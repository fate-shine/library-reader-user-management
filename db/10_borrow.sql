-- =============================================================
-- 图书管理系统 · 流通管理：预约与借阅（王圣川分工：阶段 2~5 实现）
-- 10 借阅办理、续借、预约核销与超时释放、借阅查询统计
-- DBMS: MySQL 8.0   引擎: InnoDB   字符集: utf8mb4
-- 前置：已按顺序执行 01_schema.sql ~ 06_privileges.sql、08_cataloging.sql、09_recommend.sql
-- 依赖：book_title / book_copy / reservation（编目模块）、reader / reader_type /
--       reader_type_category / library_card / fine（读者模块）
-- 说明：本脚本可重复执行（CREATE OR REPLACE VIEW 覆盖旧视图；过程/事件先 DROP 再 CREATE）。
--       重新初始化请按 01 → 02 → 03 → 04 → 05 → 06 → 08 → 09 → 10 顺序执行。
-- =============================================================
USE libdb;
SET NAMES utf8mb4;

-- =============================================================
-- 一、子模式视图（借阅身份验证、借阅明细、被借史、借阅次数统计）
-- =============================================================

-- 1.1 读者借阅身份验证聚合视图
--     一次返回：读者基本信息 + 借阅参数 + 借书证有效性 + 当前在借明细 + 超期未还数 + 未缴罚款
CREATE OR REPLACE VIEW v_reader_borrow_check AS
SELECT r.reader_id, r.reader_name, r.campus_no, r.dept, r.class_name,
       r.status                              AS reader_status,
       rt.type_id, rt.type_name,
       rt.max_borrow, rt.max_days, rt.max_renew, rt.renew_days,
       rt.max_reserve, rt.reserve_keep_days,
       c.card_no, c.status                   AS card_status, c.expire_date,
       CASE WHEN r.status = '正常'
             AND c.status = '正常'
             AND (c.expire_date IS NULL OR c.expire_date >= CURDATE())
            THEN 1 ELSE 0 END                AS card_valid,
       (SELECT COUNT(*) FROM borrow_record br
         WHERE br.reader_id = r.reader_id AND br.status = '借出')   AS borrowing_cnt,
       (SELECT COUNT(*) FROM borrow_record br
         WHERE br.reader_id = r.reader_id AND br.status = '逾期')   AS overdue_cnt,
       (SELECT COUNT(*) FROM borrow_record br
         WHERE br.reader_id = r.reader_id AND br.status IN ('借出','逾期')) AS holding_cnt,
       (SELECT COUNT(*) FROM fine f
         WHERE f.reader_id = r.reader_id AND f.status = '未缴')     AS unpaid_cnt,
       (SELECT IFNULL(SUM(f.amount - f.paid_amount), 0) FROM fine f
         WHERE f.reader_id = r.reader_id AND f.status = '未缴')     AS unpaid_amount
  FROM reader r
  JOIN reader_type rt ON rt.type_id = r.type_id
  LEFT JOIN library_card c ON c.reader_id = r.reader_id AND c.status <> '注销';

-- 1.2 借阅明细综合视图（读者 + 书目 + 馆藏 + 超期状态；供综合查询与借阅史）
CREATE OR REPLACE VIEW v_borrow_detail AS
SELECT br.borrow_id,
       br.reader_id, r.reader_name, r.campus_no, r.dept, r.class_name, rt.type_name,
       br.barcode, cp.isbn, bt.title AS book_title, bt.author,
       br.category_code, c.category_name,
       br.borrow_date, br.due_date, br.return_date, br.renew_count, br.status,
       CASE WHEN br.return_date IS NULL AND br.due_date < CURDATE()
                 THEN DATEDIFF(CURDATE(), br.due_date)
            ELSE 0 END                        AS overdue_days
  FROM borrow_record br
  JOIN reader r          ON r.reader_id = br.reader_id
  JOIN reader_type rt    ON rt.type_id = r.type_id
  LEFT JOIN book_copy cp ON cp.barcode = br.barcode
  LEFT JOIN book_title bt ON bt.isbn = cp.isbn
  LEFT JOIN book_category c ON c.category_code = COALESCE(br.category_code, bt.category_code);

