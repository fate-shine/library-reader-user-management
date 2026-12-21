-- 阶段 2：在 01、02、03、06 后执行一次；仅适用于 library_db，勿用于 libdb。
-- 先备份：DDL 隐式提交；本脚本不是已有生产库的无损迁移。
USE library_db;
SET NAMES utf8mb4;

-- 先临时兼容旧 DAMAGED，再转换并收敛至统一状态集合。
ALTER TABLE book_copy MODIFY status
  ENUM('ON_SHELF','BORROWED','RESERVED','PENDING_STORAGE','PENDING_SHELF','PENDING_REPAIR','REMOVED','LOST','DAMAGED')
  NOT NULL DEFAULT 'ON_SHELF';
UPDATE book_copy SET status='PENDING_REPAIR' WHERE status='DAMAGED';
ALTER TABLE book_copy MODIFY status
  ENUM('ON_SHELF','BORROWED','RESERVED','PENDING_STORAGE','PENDING_SHELF','PENDING_REPAIR','REMOVED','LOST')
  NOT NULL DEFAULT 'ON_SHELF';
ALTER TABLE library_area ADD COLUMN is_hot TINYINT NOT NULL DEFAULT 0 COMMENT '热门区',
  ADD CONSTRAINT ck_area_hot CHECK (is_hot IN (0,1));
ALTER TABLE book_copy ADD COLUMN is_hot TINYINT NOT NULL DEFAULT 0 COMMENT '分配架位属于热门区',
  ADD CONSTRAINT ck_copy_hot CHECK (is_hot IN (0,1));
ALTER TABLE reservation ADD COLUMN reserved_copy_id INT NULL,
  ADD UNIQUE KEY uk_reservation_copy (reserved_copy_id),
  ADD CONSTRAINT fk_reservation_copy FOREIGN KEY (reserved_copy_id) REFERENCES book_copy(copy_id);
CREATE TABLE hold_sequence (
  seq_year SMALLINT UNSIGNED PRIMARY KEY,
  last_seq INT UNSIGNED NOT NULL DEFAULT 0
) ENGINE=InnoDB COMMENT='按年分配馆藏号';
CREATE TABLE sys_operation_log (
  log_id BIGINT NOT NULL AUTO_INCREMENT PRIMARY KEY,
  user_id INT NULL,
  module VARCHAR(40) NOT NULL,
  action VARCHAR(40) NOT NULL,
  object_id VARCHAR(100) NULL,
  before_summary VARCHAR(500) NULL,
  after_summary VARCHAR(500) NULL,
  op_time DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  KEY idx_op_time_user (op_time, user_id),
  CONSTRAINT fk_op_user FOREIGN KEY (user_id) REFERENCES sys_user(user_id)
) ENGINE=InnoDB COMMENT='操作日志；归档后至少保留一年';
CREATE TABLE sys_operation_log_archive LIKE sys_operation_log;
CREATE TABLE stock_month_snapshot (
  snapshot_month DATE NOT NULL,
  cls_code VARCHAR(20) NOT NULL,
  stock_qty INT UNSIGNED NOT NULL,
  available_qty INT UNSIGNED NOT NULL,
  captured_at DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (snapshot_month, cls_code),
  CONSTRAINT fk_snapshot_category FOREIGN KEY (cls_code) REFERENCES book_category(cls_code),
  CONSTRAINT ck_snapshot_month CHECK (DAYOFMONTH(snapshot_month) = 1)
) ENGINE=InnoDB COMMENT='实际采集的月度库存快照，不回填虚构历史';

