-- =============================================================
-- 图书管理系统 · 第一部分：读者管理与用户管理
-- 03 外模式（子模式视图）设计
-- 作用：按"用户/读者/馆员"不同视角裁剪与屏蔽敏感字段（如密码摘要），
--       并封装多表连接与聚合统计，作为应用程序的访问接口。
-- =============================================================
USE libdb;

-- -------------------------------------------------------------
-- V1 读者完整信息视图（子模式①：读者管理界面使用，屏蔽密码）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_detail AS
SELECT r.reader_id,
       r.reader_name,
       r.gender,
       r.dept,
       r.major,
       r.class_name,
       r.campus_no,
       r.type_id,
       rt.type_name,
       r.phone,
       r.email,
       r.register_date,
       r.status                      AS reader_status,
       r.user_id,
       u.login_name,
       u.status                      AS account_status,
       c.card_no,
       c.status                      AS card_status,
       c.issue_date,
       c.expire_date
FROM reader r
JOIN reader_type rt ON rt.type_id = r.type_id
LEFT JOIN sys_user u ON u.user_id = r.user_id
LEFT JOIN library_card c ON c.reader_id = r.reader_id AND c.status <> '注销';

-- -------------------------------------------------------------
-- V2 用户—角色—权限视图（子模式②：登录鉴权与权限管理）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_user_role_perm AS
SELECT u.user_id,
       u.login_name,
       u.real_name,
       u.status      AS user_status,
       ro.role_id,
       ro.role_name,
       p.perm_id,
       p.perm_code,
       p.perm_name,
       p.module
FROM sys_user u
LEFT JOIN sys_user_role ur ON ur.user_id = u.user_id
LEFT JOIN sys_role ro ON ro.role_id = ur.role_id
LEFT JOIN sys_role_permission rp ON rp.role_id = ro.role_id
LEFT JOIN sys_permission p ON p.perm_id = rp.perm_id;

-- -------------------------------------------------------------
-- V3 用户详情视图（含角色聚合，供用户管理列表）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_user_detail AS
SELECT u.user_id,
       u.login_name,
       u.real_name,
       u.identity_type,
       u.phone,
       u.email,
       u.status,
       u.campus_uid,
       u.last_login_at,
       u.created_at,
       IFNULL(GROUP_CONCAT(DISTINCT ro.role_name ORDER BY ro.role_id SEPARATOR '、'), '') AS role_names,
       COUNT(DISTINCT ur.role_id) AS role_count
FROM sys_user u
LEFT JOIN sys_user_role ur ON ur.user_id = u.user_id
LEFT JOIN sys_role ro ON ro.role_id = ur.role_id
GROUP BY u.user_id, u.login_name, u.real_name, u.identity_type, u.phone, u.email,
         u.status, u.campus_uid, u.last_login_at, u.created_at;

-- -------------------------------------------------------------
-- V4 角色详情视图（角色名称、描述、关联用户数、权限数）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_role_detail AS
SELECT ro.role_id,
       ro.role_code,
       ro.role_name,
       ro.description,
       ro.is_builtin,
       ro.status,
       (SELECT COUNT(*) FROM sys_user_role ur WHERE ur.role_id = ro.role_id)        AS user_count,
       (SELECT COUNT(*) FROM sys_role_permission rp WHERE rp.role_id = ro.role_id)  AS perm_count
FROM sys_role ro;

-- -------------------------------------------------------------
-- V5 读者借阅权限视图（子模式③：读者类型 + 借阅参数 + 当前可借余量）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_borrow_right AS
SELECT r.reader_id,
       r.reader_name,
       r.campus_no,
       r.status                              AS reader_status,
       rt.type_id,
       rt.type_name,
       rt.max_borrow,
       rt.max_days,
       rt.max_renew,
       rt.renew_days,
       rt.max_reserve,
       rt.reserve_keep_days,
       (SELECT GROUP_CONCAT(rtc.category_code ORDER BY rtc.category_code SEPARATOR ',')
          FROM reader_type_category rtc WHERE rtc.type_id = rt.type_id) AS allowed_categories,
       (SELECT COUNT(*) FROM borrow_record b
         WHERE b.reader_id = r.reader_id AND b.status IN ('借出','逾期')) AS current_borrowed,
       rt.max_borrow - (SELECT COUNT(*) FROM borrow_record b
         WHERE b.reader_id = r.reader_id AND b.status IN ('借出','逾期')) AS remain_borrow
FROM reader r
JOIN reader_type rt ON rt.type_id = r.type_id;

