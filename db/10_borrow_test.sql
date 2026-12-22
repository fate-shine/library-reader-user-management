-- =============================================================
-- 10_borrow.sql 业务测试用例（王圣川：流通管理·预约与借阅）
-- 用法：在已按 01→02→03→04→05→06→08→09→10 初始化的库上执行
--   mysql -uroot --default-character-set=utf8mb4 --force < db/10_borrow_test.sql
-- 说明：预期成功的用例会 SELECT 输出成功消息；预期失败的用例会输出
--       ERROR 1644 (45000) 及业务提示，可据此人工核对。
-- =============================================================
USE libdb;
SET NAMES utf8mb4;

SET @op = 3;  -- 流通馆员 李国强（sys_user.user_id = 3）

-- ---------------------------------------------------------------
-- T1 正常借书：本科生陈思远借《数据库系统概论》在架单册
-- ---------------------------------------------------------------
CALL sp_borrow_book('R20260001', 'CP-2026-000001', @op, @bid, @msg);
SELECT 'T1 正常借书' AS 用例, @bid AS 借阅单号, @msg AS 结果;

-- ---------------------------------------------------------------
-- T2 并发防重借：另一读者借同一单册，应被 FOR UPDATE 行锁 + 状态校验拦截
-- ---------------------------------------------------------------
CALL sp_borrow_book('R20260002', 'CP-2026-000001', @op, @bid2, @msg2);
SELECT 'T2 防重借' AS 用例, @msg2 AS 结果;

-- ---------------------------------------------------------------
-- T3 借书证挂失：赵一鸣（借书证挂失）应被拦截
-- ---------------------------------------------------------------
CALL sp_borrow_book('R20260003', 'CP-2026-000002', @op, @bid3, @msg3);
SELECT 'T3 借书证挂失' AS 用例, @msg3 AS 结果;

-- ---------------------------------------------------------------
-- T4 借书证补办中：何佳怡（借书证补办中，无有效证）应被拦截
-- ---------------------------------------------------------------
CALL sp_borrow_book('R20260008', 'CP-2026-000002', @op, @bid4, @msg4);
SELECT 'T4 借书证补办中' AS 用例, @msg4 AS 结果;

-- ---------------------------------------------------------------
-- T5 分类限制：校外访客郑海涛（仅授权 I/K/Z 大类）借《机器学习》(T 大类)应被拦截
-- ---------------------------------------------------------------
CALL sp_borrow_book('R20260007', 'CP-2026-000004', @op, @bid5, @msg5);
SELECT 'T5 分类限制' AS 用例, @msg5 AS 结果;

-- ---------------------------------------------------------------
-- T6 续借成功：对 T1 的借阅单续借（本科生可续 1 次，延长 15 天）
-- ---------------------------------------------------------------
CALL sp_renew_book(@bid, @op, @msg6);
SELECT 'T6 续借成功' AS 用例, @msg6 AS 结果;

-- ---------------------------------------------------------------
-- T7 续借超限：再次续借应被拦截（本科生 max_renew=1）
-- ---------------------------------------------------------------
CALL sp_renew_book(@bid, @op, @msg7);
SELECT 'T7 续借超限' AS 用例, @msg7 AS 结果;

-- ---------------------------------------------------------------
-- T9 预约超期释放：构造一条 NOTIFIED 且已超保留期的预约，触发释放并顺延通知
-- ---------------------------------------------------------------
INSERT INTO reservation (reader_id, isbn, apply_date, status, copy_id, notify_date, due_date, priority)
VALUES ('R20260009', '9787506001915',
        DATE_SUB(CURDATE(), INTERVAL 10 DAY), 'NOTIFIED', 3,
        DATE_SUB(CURDATE(), INTERVAL 7 DAY), DATE_SUB(CURDATE(), INTERVAL 1 DAY), 1);
UPDATE book_copy SET status = 'RESERVED' WHERE copy_id = 3;
CALL sp_release_expired_reservations(@op, @cnt9, @msg9);
SELECT 'T9 超期释放' AS 用例, @cnt9 AS 释放条数, @msg9 AS 结果;

-- ---------------------------------------------------------------
-- T10 未缴罚款拦截：周文博欠缴罚款，应被拦截
-- ---------------------------------------------------------------
INSERT INTO fine (reader_id, borrow_id, amount, paid_amount, status)
VALUES ('R20260004', NULL, 5.00, 0.00, '未缴');
CALL sp_borrow_book('R20260004', 'CP-2026-000006', @op, @bid10, @msg10);
SELECT 'T10 未缴罚款' AS 用例, @msg10 AS 结果;

