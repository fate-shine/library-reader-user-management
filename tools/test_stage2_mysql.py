"""在独立临时 MySQL 实例中验证 library_db 阶段 2，不连接已有实例。"""
import argparse
from concurrent.futures import ThreadPoolExecutor
import os
from pathlib import Path
import shutil
import socket
import subprocess
import tempfile
import time

import pymysql


ROOT = Path(__file__).resolve().parents[1]
SQL = ROOT / "团队资料" / "图书管理系统数据库" / "SQL脚本"
FLAGS = getattr(subprocess, "CREATE_NO_WINDOW", 0)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--basedir", required=True, help="独立测试使用的 MySQL 安装目录")
    args = parser.parse_args()
    basedir = Path(args.basedir).resolve()
    mysqld = basedir / "bin" / "mysqld.exe"
    mysql = basedir / "bin" / "mysql.exe"
    admin = basedir / "bin" / "mysqladmin.exe"
    data = Path(tempfile.mkdtemp(prefix="library-stage2-"))
    proc = None
    port = None
    connected_to_owned_server = False
    try:
        common = [str(mysqld), "--no-defaults", f"--basedir={basedir}", f"--datadir={data}"]
        result = subprocess.run(common + ["--initialize-insecure", "--console"],
                                capture_output=True, creationflags=FLAGS)
        if result.returncode:
            raise RuntimeError(result.stderr.decode("utf-8", "replace"))
        with socket.socket() as s:
            s.bind(("127.0.0.1", 0))
            port = s.getsockname()[1]
        proc = subprocess.Popen(common + [f"--port={port}", "--bind-address=127.0.0.1",
                                         "--mysqlx=0", "--skip-log-bin", "--console"],
                                stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, creationflags=FLAGS)
        for _ in range(60):
            try:
                conn = pymysql.connect(host="127.0.0.1", port=port, user="root", connect_timeout=1, autocommit=True)
                with conn.cursor() as cur:
                    cur.execute("SELECT @@datadir, VERSION()")
                    actual, version = cur.fetchone()
                if Path(actual).resolve() != data.resolve():
                    conn.close()
                    raise RuntimeError("测试端口连接到了其他数据目录，停止测试")
                connected_to_owned_server = True
                break
            except pymysql.err.OperationalError:
                if proc.poll() is not None:
                    raise RuntimeError("临时 MySQL 启动失败")
                time.sleep(.5)
        else:
            raise RuntimeError("临时 MySQL 启动超时")
        print("isolated MySQL:", version)
        for name in ("01_schema.sql", "02_logic.sql", "03_demo_data.sql", "06_extra_books.sql",
                     "07_stage2_catalog.sql", "00_users_grants.sql", "08_backup_routine_grant.sql", "04_verify.sql"):
            if name == "07_stage2_catalog.sql":
                with conn.cursor() as cur:
                    cur.execute("USE library_db")
                    cur.execute("ALTER TABLE book_copy MODIFY status ENUM('ON_SHELF','BORROWED','RESERVED','PENDING_STORAGE','PENDING_SHELF','PENDING_REPAIR','REMOVED','LOST','DAMAGED') NOT NULL DEFAULT 'ON_SHELF'")
                    cur.execute("UPDATE book_copy SET status='DAMAGED' WHERE copy_id=3")
            result = subprocess.run([str(mysql), "--no-defaults", "-h127.0.0.1", f"-P{port}",
                                     "-uroot", "--default-character-set=utf8mb4"],
                                    input=(SQL / name).read_bytes(), capture_output=True, creationflags=FLAGS)
            if result.returncode:
                raise RuntimeError(f"{name}: {result.stderr.decode('utf-8', 'replace')}")
            print("imported", name)
        with conn.cursor() as cur:
            cur.execute("USE library_db")
            cur.execute("SELECT status FROM book_copy WHERE copy_id=3")
            assert cur.fetchone()[0] == "PENDING_REPAIR"
            cur.execute("SELECT copy_id,shelf_id,status FROM book_copy WHERE copy_id IN (5,12,42) ORDER BY copy_id")
            copies = cur.fetchall()
            assert [(r[0], r[1]) for r in copies] == [(5, 4), (12, 7), (42, None)], copies
            assert copies[2][2] == "REMOVED", copies
            cur.execute("SELECT fn_gen_hold_no(), fn_gen_hold_no()")
            first, second = cur.fetchone()
            assert int(second[-6:]) == int(first[-6:]) + 1
            cur.execute("SELECT YEAR(CURDATE())")
            if cur.fetchone()[0] == 2026:
                assert int(first[-6:]) > 100006
            cur.execute("UPDATE reader SET status='NORMAL',expire_date=DATE_ADD(CURDATE(),INTERVAL 1 YEAR) WHERE reader_id IN (1,5)")
            cur.execute("UPDATE fine_record SET paid=1 WHERE reader_id=5")
            cur.execute("UPDATE library_area SET is_hot=1 WHERE area_id=1")
            cur.execute("SELECT is_hot FROM book_copy WHERE copy_id=5")
            assert cur.fetchone()[0] == 1
            cur.execute("SELECT COUNT(*) FROM reservation WHERE isbn='9787111678902' AND status='WAITING'")
            waiting = cur.fetchone()[0]
            cur.execute("CALL sp_put_on_shelf('9787111678902','A-01-1',1,4,@msg)")
            cur.execute("SELECT COUNT(*) FROM reservation WHERE isbn='9787111678902' AND status='WAITING'")
            assert cur.fetchone()[0] == waiting - 1
            cur.execute("SELECT reserved_copy_id FROM reservation WHERE isbn='9787111678902' AND status='NOTIFIED' AND reserved_copy_id IS NOT NULL")
            copy_id = cur.fetchone()[0]
            cur.execute("SELECT status FROM book_copy WHERE copy_id=%s", (copy_id,))
            assert cur.fetchone()[0] == "RESERVED"
            cur.execute("SELECT is_hot FROM book_copy WHERE copy_id=%s", (copy_id,))
            assert cur.fetchone()[0] == 1
            cur.execute("SELECT hold_no FROM book_copy WHERE copy_id=%s", (copy_id,))
            hold_no = cur.fetchone()[0]
            try:
                cur.execute("CALL sp_borrow_book(%s,%s,4,@bid,@msg)", ("BRW-2024-1-000005", hold_no))
                raise AssertionError("非预约人竟能借出保留单册")
            except pymysql.err.OperationalError as exc:
                assert exc.args[0] == 1644 and "预约保留" in exc.args[1], exc
            cur.execute("SELECT status FROM book_copy WHERE copy_id=%s", (copy_id,))
            assert cur.fetchone()[0] == "RESERVED"
            cur.execute("UPDATE fine_record SET paid=1 WHERE reader_id=1")
            cur.execute("UPDATE borrow_rule SET max_books=100 WHERE cat_id=1 AND cls_code=(SELECT cls_code FROM book_title WHERE isbn='9787111678902')")
            cur.execute("CALL sp_borrow_book(%s,%s,4,@bid,@msg)", ("BRW-2024-1-000001", hold_no))
            cur.execute("SELECT status FROM book_copy WHERE copy_id=%s", (copy_id,))
            assert cur.fetchone()[0] == "BORROWED"
            cur.execute("SELECT status,reserved_copy_id FROM reservation WHERE reader_id=1 AND isbn='9787111678902' ORDER BY reserve_id DESC LIMIT 1")
            assert cur.fetchone() == ("PICKED", None)
            cur.execute("SELECT capacity FROM shelf WHERE shelf_code='A-01-1'")
            old_capacity = cur.fetchone()[0]
            cur.execute("UPDATE shelf SET capacity=(SELECT COUNT(*) FROM book_copy WHERE shelf_id=shelf.shelf_id AND status IN ('ON_SHELF','RESERVED')) WHERE shelf_code='A-01-1'")
            try:
                cur.execute("CALL sp_put_on_shelf('9787111678902','A-01-1',1,4,@msg)")
                raise AssertionError("容量已满仍上架成功")
            except pymysql.err.OperationalError as exc:
                assert exc.args[0] == 1644, exc
            cur.execute("UPDATE shelf SET capacity=%s WHERE shelf_code='A-01-1'", (old_capacity,))
            cur.execute("CALL sp_put_on_shelf('9787111678902','A-01-1',1,4,@msg)")
            cur.execute("SELECT reserved_copy_id FROM reservation WHERE reader_id=5 AND isbn='9787111678902' AND status='NOTIFIED'")
            expired_copy = cur.fetchone()[0]
            cur.execute("UPDATE reservation SET due_date=DATE_SUB(CURDATE(),INTERVAL 1 DAY) WHERE reserved_copy_id=%s", (expired_copy,))
            cur.execute("CALL sp_release_expired_reservations()")
            cur.execute("SELECT status FROM book_copy WHERE copy_id=%s", (expired_copy,))
            assert cur.fetchone()[0] == "ON_SHELF"
            cur.execute("SELECT status,reserved_copy_id FROM reservation WHERE reader_id=5 AND isbn='9787111678902'")
            assert cur.fetchone() == ("EXPIRED", None)
            cur.execute("SELECT hold_no FROM book_copy WHERE copy_id=3")
            repair_hold = cur.fetchone()[0]
            try:
                cur.execute("CALL sp_shelf_move(%s,'MOVE','A-01-2',4,@msg)", (repair_hold,))
                raise AssertionError("待修复馆藏被允许移架")
            except pymysql.err.OperationalError as exc:
                assert exc.args[0] == 1644, exc
            cur.execute("CALL sp_re_shelf_copy(%s,'A-01-1',4,@msg)", (repair_hold,))
            cur.execute("SELECT status FROM book_copy WHERE copy_id=3")
            assert cur.fetchone()[0] == "ON_SHELF"
            cur.execute("CALL sp_shelf_move(%s,'MOVE','A-01-2',4,@msg)", (repair_hold,))
            cur.execute("SELECT s.shelf_code FROM book_copy bc JOIN shelf s ON s.shelf_id=bc.shelf_id WHERE bc.copy_id=3")
            assert cur.fetchone()[0] == "A-01-2"
            cur.execute("CALL sp_take_stock_snapshot()")
            cur.execute("SELECT COUNT(*) FROM v_stock_trend")
            assert cur.fetchone()[0] > 0
            cur.execute("INSERT INTO sys_operation_log(module,action,op_time) VALUES('TEST','OLD','2020-01-01')")
            cur.execute("CALL sp_archive_operation_log(2020)")
            cur.execute("SELECT COUNT(*) FROM sys_operation_log_archive WHERE action='OLD'")
            assert cur.fetchone()[0] == 1
            try:
                cur.execute("CALL sp_archive_operation_log(YEAR(CURDATE()))")
                raise AssertionError("不足一年的日志被归档")
            except pymysql.err.OperationalError as exc:
                assert exc.args[0] == 1644, exc
            cur.execute("CALL sp_search_catalog('数据库',NULL,'TITLE',1,10)")
            assert len(cur.fetchall()) > 0
            cur.execute("CALL sp_save_book_title('TEST-SAVE','测试书目','测试作者','出版社',NULL,'TP3',10.00,4)")
            cur.execute("SELECT title FROM book_title WHERE isbn='TEST-SAVE'")
            assert cur.fetchone()[0] == "测试书目"
            cur.execute("SELECT COUNT(*) FROM sys_operation_log WHERE action='SAVE_TITLE' AND object_id='TEST-SAVE'")
            assert cur.fetchone()[0] == 1
            cur.execute("INSERT INTO book_category(cls_code,cls_name) VALUES ('TEST-C','test')")
            cur.execute("INSERT INTO book_title(isbn,title,cls_code) VALUES ('TEST-ISBN','test','TEST-C')")
            cur.execute("INSERT INTO book_copy(hold_no,isbn,status,entry_date) VALUES ('TEST-COPY','TEST-ISBN','ON_SHELF','2024-01-01')")
            test_copy = cur.lastrowid
            for date_value in ("2024-03-01", "2025-03-01", "2025-03-02"):
                cur.execute("INSERT INTO borrow_record(reader_id,copy_id,borrow_date,due_date,return_date,status) VALUES(1,%s,%s,%s,%s,'RETURNED')", (test_copy,date_value,date_value,date_value))
            cur.execute("SELECT lend_cnt,prev_month_cnt,last_year_cnt,mom_pct,yoy_pct FROM v_circulation_month WHERE ym='2025-03' AND cls_code='TEST-C'")
            assert tuple(cur.fetchone()) == (2, 0, 1, None, 100), "wrong natural-month comparison"
            cur.execute("SELECT lend_cnt FROM v_circulation_month WHERE ym='2025-02' AND cls_code='TEST-C'")
            assert cur.fetchone()[0] == 0
            cur.execute("ALTER USER 'lib_read'@'localhost' IDENTIFIED BY 'TemporaryTestPassword123!' ACCOUNT UNLOCK")
            cur.execute("ALTER USER 'lib_admin'@'localhost' IDENTIFIED BY '' ACCOUNT UNLOCK")
            cur.execute("ALTER USER 'lib_app'@'localhost' IDENTIFIED BY 'TemporaryTestPassword123!' ACCOUNT UNLOCK")
            print("PASS: history, reservations, shelving, capacity, snapshot, archive, search, missing months")
        readonly = pymysql.connect(host="127.0.0.1", port=port, user="lib_read", password="TemporaryTestPassword123!", database="library_db", autocommit=True)
        try:
            with readonly.cursor() as cur:
                cur.execute("SELECT COUNT(*) FROM v_stock_trend")
                assert cur.fetchone()[0] > 0
                try:
                    cur.execute("SELECT * FROM sys_user")
                    raise AssertionError("只读账号意外获得用户表权限")
                except pymysql.err.OperationalError as exc:
                    assert exc.args[0] == 1142, exc
        finally:
            readonly.close()
        print("PASS: read-only account can query report view but not sys_user")
        app_user = pymysql.connect(host="127.0.0.1", port=port, user="lib_app", password="TemporaryTestPassword123!", database="library_db", autocommit=True)
        try:
            with app_user.cursor() as cur:
                cur.execute("CALL sp_search_catalog('数据库',NULL,'TITLE',1,10)")
                assert len(cur.fetchall()) > 0
                try:
                    cur.execute("UPDATE book_copy SET status='LOST' WHERE copy_id=3")
                    raise AssertionError("应用账号获得馆藏表直接写权限")
                except pymysql.err.OperationalError as exc:
                    assert exc.args[0] == 1142, exc
        finally:
            app_user.close()
        print("PASS: app account executes search but cannot directly modify copies")
        def generate(_):
            other = pymysql.connect(host="127.0.0.1", port=port, user="root", database="library_db", autocommit=True)
            try:
                with other.cursor() as cur:
                    cur.execute("SELECT fn_gen_hold_no()")
                    return cur.fetchone()[0]
            finally:
                other.close()
        with ThreadPoolExecutor(max_workers=5) as pool:
            numbers = list(pool.map(generate, range(20)))
        assert len(set(numbers)) == 20, numbers
        print("PASS: 20 concurrent annual number allocations are unique")
        test_env = os.environ.copy()
        test_env["MYSQL_TEST_LOGIN_FILE"] = str(data / "test-login.cnf")
        test_env["PATH"] = str(basedir / "bin") + os.pathsep + test_env["PATH"]
        editor = basedir / "bin" / "mysql_config_editor.exe"
        for login, user in (("stage2-test", "root"), ("stage2-backup", "lib_admin")):
            result = subprocess.run([str(editor), "set", f"--login-path={login}", "--host=127.0.0.1",
                                     f"--port={port}", f"--user={user}"], env=test_env, capture_output=True, creationflags=FLAGS)
            if result.returncode:
                raise RuntimeError("test login path: " + result.stderr.decode("utf-8", "replace"))
        backup_bat, restore_bat = data / "backup.bat", data / "restore.bat"
        shutil.copyfile(SQL / "backup_library_db.bat", backup_bat)
        shutil.copyfile(SQL / "restore_library_db.bat", restore_bat)
        dump = data / "backup.sql"
        with conn.cursor() as cur:
            cur.execute("SELECT COUNT(*) FROM book_title")
            title_count = cur.fetchone()[0]
        result = subprocess.run(["cmd.exe", "/d", "/c", str(backup_bat), str(dump), "stage2-backup"],
                                env=test_env, capture_output=True, creationflags=FLAGS)
        if result.returncode:
            raise RuntimeError("backup: " + (result.stdout + result.stderr).decode("utf-8", "replace"))
        with conn.cursor() as cur:
            cur.execute("INSERT INTO book_category(cls_code,cls_name) VALUES ('TEST-TEMP','test')")
        result = subprocess.run(["cmd.exe", "/d", "/c", str(restore_bat), str(dump), "stage2-test"],
                                input=b"RESTORE\r\n", env=test_env, capture_output=True, creationflags=FLAGS)
        if result.returncode:
            raise RuntimeError("restore: " + (result.stdout + result.stderr).decode("utf-8", "replace"))
        conn.select_db("library_db")
        with conn.cursor() as cur:
            cur.execute("SELECT COUNT(*) FROM book_category WHERE cls_code='TEST-TEMP'")
            assert cur.fetchone()[0] == 0
            cur.execute("SELECT COUNT(*) FROM book_title")
            assert cur.fetchone()[0] == title_count
            cur.execute("SELECT COUNT(*) FROM information_schema.routines WHERE routine_schema='library_db' AND routine_name='sp_search_catalog'")
            assert cur.fetchone()[0] == 1
        print("PASS: batch backup and confirmed restore preserve data and routines")
        conn.close()
    finally:
        if connected_to_owned_server:
            subprocess.run([str(admin), "--no-defaults", "-h127.0.0.1", f"-P{port}", "-uroot", "shutdown"],
                           capture_output=True, creationflags=FLAGS, timeout=30)
        if proc is not None and proc.poll() is None:
            proc.terminate()
            proc.wait(timeout=30)
        temp_root = Path(tempfile.gettempdir()).resolve()
        if data.resolve().parent != temp_root or not data.name.startswith("library-stage2-"):
            raise RuntimeError(f"拒绝删除非测试目录: {data}")
        for attempt in range(30):
            try:
                shutil.rmtree(data)
                break
            except PermissionError:
                if attempt == 29:
                    raise
                time.sleep(.5)


if __name__ == "__main__":
    main()
