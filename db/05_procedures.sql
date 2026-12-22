-- =============================================================
-- 图书管理系统 · 第一部分：读者管理与用户管理
-- 05 存储过程与函数（事务处理 + 业务规则封装）
-- =============================================================
USE libdb;

-- -------------------------------------------------------------
-- 函数 F1：按处罚规则计算罚款金额
--   p_num  : 按天=逾期天数；按比例=损坏数量(不参与计算)；固定金额=忽略
--   p_price: 图书原价
-- -------------------------------------------------------------
DROP FUNCTION IF EXISTS fn_calc_penalty;
DELIMITER $$
CREATE FUNCTION fn_calc_penalty(p_type_id INT, p_violation VARCHAR(10), p_num DECIMAL(10,2), p_price DECIMAL(8,2))
RETURNS DECIMAL(10,2)
DETERMINISTIC
READS SQL DATA
BEGIN
  DECLARE v_mode VARCHAR(10);
  DECLARE v_rate DECIMAL(8,2);
  DECLARE v_min  DECIMAL(8,2);
  DECLARE v_max  DECIMAL(8,2);
  DECLARE v_amt  DECIMAL(10,2);

  SELECT calc_mode, rate, min_amount, max_amount
    INTO v_mode, v_rate, v_min, v_max
    FROM penalty_rule
   WHERE type_id = p_type_id AND violation = p_violation AND status = 1
   ORDER BY effective_date DESC LIMIT 1;

  IF v_mode IS NULL THEN
    RETURN 0.00;
  END IF;

  IF v_mode = '按天' THEN
    SET v_amt = p_num * v_rate;
  ELSEIF v_mode = '按比例' THEN
    SET v_amt = p_price * v_rate / 100;
  ELSE
    SET v_amt = v_rate;
  END IF;

  IF v_amt < v_min THEN SET v_amt = v_min; END IF;
  IF v_max IS NOT NULL AND v_amt > v_max THEN SET v_amt = v_max; END IF;
  RETURN ROUND(v_amt, 2);
END$$
DELIMITER ;

-- -------------------------------------------------------------
-- P1 读者注册：一次事务内完成 用户账号 + 读者 + 借书证 建档
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_register_reader;
DELIMITER $$
CREATE PROCEDURE sp_register_reader(
  IN  p_reader_name   VARCHAR(30),
  IN  p_gender        VARCHAR(4),
  IN  p_dept          VARCHAR(60),
  IN  p_major         VARCHAR(60),
  IN  p_class_name    VARCHAR(30),
  IN  p_campus_no     VARCHAR(20),
  IN  p_phone         VARCHAR(20),
  IN  p_type_id       INT,
  IN  p_password_hash VARCHAR(200),
  IN  p_clerk         VARCHAR(30),
  OUT p_reader_id     VARCHAR(20),
  OUT p_card_no       VARCHAR(20),
  OUT p_msg           VARCHAR(200)
)
BEGIN
  DECLARE v_identity VARCHAR(10);
  DECLARE v_uid      INT;
  DECLARE v_seq      INT;
  DECLARE v_cseq     INT;
  DECLARE v_type     VARCHAR(30);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
    SET p_reader_id = NULL;
    SET p_card_no = NULL;
  END;

  SET p_reader_id = NULL;
  SET p_card_no = NULL;
  SET p_msg = NULL;

  IF p_campus_no IS NULL OR TRIM(p_campus_no) = '' THEN
    SET p_msg = '学号/工号不能为空';
  ELSEIF p_reader_name IS NULL OR TRIM(p_reader_name) = '' THEN
    SET p_msg = '姓名不能为空';
  ELSEIF p_password_hash IS NULL OR p_password_hash = '' THEN
    SET p_msg = '初始密码不能为空';
  ELSE
    START TRANSACTION;

    IF EXISTS (SELECT 1 FROM sys_user WHERE login_name = p_campus_no) THEN
      SET p_msg = '该学号/工号已存在用户账号，不能重复注册';
      ROLLBACK;
    ELSEIF EXISTS (SELECT 1 FROM reader WHERE campus_no = p_campus_no) THEN
      SET p_msg = '该学号/工号已注册读者';
      ROLLBACK;
    ELSE
      SELECT type_name INTO v_type FROM reader_type WHERE type_id = p_type_id AND status = 1;
      IF v_type IS NULL THEN
        SET p_msg = '读者类型不存在或已停用';
        ROLLBACK;
      ELSE
        SET v_identity = CASE WHEN p_type_id IN (1,2) THEN '学生'
                              WHEN p_type_id = 3 THEN '教师'
                              ELSE '校外' END;

        -- ① 建立用户账号：登录名 = 学号/工号，并关联学校统一身份ID
        INSERT INTO sys_user (login_name, password_hash, real_name, identity_type, phone, email, status, campus_uid)
        VALUES (p_campus_no, p_password_hash, p_reader_name, v_identity, p_phone,
                CONCAT(p_campus_no, '@stu.haust.edu.cn'), '正常', CONCAT('U', p_campus_no));
        SET v_uid = LAST_INSERT_ID();

        -- ② 授予"读者"角色
        INSERT INTO sys_user_role (user_id, role_id, assigned_by) VALUES (v_uid, 5, p_clerk);

        -- ③ 生成读者编号并建立读者档案
        SELECT IFNULL(MAX(CAST(RIGHT(reader_id, 4) AS UNSIGNED)), 0) + 1 INTO v_seq
          FROM reader WHERE reader_id LIKE CONCAT('R', YEAR(CURDATE()), '%');
        SET p_reader_id = CONCAT('R', YEAR(CURDATE()), LPAD(v_seq, 4, '0'));

        INSERT INTO reader (reader_id, reader_name, gender, dept, major, class_name, campus_no,
                            type_id, phone, email, register_date, status, user_id)
        VALUES (p_reader_id, p_reader_name, p_gender, p_dept, p_major, p_class_name, p_campus_no,
                p_type_id, p_phone, CONCAT(p_campus_no, '@stu.haust.edu.cn'), CURDATE(), '正常', v_uid);

        -- ④ 生成借书证号并开证（触发器自动写"开证"日志）
        SELECT IFNULL(MAX(CAST(RIGHT(card_no, 4) AS UNSIGNED)), 0) + 1 INTO v_cseq
          FROM library_card WHERE card_no LIKE CONCAT('C', YEAR(CURDATE()), '%');
        SET p_card_no = CONCAT('C', YEAR(CURDATE()), LPAD(v_cseq, 4, '0'));

        SET @app_user = p_clerk;
        INSERT INTO library_card (card_no, reader_id, user_id, status, issue_date, expire_date, issue_clerk)
        VALUES (p_card_no, p_reader_id, v_uid, '正常', CURDATE(),
                DATE_ADD(CURDATE(), INTERVAL 4 YEAR), p_clerk);
        SET @app_user = NULL;

        COMMIT;
        SET p_msg = '注册成功：已建立用户账号、读者档案并发放借书证';
      END IF;
    END IF;
  END IF;
