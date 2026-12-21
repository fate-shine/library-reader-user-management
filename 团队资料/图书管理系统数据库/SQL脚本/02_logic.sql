-- =====================================================================
-- 图书管理系统 数据库设计  —— 02 业务对象（视图 / 函数 / 存储过程 / 触发器）
-- 覆盖：读者管理、采编管理、流通管理、查询统计与数据分析、用户管理
-- =====================================================================
USE library_db;
SET NAMES utf8mb4;

-- =====================================================================
-- 二、存储函数（FUNCTION）
-- =====================================================================

-- 1) 生成借书证号 BRW-<年份>-<类别>-<六位顺序号>
DROP FUNCTION IF EXISTS fn_gen_card_no;
DELIMITER $$
CREATE FUNCTION fn_gen_card_no(p_cat_id INT) RETURNS VARCHAR(32)
DETERMINISTIC
READS SQL DATA
BEGIN
  DECLARE v_year CHAR(4);
  DECLARE v_seq  INT;
  DECLARE v_code CHAR(1);
  SET v_year = YEAR(CURDATE());
  SELECT cat_code INTO v_code FROM reader_category WHERE cat_id = p_cat_id;
  SELECT IFNULL(MAX(CAST(RIGHT(card_no, 6) AS UNSIGNED)), 0) + 1
    INTO v_seq
    FROM reader
   WHERE card_no LIKE CONCAT('BRW-', v_year, '-', v_code, '-%');
  RETURN CONCAT('BRW-', v_year, '-', v_code, '-', LPAD(v_seq, 6, '0'));
END$$
DELIMITER ;

-- 2) 生成馆藏号 CP-<年份>-<六位顺序号>
DROP FUNCTION IF EXISTS fn_gen_hold_no;
DELIMITER $$
CREATE FUNCTION fn_gen_hold_no() RETURNS VARCHAR(32)
DETERMINISTIC
READS SQL DATA
BEGIN
  DECLARE v_seq INT;
  SELECT IFNULL(MAX(CAST(RIGHT(hold_no, 6) AS UNSIGNED)), 0) + 1
    INTO v_seq FROM book_copy;
  RETURN CONCAT('CP-', YEAR(CURDATE()), '-', LPAD(v_seq, 6, '0'));
END$$
DELIMITER ;

-- 3) 超期罚款计算：max(固定日罚金×天数, 单价×比例×天数)，上限为单价的倍数
DROP FUNCTION IF EXISTS fn_calc_overdue_fine;
DELIMITER $$
CREATE FUNCTION fn_calc_overdue_fine(p_borrow_id INT) RETURNS DECIMAL(10,2)
READS SQL DATA
BEGIN
  DECLARE v_days   INT DEFAULT 0;
  DECLARE v_price  DECIMAL(10,2) DEFAULT 0;
  DECLARE v_perday DECIMAL(8,2) DEFAULT 0;
  DECLARE v_ratio  DECIMAL(6,4) DEFAULT 0;
  DECLARE v_maxr   DECIMAL(6,2) DEFAULT 3;
  DECLARE v_fine   DECIMAL(10,2);
  SELECT CASE WHEN br.return_date IS NULL AND br.due_date < CURDATE()
                   THEN DATEDIFF(CURDATE(), br.due_date)
              WHEN br.return_date IS NOT NULL AND br.return_date > br.due_date
                   THEN DATEDIFF(br.return_date, br.due_date)
              ELSE 0 END,
         bt.price, ru.fine_per_day, ru.fine_price_ratio, ru.fine_max_ratio
    INTO v_days, v_price, v_perday, v_ratio, v_maxr
  FROM borrow_record br
  JOIN book_copy bc   ON bc.copy_id = br.copy_id
  JOIN book_title bt  ON bt.isbn = bc.isbn
  JOIN reader r       ON r.reader_id = br.reader_id
  JOIN borrow_rule ru ON ru.cat_id = r.cat_id AND ru.cls_code = bt.cls_code
  WHERE br.borrow_id = p_borrow_id;
  IF v_days IS NULL OR v_days <= 0 THEN
    RETURN 0.00;
  END IF;
  SET v_fine = GREATEST(v_perday * v_days, v_price * v_ratio * v_days);
  RETURN LEAST(ROUND(v_fine, 2), ROUND(v_price * v_maxr, 2));
END$$
DELIMITER ;

-- 4) 读者当前是否可借（证有效 + 无未缴罚款）
DROP FUNCTION IF EXISTS fn_reader_can_borrow;
DELIMITER $$
CREATE FUNCTION fn_reader_can_borrow(p_reader_id INT) RETURNS TINYINT
READS SQL DATA
BEGIN
  DECLARE v_status VARCHAR(10);
  DECLARE v_expire DATE;
  DECLARE v_unpaid INT DEFAULT 0;
  SELECT status, expire_date INTO v_status, v_expire FROM reader WHERE reader_id = p_reader_id;
  IF v_status IS NULL OR v_status <> 'NORMAL' OR v_expire < CURDATE() THEN
    RETURN 0;
  END IF;
  SELECT COUNT(*) INTO v_unpaid FROM fine_record WHERE reader_id = p_reader_id AND paid = 0;
  RETURN IF(v_unpaid = 0, 1, 0);
END$$
DELIMITER ;

-- =====================================================================
-- 三、存储过程（PROCEDURE）
-- =====================================================================

