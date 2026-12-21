-- =============================================================
-- 图书管理系统 · 第一部分：读者管理与用户管理
-- 04 触发器（业务规则校验 + 审计日志）
-- =============================================================
USE libdb;

-- -------------------------------------------------------------
-- T1 借书证插入：自动记录"开证/补办完成"日志，并校验绑定合法性
-- -------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_card_before_insert;
DROP TRIGGER IF EXISTS trg_card_after_insert;
DELIMITER $$

CREATE TRIGGER trg_card_before_insert
BEFORE INSERT ON library_card
FOR EACH ROW
BEGIN
  DECLARE v_reader_status VARCHAR(10);
  DECLARE v_reader_uid    INT;
  DECLARE v_user_status   VARCHAR(10);

  SELECT status, user_id INTO v_reader_status, v_reader_uid
    FROM reader WHERE reader_id = NEW.reader_id;
  IF v_reader_status IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书证绑定的读者不存在';
  END IF;
  IF v_reader_status = '注销' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '已注销读者不能办理借书证';
  END IF;
  -- 借书证号与用户ID必须一对一绑定到读者本人账号
  IF v_reader_uid IS NULL OR v_reader_uid <> NEW.user_id THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书证必须绑定读者本人的用户账号';
  END IF;
  SELECT status INTO v_user_status FROM sys_user WHERE user_id = NEW.user_id;
  IF v_user_status <> '正常' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '用户账号非正常状态，不能办理借书证';
  END IF;
END$$

CREATE TRIGGER trg_card_after_insert
AFTER INSERT ON library_card
FOR EACH ROW
BEGIN
  INSERT INTO card_event (card_no, event_type, before_status, after_status, operator, reason)
  VALUES (NEW.card_no,
          CASE WHEN NEW.prev_card_no IS NOT NULL THEN '补办完成' ELSE '开证' END,
          NEW.prev_card_no,
          NEW.status,
          IFNULL(@app_user, 'system'),
          CONCAT('发放借书证，经办人：', IFNULL(NEW.issue_clerk, '-'),
                 CASE WHEN NEW.prev_card_no IS NOT NULL THEN CONCAT('，旧证 ', NEW.prev_card_no, ' 已注销') ELSE '' END));
END$$
DELIMITER ;

-- -------------------------------------------------------------
-- T2 借书证状态变更：自动写审计日志（状态驱动，不依赖应用自觉）
-- -------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_card_status_audit;
DELIMITER $$
CREATE TRIGGER trg_card_status_audit
AFTER UPDATE ON library_card
FOR EACH ROW
BEGIN
  IF OLD.status <> NEW.status THEN
    INSERT INTO card_event (card_no, event_type, before_status, after_status, operator, reason)
    VALUES (NEW.card_no,
            CASE
              WHEN NEW.status = '挂失' THEN '挂失'
              WHEN NEW.status = '注销' THEN '注销'
              WHEN NEW.status = '补办中' THEN '申请补办'
              WHEN NEW.status = '正常' AND OLD.status = '挂失' THEN '解挂'
              WHEN NEW.status = '正常' AND OLD.status = '补办中' THEN '补办完成'
              ELSE '状态变更'
            END,
            OLD.status,
            NEW.status,
            IFNULL(@app_user, 'system'),
            CONCAT('状态由「', OLD.status, '」变更为「', NEW.status, '」',
                   IF(@app_reason IS NULL, '', CONCAT('，原因：', @app_reason))));
  END IF;
END$$
DELIMITER ;

-- -------------------------------------------------------------
-- T3 读者注销：账号同步失效、名下借书证同步注销（级联由触发器兜底）
-- -------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_reader_deregister;
DELIMITER $$
CREATE TRIGGER trg_reader_deregister
AFTER UPDATE ON reader
FOR EACH ROW
BEGIN
  IF NEW.status = '注销' AND OLD.status <> '注销' THEN
    IF NEW.user_id IS NOT NULL THEN
      UPDATE sys_user SET status = '注销' WHERE user_id = NEW.user_id AND status <> '注销';
    END IF;
    UPDATE library_card SET status = '注销', remark = '读者注销，借书证失效'
     WHERE reader_id = NEW.reader_id AND status <> '注销';
  END IF;
END$$
DELIMITER ;

-- -------------------------------------------------------------
-- T4 读者类型参数合法性校验
-- -------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_reader_type_before;
DELIMITER $$
CREATE TRIGGER trg_reader_type_before
BEFORE INSERT ON reader_type
FOR EACH ROW
BEGIN
  IF NEW.max_days < 1 OR NEW.max_days > 365 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借阅期限必须在 1~365 天之间';
  END IF;
  IF NEW.max_borrow > 50 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '最大可借册数不能超过 50 册';
  END IF;
  IF NEW.max_renew > 0 AND NEW.renew_days = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '允许续借时，续借天数必须大于 0';
  END IF;
END$$

CREATE TRIGGER trg_reader_type_before_upd
BEFORE UPDATE ON reader_type
FOR EACH ROW
BEGIN
  IF NEW.max_days < 1 OR NEW.max_days > 365 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借阅期限必须在 1~365 天之间';
  END IF;
  IF NEW.max_borrow > 50 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '最大可借册数不能超过 50 册';
  END IF;
  IF NEW.max_renew > 0 AND NEW.renew_days = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '允许续借时，续借天数必须大于 0';
  END IF;
END$$
DELIMITER ;

-- -------------------------------------------------------------
-- T5 处罚规则合法性校验
-- -------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_penalty_before;
DELIMITER $$
CREATE TRIGGER trg_penalty_before
BEFORE INSERT ON penalty_rule
FOR EACH ROW
BEGIN
  IF NEW.calc_mode = '按比例' AND NEW.rate > 100 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '按比例计费时，比例不能超过 100%';
  END IF;
  IF NEW.calc_mode = '按天' AND NEW.rate > 10 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '按天计费时，单日罚金不能超过 10 元';
  END IF;
  IF NEW.max_amount IS NOT NULL AND NEW.max_amount < NEW.min_amount THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '封顶金额不能小于起罚金额';
  END IF;
END$$
DELIMITER ;

-- -------------------------------------------------------------
-- T6 内置角色保护：禁止删除内置角色
-- -------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_role_before_delete;
DELIMITER $$
CREATE TRIGGER trg_role_before_delete
BEFORE DELETE ON sys_role
FOR EACH ROW
BEGIN
  IF OLD.is_builtin = 1 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '内置角色不允许删除';
  END IF;
END$$
DELIMITER ;