DROP FUNCTION IF EXISTS fn_gen_hold_no;
DELIMITER $$
CREATE FUNCTION fn_gen_hold_no() RETURNS VARCHAR(32)
NOT DETERMINISTIC MODIFIES SQL DATA
BEGIN
  DECLARE v_year SMALLINT;
  DECLARE v_max INT;
  DECLARE v_seq INT;
  SET v_year = YEAR(CURDATE());
  INSERT INTO hold_sequence(seq_year,last_seq) VALUES(v_year,0)
    ON DUPLICATE KEY UPDATE last_seq=last_seq;
  SELECT last_seq INTO v_seq FROM hold_sequence WHERE seq_year=v_year FOR UPDATE;
  SELECT COALESCE(MAX(CAST(RIGHT(hold_no,6) AS UNSIGNED)),0) INTO v_max
    FROM book_copy WHERE hold_no REGEXP CONCAT('^CP-',v_year,'-[0-9]{6}$');
  SET v_seq = GREATEST(v_seq,v_max) + 1;
  IF v_seq > 999999 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='本年度馆藏号已用尽'; END IF;
  UPDATE hold_sequence SET last_seq=v_seq WHERE seq_year=v_year;
  RETURN CONCAT('CP-',v_year,'-',LPAD(v_seq,6,'0'));
END$$

DROP PROCEDURE IF EXISTS sp_save_book_title$$
CREATE PROCEDURE sp_save_book_title(
 IN p_isbn VARCHAR(20), IN p_title VARCHAR(200), IN p_author VARCHAR(200),
 IN p_publisher VARCHAR(100), IN p_pub_date DATE, IN p_cls VARCHAR(20),
 IN p_price DECIMAL(10,2), IN p_operator INT)
BEGIN
  DECLARE v_before VARCHAR(500);
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  IF p_isbn IS NULL OR TRIM(p_isbn)='' OR p_title IS NULL OR TRIM(p_title)=''
     OR p_price IS NULL OR p_price<0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='ISBN、书名或价格无效';
  END IF;
  START TRANSACTION;
  SELECT MAX(title) INTO v_before FROM book_title WHERE isbn=p_isbn;
  INSERT INTO book_title(isbn,title,author,publisher,pub_date,cls_code,price)
    VALUES(p_isbn,p_title,p_author,p_publisher,p_pub_date,p_cls,p_price)
  ON DUPLICATE KEY UPDATE title=p_title, author=p_author, publisher=p_publisher,
    pub_date=p_pub_date, cls_code=p_cls, price=p_price;
  INSERT INTO sys_operation_log(user_id,module,action,object_id,before_summary,after_summary)
    VALUES(p_operator,'CATALOG','SAVE_TITLE',p_isbn,v_before,p_title);
  COMMIT;
END$$

DROP PROCEDURE IF EXISTS sp_put_on_shelf$$
CREATE PROCEDURE sp_put_on_shelf(IN p_isbn VARCHAR(20), IN p_shelf_code VARCHAR(20),
 IN p_qty INT, IN p_operator INT, OUT p_msg VARCHAR(200))