-- 1.3 图书被借阅史视图（按书目/单册查询历次借阅）
CREATE OR REPLACE VIEW v_book_borrow_history AS
SELECT br.borrow_id, cp.isbn, bt.title, bt.author, br.barcode,
       br.reader_id, r.reader_name, r.campus_no,
       br.borrow_date, br.due_date, br.return_date, br.renew_count, br.status
  FROM borrow_record br
  LEFT JOIN book_copy cp ON cp.barcode = br.barcode
  LEFT JOIN book_title bt ON bt.isbn = cp.isbn
  JOIN reader r ON r.reader_id = br.reader_id;

-- 1.4 读者借阅次数统计视图（按读者：累计/在借/超期/已还）
CREATE OR REPLACE VIEW v_reader_borrow_stat AS
SELECT r.reader_id, r.reader_name, r.campus_no, r.dept, r.class_name, rt.type_name,
       COUNT(br.borrow_id) AS borrow_total,
       IFNULL(SUM(br.status IN ('借出','逾期')), 0) AS holding_cnt,
       IFNULL(SUM(br.status = '逾期'), 0) AS overdue_cnt,
       IFNULL(SUM(br.status = '已还'), 0) AS returned_cnt,
       IFNULL(SUM(br.renew_count), 0) AS renew_total
  FROM reader r
  JOIN reader_type rt ON rt.type_id = r.type_id
  LEFT JOIN borrow_record br ON br.reader_id = r.reader_id
 GROUP BY r.reader_id, r.reader_name, r.campus_no, r.dept, r.class_name, rt.type_name;

-- 1.5 图书借阅次数统计视图（按书目：被借册次/人数）
CREATE OR REPLACE VIEW v_book_borrow_stat AS
SELECT bt.isbn, bt.title, bt.author, bt.category_code, c.category_name,
       COUNT(br.borrow_id) AS borrow_cnt,
       COUNT(DISTINCT br.reader_id) AS reader_cnt
  FROM book_title bt
  JOIN book_category c ON c.category_code = bt.category_code
  LEFT JOIN book_copy cp ON cp.isbn = bt.isbn
  LEFT JOIN borrow_record br ON br.barcode = cp.barcode
 GROUP BY bt.isbn, bt.title, bt.author, bt.category_code, c.category_name;

-- =============================================================
-- 二、存储过程
-- =============================================================
DROP PROCEDURE IF EXISTS sp_borrow_book;
DROP PROCEDURE IF EXISTS sp_renew_book;
DROP PROCEDURE IF EXISTS sp_cancel_reservation;
DROP PROCEDURE IF EXISTS sp_release_expired_reservations;
DELIMITER $$