-- -------------------------------------------------------------
-- V6 借书证状态视图（子模式④：借书证管理界面）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_card_status AS
SELECT c.card_no,
       c.reader_id,
       r.reader_name,
       r.campus_no,
       c.user_id,
       u.login_name,
       c.status,
       c.issue_date,
       c.expire_date,
       c.prev_card_no,
       c.issue_clerk,
       c.remark
FROM library_card c
JOIN reader r ON r.reader_id = c.reader_id
JOIN sys_user u ON u.user_id = c.user_id;

-- -------------------------------------------------------------
-- V7 借书证变更日志视图
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_card_event_log AS
SELECT e.event_id,
       e.card_no,
       c.reader_id,
       r.reader_name,
       e.event_type,
       e.before_status,
       e.after_status,
       e.operator,
       e.event_time,
       e.reason
FROM card_event e
JOIN library_card c ON c.card_no = e.card_no
JOIN reader r ON r.reader_id = c.reader_id;

-- -------------------------------------------------------------
-- V8 读者标签视图（子模式⑤：画像与标签界面）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_tag_list AS
SELECT r.reader_id,
       r.reader_name,
       r.dept,
       r.campus_no,
       COUNT(t.tag_id) AS tag_count,
       IFNULL(GROUP_CONCAT(CONCAT(t.tag_name, '(', t.tag_category, ')')
                            ORDER BY t.tag_id SEPARATOR '、'), '') AS tag_list
FROM reader r
LEFT JOIN reader_tag rtg ON rtg.reader_id = r.reader_id
LEFT JOIN tag t ON t.tag_id = rtg.tag_id AND t.status = 1
GROUP BY r.reader_id, r.reader_name, r.dept, r.campus_no;

-- -------------------------------------------------------------
-- V9 读者画像视图（子模式⑥：读者本人/馆员查看画像）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_profile_view AS
SELECT r.reader_id,
       r.reader_name,
       r.dept,
       rt.type_name,
       p.borrow_total,
       p.year_borrow,
       p.prefer_category,
       p.avg_days,
       p.late_count,
       p.profile_text,
       p.updated_at
FROM reader r
JOIN reader_type rt ON rt.type_id = r.type_id
LEFT JOIN reader_profile p ON p.reader_id = r.reader_id;

-- -------------------------------------------------------------
-- V10 读者欠账视图（借书证补办前置校验：未还册数 + 未缴罚款）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_outstanding AS
SELECT r.reader_id,
       r.reader_name,
       r.campus_no,
       (SELECT COUNT(*) FROM borrow_record b
         WHERE b.reader_id = r.reader_id AND b.status IN ('借出','逾期')) AS unreturned_count,
       (SELECT COUNT(*) FROM fine f
         WHERE f.reader_id = r.reader_id AND f.status = '未缴') AS unpaid_count,
       (SELECT IFNULL(SUM(f.amount - f.paid_amount), 0) FROM fine f
         WHERE f.reader_id = r.reader_id AND f.status = '未缴') AS unpaid_amount
FROM reader r;

-- -------------------------------------------------------------
-- V11 读者类型规则明细视图（类型 + 可借大类名称 + 处罚规则）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_type_rule AS
SELECT rt.type_id,
       rt.type_name,
       rt.max_borrow,
       rt.max_days,
       rt.max_renew,
       rt.renew_days,
       rt.max_reserve,
       rt.reserve_keep_days,
       rt.status,
       rt.remark,
       IFNULL((SELECT GROUP_CONCAT(CONCAT(c.category_code, ' ', c.category_name) ORDER BY c.category_code SEPARATOR '；')
                 FROM reader_type_category rtc
                 JOIN book_category c ON c.category_code = rtc.category_code
                WHERE rtc.type_id = rt.type_id), '') AS allowed_category_text,
       IFNULL((SELECT GROUP_CONCAT(CONCAT(pr.violation, '：', pr.calc_mode, pr.rate, '元') ORDER BY pr.violation SEPARATOR '；')
                 FROM penalty_rule pr WHERE pr.type_id = rt.type_id AND pr.status = 1), '') AS penalty_text
FROM reader_type rt;

-- -------------------------------------------------------------
-- V12 处罚规则明细视图
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_penalty_detail AS
SELECT pr.rule_id,
       pr.type_id,
       rt.type_name,
       pr.violation,
       pr.calc_mode,
       pr.rate,
       pr.min_amount,
       pr.max_amount,
       pr.effective_date,
       pr.status,
       pr.remark
FROM penalty_rule pr
JOIN reader_type rt ON rt.type_id = pr.type_id;