-- 1) 读者管理：注册新读者 + 办理借书证 + 自动生成登录账号
DROP PROCEDURE IF EXISTS sp_register_reader;
DELIMITER $$
CREATE PROCEDURE sp_register_reader(
  IN p_name VARCHAR(50), IN p_cat_id INT, IN p_gender ENUM('男','女'),
  IN p_phone VARCHAR(20), IN p_class VARCHAR(50), IN p_id_card VARCHAR(20),
  IN p_photo VARCHAR(200), IN p_operator INT,
  OUT p_card_no VARCHAR(32), OUT p_username VARCHAR(50), OUT p_msg VARCHAR(200))
BEGIN
  DECLARE v_reader_id INT;
  DECLARE v_months INT;
  DECLARE v_seqname INT;
  SET p_card_no = fn_gen_card_no(p_cat_id);
  SELECT valid_months INTO v_months FROM reader_category WHERE cat_id = p_cat_id;
  INSERT INTO reader(card_no, name, gender, id_card, phone, school_class, photo_path,
                     cat_id, status, issue_date, expire_date)
  VALUES (p_card_no, p_name, p_gender, p_id_card, p_phone, p_class, p_photo,
          p_cat_id, 'NORMAL', CURDATE(), DATE_ADD(CURDATE(), INTERVAL v_months MONTH));
  SET v_reader_id = LAST_INSERT_ID();
  SET p_username = CONCAT('reader', LPAD(v_reader_id, 4, '0'));
  INSERT INTO sys_user(username, pwd, role, real_name, status, reader_id)
  VALUES (p_username, '123', 'READER', p_name, 1, v_reader_id);
  INSERT INTO card_transaction(reader_id, trans_type, new_card_no, trans_date, operator, remark)
  VALUES (v_reader_id, 'ISSUE', p_card_no, NOW(), p_operator, '注册新读者并办理借书证');
  SET p_msg = CONCAT('注册成功，借书证号：', p_card_no, '，登录账号：', p_username, '（初始密码123）');
END$$
DELIMITER ;

-- 2) 读者管理：借书证日常事务（挂失/补办/停止借阅/启用/续期）
DROP PROCEDURE IF EXISTS sp_card_service;
DELIMITER $$
CREATE PROCEDURE sp_card_service(
  IN p_card_no VARCHAR(32), IN p_type VARCHAR(10), IN p_operator INT, OUT p_msg VARCHAR(200))
BEGIN
  DECLARE v_reader INT; DECLARE v_old VARCHAR(32); DECLARE v_new VARCHAR(32);
  DECLARE v_cat INT;
  SELECT reader_id, card_no, cat_id INTO v_reader, v_old, v_cat FROM reader WHERE card_no = p_card_no;
  IF v_reader IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书证号不存在';
  END IF;
  SET v_new = NULL;
  CASE p_type
    WHEN 'LOSS' THEN
      UPDATE reader SET status = 'LOST' WHERE reader_id = v_reader;
      SET p_msg = '已办理挂失，该证暂停借阅';
    WHEN 'REISSUE' THEN
      SET v_new = fn_gen_card_no(v_cat);
      UPDATE reader SET status = 'NORMAL', card_no = v_new,
                        issue_date = CURDATE(),
                        expire_date = DATE_ADD(CURDATE(), INTERVAL 12 MONTH)
      WHERE reader_id = v_reader;
      SET p_msg = CONCAT('补办成功，新证号：', v_new);
    WHEN 'STOP' THEN
      UPDATE reader SET status = 'STOPPED' WHERE reader_id = v_reader;
      SET p_msg = '已办理停止借阅';
    WHEN 'RESUME' THEN
      UPDATE reader SET status = 'NORMAL',
                        expire_date = DATE_ADD(CURDATE(), INTERVAL 12 MONTH)
      WHERE reader_id = v_reader;
      SET p_msg = '管理员审核通过，借书证已启用（有效期顺延一年）';
    WHEN 'RENEW' THEN
      UPDATE reader SET status = 'NORMAL',
                        expire_date = DATE_ADD(expire_date, INTERVAL 12 MONTH)
      WHERE reader_id = v_reader;
      SET p_msg = '借书证已续期一年';
    ELSE
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '事务类型不合法';
  END CASE;
  INSERT INTO card_transaction(reader_id, trans_type, old_card_no, new_card_no, trans_date, operator, remark)
  VALUES (v_reader, p_type, v_old, v_new, NOW(), p_operator, p_msg);
END$$
DELIMITER ;

-- 3) 采编管理：新书上架（写入馆藏号、架位，并登记备查档案）
DROP PROCEDURE IF EXISTS sp_put_on_shelf;
DELIMITER $$
CREATE PROCEDURE sp_put_on_shelf(
  IN p_isbn VARCHAR(20), IN p_shelf_code VARCHAR(20), IN p_qty INT, IN p_operator INT,
  OUT p_msg VARCHAR(200))
BEGIN
  DECLARE i INT DEFAULT 0; DECLARE v_shelf INT; DECLARE v_hold VARCHAR(32);
  SELECT shelf_id INTO v_shelf FROM shelf WHERE shelf_code = p_shelf_code;
  IF v_shelf IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '书架编码不存在'; END IF;
  IF NOT EXISTS (SELECT 1 FROM book_title WHERE isbn = p_isbn) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '该ISBN尚未编目，请先做新书索引';
  END IF;
  WHILE i < p_qty DO
    SET v_hold = fn_gen_hold_no();
    INSERT INTO book_copy(hold_no, isbn, status, shelf_id, entry_date)
    VALUES (v_hold, p_isbn, 'ON_SHELF', v_shelf, CURDATE());
    INSERT INTO shelf_movement(copy_id, move_type, from_shelf_id, to_shelf_id, move_date, operator, remark)
    VALUES (LAST_INSERT_ID(), 'PUT_ON', NULL, v_shelf, NOW(), p_operator, '新书上架');
    SET i = i + 1;
  END WHILE;
  SET p_msg = CONCAT('上架成功：', p_qty, ' 册，架位 ', p_shelf_code);