-- 2.1 借书核心事务（读者身份验证 + 规则校验 + 并发防重借 + 预留核销 + 自动算应还日）
--     并发控制：整个校验与写入包裹在同一事务内，并用 SELECT ... FOR UPDATE
--     锁定目标 book_copy 行，保证同一册书不会被多人同时借走（InnoDB 行锁）。
CREATE PROCEDURE sp_borrow_book(
  IN  p_reader_id VARCHAR(20),
  IN  p_barcode   VARCHAR(30),
  IN  p_operator  INT,
  OUT p_borrow_id BIGINT,
  OUT p_msg       VARCHAR(200)
)
BEGIN
  DECLARE v_copy_id    BIGINT       DEFAULT NULL;
  DECLARE v_status     VARCHAR(20)  DEFAULT NULL;
  DECLARE v_isbn       VARCHAR(20)  DEFAULT NULL;
  DECLARE v_title      VARCHAR(200) DEFAULT NULL;
  DECLARE v_cat        VARCHAR(20)  DEFAULT NULL;
  DECLARE v_rt_id      INT          DEFAULT NULL;
  DECLARE v_max_borrow INT          DEFAULT 0;
  DECLARE v_max_days   INT          DEFAULT 0;
  DECLARE v_holding    INT          DEFAULT 0;
  DECLARE v_overdue    INT          DEFAULT 0;
  DECLARE v_reserve_id INT          DEFAULT NULL;
  DECLARE v_res_reader VARCHAR(20)  DEFAULT NULL;
  DECLARE v_due        DATE         DEFAULT NULL;
  DECLARE v_err        VARCHAR(200) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET p_borrow_id = NULL;
  SET p_msg = NULL;
  START TRANSACTION;

  -- 1) 读者存在且状态正常
  SELECT r.type_id, rt.max_borrow, rt.max_days
    INTO v_rt_id, v_max_borrow, v_max_days
    FROM reader r
    JOIN reader_type rt ON rt.type_id = r.type_id
   WHERE r.reader_id = p_reader_id AND r.status = '正常';
  IF v_rt_id IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：读者不存在或已注销';
  END IF;

  -- 2) 借书证有效（未挂失、未注销、未过期）
  IF NOT EXISTS (SELECT 1 FROM library_card c
                  WHERE c.reader_id = p_reader_id AND c.status = '正常'
                    AND (c.expire_date IS NULL OR c.expire_date >= CURDATE())) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：借书证无效（未办理/已挂失/已过期），请先到读者管理处理';
  END IF;

  -- 3) 无未缴罚款
  IF EXISTS (SELECT 1 FROM fine f WHERE f.reader_id = p_reader_id AND f.status = '未缴') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：存在未缴罚款，缴清后方可借阅';
  END IF;

  -- 4) 无超期未还
  SELECT COUNT(*) INTO v_overdue FROM borrow_record br
   WHERE br.reader_id = p_reader_id AND br.status = '逾期';
  IF v_overdue > 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：存在超期未还图书，请先归还并处理逾期';
  END IF;

  -- 5) 锁定目标馆藏单册（并发防重借：FOR UPDATE 行锁）
  SELECT cp.copy_id, cp.status, cp.isbn
    INTO v_copy_id, v_status, v_isbn
    FROM book_copy cp
   WHERE cp.barcode = p_barcode
   FOR UPDATE;
  IF v_copy_id IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：馆藏条码不存在';
  END IF;

  -- 6) 状态校验 + 预约预留校验
  IF v_status = 'BORROWED' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：该书已被借出';
  ELSEIF v_status = 'RESERVED' THEN
    -- 被预约保留的书：仅对应预约读者可借，借出后核销预约
    SELECT rv.reserve_id, rv.reader_id INTO v_reserve_id, v_res_reader
      FROM reservation rv
     WHERE rv.copy_id = v_copy_id AND rv.status = 'NOTIFIED'
     ORDER BY rv.reserve_id LIMIT 1;
    IF v_reserve_id IS NULL OR v_res_reader <> p_reader_id THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：该书已被他人预约保留，仅预约读者本人可借';
    END IF;
  ELSEIF v_status <> 'ON_SHELF' THEN
    SET v_err = CONCAT('借书失败：该书当前状态为 ', v_status, '，不可外借');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  -- 7) 书目信息与分类
  SELECT bt.title, bt.category_code INTO v_title, v_cat
    FROM book_title bt WHERE bt.isbn = v_isbn;
  IF v_title IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：书目信息缺失';
  END IF;

  -- 8) 读者类型可借分类（按大类授权，对子类自动生效）
  IF fn_reader_can_borrow_category(p_reader_id, v_cat) = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：该读者类型不可借阅此类图书（借阅范围限制）';
  END IF;

  -- 9) 总册数上限（在借 = 借出 + 逾期）
  SELECT COUNT(*) INTO v_holding FROM borrow_record br
   WHERE br.reader_id = p_reader_id AND br.status IN ('借出','逾期');
  IF v_holding >= v_max_borrow THEN
    SET v_err = CONCAT('借书失败：已达最大可借册数（', v_max_borrow, ' 册），当前在借 ', v_holding, ' 册');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  -- 10) 自动计算应还日期
  SET v_due = DATE_ADD(CURDATE(), INTERVAL v_max_days DAY);

  -- 11) 写借阅记录 + 联动馆藏状态（在架/预约保留 → 借出，清空架位）
  INSERT INTO borrow_record (reader_id, barcode, book_title, category_code, borrow_date, due_date, renew_count, status)
  VALUES (p_reader_id, p_barcode, v_title, v_cat, CURDATE(), v_due, 0, '借出');
  SET p_borrow_id = LAST_INSERT_ID();

  UPDATE book_copy SET status = 'BORROWED', shelf_id = NULL WHERE copy_id = v_copy_id;

  -- 12) 核销预约（预约读者本人取书）
  IF v_reserve_id IS NOT NULL THEN
    UPDATE reservation
       SET status = 'PICKED', remark = CONCAT(IFNULL(remark, ''), ' [已借出]')
     WHERE reserve_id = v_reserve_id;
  END IF;

  CALL sp_log_operation(p_operator, '流通.借书', 'borrow_record', p_barcode, 'SUCCESS',
       CONCAT('读者 ', p_reader_id, ' 借阅《', v_title, '》', p_barcode,
              IF(v_reserve_id IS NOT NULL, CONCAT('（核销预约单 ', v_reserve_id, '）'), ''),
              '，应还 ', v_due));

  COMMIT;
  SET p_msg = CONCAT('借书成功：应还日期 ', v_due, '（该读者类型可借 ', v_max_days, ' 天）');