-- ---------------------------------------------------------------
-- T11 预约核销：到书保留的单册仅预约读者本人可借
-- ---------------------------------------------------------------
INSERT INTO reservation (reader_id, isbn, apply_date, status, copy_id, notify_date, due_date, priority)
VALUES ('R20260005', '9787302000716',
        DATE_SUB(CURDATE(), INTERVAL 5 DAY), 'NOTIFIED', 4,
        DATE_SUB(CURDATE(), INTERVAL 2 DAY), DATE_ADD(CURDATE(), INTERVAL 7 DAY), 1);
UPDATE book_copy SET status = 'RESERVED' WHERE copy_id = 4;

-- T11a 他人借保留书 → 拦截
CALL sp_borrow_book('R20260001', 'CP-2026-000004', @op, @bid11a, @msg11a);
SELECT 'T11a 他人借保留书' AS 用例, @msg11a AS 结果;

-- T11b 预约读者本人借 → 成功并核销预约
CALL sp_borrow_book('R20260005', 'CP-2026-000004', @op, @bid11b, @msg11b);
SELECT 'T11b 本人借保留书' AS 用例, @bid11b AS 借阅单号, @msg11b AS 结果;

-- ---------------------------------------------------------------
-- T8 取消预约：取消一条 WAITING 排队预约
-- ---------------------------------------------------------------
CALL sp_cancel_reservation(3, @op, @msg8);
SELECT 'T8 取消预约' AS 用例, @msg8 AS 结果;

-- ---------------------------------------------------------------
-- T12 预约排队顺位 / 重复预约拦截 / 预约上限拦截
-- ---------------------------------------------------------------
CALL sp_reserve_add('R20260009', '9787506001915', @op, @msg12a);
SELECT 'T12a 预约排队顺位' AS 用例, @msg12a AS 结果;

CALL sp_reserve_add('R20260009', '9787506001915', @op, @msg12b);
SELECT 'T12b 重复预约拦截' AS 用例, @msg12b AS 结果;

-- 使用持有效证的本科生，避免先被补办中证件拦截。
CALL sp_reserve_add('R20260010', '9787040001105', @op, @msg12c);
CALL sp_reserve_add('R20260010', '9787302000716', @op, @msg12d);
CALL sp_reserve_add('R20260010', '9787040032109', @op, @msg12e);
SELECT 'T12c 预约上限拦截' AS 用例, @msg12c AS 第1本, @msg12d AS 第2本, @msg12e AS 第3本;

-- ---------------------------------------------------------------
-- T13 超期未还拦截：为 R20260002 临时插入一条逾期记录后尝试借书（应被拒），随后清理夹具
-- ---------------------------------------------------------------
INSERT INTO borrow_record (reader_id, barcode, book_title, category_code, borrow_date, due_date, renew_count, status)
VALUES ('R20260002', 'CP-2026-000007', '测试逾期夹具', 'I', DATE_SUB(CURDATE(), INTERVAL 40 DAY),
        DATE_SUB(CURDATE(), INTERVAL 10 DAY), 0, '逾期');
CALL sp_borrow_book('R20260002', 'CP-2026-000007', @op, @bid13, @msg13);
SELECT 'T13 超期未还拦截' AS 用例, @msg13 AS 结果;
DELETE FROM borrow_record WHERE reader_id = 'R20260002' AND book_title = '测试逾期夹具';

-- ---------------------------------------------------------------
-- 最终核对：读者借阅身份验证视图 / 借阅记录 / 预约状态 / 操作日志
-- ---------------------------------------------------------------
SELECT '--- 读者 R20260001 借阅身份验证 ---' AS 说明;
SELECT reader_id, reader_name, type_name, max_borrow, card_valid,
       borrowing_cnt, overdue_cnt, holding_cnt, unpaid_cnt, unpaid_amount
  FROM v_reader_borrow_check WHERE reader_id = 'R20260001';

SELECT '--- 借阅记录状态汇总 ---' AS 说明;
SELECT status, COUNT(*) AS cnt FROM borrow_record GROUP BY status;

SELECT '--- 预约最终状态 ---' AS 说明;
SELECT reserve_id, reader_id, isbn, status, copy_id, due_date FROM reservation ORDER BY reserve_id;

SELECT '--- 本次操作日志（最近 8 条）---' AS 说明;
SELECT log_id, actor_name, action, object_key, result FROM sys_operation_log
 ORDER BY log_id DESC LIMIT 8;