END$$
DELIMITER ;

-- 4) 采编管理：移架 / 下架（注销），登记备查档案
DROP PROCEDURE IF EXISTS sp_shelf_move;
DELIMITER $$
CREATE PROCEDURE sp_shelf_move(
  IN p_hold_no VARCHAR(32), IN p_type VARCHAR(10), IN p_shelf_code VARCHAR(20),
  IN p_operator INT, OUT p_msg VARCHAR(200))
BEGIN
  DECLARE v_copy INT; DECLARE v_from INT; DECLARE v_to INT; DECLARE v_status VARCHAR(10);
  SELECT copy_id, shelf_id, status INTO v_copy, v_from, v_status FROM book_copy WHERE hold_no = p_hold_no;
  IF v_copy IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '馆藏号不存在'; END IF;
  IF v_status = 'BORROWED' THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '该书在借，不能移架/下架'; END IF;
  IF p_type = 'MOVE' THEN
    SELECT shelf_id INTO v_to FROM shelf WHERE shelf_code = p_shelf_code;
    IF v_to IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '目标书架不存在'; END IF;
    UPDATE book_copy SET shelf_id = v_to WHERE copy_id = v_copy;
    SET p_msg = CONCAT('已移架至 ', p_shelf_code);
  ELSE
    SET v_to = NULL;
    UPDATE book_copy SET shelf_id = NULL, status = 'REMOVED' WHERE copy_id = v_copy;
    SET p_msg = '已下架注销';
  END IF;
  INSERT INTO shelf_movement(copy_id, move_type, from_shelf_id, to_shelf_id, move_date, operator, remark)
  VALUES (v_copy, p_type, v_from, v_to, NOW(), p_operator, p_msg);
END$$
DELIMITER ;

-- 5) 采编管理：新书预约（校验预约规则，成功与否都给提示）
DROP PROCEDURE IF EXISTS sp_reserve_book;
DELIMITER $$
CREATE PROCEDURE sp_reserve_book(
  IN p_card_no VARCHAR(32), IN p_isbn VARCHAR(20), OUT p_msg VARCHAR(200))
BEGIN
  DECLARE v_reader INT; DECLARE v_cat INT; DECLARE v_cls VARCHAR(20);
  DECLARE v_max INT; DECLARE v_keep INT; DECLARE v_used INT;
  SELECT reader_id, cat_id INTO v_reader, v_cat FROM reader WHERE card_no = p_card_no;
  IF v_reader IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书证号不存在'; END IF;
  SELECT cls_code INTO v_cls FROM book_title WHERE isbn = p_isbn;
  IF v_cls IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '该书目未编目，暂不可预约'; END IF;
  SELECT max_reserve, reserve_keep_days INTO v_max, v_keep
    FROM borrow_rule WHERE cat_id = v_cat AND cls_code = v_cls;
  SELECT COUNT(*) INTO v_used FROM reservation
   WHERE reader_id = v_reader AND status IN ('WAITING','NOTIFIED')
     AND isbn IN (SELECT isbn FROM book_title WHERE cls_code = v_cls);
  IF v_used >= v_max THEN
    SET p_msg = CONCAT('预约失败：该类图书最多可预约 ', v_max, ' 册，您已预约 ', v_used, ' 册');
  ELSE
    INSERT INTO reservation(reader_id, isbn, apply_date, status, priority, remark)
    VALUES (v_reader, p_isbn, CURDATE(), 'WAITING', v_used + 1, '预约成功，新书入库后将通知您优先借阅');
    SET p_msg = CONCAT('预约成功！序号 ', v_used + 1, '，到书后保留 ', v_keep, ' 天，逾期将重新回架');
  END IF;
END$$
DELIMITER ;

-- 6) 采编管理：新书到馆通知预约读者
DROP PROCEDURE IF EXISTS sp_notify_arrival;
DELIMITER $$
CREATE PROCEDURE sp_notify_arrival(IN p_isbn VARCHAR(20), OUT p_msg VARCHAR(200))
BEGIN
  DECLARE v_keep INT DEFAULT 7;
  UPDATE reservation res
    JOIN reader r ON r.reader_id = res.reader_id
    JOIN book_title bt ON bt.isbn = res.isbn
    JOIN borrow_rule ru ON ru.cat_id = r.cat_id AND ru.cls_code = bt.cls_code
     SET res.status = 'NOTIFIED',
         res.notify_date = CURDATE(),
         res.due_date = DATE_ADD(CURDATE(), INTERVAL ru.reserve_keep_days DAY),
         res.remark = '新书已入库，请在保留期内办理借阅'
   WHERE res.isbn = p_isbn AND res.status = 'WAITING';
  SET p_msg = CONCAT('已通知 ', ROW_COUNT(), ' 位预约读者到馆取书');
END$$
DELIMITER ;

-- 7) 流通管理：借书（验证身份 → 校验规则 → 自动生成应还日期 → 保存借阅记录）
DROP PROCEDURE IF EXISTS sp_borrow_book;
DELIMITER $$
CREATE PROCEDURE sp_borrow_book(
  IN p_card_no VARCHAR(32), IN p_hold_no VARCHAR(32), IN p_operator INT,
  OUT p_borrow_id INT, OUT p_msg VARCHAR(200))
