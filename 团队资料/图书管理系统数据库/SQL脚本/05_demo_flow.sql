-- =====================================================================
-- 图书管理系统 数据库设计  —— 05 业务流程联调（借书 / 还书 / 罚款 / 预约 / 上架）
-- 说明：含 3 处“预期报错”演示（挂失证、过期证、未缴罚款），属正常业务拦截
-- =====================================================================
USE library_db;
SET NAMES utf8mb4;

-- ① 流通管理：借书（验证身份 → 校验规则 → 自动生成应还日期）
CALL sp_borrow_book('BRW-2024-1-000002', 'CP-2024-000017', 2, @bid, @msg);
SELECT @bid AS 借阅记录ID, @msg AS 系统提示;
SELECT borrow_id 借阅ID, card_no 借书证号, reader_name 读者, title 书名, hold_no 馆藏号,
       borrow_date 借书日期, due_date 应还日期, status 状态
FROM v_borrow_detail WHERE borrow_id = @bid;

-- ② 业务拦截演示：已挂失的借书证借书（预期报错）
CALL sp_borrow_book('BRW-2024-1-000007', 'CP-2024-000017', 2, @bid, @msg);

-- ③ 业务拦截演示：已过期的借书证借书（预期报错）
CALL sp_borrow_book('BRW-2024-1-000004', 'CP-2024-000017', 2, @bid, @msg);

-- ④ 流通管理：还书（超期 → 先缴罚款 → 再办还书）
SELECT borrow_id 借阅ID, card_no 借书证号, title 书名, due_date 应还日期,
       overdue_days 超期天数, fine_due 应缴罚款
FROM v_borrow_detail WHERE hold_no = 'CP-2024-000003' AND status <> 'RETURNED';
SELECT borrow_id INTO @b3 FROM borrow_record br JOIN book_copy bc ON bc.copy_id = br.copy_id
 WHERE bc.hold_no = 'CP-2024-000003' AND br.status <> 'RETURNED' LIMIT 1;
-- 4.1 未缴罚款直接还书（预期报错）
CALL sp_return_book('CP-2024-000003', 2, @fine, @msg);
-- 4.2 缴纳罚款
CALL sp_pay_fine(@b3, 2, @msg);
SELECT @msg AS 缴费提示;
-- 4.3 再次还书
CALL sp_return_book('CP-2024-000003', 2, @fine, @msg);
SELECT @fine AS 罚款金额, @msg AS 还书提示;
SELECT br.borrow_id 借阅ID, bc.hold_no 馆藏号, br.return_date 实还日期, br.status 状态,
       br.fine_amount 罚款
FROM borrow_record br JOIN book_copy bc ON bc.copy_id = br.copy_id WHERE br.borrow_id = @b3;
SELECT hold_no 馆藏号, status 馆藏状态 FROM book_copy WHERE hold_no = 'CP-2024-000003';

-- ⑤ 读者管理：注册新读者（自动生成借书证号与登录账号）
CALL sp_register_reader('黄文杰', 1, '男', '13800138009', '计算机2301班',
                        '410103200601011234', '/photo/reader/new.jpg', 1,
                        @card, @uname, @msg);
SELECT @card AS 新借书证号, @uname AS 登录账号, @msg AS 系统提示;
SELECT card_no 借书证号, name 姓名, issue_date 发证日期, expire_date 有效期至, status 状态
FROM reader WHERE card_no = @card;
SELECT username 账号, pwd 初始密码, role 角色 FROM sys_user WHERE username = @uname;

-- ⑥ 读者管理：借书证挂失与补办
CALL sp_card_service(@card, 'LOSS', 1, @msg);
SELECT @msg AS 挂失提示;
SELECT card_no, status FROM reader WHERE card_no = @card;

-- ⑦ 采编管理：新书上架 / 移架 / 下架（并登记备查档案）
CALL sp_put_on_shelf('9787111678902', 'A-02-1', 2, 4, @msg);
SELECT @msg AS 上架提示;
CALL sp_shelf_move('CP-2024-000019', 'MOVE', 'C-02-1', 4, @msg);
SELECT @msg AS 移架提示;
SELECT m.move_type 变动类型, bc.hold_no 馆藏号, sf.shelf_code 原架位, st.shelf_code 新架位,
       m.move_date 时间, m.remark 备注
FROM shelf_movement m JOIN book_copy bc ON bc.copy_id = m.copy_id
LEFT JOIN shelf sf ON sf.shelf_id = m.from_shelf_id
LEFT JOIN shelf st ON st.shelf_id = m.to_shelf_id
ORDER BY m.move_id DESC LIMIT 5;

-- ⑧ 采编管理：新书预约（按预约规则校验，成功与否都提示）
CALL sp_reserve_book('BRW-2024-1-000003', '9787111678902', @msg);
SELECT @msg AS 预约提示;
CALL sp_reserve_book('BRW-2024-1-000003', '9787111678902', @msg);
SELECT @msg AS 再次预约提示;
CALL sp_reserve_book('BRW-2024-1-000003', '9787111678902', @msg);
SELECT @msg AS 第三次预约提示;
CALL sp_notify_arrival('9787111678902', @msg);
SELECT @msg AS 到馆通知提示;
SELECT r.card_no 借书证号, rd.name 姓名, bt.title 预约书目, res.status 状态,
       res.notify_date 通知日期, res.due_date 取书截止, res.remark 提示
FROM reservation res JOIN reader rd ON rd.reader_id = res.reader_id
JOIN reader r ON r.reader_id = res.reader_id
JOIN book_title bt ON bt.isbn = res.isbn
WHERE res.isbn = '9787111678902';

-- ⑨ 流通管理：还书时图书损坏处理（按规则赔偿并登记）
CALL sp_report_damage('CP-2024-000002', 'DAMAGE', '书页撕裂', 2, @msg);
SELECT @msg AS 损坏处理提示;
SELECT bc.hold_no 馆藏号, d.damage_type 类型, d.degree 程度, d.handling 处理,
       d.compensation 赔偿金额, d.record_date 日期
FROM damage_record d JOIN book_copy bc ON bc.copy_id = d.copy_id
ORDER BY d.damage_id DESC LIMIT 3;

-- ⑩ 用户管理：修改密码（需原密码）/ 管理员复位密码
CALL sp_change_password('reader0002', '123', 'abc@2026', @msg);
SELECT @msg AS 改密提示;
CALL sp_reset_password('reader0002', @msg);
SELECT @msg AS 复位提示;

-- ⑪ 最终状态核对
SELECT (SELECT COUNT(*) FROM reader) 读者数, (SELECT COUNT(*) FROM sys_user) 账号数,
       (SELECT COUNT(*) FROM book_copy) 馆藏册数, (SELECT COUNT(*) FROM borrow_record) 借阅记录数,
       (SELECT COUNT(*) FROM fine_record) 罚款记录数, (SELECT COUNT(*) FROM reservation) 预约数,
       (SELECT COUNT(*) FROM shelf_movement) 架位变动档案数;
