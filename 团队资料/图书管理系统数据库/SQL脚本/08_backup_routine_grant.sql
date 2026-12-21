-- 可选：MySQL 8.0.20 及以上，由 DBA 执行，允许 lib_admin 备份其他定义者创建的过程和函数。
-- SHOW_ROUTINE 是全局权限，可查看所有库的例程定义；共享服务器上请评估此范围。
-- 较早 MySQL 8.0 不支持此权限，使用受控 DBA 登录路径执行备份。
GRANT SHOW_ROUTINE ON *.* TO 'lib_admin'@'localhost';