BEGIN
  DECLARE v_reader INT; DECLARE v_cat INT; DECLARE v_rstatus VARCHAR(10); DECLARE v_expire DATE;
  DECLARE v_copy INT; DECLARE v_cstatus VARCHAR(10); DECLARE v_isbn VARCHAR(20); DECLARE v_cls VARCHAR(20);
  DECLARE v_can TINYINT; DECLARE v_max INT; DECLARE v_days INT; DECLARE v_holding INT;
  -- 1) 验证读者身份
  SELECT reader_id, cat_id, status, expire_date
    INTO v_reader, v_cat, v_rstatus, v_expire
    FROM reader WHERE card_no = p_card_no;
  IF v_reader IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：借书证号不存在'; END IF;
  IF v_expire < CURDATE() THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：借书证已过期，请由管理员审核启用'; END IF;
  IF v_rstatus <> 'NORMAL' THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：借书证状态异常（挂失/停止借阅）'; END IF;
  IF fn_reader_can_borrow(v_reader) = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：存在未缴罚款，缴清后方可借阅';
  END IF;
  -- 2) 条码识别图书
  SELECT copy_id, status, isbn INTO v_copy, v_cstatus, v_isbn FROM book_copy WHERE hold_no = p_hold_no;
  IF v_copy IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：馆藏号不存在'; END IF;
  IF v_cstatus <> 'ON_SHELF' THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：该馆藏不在架，不可外借'; END IF;
  SELECT cls_code INTO v_cls FROM book_title WHERE isbn = v_isbn;
  -- 3) 借阅规则校验
  SELECT can_borrow, max_books, borrow_days INTO v_can, v_max, v_days
    FROM borrow_rule WHERE cat_id = v_cat AND cls_code = v_cls;
  IF v_can = 0 THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：该读者类别不可借阅此类图书（借阅范围限制）'; END IF;
  SELECT COUNT(*) INTO v_holding
    FROM borrow_record br
    JOIN book_copy bc ON bc.copy_id = br.copy_id
    JOIN book_title bt ON bt.isbn = bc.isbn
   WHERE br.reader_id = v_reader AND br.status IN ('BORROWING','OVERDUE') AND bt.cls_code = v_cls;
  IF v_holding >= v_max THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：已达该类图书借阅上限';
  END IF;
  -- 4) 保存借阅记录并自动生成还书日期
  START TRANSACTION;
  INSERT INTO borrow_record(reader_id, copy_id, borrow_date, due_date, status, operator)
  VALUES (v_reader, v_copy, CURDATE(), DATE_ADD(CURDATE(), INTERVAL v_days DAY), 'BORROWING', p_operator);
  SET p_borrow_id = LAST_INSERT_ID();
  COMMIT;
  SET p_msg = CONCAT('借书成功：应还日期 ', DATE_ADD(CURDATE(), INTERVAL v_days DAY),
                     '（该类可借 ', v_days, ' 天）');
END$$
DELIMITER ;

-- 8) 流通管理：还书（超期自动按规则计算罚款，交足罚款后方可还书）
DROP PROCEDURE IF EXISTS sp_return_book;
DELIMITER $$
CREATE PROCEDURE sp_return_book(
  IN p_hold_no VARCHAR(32), IN p_operator INT, OUT p_fine DECIMAL(10,2), OUT p_msg VARCHAR(200))
BEGIN
  DECLARE v_borrow INT; DECLARE v_paid DECIMAL(10,2) DEFAULT 0; DECLARE v_days INT DEFAULT 0;
  SELECT borrow_id INTO v_borrow FROM borrow_record br
    JOIN book_copy bc ON bc.copy_id = br.copy_id
   WHERE bc.hold_no = p_hold_no AND br.status IN ('BORROWING','OVERDUE')
   ORDER BY br.borrow_date DESC LIMIT 1;
  IF v_borrow IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '还书失败：未找到该书的在借记录'; END IF;
  SET p_fine = fn_calc_overdue_fine(v_borrow);
  SELECT IFNULL(SUM(amount), 0) INTO v_paid FROM fine_record
   WHERE borrow_id = v_borrow AND fine_type = 'OVERDUE' AND paid = 1;
  IF p_fine > v_paid THEN
    SELECT DATEDIFF(CURDATE(), due_date) INTO v_days FROM borrow_record WHERE borrow_id = v_borrow;
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT =
      '该书已超期，请先缴纳罚款（见罚款单），交足罚款后方可办理还书手续';
  END IF;
  START TRANSACTION;
  UPDATE borrow_record
     SET return_date = CURDATE(), status = 'RETURNED', fine_amount = p_fine
   WHERE borrow_id = v_borrow;
  COMMIT;
  SET p_msg = IF(p_fine > 0,
                 CONCAT('还书成功，已缴超期罚款 ', p_fine, ' 元'),
                 '还书成功，无超期');
END$$
DELIMITER ;

-- 9) 流通管理：缴纳罚款
DROP PROCEDURE IF EXISTS sp_pay_fine;
DELIMITER $$
CREATE PROCEDURE sp_pay_fine(IN p_borrow_id INT, IN p_operator INT, OUT p_msg VARCHAR(200))
BEGIN
  DECLARE v_reader INT; DECLARE v_fine DECIMAL(10,2); DECLARE v_exist INT;
  SET v_fine = fn_calc_overdue_fine(p_borrow_id);
  SELECT reader_id INTO v_reader FROM borrow_record WHERE borrow_id = p_borrow_id;
  SELECT COUNT(*) INTO v_exist FROM fine_record
   WHERE borrow_id = p_borrow_id AND fine_type = 'OVERDUE' AND paid = 1;
  IF v_exist > 0 THEN
    SET p_msg = CONCAT('该借阅记录的超期罚款已缴纳，金额 ', v_fine, ' 元');
  ELSE
    INSERT INTO fine_record(borrow_id, reader_id, fine_type, amount, occur_date, paid, pay_date, operator, remark)
    VALUES (p_borrow_id, v_reader, 'OVERDUE', v_fine, CURDATE(), 1, CURDATE(), p_operator, '超期还书罚款');
    UPDATE borrow_record SET fine_amount = v_fine WHERE borrow_id = p_borrow_id;
    SET p_msg = CONCAT('罚款已缴纳：', v_fine, ' 元，可继续办理还书');
  END IF;