END$$

-- -------------------------------------------------------------
-- P2 读者注销：校验未还图书 → 读者/账号/借书证同步失效
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_deregister_reader;
CREATE PROCEDURE sp_deregister_reader(
  IN  p_reader_id VARCHAR(20),
  IN  p_operator  VARCHAR(30),
  OUT p_msg       VARCHAR(200)
)
BEGIN
  DECLARE v_status     VARCHAR(10);
  DECLARE v_unreturned INT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
  END;

  SET p_msg = NULL;

  START TRANSACTION;
  SELECT status INTO v_status FROM reader WHERE reader_id = p_reader_id FOR UPDATE;

  IF v_status IS NULL THEN
    SET p_msg = '读者不存在';
    ROLLBACK;
  ELSEIF v_status = '注销' THEN
    SET p_msg = '该读者已注销';
    ROLLBACK;
  ELSE
    SELECT COUNT(*) INTO v_unreturned FROM borrow_record
     WHERE reader_id = p_reader_id AND status IN ('借出','逾期');
    IF v_unreturned > 0 THEN
      SET p_msg = CONCAT('尚有 ', v_unreturned, ' 册图书未归还，不能注销');
      ROLLBACK;
    ELSEIF EXISTS (SELECT 1 FROM fine WHERE reader_id=p_reader_id AND status='未缴') THEN
      SET p_msg = '尚有未缴罚款，请缴清后再注销';
      ROLLBACK;
    ELSE
      SET @app_user = p_operator;
      UPDATE reader SET status = '注销' WHERE reader_id = p_reader_id;
      SET @app_user = NULL;
      COMMIT;
      SET p_msg = '注销成功：读者、账号、借书证已同步失效';
    END IF;
  END IF;
END$$

