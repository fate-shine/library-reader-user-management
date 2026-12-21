-- =====================================================================
-- 图书管理系统 数据库设计  —— 04 功能验证（按题目五大模块逐条验证）
-- =====================================================================
USE library_db;
SET NAMES utf8mb4;

-- 【模块5 用户管理】账号与角色
SELECT username 账号, pwd 初始密码, role 角色, real_name 姓名,
       IF(status=1,'启用','停用') 状态 FROM sys_user ORDER BY user_id;

-- 【模块1 读者管理】读者与借书证（编号规则 BRW-<年份>-<类别>-<六位顺序号>）
SELECT card_no 借书证号, name 姓名, c.cat_name 读者类别, school_class 班级,
       status 证状态, issue_date 发证日期, expire_date 有效期至,
       IF(expire_date >= CURDATE(), '有效', '已过期') 是否有效
FROM reader r JOIN reader_category c ON c.cat_id = r.cat_id
ORDER BY card_no;

-- 【模块1】借阅/预约/罚款规则（读者类别 × 图书分类）
SELECT c.cat_name 读者类别, r.cls_code 分类号, r.max_books 可借册数, r.borrow_days 可借天数,
       r.max_reserve 可预约册数, r.reserve_keep_days 预约保留天数,
       r.fine_per_day 日罚金, r.fine_price_ratio 单价比例, r.damage_ratio 损坏赔偿比例,
       r.loss_ratio 丢失赔偿比例, r.stop_days_on_loss 丢失停借天数
FROM borrow_rule r JOIN reader_category c ON c.cat_id = r.cat_id
ORDER BY r.cat_id, r.cls_code;

-- 【模块2 采编管理】馆藏图书检索（分类、书名、作者、架位）
SELECT isbn, title 书名, author 作者, publisher 出版社, cls_name 分类, price 单价,
       hold_no 馆藏号, copy_status 状态, shelf_code 架位, area_name 阅览室
FROM v_book_search ORDER BY cls_code, title, hold_no;

-- 【模块2】馆藏量统计（按书目）
SELECT isbn, title 书名, cls_name 分类, total_copies 馆藏册数,
       on_shelf_copies 在架, borrowed_copies 借出, unavailable_copies 不可用
FROM v_book_stock ORDER BY total_copies DESC, title;

-- 【模块2】新书预约
SELECT r.card_no 借书证号, rd.name 姓名, bt.title 预约书目, res.apply_date 申请日期,
       res.status 状态, res.notify_date 通知日期, res.due_date 取书截止, res.remark 提示
FROM reservation res
JOIN reader rd ON rd.reader_id = res.reader_id
JOIN reader r  ON r.reader_id = res.reader_id
JOIN book_title bt ON bt.isbn = res.isbn
ORDER BY res.reserve_id;

-- 【模块2】书架变动备查档案
SELECT bc.hold_no 馆藏号, m.move_type 变动类型,
       sf.shelf_code 原架位, st.shelf_code 新架位, m.move_date 变动时间, u.real_name 经办人, m.remark 备注
FROM shelf_movement m
JOIN book_copy bc ON bc.copy_id = m.copy_id
LEFT JOIN shelf sf ON sf.shelf_id = m.from_shelf_id
LEFT JOIN shelf st ON st.shelf_id = m.to_shelf_id
LEFT JOIN sys_user u ON u.user_id = m.operator
ORDER BY m.move_date DESC LIMIT 20;

-- 【模块3 流通管理】借阅明细（含超期天数、应缴/已缴罚款）
SELECT card_no 借书证号, reader_name 读者, title 书名, hold_no 馆藏号,
       borrow_date 借书日期, due_date 应还日期, return_date 实还日期, status 状态,
       overdue_days 超期天数, fine_due 应缴罚款, fine_paid 已缴, fine_unpaid 待缴
FROM v_borrow_detail ORDER BY borrow_date DESC LIMIT 30;

-- 【模块3】当前在借与超期未还
SELECT status 状态, COUNT(*) 条数 FROM borrow_record GROUP BY status;

-- 【模块3】图书损坏/丢失记录（含每本书上次损坏记录）
SELECT bc.hold_no 馆藏号, bt.title 书名, d.damage_type 类型, d.degree 程度,
       d.handling 处理, d.compensation 赔偿金额, d.record_date 日期, u.real_name 经办人
FROM damage_record d
JOIN book_copy bc ON bc.copy_id = d.copy_id
JOIN book_title bt ON bt.isbn = bc.isbn
LEFT JOIN sys_user u ON u.user_id = d.operator
ORDER BY d.record_date DESC;

-- 【模块4 查询统计】催还书通知单（存储过程）
CALL sp_overdue_notice();

-- 【模块4】罚款统计（按月 × 经办管理员 × 罚款类型）
SELECT * FROM v_fine_month_stat ORDER BY stat_month DESC, librarian, fine_type;

-- 【模块4】流通统计：指定日期范围流通率与分类流通率
CALL sp_circulation_report('2026-01-01', '2026-10-31');

-- 【模块4】流通趋势（月度，含环比同比）
SELECT * FROM v_circulation_month WHERE ym >= '2025-10' ORDER BY ym DESC, cls_code;

-- 【模块4】馆藏统计（图表/表格展示）
SELECT cls_code 分类号, cls_name 分类名称, title_qty 书种数, stock_qty 馆藏册数, on_shelf_qty 在架册数
FROM v_cls_stock_stat ORDER BY stock_qty DESC;

-- 【模块4】读者借阅统计（按读者/类别/班级）
SELECT * FROM v_reader_borrow_stat ORDER BY borrow_times DESC;

-- 【模块4 数据挖掘】读者 × 分类借阅偏好
SELECT * FROM v_reader_preference ORDER BY reader_id, borrow_cnt DESC;

-- 【模块4 数据挖掘】相似读者聚类 + 个性化新书推荐
CALL sp_recommend_books('BRW-2025-1-000001');