END$$
DELIMITER ;

-- 10) 流通管理：还书时损坏/丢失处理（按规则赔偿，登记损坏档案）
DROP PROCEDURE IF EXISTS sp_report_damage;
DELIMITER $$
CREATE PROCEDURE sp_report_damage(
  IN p_hold_no VARCHAR(32), IN p_type VARCHAR(10), IN p_degree VARCHAR(30),
  IN p_operator INT, OUT p_msg VARCHAR(200))
BEGIN
  DECLARE v_copy INT; DECLARE v_borrow INT; DECLARE v_reader INT; DECLARE v_cat INT;
  DECLARE v_cls VARCHAR(20); DECLARE v_price DECIMAL(10,2); DECLARE v_ratio DECIMAL(6,4);
  DECLARE v_stop INT; DECLARE v_comp DECIMAL(10,2);
  SELECT copy_id INTO v_copy FROM book_copy WHERE hold_no = p_hold_no;
  IF v_copy IS NULL THEN SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '馆藏号不存在'; END IF;
  SELECT br.borrow_id, br.reader_id INTO v_borrow, v_reader
    FROM borrow_record br WHERE br.copy_id = v_copy AND br.status IN ('BORROWING','OVERDUE')
    ORDER BY br.borrow_date DESC LIMIT 1;
  SELECT bt.price, bt.cls_code, r.cat_id
    INTO v_price, v_cls, v_cat
    FROM book_copy bc
    JOIN book_title bt ON bt.isbn = bc.isbn
    LEFT JOIN reader r ON r.reader_id = v_reader
   WHERE bc.copy_id = v_copy;
  IF p_type = 'LOSS' THEN
    SELECT loss_ratio, stop_days_on_loss INTO v_ratio, v_stop
      FROM borrow_rule WHERE cat_id = v_cat AND cls_code = v_cls;
    UPDATE book_copy SET status = 'LOST' WHERE copy_id = v_copy;
    IF v_borrow IS NOT NULL THEN
      UPDATE borrow_record SET status = 'LOST' WHERE borrow_id = v_borrow;
    END IF;
    IF v_reader IS NOT NULL THEN
      UPDATE reader SET status = 'STOPPED' WHERE reader_id = v_reader;
    END IF;
  ELSE
    SELECT damage_ratio, 0 INTO v_ratio, v_stop
      FROM borrow_rule WHERE cat_id = v_cat AND cls_code = v_cls;
    UPDATE book_copy SET status = 'PENDING_REPAIR' WHERE copy_id = v_copy;
  END IF;
  SET v_comp = ROUND(v_price * v_ratio, 2);
  INSERT INTO damage_record(copy_id, borrow_id, damage_type, degree, handling, compensation, record_date, operator, remark)
  VALUES (v_copy, v_borrow, p_type, p_degree,
          CONCAT('按规则赔偿：单价×', v_ratio), v_comp, CURDATE(), p_operator,
          IF(p_type = 'LOSS', CONCAT('丢失赔偿并停止借阅 ', v_stop, ' 天'), '损坏赔偿后修复上架'));
  IF v_reader IS NOT NULL THEN
    INSERT INTO fine_record(borrow_id, reader_id, fine_type, amount, occur_date, paid, operator, remark)
    VALUES (v_borrow, v_reader, p_type, v_comp, CURDATE(), 0, p_operator, CONCAT('图书', IF(p_type='LOSS','丢失','损坏'), '赔偿'));
  END IF;
  SET p_msg = CONCAT('已登记：', IF(p_type='LOSS','丢失','损坏'), '，应赔偿 ', v_comp,
                     ' 元', IF(v_stop > 0, CONCAT('，停止借阅 ', v_stop, ' 天'), ''));
END$$
DELIMITER ;

-- 11) 查询统计：指定日期范围内的流通率 / 分类流通率
DROP PROCEDURE IF EXISTS sp_circulation_report;
DELIMITER $$
CREATE PROCEDURE sp_circulation_report(IN p_start DATE, IN p_end DATE)
BEGIN
  SELECT c.cls_code AS 分类号, c.cls_name AS 分类名称,
         COUNT(DISTINCT bc.copy_id) AS 参与流通册数,
         COUNT(br.borrow_id) AS 借阅人次,
         (SELECT COUNT(*) FROM book_copy x
            JOIN book_title t ON t.isbn = x.isbn
           WHERE t.cls_code = c.cls_code AND x.status <> 'REMOVED') AS 该类馆藏册数,
         ROUND(COUNT(br.borrow_id)
               / NULLIF((SELECT COUNT(*) FROM book_copy x
                           JOIN book_title t ON t.isbn = x.isbn
                          WHERE t.cls_code = c.cls_code AND x.status <> 'REMOVED'), 0), 2) AS 分类流通率,
         ROUND(COUNT(br.borrow_id)
               / NULLIF((SELECT COUNT(*) FROM book_copy x WHERE x.status <> 'REMOVED'), 0) * 100, 2) AS 占总流通百分比
  FROM borrow_record br
  JOIN book_copy bc   ON bc.copy_id = br.copy_id
  JOIN book_title bt  ON bt.isbn = bc.isbn
  JOIN book_category c ON c.cls_code = bt.cls_code
  WHERE br.borrow_date BETWEEN p_start AND p_end
  GROUP BY c.cls_code, c.cls_name
  ORDER BY 借阅人次 DESC;