END$$

-- 2.2 续借（在借未超期 + 未达续借次数上限 + 无他人排队预约）
CREATE PROCEDURE sp_renew_book(
  IN  p_borrow_id BIGINT,
  IN  p_operator  INT,
  OUT p_msg       VARCHAR(200)
)
BEGIN
  DECLARE v_reader     VARCHAR(20)  DEFAULT NULL;
  DECLARE v_status     VARCHAR(10)  DEFAULT NULL;
  DECLARE v_due        DATE         DEFAULT NULL;
  DECLARE v_renew      TINYINT      DEFAULT 0;
  DECLARE v_barcode    VARCHAR(30)  DEFAULT NULL;
  DECLARE v_title      VARCHAR(100) DEFAULT NULL;
  DECLARE v_isbn       VARCHAR(20)  DEFAULT NULL;
  DECLARE v_max_renew  INT          DEFAULT 0;
  DECLARE v_renew_days INT          DEFAULT 0;
  DECLARE v_waiting    INT          DEFAULT 0;
  DECLARE v_new_due    DATE         DEFAULT NULL;
  DECLARE v_err        VARCHAR(200) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  START TRANSACTION;

  -- 锁定借阅记录
  SELECT br.reader_id, br.status, br.due_date, br.renew_count, br.barcode, br.book_title
    INTO v_reader, v_status, v_due, v_renew, v_barcode, v_title
    FROM borrow_record br
   WHERE br.borrow_id = p_borrow_id
   FOR UPDATE;
  IF v_reader IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '续借失败：借阅记录不存在';
  END IF;
  IF v_status <> '借出' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '续借失败：仅“借出”状态的图书可续借';
  END IF;
  IF v_due < CURDATE() THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '续借失败：该书已超期，请先归还并处理逾期';
  END IF;

  -- 读者类型的续借参数
  SELECT rt.max_renew, rt.renew_days INTO v_max_renew, v_renew_days
    FROM reader r JOIN reader_type rt ON rt.type_id = r.type_id
   WHERE r.reader_id = v_reader;
  IF IFNULL(v_max_renew, 0) <= 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '续借失败：该读者类型不允许续借';
  END IF;
  IF v_renew >= v_max_renew THEN
    SET v_err = CONCAT('续借失败：已达最大续借次数（', v_max_renew, ' 次）');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  -- 无他人排队预约该书目（有人排队则须按时归还让位）
  SELECT cp.isbn INTO v_isbn FROM book_copy cp WHERE cp.barcode = v_barcode;
  IF v_isbn IS NOT NULL THEN
    SELECT COUNT(*) INTO v_waiting FROM reservation rv
     WHERE rv.isbn = v_isbn AND rv.status = 'WAITING' AND rv.reader_id <> v_reader;
    IF v_waiting > 0 THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '续借失败：该书目已有他人排队预约，请按时归还';
    END IF;
  END IF;

  SET v_new_due = DATE_ADD(v_due, INTERVAL v_renew_days DAY);
  UPDATE borrow_record
     SET due_date = v_new_due, renew_count = renew_count + 1
   WHERE borrow_id = p_borrow_id;

  CALL sp_log_operation(p_operator, '流通.续借', 'borrow_record', v_barcode, 'SUCCESS',
       CONCAT('读者 ', v_reader, ' 续借《', v_title, '》', v_barcode,
              '，应还 ', v_due, ' → ', v_new_due, '（第 ', v_renew + 1, ' 次）'));

  COMMIT;
  SET p_msg = CONCAT('续借成功：新应还日期 ', v_new_due);
