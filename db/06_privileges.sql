-- =============================================================
-- 图书管理系统 · 第一部分：读者管理与用户管理
-- 06 安全控制：数据库角色、账号与访问权限（最小授权原则）
-- 注：MySQL 的 GRANT 一次只能授权一个表对象，因此逐条书写。
-- =============================================================
USE libdb;

-- 清理旧定义，保证脚本可重复执行
DROP USER IF EXISTS 'libapp'@'127.0.0.1', 'reader_admin'@'localhost', 'clerk01'@'localhost',
                      'reader01'@'localhost', 'auditor'@'localhost';
DROP ROLE IF EXISTS 'r_reader_admin', 'r_reader_clerk', 'r_reader_self';

-- -------------------------------------------------------------
-- 1. 数据库角色（按岗位抽象权限）
-- -------------------------------------------------------------
CREATE ROLE 'r_reader_admin', 'r_reader_clerk', 'r_reader_self';

-- 1.1 读者管理员：读者管理模块全部权限 + 用户查询/角色分配
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.reader               TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.reader_type          TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.reader_type_category TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.penalty_rule         TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.library_card         TO 'r_reader_admin';
GRANT SELECT, INSERT                 ON libdb.card_event           TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.tag                  TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.reader_tag           TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE         ON libdb.reader_profile       TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE         ON libdb.sys_user             TO 'r_reader_admin';
GRANT SELECT, INSERT, DELETE         ON libdb.sys_user_role        TO 'r_reader_admin';
GRANT SELECT ON libdb.borrow_record  TO 'r_reader_admin';
GRANT SELECT ON libdb.fine           TO 'r_reader_admin';
GRANT SELECT ON libdb.book_category  TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_detail      TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_borrow_right TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_tag_list    TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_profile_view TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_outstanding TO 'r_reader_admin';
GRANT SELECT ON libdb.v_card_status        TO 'r_reader_admin';
GRANT SELECT ON libdb.v_card_event_log     TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_type_rule   TO 'r_reader_admin';
GRANT SELECT ON libdb.v_penalty_detail     TO 'r_reader_admin';
GRANT SELECT ON libdb.v_user_role_perm     TO 'r_reader_admin';
GRANT SELECT ON libdb.v_user_detail        TO 'r_reader_admin';
GRANT SELECT ON libdb.v_role_detail        TO 'r_reader_admin';
GRANT EXECUTE ON libdb.* TO 'r_reader_admin';

-- 1.2 流通馆员（窗口）：可查读者、办挂失/解挂/补办，不能删改读者档案和用户账号
GRANT SELECT (user_id, login_name, real_name, status) ON libdb.sys_user TO 'r_reader_clerk';
GRANT SELECT ON libdb.reader               TO 'r_reader_clerk';
GRANT SELECT ON libdb.reader_type          TO 'r_reader_clerk';
GRANT SELECT ON libdb.reader_type_category TO 'r_reader_clerk';
GRANT SELECT ON libdb.penalty_rule         TO 'r_reader_clerk';
GRANT SELECT ON libdb.library_card         TO 'r_reader_clerk';
GRANT UPDATE (status, remark) ON libdb.library_card TO 'r_reader_clerk';
GRANT SELECT, INSERT ON libdb.card_event   TO 'r_reader_clerk';
GRANT SELECT ON libdb.tag                  TO 'r_reader_clerk';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.reader_tag TO 'r_reader_clerk';
GRANT SELECT ON libdb.borrow_record        TO 'r_reader_clerk';
GRANT SELECT ON libdb.fine                 TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_reader_detail       TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_reader_borrow_right TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_reader_tag_list     TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_reader_profile_view TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_reader_outstanding  TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_card_status         TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_card_event_log      TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_reader_type_rule    TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_report_card_lost TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_unreport_card    TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_reissue_card     TO 'r_reader_clerk';

-- 1.3 读者（本人）：只能读视图，看不到密码摘要与其他读者的内部字段
GRANT SELECT ON libdb.v_reader_detail       TO 'r_reader_self';
GRANT SELECT ON libdb.v_reader_borrow_right TO 'r_reader_self';
GRANT SELECT ON libdb.v_reader_tag_list     TO 'r_reader_self';
GRANT SELECT ON libdb.v_reader_profile_view TO 'r_reader_self';
GRANT SELECT ON libdb.v_reader_type_rule    TO 'r_reader_self';
GRANT SELECT ON libdb.v_card_status         TO 'r_reader_self';

-- -------------------------------------------------------------
-- 2. 登录账号
-- -------------------------------------------------------------
-- 2.1 应用账号（Flask 程序使用）
CREATE USER 'libapp'@'127.0.0.1' IDENTIFIED BY 'Lib@2026';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.* TO 'libapp'@'127.0.0.1';
GRANT EXECUTE ON libdb.* TO 'libapp'@'127.0.0.1';

-- 2.2 读者管理员
CREATE USER 'reader_admin'@'localhost' IDENTIFIED BY 'Reader@2026';
GRANT 'r_reader_admin' TO 'reader_admin'@'localhost';
SET DEFAULT ROLE ALL TO 'reader_admin'@'localhost';

-- 2.3 流通馆员
CREATE USER 'clerk01'@'localhost' IDENTIFIED BY 'Clerk@2026';
GRANT 'r_reader_clerk' TO 'clerk01'@'localhost';
SET DEFAULT ROLE ALL TO 'clerk01'@'localhost';

-- 2.4 读者本人
CREATE USER 'reader01'@'localhost' IDENTIFIED BY 'Self@2026';
GRANT 'r_reader_self' TO 'reader01'@'localhost';
SET DEFAULT ROLE ALL TO 'reader01'@'localhost';

-- 2.5 审计/报表账号（只读视图）
CREATE USER 'auditor'@'localhost' IDENTIFIED BY 'Audit@2026';
GRANT SELECT ON libdb.v_reader_detail       TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_reader_borrow_right TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_reader_tag_list     TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_reader_profile_view TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_reader_type_rule    TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_user_detail         TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_role_detail         TO 'auditor'@'localhost';

FLUSH PRIVILEGES;