END$$
DELIMITER ;

-- 12) 查询统计：催还书通知单
DROP PROCEDURE IF EXISTS sp_overdue_notice;
DELIMITER $$
CREATE PROCEDURE sp_overdue_notice()
BEGIN
  SELECT card_no AS 借书证号, reader_name AS 读者姓名, phone AS 联系电话,
         title AS 书名, hold_no AS 馆藏号, borrow_date AS 借书日期,
         due_date AS 应还日期, overdue_days AS 超期天数,
         fine_due AS 应缴罚款, notice_level AS 催还级别
  FROM v_overdue_notice
  ORDER BY overdue_days DESC;
END$$
DELIMITER ;

-- 13) 数据挖掘：基于读者借阅分类偏好的相似读者聚类 + 个性化新书推荐
DROP PROCEDURE IF EXISTS sp_recommend_books;
DELIMITER $$
CREATE PROCEDURE sp_recommend_books(IN p_card_no VARCHAR(32))
BEGIN
  WITH pref AS (
    SELECT reader_id, cls_code, SUM(borrow_cnt) AS cnt FROM v_reader_preference GROUP BY reader_id, cls_code
  ),
  norm AS (
    SELECT reader_id, SQRT(SUM(cnt * cnt)) AS n FROM pref GROUP BY reader_id
  ),
  sim AS (
    SELECT pr.reader_id,
           SUM(pr.cnt * t.cnt) / (n1.n * n2.n) AS cos_sim
    FROM pref pr
    JOIN pref t  ON t.cls_code = pr.cls_code
    JOIN norm n1 ON n1.reader_id = pr.reader_id
    JOIN norm n2 ON n2.reader_id = t.reader_id
    JOIN reader rt ON rt.reader_id = t.reader_id
    WHERE rt.card_no = p_card_no AND pr.reader_id <> t.reader_id
    GROUP BY pr.reader_id, n1.n, n2.n
    ORDER BY cos_sim DESC
    LIMIT 5
  )
  SELECT r.card_no AS 目标读者, r.name AS 目标读者姓名,
         ROUND(s.cos_sim, 4) AS 兴趣相似度,
         sr.card_no AS 相似读者, sr.name AS 相似读者姓名,
         bt.title AS 推荐书目, bt.author, c.cls_name AS 分类, bt.price AS 单价,
         COUNT(*) AS 相似读者借阅次数
  FROM sim s
  JOIN reader r  ON r.card_no = p_card_no
  JOIN reader sr ON sr.reader_id = s.reader_id
  JOIN borrow_record br ON br.reader_id = s.reader_id
  JOIN book_copy bc ON bc.copy_id = br.copy_id
  JOIN book_title bt ON bt.isbn = bc.isbn
  JOIN book_category c ON c.cls_code = bt.cls_code
  WHERE NOT EXISTS (SELECT 1 FROM borrow_record x
                      JOIN book_copy y ON y.copy_id = x.copy_id
                     WHERE x.reader_id = r.reader_id AND y.isbn = bt.isbn)
  GROUP BY r.card_no, r.name, s.cos_sim, sr.card_no, sr.name, bt.title, bt.author, c.cls_name, bt.price
  ORDER BY s.cos_sim DESC, 相似读者借阅次数 DESC
  LIMIT 10;
END$$
DELIMITER ;

-- 14) 用户管理：修改密码（需提供原密码）/ 管理员复位密码
DROP PROCEDURE IF EXISTS sp_change_password;
DELIMITER $$
CREATE PROCEDURE sp_change_password(
  IN p_username VARCHAR(50), IN p_old_pwd VARCHAR(64), IN p_new_pwd VARCHAR(64), OUT p_msg VARCHAR(200))
BEGIN
  DECLARE v_cnt INT;
  SELECT COUNT(*) INTO v_cnt FROM sys_user
   WHERE username = p_username AND pwd = p_old_pwd AND status = 1;
  IF v_cnt = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '原密码错误或账号已停用';
  END IF;
  UPDATE sys_user SET pwd = p_new_pwd WHERE username = p_username;
  SET p_msg = '密码修改成功';
END$$
DELIMITER ;

DROP PROCEDURE IF EXISTS sp_reset_password;
DELIMITER $$
CREATE PROCEDURE sp_reset_password(IN p_username VARCHAR(50), OUT p_msg VARCHAR(200))
BEGIN
  UPDATE sys_user SET pwd = '123' WHERE username = p_username;
  SET p_msg = CONCAT('账号 ', p_username, ' 密码已复位为 123');
END$$
DELIMITER ;

-- =====================================================================
-- 一、视图（VIEW）· 查询与统计（依赖下述函数，故置于函数之后）
-- =====================================================================

-- 1) 有效读者视图：借书证有效（未挂失、未停用、在有效期内）
DROP VIEW IF EXISTS v_reader_valid;
CREATE VIEW v_reader_valid AS
SELECT r.reader_id, r.card_no, r.name, rc.cat_name, r.school_class, r.phone,
       r.status, r.issue_date, r.expire_date,
       CASE WHEN r.status = 'NORMAL' AND r.expire_date >= CURDATE() THEN 1 ELSE 0 END AS is_valid
