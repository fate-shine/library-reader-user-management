-- 归还与缴费登记。沿用 libdb 的借阅、馆藏、处罚规则及罚款单，旧演示罚款均为逾期。
USE libdb;
SET NAMES utf8mb4;

DROP PROCEDURE IF EXISTS tmp_return_columns;
DELIMITER $$
CREATE PROCEDURE tmp_return_columns()
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema=DATABASE()
                 AND table_name='fine' AND column_name='violation') THEN
    IF EXISTS (SELECT 1 FROM fine WHERE borrow_id IS NOT NULL GROUP BY borrow_id HAVING COUNT(*)>1) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='同一借阅已有多张旧罚款单，请先核对账目后再升级';
    END IF;
    ALTER TABLE fine
      ADD violation ENUM('逾期','损坏','丢失') NOT NULL DEFAULT '逾期',
      ADD pay_method ENUM('现金','扫码','校园卡') NULL,
      ADD paid_at DATETIME NULL,
      ADD operator_id INT NULL,
      ADD CONSTRAINT fk_fine_operator FOREIGN KEY (operator_id) REFERENCES sys_user(user_id),
      ADD UNIQUE KEY uk_fine_borrow_type (borrow_id, violation);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema=DATABASE()
                 AND table_name='borrow_record' AND column_name='return_condition') THEN
    ALTER TABLE borrow_record
      MODIFY book_title VARCHAR(200) NOT NULL COMMENT '借出时题名',
      ADD return_condition ENUM('完好','损坏','丢失') NULL;
  END IF;
END$$
DELIMITER ;
CALL tmp_return_columns();
DROP PROCEDURE tmp_return_columns;

DROP PROCEDURE IF EXISTS sp_return_book;
DROP PROCEDURE IF EXISTS sp_pay_fine;
DELIMITER $$
CREATE PROCEDURE sp_return_book(
  IN p_borrow_id BIGINT, IN p_barcode VARCHAR(30), IN p_condition VARCHAR(10),
  IN p_operator INT, OUT p_msg VARCHAR(200)
)
BEGIN
  DECLARE v_reader VARCHAR(20);
  DECLARE v_type INT;
  DECLARE v_due DATE;
  DECLARE v_price DECIMAL(10,2);
  DECLARE v_amount DECIMAL(10,2) DEFAULT 0;
  DECLARE v_paid VARCHAR(10);
  DECLARE v_status VARCHAR(20);
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  START TRANSACTION;
  IF p_condition IS NULL OR p_condition NOT IN ('完好','损坏','丢失') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='请选择图书完整性检查结果';
  END IF;
  -- 流水和条码同时匹配，防止旧表单误还同一册的下一笔借阅。
  SELECT b.reader_id, r.type_id, b.due_date, t.price INTO v_reader, v_type, v_due, v_price
    FROM borrow_record b JOIN reader r ON r.reader_id=b.reader_id
    JOIN book_copy c ON c.barcode=b.barcode JOIN book_title t ON t.isbn=c.isbn
   WHERE b.borrow_id=p_borrow_id AND b.barcode=p_barcode AND b.status IN ('借出','逾期')
     AND b.return_date IS NULL AND c.status='BORROWED' FOR UPDATE;
  IF v_reader IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='未找到匹配的在借记录，请重新扫描条码';
  END IF;

  -- 已开单按原单结清。跨天办理时已缴单不再计费，赔偿单不抵扣逾期款。
  SELECT status INTO v_paid FROM fine
   WHERE borrow_id=p_borrow_id AND violation='逾期' FOR UPDATE;
  IF v_paid IS NULL AND v_due<CURDATE() THEN
    SET v_amount=fn_calc_penalty(v_type, '逾期', DATEDIFF(CURDATE(),v_due), v_price);
    IF v_amount>0 THEN
      INSERT INTO fine(reader_id,borrow_id,amount,violation) VALUES(v_reader,p_borrow_id,v_amount,'逾期');
      CALL sp_log_operation(p_operator,'流通.逾期开单','fine',LAST_INSERT_ID(),'SUCCESS',
                            CONCAT('借阅 ',p_borrow_id,'，应缴 ',v_amount,' 元'));
      SET v_paid='未缴';
    END IF;
  END IF;
  IF v_paid='未缴' THEN
    -- 只保留待缴单，不改变借阅和单册状态。
    COMMIT;
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='该笔借阅有未缴逾期罚款，请登记缴费后再确认归还';
  END IF;

  SET v_status=CASE p_condition WHEN '完好' THEN 'PENDING_STORAGE'
                              WHEN '损坏' THEN 'PENDING_REPAIR' ELSE 'LOST' END;
  IF p_condition<>'完好' THEN
    SET v_amount=fn_calc_penalty(v_type,p_condition,1,v_price);
    IF v_amount>0 THEN
      INSERT INTO fine(reader_id,borrow_id,amount,violation)
      VALUES(v_reader,p_borrow_id,v_amount,p_condition);
    END IF;
  END IF;
  UPDATE borrow_record SET status='已还', return_date=CURDATE(), return_condition=p_condition
   WHERE borrow_id=p_borrow_id;
  UPDATE book_copy SET status=v_status, shelf_id=NULL WHERE barcode=p_barcode;
  SET p_msg=CONCAT('还书成功，', CASE p_condition WHEN '完好' THEN '待入库'
                     WHEN '损坏' THEN '待修复' ELSE '已登记丢失' END,
                     IF(v_amount>0, CONCAT('，待缴赔偿 ',v_amount,' 元'),''));
  CALL sp_log_operation(p_operator,'流通.还书','borrow_record',p_borrow_id,'SUCCESS',CONCAT(p_barcode,' ',p_msg));
  COMMIT;
END$$

CREATE PROCEDURE sp_pay_fine(
  IN p_fine_id BIGINT, IN p_method VARCHAR(10), IN p_operator INT, OUT p_msg VARCHAR(200)
)
BEGIN
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;
  START TRANSACTION;
  IF p_method IS NULL OR p_method NOT IN ('现金','扫码','校园卡') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='缴费方式无效';
  END IF;
  UPDATE fine SET paid_amount=amount, status='已缴', pay_method=p_method,
                  paid_at=NOW(), operator_id=p_operator
   WHERE fine_id=p_fine_id AND status='未缴';
  IF ROW_COUNT()<>1 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='罚款单不存在或已缴清，不能重复登记';
  END IF;
  CALL sp_log_operation(p_operator,'流通.缴费','fine',p_fine_id,'SUCCESS',CONCAT('结清方式 ',p_method));
  COMMIT;
  SET p_msg='登记缴费成功，原罚款单已结清';
END$$
DELIMITER ;

GRANT EXECUTE ON PROCEDURE libdb.sp_return_book TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_pay_fine TO 'r_reader_clerk';