BEGIN
  DECLARE i INT DEFAULT 0; DECLARE v_shelf INT DEFAULT NULL; DECLARE v_capacity INT;
  DECLARE v_hot TINYINT; DECLARE v_occupied INT; DECLARE v_title VARCHAR(200) DEFAULT NULL;
  DECLARE v_hold VARCHAR(32); DECLARE v_copy INT; DECLARE v_res INT; DECLARE v_keep INT;
  DECLARE v_notified INT DEFAULT 0;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  IF p_qty IS NULL OR p_qty<1 OR p_qty>500 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='上架数量须在1至500之间'; END IF;
  START TRANSACTION;
  SELECT title INTO v_title FROM book_title WHERE isbn=p_isbn FOR UPDATE;
  IF v_title IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='书目不存在'; END IF;
  SELECT s.shelf_id,s.capacity,a.is_hot INTO v_shelf,v_capacity,v_hot
    FROM shelf s JOIN library_area a ON a.area_id=s.area_id WHERE s.shelf_code=p_shelf_code FOR UPDATE;
  IF v_shelf IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='书架不存在'; END IF;
  SELECT COUNT(*) INTO v_occupied FROM book_copy WHERE shelf_id=v_shelf AND status IN ('ON_SHELF','RESERVED');
  IF v_occupied+p_qty>v_capacity THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='书架容量不足'; END IF;
  WHILE i<p_qty DO
    SET v_hold=fn_gen_hold_no();
    INSERT INTO book_copy(hold_no,isbn,status,shelf_id,entry_date,is_hot)
      VALUES(v_hold,p_isbn,'ON_SHELF',v_shelf,CURDATE(),v_hot);
    SET v_copy=LAST_INSERT_ID();
    INSERT INTO shelf_movement(copy_id,move_type,to_shelf_id,operator,remark)
      VALUES(v_copy,'PUT_ON',v_shelf,p_operator,'新书上架');
    SET v_res=NULL; SET v_keep=NULL;
    SELECT res.reserve_id,ru.reserve_keep_days INTO v_res,v_keep
      FROM reservation res JOIN reader r ON r.reader_id=res.reader_id
      JOIN book_title bt ON bt.isbn=res.isbn
      JOIN borrow_rule ru ON ru.cat_id=r.cat_id AND ru.cls_code=bt.cls_code
     WHERE res.isbn=p_isbn AND res.status='WAITING' AND r.status='NORMAL'
       AND r.expire_date>=CURDATE()
     ORDER BY res.apply_date,res.priority,res.reserve_id LIMIT 1 FOR UPDATE;
    IF v_res IS NOT NULL THEN
      UPDATE reservation SET status='NOTIFIED',reserved_copy_id=v_copy,notify_date=CURDATE(),
        due_date=DATE_ADD(CURDATE(),INTERVAL v_keep DAY),remark='到书已保留，请在期限内借阅'
        WHERE reserve_id=v_res;
      UPDATE book_copy SET status='RESERVED' WHERE copy_id=v_copy;
      SET v_notified=v_notified+1;
    END IF;
    INSERT INTO sys_operation_log(user_id,module,action,object_id,after_summary)
      VALUES(p_operator,'CATALOG','PUT_ON',v_hold,p_shelf_code);
    SET i=i+1;
  END WHILE;
  COMMIT;
  SET p_msg=CONCAT('上架 ',p_qty,' 册，预约通知 ',v_notified,' 人');
END$$

-- 旧的批量通知过程不再直接修改预约，避免绕过实际单册分配。
DROP PROCEDURE IF EXISTS sp_notify_arrival$$
CREATE PROCEDURE sp_notify_arrival(IN p_isbn VARCHAR(20), OUT p_msg VARCHAR(200))
BEGIN
  SET p_msg='通知由新书上架过程按实际册数分配，未执行批量通知';
END$$

-- 衔接已有借阅接口：锁定读者与单册，预约保留只能由对应读者领取。
DROP PROCEDURE IF EXISTS sp_borrow_book$$
CREATE PROCEDURE sp_borrow_book(IN p_card_no VARCHAR(32), IN p_hold_no VARCHAR(32),
 IN p_operator INT, OUT p_borrow_id INT, OUT p_msg VARCHAR(200))