END$$

-- 2.3 取消预约（读者或管理员取消；若已到书保留，则释放被锁定的单册回架）
CREATE PROCEDURE sp_cancel_reservation(
  IN  p_reserve_id INT,
  IN  p_operator   INT,
  OUT p_msg        VARCHAR(200)
)
BEGIN
  DECLARE v_status VARCHAR(10) DEFAULT NULL;
  DECLARE v_copy   BIGINT      DEFAULT NULL;
  DECLARE v_bc     VARCHAR(30) DEFAULT NULL;
  DECLARE v_err    VARCHAR(200) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  START TRANSACTION;

  SELECT rv.status, rv.copy_id INTO v_status, v_copy
    FROM reservation rv
   WHERE rv.reserve_id = p_reserve_id
   FOR UPDATE;
  IF v_status IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '取消失败：预约单不存在';
  END IF;
  IF v_status NOT IN ('WAITING', 'NOTIFIED') THEN
    SET v_err = CONCAT('取消失败：预约已办结（', v_status, '），不能取消');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  -- 已到书保留：释放被锁定的单册（预约保留 → 在架，架位保持原值）
  IF v_copy IS NOT NULL THEN
    UPDATE book_copy SET status = 'ON_SHELF'
     WHERE copy_id = v_copy AND status = 'RESERVED';
    SELECT barcode INTO v_bc FROM book_copy WHERE copy_id = v_copy;
  END IF;

  UPDATE reservation
     SET status = 'CANCELLED', remark = CONCAT(IFNULL(remark, ''), ' [已取消]')
   WHERE reserve_id = p_reserve_id;

  CALL sp_log_operation(p_operator, '流通.取消预约', 'reservation', p_reserve_id, 'SUCCESS',
       CONCAT('取消预约单 ', p_reserve_id, IF(v_bc IS NOT NULL, CONCAT('，释放单册 ', v_bc), '')));

  COMMIT;
  SET p_msg = IF(v_bc IS NOT NULL,
                 CONCAT('预约已取消，保留单册 ', v_bc, ' 已释放回架'),
                 '预约已取消');
END$$

