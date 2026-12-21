-- 在创建 library_db 并执行 07_stage2_catalog.sql 后由 DBA 执行。
-- 新账号默认锁定、不内置密码；DBA 单独设置强密码并解锁。
-- IF NOT EXISTS 不修改同名账号原有权限，已有账号需 DBA 先审计 SHOW GRANTS。
CREATE USER IF NOT EXISTS 'lib_admin'@'localhost' ACCOUNT LOCK;
CREATE USER IF NOT EXISTS 'lib_app'@'localhost' ACCOUNT LOCK;
CREATE USER IF NOT EXISTS 'lib_read'@'localhost' ACCOUNT LOCK;

GRANT ALL PRIVILEGES ON library_db.* TO 'lib_admin'@'localhost';
GRANT SELECT ON library_db.v_book_search TO 'lib_app'@'localhost';
GRANT SELECT ON library_db.v_book_stock TO 'lib_app'@'localhost';
GRANT SELECT ON library_db.v_circulation_month TO 'lib_app'@'localhost';
GRANT SELECT ON library_db.v_stock_trend TO 'lib_app'@'localhost';
GRANT EXECUTE ON PROCEDURE library_db.sp_save_book_title TO 'lib_app'@'localhost';
GRANT EXECUTE ON PROCEDURE library_db.sp_put_on_shelf TO 'lib_app'@'localhost';
GRANT EXECUTE ON PROCEDURE library_db.sp_shelf_move TO 'lib_app'@'localhost';
GRANT EXECUTE ON PROCEDURE library_db.sp_re_shelf_copy TO 'lib_app'@'localhost';
GRANT EXECUTE ON PROCEDURE library_db.sp_search_catalog TO 'lib_app'@'localhost';
GRANT EXECUTE ON PROCEDURE library_db.sp_borrow_book TO 'lib_app'@'localhost';
GRANT EXECUTE ON PROCEDURE library_db.sp_take_stock_snapshot TO 'lib_app'@'localhost';
GRANT SELECT ON library_db.v_book_search TO 'lib_read'@'localhost';
GRANT SELECT ON library_db.v_book_stock TO 'lib_read'@'localhost';
GRANT SELECT ON library_db.v_circulation_month TO 'lib_read'@'localhost';
GRANT SELECT ON library_db.v_stock_trend TO 'lib_read'@'localhost';