BEGIN
  DECLARE v_reader INT DEFAULT NULL; DECLARE v_cat INT; DECLARE v_reader_status VARCHAR(20);
  DECLARE v_expire DATE; DECLARE v_copy INT DEFAULT NULL; DECLARE v_status VARCHAR(20);
  DECLARE v_isbn VARCHAR(20); DECLARE v_cls VARCHAR(20); DECLARE v_can INT DEFAULT NULL;
  DECLARE v_max INT; DECLARE v_days INT; DECLARE v_holding INT; DECLARE v_reserved INT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  START TRANSACTION;
  SELECT reader_id,cat_id,status,expire_date INTO v_reader,v_cat,v_reader_status,v_expire
    FROM reader WHERE card_no=p_card_no FOR UPDATE;
  IF v_reader IS NULL OR v_reader_status<>'NORMAL' OR v_expire<CURDATE() THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='借书证不存在、已过期或状态异常';
  END IF;
  IF fn_reader_can_borrow(v_reader)=0 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='存在未缴罚款'; END IF;
  SELECT copy_id,status,isbn INTO v_copy,v_status,v_isbn FROM book_copy WHERE hold_no=p_hold_no FOR UPDATE;
  IF v_copy IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='馆藏号不存在'; END IF;
  IF v_status='RESERVED' THEN
    SELECT COUNT(*) INTO v_reserved FROM reservation WHERE reserved_copy_id=v_copy
      AND reader_id=v_reader AND status='NOTIFIED' AND due_date>=CURDATE();
    IF v_reserved<>1 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='该册已预约保留给其他读者或已过期'; END IF;
  ELSEIF v_status<>'ON_SHELF' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='该册当前不可借';
  END IF;
  SELECT cls_code INTO v_cls FROM book_title WHERE isbn=v_isbn;
  SELECT can_borrow,max_books,borrow_days INTO v_can,v_max,v_days
    FROM borrow_rule WHERE cat_id=v_cat AND cls_code=v_cls;
  IF v_can IS NULL OR v_can<>1 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='未配置借阅规则或不可借阅'; END IF;
  SELECT COUNT(*) INTO v_holding FROM borrow_record br
    JOIN book_copy bc ON bc.copy_id=br.copy_id JOIN book_title bt ON bt.isbn=bc.isbn
    WHERE br.reader_id=v_reader AND br.status IN ('BORROWING','OVERDUE') AND bt.cls_code=v_cls;
  IF v_holding>=v_max THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='已达到该分类借阅上限'; END IF;
  INSERT INTO borrow_record(reader_id,copy_id,borrow_date,due_date,status,operator)
    VALUES(v_reader,v_copy,CURDATE(),DATE_ADD(CURDATE(),INTERVAL v_days DAY),'BORROWING',p_operator);
  SET p_borrow_id=LAST_INSERT_ID();
  SET p_msg=CONCAT('借书成功：应还日期 ',DATE_ADD(CURDATE(),INTERVAL v_days DAY));
  COMMIT;
END$$

DROP TRIGGER IF EXISTS trg_reserve_picked$$
CREATE TRIGGER trg_reserve_picked AFTER INSERT ON borrow_record FOR EACH ROW
BEGIN
  UPDATE reservation SET status='PICKED',reserved_copy_id=NULL
   WHERE reader_id=NEW.reader_id AND reserved_copy_id=NEW.copy_id AND status='NOTIFIED';
END$$

DROP TRIGGER IF EXISTS trg_area_hot_update$$
CREATE TRIGGER trg_area_hot_update AFTER UPDATE ON library_area FOR EACH ROW
BEGIN
  IF NEW.is_hot<>OLD.is_hot THEN
    UPDATE book_copy bc JOIN shelf s ON s.shelf_id=bc.shelf_id
       SET bc.is_hot=NEW.is_hot WHERE s.area_id=NEW.area_id;
  END IF;
END$$

DROP PROCEDURE IF EXISTS sp_shelf_move$$
CREATE PROCEDURE sp_shelf_move(
 IN p_hold_no VARCHAR(32), IN p_type VARCHAR(10), IN p_shelf_code VARCHAR(20),
 IN p_operator INT, OUT p_msg VARCHAR(200))