FROM reader r
JOIN reader_category rc ON rc.cat_id = r.cat_id;

-- 2) 馆藏图书检索视图（可按分类、书名、作者、出版社、架位检索）
DROP VIEW IF EXISTS v_book_search;
CREATE VIEW v_book_search AS
SELECT bt.isbn, bt.title, bt.author, bt.publisher, bt.pub_date, bt.price,
       c.cls_code, c.cls_name,
       bc.copy_id, bc.hold_no, bc.status AS copy_status, bc.entry_date,
       s.shelf_code, a.area_name
FROM book_title bt
JOIN book_category c ON c.cls_code = bt.cls_code
LEFT JOIN book_copy bc ON bc.isbn = bt.isbn
LEFT JOIN shelf s ON s.shelf_id = bc.shelf_id
LEFT JOIN library_area a ON a.area_id = s.area_id;

-- 3) 馆藏量统计视图（书目维度：总馆藏 / 在架 / 借出）
DROP VIEW IF EXISTS v_book_stock;
CREATE VIEW v_book_stock AS
SELECT bt.isbn, bt.title, bt.author, bt.publisher, bt.price, bt.cls_code, c.cls_name,
       COUNT(bc.copy_id) AS total_copies,
       SUM(bc.status = 'ON_SHELF') AS on_shelf_copies,
       SUM(bc.status = 'BORROWED') AS borrowed_copies,
       SUM(bc.status IN ('REMOVED','LOST','PENDING_REPAIR')) AS unavailable_copies
FROM book_title bt
JOIN book_category c ON c.cls_code = bt.cls_code
LEFT JOIN book_copy bc ON bc.isbn = bt.isbn
GROUP BY bt.isbn, bt.title, bt.author, bt.publisher, bt.price, bt.cls_code, c.cls_name;

-- 4) 借阅明细视图（含是否超期、超期天数、应缴/已缴罚款）
DROP VIEW IF EXISTS v_borrow_detail;
CREATE VIEW v_borrow_detail AS
SELECT br.borrow_id,
       r.card_no, r.name AS reader_name, rc.cat_name, r.school_class,
       bt.isbn, bt.title, c.cls_name, bc.hold_no,
       br.borrow_date, br.due_date, br.return_date, br.status,
       CASE WHEN br.return_date IS NULL AND br.due_date < CURDATE()
                 THEN DATEDIFF(CURDATE(), br.due_date)
            WHEN br.return_date IS NOT NULL AND br.return_date > br.due_date
                 THEN DATEDIFF(br.return_date, br.due_date)
            ELSE 0 END AS overdue_days,
       fn_calc_overdue_fine(br.borrow_id) AS fine_due,
       IFNULL((SELECT SUM(f.amount) FROM fine_record f
               WHERE f.borrow_id = br.borrow_id AND f.paid = 1), 0) AS fine_paid,
       fn_calc_overdue_fine(br.borrow_id)
         - IFNULL((SELECT SUM(f.amount) FROM fine_record f
                   WHERE f.borrow_id = br.borrow_id AND f.paid = 1), 0) AS fine_unpaid,
       u.username AS librarian
FROM borrow_record br
JOIN reader r           ON r.reader_id = br.reader_id
JOIN reader_category rc ON rc.cat_id = r.cat_id
JOIN book_copy bc       ON bc.copy_id = br.copy_id
JOIN book_title bt      ON bt.isbn = bc.isbn
JOIN book_category c    ON c.cls_code = bt.cls_code
LEFT JOIN sys_user u    ON u.user_id = br.operator;

-- 5) 催还书通知单视图（超期未还明细）
DROP VIEW IF EXISTS v_overdue_notice;
CREATE VIEW v_overdue_notice AS
SELECT v.*, r.phone,
       CASE WHEN v.overdue_days BETWEEN 1 AND 7   THEN '提醒'
            WHEN v.overdue_days BETWEEN 8 AND 30  THEN '催还'
            ELSE '紧急催还' END AS notice_level
FROM v_borrow_detail v
JOIN reader r ON r.card_no = v.card_no
WHERE v.status IN ('BORROWING','OVERDUE')
  AND v.due_date < CURDATE();

-- 6) 读者借阅统计视图（按读者/类别/班级）
DROP VIEW IF EXISTS v_reader_borrow_stat;
CREATE VIEW v_reader_borrow_stat AS
SELECT r.card_no, r.name AS reader_name, rc.cat_name, r.school_class,
       COUNT(br.borrow_id) AS borrow_times,
       SUM(br.status IN ('BORROWING','OVERDUE')) AS holding_now,
       SUM(CASE WHEN br.return_date IS NOT NULL AND br.return_date > br.due_date
                THEN 1 ELSE 0 END) AS overdue_times,
       SUM(CASE WHEN br.return_date IS NULL AND br.due_date < CURDATE()
                THEN 1 ELSE 0 END) AS overdue_now,
       IFNULL(SUM(br.fine_amount), 0) AS fine_total
FROM reader r
JOIN reader_category rc ON rc.cat_id = r.cat_id
LEFT JOIN borrow_record br ON br.reader_id = r.reader_id
GROUP BY r.card_no, r.name, rc.cat_name, r.school_class;

-- 7) 罚款统计视图（按月 × 经办管理员 × 罚款类型）
DROP VIEW IF EXISTS v_fine_month_stat;
CREATE VIEW v_fine_month_stat AS
SELECT DATE_FORMAT(f.occur_date, '%Y-%m') AS stat_month,
       u.username AS librarian, u.real_name,
       f.fine_type,
       COUNT(*) AS fine_count,
       SUM(f.amount) AS fine_amount,
       SUM(CASE WHEN f.paid = 1 THEN f.amount ELSE 0 END) AS paid_amount,
       SUM(CASE WHEN f.paid = 0 THEN f.amount ELSE 0 END) AS unpaid_amount
