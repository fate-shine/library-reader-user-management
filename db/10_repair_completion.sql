-- 确认维修完成：单册状态与操作日志在同一事务中提交。
-- 本脚本适用于团队 libdb；不存在的条码、非待修复状态均拒绝。
USE libdb;
DROP PROCEDURE IF EXISTS sp_copy_repair_complete;
DELIMITER $$
CREATE PROCEDURE sp_copy_repair_complete(
  IN p_barcode VARCHAR(30), IN p_operator INT, OUT p_msg VARCHAR(200)
)
BEGIN
  DECLARE v_copy_id BIGINT DEFAULT NULL;
  DECLARE v_status VARCHAR(20) DEFAULT NULL;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  START TRANSACTION;
  SELECT copy_id, status INTO v_copy_id, v_status
    FROM book_copy WHERE barcode = TRIM(p_barcode) FOR UPDATE;
  IF v_copy_id IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '馆藏条码不存在';
  END IF;
  IF v_status <> 'PENDING_REPAIR' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '仅待修复的馆藏可以确认修复完成';
  END IF;
  UPDATE book_copy SET status = 'PENDING_SHELF' WHERE copy_id = v_copy_id;
  CALL sp_log_operation(p_operator, '编目.确认修复', 'book_copy', TRIM(p_barcode),
                        'SUCCESS', '维修完成并确认，状态变为待上架');
  COMMIT;
  SET p_msg = '已确认修复完成，请选择架位重新上架';
END$$
DELIMITER ;