BEGIN
  DECLARE v_copy INT DEFAULT NULL; DECLARE v_from INT; DECLARE v_to INT DEFAULT NULL;
  DECLARE v_status VARCHAR(20); DECLARE v_capacity INT; DECLARE v_occupied INT; DECLARE v_hot TINYINT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  IF p_type NOT IN ('MOVE','TAKE_OFF') OR p_type IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='操作类型必须为 MOVE 或 TAKE_OFF';
  END IF;
  START TRANSACTION;
  SELECT copy_id,shelf_id,status INTO v_copy,v_from,v_status FROM book_copy WHERE hold_no=p_hold_no FOR UPDATE;
  IF v_copy IS NULL OR v_status <> 'ON_SHELF' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='馆藏不存在或不处于可移架状态';
  END IF;
  IF p_type='MOVE' THEN
    SELECT s.shelf_id,s.capacity,a.is_hot INTO v_to,v_capacity,v_hot
      FROM shelf s JOIN library_area a ON a.area_id=s.area_id WHERE s.shelf_code=p_shelf_code FOR UPDATE;
    IF v_to IS NULL OR v_to=v_from THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='目标架位不存在或与原架位相同'; END IF;
    SELECT COUNT(*) INTO v_occupied FROM book_copy WHERE shelf_id=v_to AND status IN ('ON_SHELF','RESERVED');
    IF v_occupied>=v_capacity THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='目标书架容量不足'; END IF;
    UPDATE book_copy SET shelf_id=v_to,is_hot=v_hot WHERE copy_id=v_copy;
    SET p_msg='移架成功';
  ELSE
    UPDATE book_copy SET shelf_id=NULL,is_hot=0,status='REMOVED' WHERE copy_id=v_copy;
    SET p_msg='下架注销成功';
  END IF;
  INSERT INTO shelf_movement(copy_id,move_type,from_shelf_id,to_shelf_id,operator,remark)
    VALUES(v_copy,p_type,v_from,v_to,p_operator,p_msg);
  INSERT INTO sys_operation_log(user_id,module,action,object_id,before_summary,after_summary)
    VALUES(p_operator,'CATALOG',p_type,p_hold_no,CONCAT('shelf=',v_from),CONCAT('shelf=',COALESCE(v_to,'NULL')));
  COMMIT;
END$$

DROP PROCEDURE IF EXISTS sp_re_shelf_copy$$
CREATE PROCEDURE sp_re_shelf_copy(IN p_hold_no VARCHAR(32), IN p_shelf_code VARCHAR(20),
 IN p_operator INT, OUT p_msg VARCHAR(200))
BEGIN
  DECLARE v_copy INT DEFAULT NULL; DECLARE v_status VARCHAR(20); DECLARE v_old INT;
  DECLARE v_shelf INT DEFAULT NULL; DECLARE v_capacity INT; DECLARE v_count INT; DECLARE v_hot TINYINT;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  START TRANSACTION;
  SELECT copy_id,status,shelf_id INTO v_copy,v_status,v_old FROM book_copy WHERE hold_no=p_hold_no FOR UPDATE;
  IF v_copy IS NULL OR v_status NOT IN ('PENDING_SHELF','PENDING_REPAIR') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='仅待上架或已修复馆藏可以重新上架';
  END IF;
  SELECT s.shelf_id,s.capacity,a.is_hot INTO v_shelf,v_capacity,v_hot
    FROM shelf s JOIN library_area a ON a.area_id=s.area_id WHERE s.shelf_code=p_shelf_code FOR UPDATE;
  IF v_shelf IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='书架不存在'; END IF;
  SELECT COUNT(*) INTO v_count FROM book_copy WHERE shelf_id=v_shelf AND status IN ('ON_SHELF','RESERVED');
  IF v_count>=v_capacity THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='目标书架容量不足'; END IF;
  UPDATE book_copy SET status='ON_SHELF',shelf_id=v_shelf,is_hot=v_hot WHERE copy_id=v_copy;
  INSERT INTO shelf_movement(copy_id,move_type,from_shelf_id,to_shelf_id,operator,remark)
    VALUES(v_copy,'PUT_ON',v_old,v_shelf,p_operator,'重新上架');
  INSERT INTO sys_operation_log(user_id,module,action,object_id,before_summary,after_summary)
    VALUES(p_operator,'CATALOG','RE_SHELF',p_hold_no,v_status,p_shelf_code);
  SET p_msg='重新上架成功';
  COMMIT;
END$$

