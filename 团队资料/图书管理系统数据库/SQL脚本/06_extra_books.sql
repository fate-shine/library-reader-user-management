-- =====================================================================
-- 图书管理系统 数据库设计  —— 06 补充数据与推荐过程（在 03 之后执行）
-- 说明：为「数据挖掘·个性化推荐」补充新入库书目与少量借阅历史，
--       并更新 sp_recommend_books（输出相似读者借阅次数）。
-- =====================================================================
USE library_db;
SET NAMES utf8mb4;

-- 1) 新书编目（数据库类）
INSERT INTO book_title(isbn, title, author, publisher, pub_date, cls_code, price, cover_path, summary) VALUES
('9787111701234','高性能MySQL（第4版）','Baron Schwartz','机械工业出版社','2023-05-01','TP311.13',128.00,'/cover/9787111701234.jpg','MySQL 性能优化与架构经典'),
('9787111601234','数据库系统实现','Jeffrey Ullman','机械工业出版社','2021-09-01','TP311.13',89.00,'/cover/9787111601234.jpg','数据库内核实现原理'),
('9787115512345','SQL进阶教程','MICK','人民邮电出版社','2022-11-01','TP311.13',69.00,'/cover/9787115512345.jpg','SQL 高级技巧与实战');

-- 2) 新书上架
INSERT INTO book_copy(hold_no, isbn, status, shelf_id, entry_date, remark) VALUES
('CP-2026-100001','9787111701234','ON_SHELF',(SELECT shelf_id FROM shelf WHERE shelf_code='A-01-3'),'2026-09-20','新书入库'),
('CP-2026-100002','9787111701234','ON_SHELF',(SELECT shelf_id FROM shelf WHERE shelf_code='A-01-3'),'2026-09-20','新书入库'),
('CP-2026-100003','9787111601234','ON_SHELF',(SELECT shelf_id FROM shelf WHERE shelf_code='A-02-1'),'2026-09-20','新书入库'),
('CP-2026-100004','9787111601234','ON_SHELF',(SELECT shelf_id FROM shelf WHERE shelf_code='A-02-1'),'2026-09-20','新书入库'),
('CP-2026-100005','9787115512345','ON_SHELF',(SELECT shelf_id FROM shelf WHERE shelf_code='A-01-2'),'2026-09-20','新书入库'),
('CP-2026-100006','9787115512345','ON_SHELF',(SELECT shelf_id FROM shelf WHERE shelf_code='A-01-2'),'2026-09-20','新书入库');

-- 3) 相似偏好读者的历史借阅（供聚类推荐使用；注意触发器中会更新 book_copy，
--    因此 copy_id 先用变量取出，避免 "Can't update table used by statement" 错误）
SET @c1=(SELECT copy_id FROM book_copy WHERE hold_no='CP-2026-100001');
SET @c2=(SELECT copy_id FROM book_copy WHERE hold_no='CP-2026-100003');
SET @c3=(SELECT copy_id FROM book_copy WHERE hold_no='CP-2026-100005');
SET @c4=(SELECT copy_id FROM book_copy WHERE hold_no='CP-2026-100004');
INSERT INTO borrow_record(reader_id, copy_id, borrow_date, due_date, return_date, status, operator) VALUES
(2,@c1,'2026-06-05','2026-07-05','2026-06-28','RETURNED',2),
(10,@c2,'2026-06-18','2026-08-17','2026-07-30','RETURNED',3),
(11,@c3,'2026-07-02','2026-07-17','2026-07-15','RETURNED',2),
(2,@c4,'2026-08-01','2026-09-30','2026-09-10','RETURNED',3);
UPDATE book_copy SET status='ON_SHELF' WHERE hold_no LIKE 'CP-2026-1000%';

-- 4) 更新数据挖掘过程：输出相似读者借阅次数，便于排序推荐
DROP PROCEDURE IF EXISTS sp_recommend_books;
DELIMITER $$
CREATE PROCEDURE sp_recommend_books(IN p_card_no VARCHAR(32))
BEGIN
  WITH pref AS (
    SELECT reader_id, cls_code, SUM(borrow_cnt) AS cnt FROM v_reader_preference GROUP BY reader_id, cls_code
  ),
  norm AS (
    SELECT reader_id, SQRT(SUM(cnt*cnt)) AS n FROM pref GROUP BY reader_id
  ),
  sim AS (
    SELECT pr.reader_id, SUM(pr.cnt*t.cnt)/(n1.n*n2.n) AS cos_sim
    FROM pref pr
    JOIN pref t ON t.cls_code = pr.cls_code
    JOIN norm n1 ON n1.reader_id = pr.reader_id
    JOIN norm n2 ON n2.reader_id = t.reader_id
    JOIN reader rt ON rt.reader_id = t.reader_id
    WHERE rt.card_no = p_card_no AND pr.reader_id <> t.reader_id
    GROUP BY pr.reader_id, n1.n, n2.n ORDER BY cos_sim DESC LIMIT 5
  )
  SELECT r.card_no AS 目标读者, r.name AS 目标读者姓名,
         ROUND(s.cos_sim,4) AS 兴趣相似度,
         sr.card_no AS 相似读者, sr.name AS 相似读者姓名,
         bt.title AS 推荐书目, bt.author AS 作者, c.cls_name AS 分类, bt.price AS 单价,
         COUNT(*) AS 相似读者借阅次数
  FROM sim s
  JOIN reader r ON r.card_no = p_card_no
  JOIN reader sr ON sr.reader_id = s.reader_id
  JOIN borrow_record br ON br.reader_id = s.reader_id
  JOIN book_copy bc ON bc.copy_id = br.copy_id
  JOIN book_title bt ON bt.isbn = bc.isbn
  JOIN book_category c ON c.cls_code = bt.cls_code
  WHERE NOT EXISTS (SELECT 1 FROM borrow_record x JOIN book_copy y ON y.copy_id = x.copy_id
                    WHERE x.reader_id = r.reader_id AND y.isbn = bt.isbn)
  GROUP BY r.card_no, r.name, s.cos_sim, sr.card_no, sr.name, bt.title, bt.author, c.cls_name, bt.price
  ORDER BY s.cos_sim DESC, 相似读者借阅次数 DESC LIMIT 10;
END$$
DELIMITER ;