-- -------------------------------------------------------------
-- P3 借书证挂失
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_report_card_lost;
CREATE PROCEDURE sp_report_card_lost(
  IN  p_card_no  VARCHAR(20),
  IN  p_operator VARCHAR(30),
  IN  p_reason   VARCHAR(200),
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE v_status VARCHAR(10);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
  END;

  SET p_msg = NULL;
  START TRANSACTION;
  SELECT status INTO v_status FROM library_card WHERE card_no = p_card_no FOR UPDATE;

  IF v_status IS NULL THEN
    SET p_msg = '借书证不存在';
    ROLLBACK;
  ELSEIF v_status <> '正常' THEN
    SET p_msg = CONCAT('当前状态为「', v_status, '」，只有正常状态的借书证可以挂失');
    ROLLBACK;
  ELSE
    SET @app_user = p_operator;
    SET @app_reason = IFNULL(p_reason, '读者报失');
    UPDATE library_card SET status = '挂失' WHERE card_no = p_card_no;
    SET @app_user = NULL;
    SET @app_reason = NULL;
    COMMIT;
    SET p_msg = '挂失成功：该证暂停借书功能，可凭有效身份证明解挂或申请补办';
  END IF;
END$$

-- -------------------------------------------------------------
-- P4 借书证解挂
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_unreport_card;
CREATE PROCEDURE sp_unreport_card(
  IN  p_card_no  VARCHAR(20),
  IN  p_operator VARCHAR(30),
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE v_status VARCHAR(10);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
  END;

  SET p_msg = NULL;
  START TRANSACTION;
  SELECT status INTO v_status FROM library_card WHERE card_no = p_card_no FOR UPDATE;

  IF v_status IS NULL THEN
    SET p_msg = '借书证不存在';
    ROLLBACK;
  ELSEIF v_status <> '挂失' THEN
    SET p_msg = CONCAT('当前状态为「', IFNULL(v_status,'-'), '」，只有挂失状态的借书证可以解挂');
    ROLLBACK;
  ELSE
    SET @app_user = p_operator;
    SET @app_reason = '证件找回，解除挂失';
    UPDATE library_card SET status = '正常' WHERE card_no = p_card_no;
    SET @app_user = NULL;
    SET @app_reason = NULL;
    COMMIT;
    SET p_msg = '解挂成功：借书证恢复正常使用';
  END IF;
END$$

-- -------------------------------------------------------------
-- P5 借书证补办：校验未还图书 + 未缴罚款 → 旧证注销 + 新证启用
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_reissue_card;
CREATE PROCEDURE sp_reissue_card(
  IN  p_reader_id VARCHAR(20),
  IN  p_operator  VARCHAR(30),
  OUT p_new_card  VARCHAR(20),
  OUT p_msg       VARCHAR(200)
)
BEGIN
  DECLARE v_old        VARCHAR(20);
  DECLARE v_os         VARCHAR(10);
  DECLARE v_unreturned INT;
  DECLARE v_unpaid     DECIMAL(10,2);
  DECLARE v_seq        INT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
    SET p_new_card = NULL;
  END;

  SET p_new_card = NULL;
  SET p_msg = NULL;

  START TRANSACTION;
  SELECT card_no, status INTO v_old, v_os
    FROM library_card
   WHERE reader_id = p_reader_id AND status <> '注销'
   FOR UPDATE;

  IF v_old IS NULL THEN
    SET p_msg = '该读者没有有效的借书证，无法补办';
    ROLLBACK;
  ELSE
    SELECT COUNT(*) INTO v_unreturned FROM borrow_record
     WHERE reader_id = p_reader_id AND status IN ('借出','逾期');
    SELECT IFNULL(SUM(amount - paid_amount), 0) INTO v_unpaid FROM fine
     WHERE reader_id = p_reader_id AND status = '未缴';

    IF v_unreturned > 0 THEN
      SET p_msg = CONCAT('尚有 ', v_unreturned, ' 册图书未归还，不能补办新证');
      ROLLBACK;
    ELSEIF v_unpaid > 0 THEN
      SET p_msg = CONCAT('尚有未缴罚款 ', v_unpaid, ' 元，请缴清后再补办新证');
      ROLLBACK;
    ELSE
      SET @app_user = p_operator;
      SET @app_reason = CONCAT('遗失补办，旧证 ', v_old, ' 注销');

      -- 旧证注销（触发器写审计日志）
      UPDATE library_card SET status = '注销' WHERE card_no = v_old;

      -- 生成新证号并启用新证（触发器写"补办完成"日志）
      SELECT IFNULL(MAX(CAST(RIGHT(card_no, 4) AS UNSIGNED)), 0) + 1 INTO v_seq
        FROM library_card WHERE card_no LIKE CONCAT('C', YEAR(CURDATE()), '%');
      SET p_new_card = CONCAT('C', YEAR(CURDATE()), LPAD(v_seq, 4, '0'));

      INSERT INTO library_card (card_no, reader_id, user_id, status, issue_date, expire_date,
                                prev_card_no, issue_clerk, remark)
      SELECT p_new_card, reader_id, user_id, '正常', CURDATE(),
             DATE_ADD(CURDATE(), INTERVAL 4 YEAR), v_old, p_operator, '遗失补办'
        FROM library_card WHERE card_no = v_old;

      SET @app_user = NULL;
      SET @app_reason = NULL;
      COMMIT;
      SET p_msg = CONCAT('补办成功：新证 ', p_new_card, ' 已启用，旧证 ', v_old, ' 已注销');
    END IF;
  END IF;
END$$

-- -------------------------------------------------------------
-- P6 调整读者类型（等级分类），新借阅规则即时生效
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_change_reader_type;
CREATE PROCEDURE sp_change_reader_type(
  IN  p_reader_id VARCHAR(20),
  IN  p_type_id   INT,
  IN  p_operator  VARCHAR(30),
  OUT p_msg       VARCHAR(200)
)
BEGIN
  DECLARE v_old      INT;
  DECLARE v_new_name VARCHAR(30);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
  END;

  SET p_msg = NULL;
  START TRANSACTION;
  SELECT type_id INTO v_old FROM reader WHERE reader_id = p_reader_id FOR UPDATE;

  IF v_old IS NULL THEN
    SET p_msg = '读者不存在';
    ROLLBACK;
  ELSEIF v_old = p_type_id THEN
    SET p_msg = '读者当前已是该类型，无需修改';
    ROLLBACK;
  ELSE
    SELECT type_name INTO v_new_name FROM reader_type WHERE type_id = p_type_id AND status = 1;
    IF v_new_name IS NULL THEN
      SET p_msg = '目标读者类型不存在或已停用';
      ROLLBACK;
    ELSE
      UPDATE reader SET type_id = p_type_id WHERE reader_id = p_reader_id;
      COMMIT;
      SET p_msg = CONCAT('读者类型已调整为「', v_new_name, '」，新借阅规则即时生效');
    END IF;
  END IF;
END$$

-- -------------------------------------------------------------
-- P7 单个用户分配角色
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_grant_role;
CREATE PROCEDURE sp_grant_role(
  IN  p_user_id  INT,
  IN  p_role_id  INT,
  IN  p_operator VARCHAR(30),
  OUT p_msg      VARCHAR(200)
)
BEGIN
  IF NOT EXISTS (SELECT 1 FROM sys_user WHERE user_id = p_user_id) THEN
    SET p_msg = '用户不存在';
  ELSEIF NOT EXISTS (SELECT 1 FROM sys_role WHERE role_id = p_role_id AND status = 1) THEN
    SET p_msg = '角色不存在或已停用';
  ELSE
    INSERT IGNORE INTO sys_user_role (user_id, role_id, assigned_by)
    VALUES (p_user_id, p_role_id, p_operator);
    IF ROW_COUNT() = 0 THEN
      SET p_msg = '该用户已拥有此角色';
    ELSE
      SET p_msg = '角色分配成功';
    END IF;
  END IF;
END$$

-- -------------------------------------------------------------
-- P8 批量用户分配角色（一次事务，p_user_ids 为逗号分隔的用户编号）
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_batch_grant_role;
CREATE PROCEDURE sp_batch_grant_role(
  IN  p_role_id  INT,
  IN  p_user_ids VARCHAR(500),
  IN  p_operator VARCHAR(30),
  OUT p_count    INT,
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
    SET p_count = 0;
  END;

  SET p_count = 0;
  SET p_msg = NULL;

  IF NOT EXISTS (SELECT 1 FROM sys_role WHERE role_id = p_role_id AND status = 1) THEN
    SET p_msg = '角色不存在或已停用';
  ELSE
    START TRANSACTION;
    INSERT IGNORE INTO sys_user_role (user_id, role_id, assigned_by)
    SELECT u.user_id, p_role_id, p_operator
      FROM sys_user u
     WHERE FIND_IN_SET(u.user_id, p_user_ids) > 0
       AND u.status = '正常';
    SET p_count = ROW_COUNT();
    COMMIT;
    SET p_msg = CONCAT('批量分配完成：新增 ', p_count, ' 条角色授权');
  END IF;
END$$

-- -------------------------------------------------------------
-- P9 生成 / 刷新读者画像，并按画像自动匹配标签
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_refresh_profile;
CREATE PROCEDURE sp_refresh_profile(
  IN  p_reader_id VARCHAR(20),
  OUT p_msg       VARCHAR(200)
)
BEGIN
  DECLARE v_name    VARCHAR(30);
  DECLARE v_type    VARCHAR(30);
  DECLARE v_dept    VARCHAR(60);
  DECLARE v_total   INT DEFAULT 0;
  DECLARE v_year    INT DEFAULT 0;
  DECLARE v_late    INT DEFAULT 0;
  DECLARE v_avg     DECIMAL(6,1);
  DECLARE v_cat     CHAR(1);
  DECLARE v_catname VARCHAR(30);
  DECLARE v_text    VARCHAR(500);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
  END;

  SET p_msg = NULL;

  SELECT r.reader_name, rt.type_name, r.dept
    INTO v_name, v_type, v_dept
    FROM reader r JOIN reader_type rt ON rt.type_id = r.type_id
   WHERE r.reader_id = p_reader_id;

  IF v_name IS NULL THEN
    SET p_msg = '读者不存在';
  ELSE
    START TRANSACTION;

    SELECT COUNT(*),
           IFNULL(SUM(b.borrow_date >= DATE_SUB(CURDATE(), INTERVAL 1 YEAR)), 0),
           IFNULL(SUM(b.status = '逾期' OR COALESCE(b.return_date, CURDATE()) > b.due_date), 0),
           ROUND(AVG(CASE WHEN b.return_date IS NOT NULL THEN DATEDIFF(b.return_date, b.borrow_date) END), 1)
      INTO v_total, v_year, v_late, v_avg
      FROM borrow_record b
     WHERE b.reader_id = p_reader_id;

    SELECT LEFT(b.category_code, 1), c.category_name
      INTO v_cat, v_catname
      FROM borrow_record b
      LEFT JOIN book_category c ON c.category_code = LEFT(b.category_code, 1)
     WHERE b.reader_id = p_reader_id AND b.category_code IS NOT NULL
     GROUP BY LEFT(b.category_code, 1), c.category_name
     ORDER BY COUNT(*) DESC, LEFT(b.category_code, 1)
     LIMIT 1;

    SET v_text = CONCAT(v_name, '（', v_type, '，', IFNULL(v_dept, '未填写单位'), '）：累计借阅 ', v_total,
                        ' 次，近一年 ', v_year, ' 次；偏好「', IFNULL(v_catname, '暂无数据'),
                        '」类图书；平均借阅 ', IFNULL(v_avg, 0), ' 天；逾期 ', v_late, ' 次。');

    INSERT INTO reader_profile (reader_id, borrow_total, year_borrow, prefer_category, avg_days, late_count, profile_text)
    VALUES (p_reader_id, v_total, v_year, v_catname, v_avg, v_late, v_text)
    ON DUPLICATE KEY UPDATE
      borrow_total = VALUES(borrow_total),
      year_borrow  = VALUES(year_borrow),
      prefer_category = VALUES(prefer_category),
      avg_days     = VALUES(avg_days),
      late_count   = VALUES(late_count),
      profile_text = VALUES(profile_text),
      updated_at   = CURRENT_TIMESTAMP;

    -- 先清除旧的"自动"标签，再按最新画像重新匹配（手动标签保留）
    DELETE FROM reader_tag WHERE reader_id = p_reader_id AND source = '自动';

    IF v_cat = 'T' THEN
      INSERT IGNORE INTO reader_tag (reader_id, tag_id, source, tagged_by) VALUES (p_reader_id, 4, '自动', 'system');
    ELSEIF v_cat = 'I' THEN
      INSERT IGNORE INTO reader_tag (reader_id, tag_id, source, tagged_by) VALUES (p_reader_id, 5, '自动', 'system');
    ELSEIF v_cat = 'B' THEN
      INSERT IGNORE INTO reader_tag (reader_id, tag_id, source, tagged_by) VALUES (p_reader_id, 7, '自动', 'system');
    END IF;

    IF v_cat = 'H' OR (SELECT COUNT(*) FROM borrow_record b WHERE b.reader_id = p_reader_id AND LEFT(b.category_code, 1) = 'H') >= 2 THEN
      INSERT IGNORE INTO reader_tag (reader_id, tag_id, source, tagged_by) VALUES (p_reader_id, 3, '自动', 'system');
    END IF;

    IF v_year >= 10 THEN
      INSERT IGNORE INTO reader_tag (reader_id, tag_id, source, tagged_by) VALUES (p_reader_id, 6, '自动', 'system');
    END IF;

    IF v_year >= 8 AND v_type IN ('研究生','教职工') THEN
      INSERT IGNORE INTO reader_tag (reader_id, tag_id, source, tagged_by) VALUES (p_reader_id, 1, '自动', 'system');
    END IF;

    COMMIT;
    SET p_msg = '画像已刷新，并完成标签自动匹配';
  END IF;
END$$
DELIMITER ;
