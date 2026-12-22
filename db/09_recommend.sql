-- =============================================================
-- 09 借阅排行与读者聚类推荐（基于流通借阅数据）
-- 任务表对应：8. 基于流通数据的时间分析，结合数据库特性完成读者聚类推荐，
--             生成推荐进度、聚类标签，生成推荐结果；
--             12. 记录师生读者借阅历史，基于图书分类特征或借阅频次，借阅图书畅销排行，
--                 提供读者借阅图书推荐。
-- 依赖：08_cataloging.sql（book_title / book_category 已扩展为中图法多级分类）
-- 口径：
--   - 借阅排行：borrow_record 全部记录（含已还与在借），按书目统计借出册次；
--   - 读者聚类：按读者借阅册次最多的一级大类（分类偏好）+ 总借阅频次（高/中/低频）打聚类标签；
--   - 推荐结果：取读者偏好一级大类内借阅热度最高、且该读者尚未借过的书目 Top 3（热度=全书目借出册次）。
-- 可重复执行：CREATE OR REPLACE VIEW 会覆盖旧定义。
-- =============================================================
USE libdb;

-- -------------------------------------------------------------
-- 1. 图书借阅畅销排行（按书目）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_book_borrow_rank AS
SELECT b.isbn, b.title, b.author, b.category_code, c.category_name,
       COUNT(br.borrow_id) AS borrow_cnt,
       COUNT(DISTINCT br.reader_id) AS reader_cnt,
       RANK() OVER (ORDER BY COUNT(br.borrow_id) DESC) AS rank_no
  FROM book_title b
  JOIN book_category c ON c.category_code = b.category_code
  LEFT JOIN book_copy cp ON cp.isbn = b.isbn
  LEFT JOIN borrow_record br ON br.barcode = cp.barcode
 GROUP BY b.isbn, b.title, b.author, b.category_code, c.category_name;

-- -------------------------------------------------------------
-- 2. 读者分类偏好（各一级大类借阅册次与占比）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_category_pref AS
SELECT br.reader_id, rd.reader_name, LEFT(br.category_code, 1) AS top_code, tc.category_name AS top_name,
       COUNT(*) AS borrow_cnt,
       ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (PARTITION BY br.reader_id), 2) AS pref_share
  FROM borrow_record br
  JOIN reader rd ON rd.reader_id = br.reader_id
  JOIN book_category tc ON tc.category_code = LEFT(br.category_code, 1)
 WHERE br.category_code IS NOT NULL
 GROUP BY br.reader_id, rd.reader_name, LEFT(br.category_code, 1), tc.category_name;

-- -------------------------------------------------------------
-- 3. 读者聚类标签（主导大类偏好型 + 高频/中频/低频）
--    高频：累计借阅 ≥6 册次；中频：3~5 册次；低频：1~2 册次
--    偏好占比并列时取借阅册次多者，再按分类号排序，保证每人唯一一个聚类标签
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_cluster AS
SELECT c.reader_id, c.reader_name, c.top_code, c.top_name, c.borrow_cnt AS top_borrow_cnt, c.pref_share,
       t.total_cnt,
       CASE WHEN t.total_cnt >= 6 THEN '高频' WHEN t.total_cnt >= 3 THEN '中频' ELSE '低频' END AS freq_level,
       CONCAT(c.top_code, ' ', c.top_name, '偏好型') AS cluster_label,
       CONCAT(c.top_code, ' ', c.top_name, '偏好型·',
              CASE WHEN t.total_cnt >= 6 THEN '高频' WHEN t.total_cnt >= 3 THEN '中频' ELSE '低频' END) AS cluster_tag
  FROM (
    SELECT p.*, ROW_NUMBER() OVER (PARTITION BY p.reader_id
                                   ORDER BY p.pref_share DESC, p.borrow_cnt DESC, p.top_code) AS rn
      FROM v_reader_category_pref p
  ) c
  JOIN (
    SELECT reader_id, SUM(borrow_cnt) AS total_cnt
      FROM v_reader_category_pref
     GROUP BY reader_id
  ) t ON t.reader_id = c.reader_id
 WHERE c.rn = 1;

-- -------------------------------------------------------------
-- 4. 读者推荐结果（每位读者按偏好大类推荐未借过的热门书目 Top 3）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_recommend AS
SELECT x.reader_id, x.reader_name, x.cluster_tag, x.isbn, x.title, x.author, x.category_code,
       x.category_name, x.borrow_cnt AS hot_score, x.rec_no
  FROM (
    SELECT cl.reader_id, cl.reader_name, cl.cluster_tag, r.isbn, r.title, r.author, r.category_code,
           r.category_name, r.borrow_cnt,
           ROW_NUMBER() OVER (PARTITION BY cl.reader_id ORDER BY r.borrow_cnt DESC, r.isbn) AS rec_no
      FROM v_reader_cluster cl
      JOIN v_book_borrow_rank r ON LEFT(r.category_code, 1) = cl.top_code
     WHERE r.borrow_cnt > 0
       AND NOT EXISTS (SELECT 1 FROM borrow_record br
                        JOIN book_copy cp ON cp.barcode = br.barcode
                        WHERE br.reader_id = cl.reader_id AND cp.isbn = r.isbn)
  ) x
 WHERE x.rec_no <= 3;

-- -------------------------------------------------------------
-- 5. 新视图授权（最小授权：只读）
-- -------------------------------------------------------------
GRANT SELECT ON libdb.v_book_borrow_rank   TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_reader_category_pref TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_reader_cluster       TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_reader_recommend     TO 'r_catalog_admin';

GRANT SELECT ON libdb.v_book_borrow_rank   TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_category_pref TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_cluster       TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_recommend     TO 'r_reader_admin';

GRANT SELECT ON libdb.v_book_borrow_rank   TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_reader_cluster       TO 'auditor'@'localhost';

FLUSH PRIVILEGES;

-- 完成提示
SELECT '09_recommend.sql 执行完成' AS 说明,
       (SELECT COUNT(*) FROM v_book_borrow_rank WHERE borrow_cnt > 0) AS 有借阅书目数,
       (SELECT COUNT(*) FROM v_reader_cluster)                        AS 聚类读者数,
       (SELECT COUNT(*) FROM v_reader_recommend)                      AS 推荐结果条数;