FROM fine_record f
LEFT JOIN sys_user u ON u.user_id = f.operator
GROUP BY DATE_FORMAT(f.occur_date, '%Y-%m'), u.username, u.real_name, f.fine_type;

-- 8) 分类馆藏量统计视图（图表/表格展示）
DROP VIEW IF EXISTS v_cls_stock_stat;
CREATE VIEW v_cls_stock_stat AS
SELECT c.cls_code, c.cls_name,
       COUNT(bc.copy_id) AS stock_qty,
       COUNT(DISTINCT bt.isbn) AS title_qty,
       SUM(bc.status = 'ON_SHELF') AS on_shelf_qty
FROM book_category c
LEFT JOIN book_title bt ON bt.cls_code = c.cls_code
LEFT JOIN book_copy bc  ON bc.isbn = bt.isbn
GROUP BY c.cls_code, c.cls_name;

-- 9) 月度流通统计视图（含环比、同比）
DROP VIEW IF EXISTS v_circulation_month;
CREATE VIEW v_circulation_month AS
WITH m AS (
  SELECT DATE_FORMAT(br.borrow_date, '%Y-%m') AS ym,
         bt.cls_code, c.cls_name, COUNT(*) AS lend_cnt
  FROM borrow_record br
  JOIN book_copy bc   ON bc.copy_id = br.copy_id
  JOIN book_title bt  ON bt.isbn = bc.isbn
  JOIN book_category c ON c.cls_code = bt.cls_code
  GROUP BY DATE_FORMAT(br.borrow_date, '%Y-%m'), bt.cls_code, c.cls_name
)
SELECT ym, cls_code, cls_name, lend_cnt,
       LAG(lend_cnt, 1)  OVER (PARTITION BY cls_code ORDER BY ym) AS prev_month_cnt,
       ROUND((lend_cnt - LAG(lend_cnt, 1) OVER (PARTITION BY cls_code ORDER BY ym))
             / NULLIF(LAG(lend_cnt, 1) OVER (PARTITION BY cls_code ORDER BY ym), 0) * 100, 2) AS mom_pct,
       LAG(lend_cnt, 12) OVER (PARTITION BY cls_code ORDER BY ym) AS last_year_cnt,
       ROUND((lend_cnt - LAG(lend_cnt, 12) OVER (PARTITION BY cls_code ORDER BY ym))
             / NULLIF(LAG(lend_cnt, 12) OVER (PARTITION BY cls_code ORDER BY ym), 0) * 100, 2) AS yoy_pct
FROM m;

-- 10) 读者 × 图书分类 借阅偏好矩阵（数据挖掘：聚类分析素材）
DROP VIEW IF EXISTS v_reader_preference;
CREATE VIEW v_reader_preference AS
SELECT r.reader_id, r.card_no, r.name AS reader_name, r.school_class,
       bt.cls_code, COUNT(*) AS borrow_cnt
FROM borrow_record br
JOIN reader r           ON r.reader_id = br.reader_id
JOIN book_copy bc       ON bc.copy_id = br.copy_id
JOIN book_title bt      ON bt.isbn = bc.isbn
GROUP BY r.reader_id, r.card_no, r.name, r.school_class, bt.cls_code;

-- =====================================================================
-- 四、触发器（TRIGGER）
-- =====================================================================

-- 借书后：馆藏状态置为“借出”
DROP TRIGGER IF EXISTS trg_borrow_after_insert;
DELIMITER $$
CREATE TRIGGER trg_borrow_after_insert
AFTER INSERT ON borrow_record
FOR EACH ROW
BEGIN
  IF NEW.status IN ('BORROWING','OVERDUE') THEN
    UPDATE book_copy SET status = 'BORROWED' WHERE copy_id = NEW.copy_id;
  END IF;
END$$
DELIMITER ;

-- 还书后：馆藏状态回到“在架”（丢失/损坏由损坏处理单独置状态）
DROP TRIGGER IF EXISTS trg_borrow_after_update;
DELIMITER $$
CREATE TRIGGER trg_borrow_after_update
AFTER UPDATE ON borrow_record
FOR EACH ROW
BEGIN
  IF NEW.return_date IS NOT NULL AND OLD.return_date IS NULL AND NEW.status = 'RETURNED' THEN
    UPDATE book_copy SET status = CASE WHEN status IN ('LOST','PENDING_REPAIR') THEN status ELSE 'PENDING_STORAGE' END,
      shelf_id = NULL WHERE copy_id = NEW.copy_id;
  END IF;
END$$
DELIMITER ;

-- 预约取书后：回写预约状态为已借走
DROP TRIGGER IF EXISTS trg_reserve_picked;
DELIMITER $$
CREATE TRIGGER trg_reserve_picked
AFTER INSERT ON borrow_record
FOR EACH ROW
BEGIN
  UPDATE reservation res
    JOIN book_copy bc ON bc.isbn = res.isbn
     SET res.status = 'PICKED'
   WHERE res.reader_id = NEW.reader_id
     AND bc.copy_id = NEW.copy_id
     AND res.status = 'NOTIFIED';
END$$
DELIMITER ;

-- 对象清单
SELECT ROUTINE_NAME AS 对象名, ROUTINE_TYPE AS 类型, ROUTINE_COMMENT AS 说明
FROM information_schema.ROUTINES WHERE ROUTINE_SCHEMA = 'library_db';