DROP PROCEDURE IF EXISTS sp_search_catalog$$
CREATE PROCEDURE sp_search_catalog(IN p_keyword VARCHAR(200), IN p_cls VARCHAR(20),
 IN p_sort VARCHAR(10), IN p_page INT, IN p_page_size INT)
BEGIN
  DECLARE v_offset INT;
  IF p_page IS NULL OR p_page_size IS NULL OR p_page<1 OR p_page_size<1 OR p_page_size>100
     OR p_page>100000 OR p_sort NOT IN ('TITLE','NEWEST','AVAILABLE') OR p_sort IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='分页或排序参数无效';
  END IF;
  SET v_offset=(p_page-1)*p_page_size;
  WITH RECURSIVE descendants AS (
    SELECT cls_code FROM book_category WHERE cls_code=p_cls
    UNION DISTINCT
    SELECT c.cls_code FROM book_category c JOIN descendants d ON c.parent_code=d.cls_code
  )
  SELECT b.isbn,b.title,b.author,b.publisher,b.pub_date,b.cls_code,b.summary,
    SUM(CASE WHEN bc.copy_id IS NOT NULL AND bc.status NOT IN ('REMOVED','LOST') THEN 1 ELSE 0 END) AS total_copies,
    SUM(CASE WHEN bc.status='ON_SHELF' THEN 1 ELSE 0 END) AS available_copies,
    COUNT(*) OVER() AS total_titles
  FROM book_title b LEFT JOIN book_copy bc ON bc.isbn=b.isbn
  WHERE (p_cls IS NULL OR p_cls='' OR b.cls_code IN (SELECT cls_code FROM descendants))
    AND (p_keyword IS NULL OR p_keyword='' OR b.title LIKE CONCAT('%',p_keyword,'%')
      OR b.author LIKE CONCAT('%',p_keyword,'%') OR b.publisher LIKE CONCAT('%',p_keyword,'%')
      OR b.isbn LIKE CONCAT('%',p_keyword,'%'))
  GROUP BY b.isbn,b.title,b.author,b.publisher,b.pub_date,b.cls_code,b.summary
  ORDER BY CASE WHEN p_sort='TITLE' THEN b.title END ASC,
    CASE WHEN p_sort='NEWEST' THEN b.pub_date END DESC,
    CASE WHEN p_sort='AVAILABLE' THEN available_copies END DESC,b.isbn ASC
  LIMIT p_page_size OFFSET v_offset;
END$$

DROP PROCEDURE IF EXISTS sp_release_expired_reservations$$
CREATE PROCEDURE sp_release_expired_reservations()
BEGIN
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  START TRANSACTION;
  UPDATE book_copy bc JOIN reservation r ON r.reserved_copy_id=bc.copy_id
     SET bc.status='ON_SHELF'
   WHERE r.status='NOTIFIED' AND r.due_date<CURDATE() AND bc.status='RESERVED';
  UPDATE reservation SET status='EXPIRED',reserved_copy_id=NULL,remark='预约超期，已释放'
   WHERE status='NOTIFIED' AND due_date<CURDATE();
  COMMIT;
END$$

DROP PROCEDURE IF EXISTS sp_archive_operation_log$$
CREATE PROCEDURE sp_archive_operation_log(IN p_year INT)
BEGIN
  DECLARE v_start DATE; DECLARE v_end DATE;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION BEGIN ROLLBACK; RESIGNAL; END;
  IF p_year IS NULL OR p_year<1000 OR p_year>9998 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='归档年份无效';
  END IF;
  SET v_start=STR_TO_DATE(CONCAT(p_year,'-01-01'),'%Y-%m-%d');
  SET v_end=DATE_ADD(v_start,INTERVAL 1 YEAR);
  IF v_end>DATE_SUB(CURDATE(),INTERVAL 1 YEAR) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='该年度尚未全部满一年，不能归档';
  END IF;
  START TRANSACTION;
  INSERT INTO sys_operation_log_archive SELECT * FROM sys_operation_log
    WHERE op_time>=v_start AND op_time<v_end;
  DELETE FROM sys_operation_log WHERE op_time>=v_start AND op_time<v_end;
  COMMIT;