-- 2.4 预约超期自动释放（每日执行）：NOTIFIED 超保留期未取 → EXPIRED，释放单册回架，
--     并顺延通知下一位排队读者（重新锁定在架单册并置 NOTIFIED）。
--     实现：阶段 A 用临时表 + 批量 UPDATE 一次性置过期并释放单册（避免逐行游标）；
--           阶段 B 遍历受影响 ISBN，用标量子查询取队首 + FOR UPDATE 锁定，避免
--           NOT FOUND 信号在游标与 SELECT INTO 之间互相污染。
CREATE PROCEDURE sp_release_expired_reservations(
  IN  p_operator INT,
  OUT p_cnt      INT,
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE v_total   INT         DEFAULT 0;
  DECLARE v_done    INT         DEFAULT 0;
  DECLARE v_isbn2   VARCHAR(20) DEFAULT NULL;
  DECLARE v_rv2     INT         DEFAULT NULL;
  DECLARE v_reader2 VARCHAR(20) DEFAULT NULL;
  DECLARE v_rname   VARCHAR(30) DEFAULT NULL;
  DECLARE v_keep    INT         DEFAULT 3;
  DECLARE v_copy2   BIGINT      DEFAULT NULL;
  DECLARE v_bc2     VARCHAR(30) DEFAULT NULL;
  DECLARE v_due2    DATE        DEFAULT NULL;

  DECLARE cur_isbn CURSOR FOR
    SELECT DISTINCT isbn FROM tmp_released ORDER BY isbn;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = 1;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET p_cnt = 0;
  SET p_msg = '';
  START TRANSACTION;

  -- 阶段 A：找出所有超期未取的 NOTIFIED 预约，一次性置 EXPIRED 并释放单册回架
  DROP TEMPORARY TABLE IF EXISTS tmp_released;
  CREATE TEMPORARY TABLE tmp_released (
    reserve_id INT PRIMARY KEY,
    copy_id    BIGINT,
    isbn       VARCHAR(20)
  );

  INSERT INTO tmp_released (reserve_id, copy_id, isbn)
  SELECT reserve_id, copy_id, isbn
    FROM reservation
   WHERE status = 'NOTIFIED' AND due_date < CURDATE();

  SET v_total = (SELECT COUNT(*) FROM tmp_released);

  IF v_total > 0 THEN
    -- 释放被过期预约锁定的单册（预约保留 → 在架，架位保持原值）
    UPDATE book_copy cp
      JOIN tmp_released t ON t.copy_id = cp.copy_id
       SET cp.status = 'ON_SHELF'
     WHERE cp.status = 'RESERVED';
    -- 置预约状态为逾期失效
    UPDATE reservation rv
      JOIN tmp_released t ON t.reserve_id = rv.reserve_id
       SET rv.status = 'EXPIRED', rv.remark = CONCAT(IFNULL(rv.remark, ''), ' [超期未取，已释放]');

    -- 阶段 B：对每个受影响 ISBN，顺延通知下一位排队读者
    OPEN cur_isbn;
    SET v_done = 0;
    read_isbn: LOOP
      FETCH cur_isbn INTO v_isbn2;
      IF v_done = 1 THEN
        LEAVE read_isbn;
      END IF;

      notify_loop: LOOP
        -- 标量子查询找下一位 WAITING（正常读者），不触发 NOT FOUND
        SET v_rv2 = (SELECT rv.reserve_id
                       FROM reservation rv
                       JOIN reader r ON r.reader_id = rv.reader_id AND r.status = '正常'
                      WHERE rv.isbn = v_isbn2 AND rv.status = 'WAITING'
                      ORDER BY rv.priority, rv.reserve_id
                      LIMIT 1);
        IF v_rv2 IS NULL THEN
          LEAVE notify_loop;
        END IF;
        -- 锁定该预约行并取读者
        SELECT reader_id INTO v_reader2 FROM reservation WHERE reserve_id = v_rv2 FOR UPDATE;

        -- 标量子查询找一册在架可分配单册
        SET v_copy2 = (SELECT cp.copy_id
                         FROM book_copy cp
                        WHERE cp.isbn = v_isbn2 AND cp.status = 'ON_SHELF'
                        ORDER BY cp.copy_id
                        LIMIT 1);
        IF v_copy2 IS NULL THEN
          LEAVE notify_loop;
        END IF;
        -- 锁定单册（并发防抢）
        SELECT barcode INTO v_bc2 FROM book_copy WHERE copy_id = v_copy2 FOR UPDATE;

        SELECT rt.reserve_keep_days INTO v_keep
          FROM reservation rv
          JOIN reader r ON r.reader_id = rv.reader_id
          JOIN reader_type rt ON rt.type_id = r.type_id
         WHERE rv.reserve_id = v_rv2;
        SET v_keep = IF(IFNULL(v_keep, 0) <= 0, 3, v_keep);
        SET v_due2 = DATE_ADD(CURDATE(), INTERVAL v_keep DAY);

        UPDATE book_copy SET status = 'RESERVED' WHERE copy_id = v_copy2;
        UPDATE reservation
           SET status = 'NOTIFIED', copy_id = v_copy2, notify_date = CURDATE(), due_date = v_due2
         WHERE reserve_id = v_rv2;

        SELECT reader_name INTO v_rname FROM reader WHERE reader_id = v_reader2;
        CALL sp_log_operation(p_operator, '流通.预约顺延', 'book_copy', v_bc2, 'SUCCESS',
             CONCAT('预约单 ', v_rv2, '：为读者 ', v_reader2, ' ', v_rname,
                    ' 顺延分配单册 ', v_bc2, '，保留至 ', v_due2));
      END LOOP;
    END LOOP;
    CLOSE cur_isbn;
  END IF;

  DROP TEMPORARY TABLE IF EXISTS tmp_released;

  IF v_total = 0 THEN
    SET p_msg = '当前没有超期未取的预约，无需释放';
  ELSE
    CALL sp_log_operation(p_operator, '流通.预约超期释放', 'reservation', NULL, 'SUCCESS',
         CONCAT('释放 ', v_total, ' 条超期预约并顺延通知'));
    SET p_msg = CONCAT('已释放 ', v_total, ' 条超期预约，并顺延通知下一位排队读者');
  END IF;

  COMMIT;
  SET p_cnt = v_total;
END$$
DELIMITER ;

-- =============================================================
-- 三、定时事件（每日自动释放超期预约）
--     注意：需 MySQL 全局开启 event_scheduler（SET GLOBAL event_scheduler = ON），
--           否则事件不会自动触发；也可在应用层手动调用该过程。
-- =============================================================
DROP EVENT IF EXISTS ev_release_expired_reservations;
DELIMITER $$
CREATE EVENT ev_release_expired_reservations
ON SCHEDULE EVERY 1 DAY
STARTS (CURRENT_DATE + INTERVAL 1 DAY + INTERVAL 2 HOUR)
ON COMPLETION PRESERVE
ENABLE
COMMENT '每日自动释放超期未取的预约并顺延通知'
DO
BEGIN
  CALL sp_release_expired_reservations(NULL, @ev_cnt, @ev_msg);
END$$
DELIMITER ;

-- =============================================================
-- 四、最小授权（把新增视图/过程授给对应数据库角色；应用层统一走 libapp）
-- =============================================================

-- 4.1 流通馆员（窗口借还书）：读借阅/预约视图 + 执行借还书过程
GRANT SELECT ON libdb.v_reader_borrow_check TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_borrow_detail       TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_book_borrow_history TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_reader_borrow_stat  TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_book_borrow_stat    TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_borrow_book                 TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_renew_book                  TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_cancel_reservation          TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_release_expired_reservations TO 'r_reader_clerk';

-- 4.2 读者管理员 / 编目管理员 / 审计：只读借阅统计视图
GRANT SELECT ON libdb.v_borrow_detail       TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_borrow_stat  TO 'r_reader_admin';
GRANT SELECT ON libdb.v_book_borrow_stat    TO 'r_reader_admin';
GRANT SELECT ON libdb.v_book_borrow_history TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_borrow_detail       TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_borrow_detail       TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_book_borrow_history TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_reader_borrow_stat  TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_book_borrow_stat    TO 'auditor'@'localhost';

FLUSH PRIVILEGES;

-- =============================================================
-- 五、完成提示
-- =============================================================
SELECT '10_borrow.sql 执行完成' AS 说明,
       (SELECT COUNT(*) FROM v_borrow_detail) AS 借阅明细数,
       (SELECT COUNT(*) FROM reservation WHERE status IN ('WAITING','NOTIFIED')) AS 有效预约数,
       (SELECT COUNT(*) FROM book_copy WHERE status = 'RESERVED') AS 预约保留单册数;