END$$

DROP PROCEDURE IF EXISTS sp_take_stock_snapshot$$
CREATE PROCEDURE sp_take_stock_snapshot()
BEGIN
  INSERT INTO stock_month_snapshot(snapshot_month,cls_code,stock_qty,available_qty)
  SELECT DATE_FORMAT(CURDATE(),'%Y-%m-01'),c.cls_code,
    COUNT(bc.copy_id),SUM(CASE WHEN bc.status='ON_SHELF' THEN 1 ELSE 0 END)
  FROM book_category c LEFT JOIN book_title b ON b.cls_code=c.cls_code
    LEFT JOIN book_copy bc ON bc.isbn=b.isbn AND bc.status NOT IN ('REMOVED','LOST')
  GROUP BY c.cls_code;
END$$
DELIMITER ;

DROP VIEW IF EXISTS v_circulation_month;
CREATE VIEW v_circulation_month AS
WITH RECURSIVE m AS (
 SELECT DATE_SUB(br.borrow_date,INTERVAL DAYOFMONTH(br.borrow_date)-1 DAY) AS month_date,
   bt.cls_code,COUNT(*) AS lend_cnt
 FROM borrow_record br JOIN book_copy bc ON bc.copy_id=br.copy_id
 JOIN book_title bt ON bt.isbn=bc.isbn GROUP BY month_date,bt.cls_code
), months AS (
 SELECT MIN(month_date) AS month_date FROM m HAVING MIN(month_date) IS NOT NULL
 UNION ALL
 SELECT DATE_ADD(month_date,INTERVAL 1 MONTH) FROM months
  WHERE month_date < (SELECT MAX(month_date) FROM m)
)
SELECT DATE_FORMAT(n.month_date,'%Y-%m') AS ym,c.cls_code,c.cls_name,COALESCE(a.lend_cnt,0) AS lend_cnt,
 COALESCE(b.lend_cnt,0) AS prev_month_cnt,
 ROUND((COALESCE(a.lend_cnt,0)-COALESCE(b.lend_cnt,0))*100/NULLIF(b.lend_cnt,0),2) AS mom_pct,
 COALESCE(y.lend_cnt,0) AS last_year_cnt,
 ROUND((COALESCE(a.lend_cnt,0)-COALESCE(y.lend_cnt,0))*100/NULLIF(y.lend_cnt,0),2) AS yoy_pct
FROM months n CROSS JOIN book_category c
LEFT JOIN m a ON a.cls_code=c.cls_code AND a.month_date=n.month_date
LEFT JOIN m b ON b.cls_code=c.cls_code AND b.month_date=DATE_SUB(n.month_date,INTERVAL 1 MONTH)
LEFT JOIN m y ON y.cls_code=c.cls_code AND y.month_date=DATE_SUB(n.month_date,INTERVAL 1 YEAR);

CREATE VIEW v_stock_trend AS
SELECT a.snapshot_month,a.cls_code,c.cls_name,a.stock_qty,a.available_qty,
 b.stock_qty AS previous_stock,
 ROUND((a.stock_qty-b.stock_qty)*100/NULLIF(b.stock_qty,0),2) AS mom_pct,
 y.stock_qty AS last_year_stock,
 ROUND((a.stock_qty-y.stock_qty)*100/NULLIF(y.stock_qty,0),2) AS yoy_pct
FROM stock_month_snapshot a JOIN book_category c ON c.cls_code=a.cls_code
LEFT JOIN stock_month_snapshot b ON b.cls_code=a.cls_code AND b.snapshot_month=DATE_SUB(a.snapshot_month,INTERVAL 1 MONTH)
LEFT JOIN stock_month_snapshot y ON y.cls_code=a.cls_code AND y.snapshot_month=DATE_SUB(a.snapshot_month,INTERVAL 1 YEAR);
