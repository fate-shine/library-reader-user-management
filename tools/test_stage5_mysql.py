"""在临时隔离 MySQL 中验证 Flask 编目、权限、升级与借还流程。"""
import argparse
import os
from pathlib import Path
import shutil
import socket
import subprocess
import sys
import tempfile
import time

import pymysql

ROOT = Path(__file__).resolve().parents[1]
FLAGS = getattr(subprocess, "CREATE_NO_WINDOW", 0)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--basedir", required=True)
    base = Path(parser.parse_args().basedir).resolve()
    data = Path(tempfile.mkdtemp(prefix="library-stage5-"))
    server = None
    conn = None
    owned = False
    port = None
    try:
        common = [str(base / "bin/mysqld.exe"), "--no-defaults", f"--basedir={base}", f"--datadir={data}"]
        result = subprocess.run(common + ["--initialize-insecure", "--console"], capture_output=True, creationflags=FLAGS)
        if result.returncode:
            raise RuntimeError(result.stderr.decode("utf-8", "replace"))
        with socket.socket() as sock:
            sock.bind(("127.0.0.1", 0))
            port = sock.getsockname()[1]
        server = subprocess.Popen(common + [f"--port={port}", "--bind-address=127.0.0.1", "--mysqlx=0", "--skip-log-bin"],
                                  stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, creationflags=FLAGS)
        for _ in range(60):
            try:
                conn = pymysql.connect(host="127.0.0.1", port=port, user="root", autocommit=True, connect_timeout=1)
                with conn.cursor() as cur:
                    cur.execute("SELECT @@datadir, VERSION()")
                    actual, version = cur.fetchone()
                if Path(actual).resolve() != data.resolve():
                    raise RuntimeError("连接的数据目录与隔离测试目录不同")
                owned = True
                break
            except pymysql.err.OperationalError:
                if server.poll() is not None:
                    raise RuntimeError("隔离 MySQL 未能启动")
                time.sleep(.5)
        else:
            raise RuntimeError("隔离 MySQL 启动超时")
        print("isolated MySQL:", version)
        from merge_sql import build, upgrade
        mysql = [str(base / "bin/mysql.exe"), "--no-defaults", "-h127.0.0.1", f"-P{port}",
                 "-uroot", "--default-character-set=utf8mb4"]
        full = (ROOT / "db/all_in_one.sql").read_text(encoding="utf-8")
        assert full == build(), "请运行 python tools/merge_sql.py 同步总脚本"
        for script in (full, upgrade()):
            result = subprocess.run(mysql, input=script.encode("utf-8"), capture_output=True, creationflags=FLAGS)
            if result.returncode:
                raise RuntimeError(result.stderr.decode("utf-8", "replace"))
        with conn.cursor() as cur:
            cur.execute("""SELECT COUNT(*) FROM mysql.procs_priv WHERE Db='libdb' AND User='r_reader_clerk'
                           AND Routine_name IN ('sp_report_card_lost','sp_unreport_card','sp_reissue_card')""")
            assert cur.fetchone()[0] == 3, "升级不得丢失原借书证过程授权"
        print("imported db/all_in_one.sql and verified repeat upgrade")
        sys.path.insert(0, str(ROOT / "app"))
        import app as webapp
        webapp.DB_CONFIG.update(host="127.0.0.1", port=port, database="libdb")
        webapp.app.config.update(TESTING=True)
        client = webapp.app.test_client()
        with client.session_transaction() as session:
            session["uid"] = 1
        page = client.get("/catalog/search?sort=title&page=2")
        assert page.status_code == 200 and "第 2 页" in page.get_data(as_text=True)
        lookup = client.get("/catalog/isbn-lookup?isbn=978-7-04-000110-5")
        assert lookup.status_code == 200 and lookup.get_json()["isbn"] == "9787040001105"
        with conn.cursor() as cur:
            cur.execute("USE libdb")
            cur.execute("SELECT status FROM book_copy WHERE barcode='CP-2026-000009'")
            assert cur.fetchone()[0] == "PENDING_REPAIR"
            cur.execute("CREATE TRIGGER stage5_log_failure BEFORE INSERT ON sys_operation_log FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='test failure'")
            response = client.post("/catalog/copies/CP-2026-000009/repair-complete")
            assert response.status_code == 302
            cur.execute("SELECT status FROM book_copy WHERE barcode='CP-2026-000009'")
            assert cur.fetchone()[0] == "PENDING_REPAIR", "日志失败时状态必须回滚"
            cur.execute("DROP TRIGGER stage5_log_failure")
            client.post("/catalog/copies/CP-2026-000009/repair-complete")
            cur.execute("SELECT status FROM book_copy WHERE barcode='CP-2026-000009'")
            assert cur.fetchone()[0] == "PENDING_SHELF"
            cur.execute("SELECT COUNT(*) FROM sys_operation_log WHERE action='编目.确认修复' AND object_key='CP-2026-000009'")
            assert cur.fetchone()[0] == 1
            cur.execute("SELECT shelf_code FROM v_shelf_usage WHERE remaining>0 ORDER BY shelf_code LIMIT 1")
            shelf = cur.fetchone()[0]
            client.post("/catalog/copies/CP-2026-000009/put-on", data={"shelf_code": shelf})
            cur.execute("SELECT status FROM book_copy WHERE barcode='CP-2026-000009'")
            assert cur.fetchone()[0] == "ON_SHELF"
            cur.execute("SELECT barcode FROM book_copy WHERE status='BORROWED' LIMIT 1")
            borrowed = cur.fetchone()[0]
            try:
                cur.callproc("sp_move_copy", (borrowed, shelf, 1, None))
                raise AssertionError("借出单册不能移架")
            except pymysql.err.OperationalError as exc:
                assert exc.args[0] == 1644, exc
            cur.execute("SELECT shelf_id,shelf_code,occupied FROM v_shelf_usage WHERE occupied>0 ORDER BY shelf_id LIMIT 1")
            shelf_id, full_shelf, occupied = cur.fetchone()
            cur.execute("UPDATE shelf SET capacity=%s WHERE shelf_id=%s", (occupied, shelf_id))
            cur.execute("SELECT barcode FROM book_copy WHERE status='PENDING_SHELF' LIMIT 1")
            pending = cur.fetchone()[0]
            try:
                cur.callproc("sp_put_on_shelf", (pending, full_shelf, 1, None))
                raise AssertionError("满架时不能继续上架")
            except pymysql.err.OperationalError as exc:
                assert exc.args[0] == 1644, exc
            cur.execute("SELECT status,shelf_id FROM book_copy WHERE barcode=%s", (pending,))
            assert cur.fetchone() == ("PENDING_SHELF", None)
        with client.session_transaction() as session:
            session["uid"] = 5
        assert client.post("/catalog/copies/CP-2026-000009/repair-complete").status_code == 403
        assert client.get("/catalog/search").status_code == 200
        from circulation_checks import check_circulation
        check_circulation(webapp, conn)
        with conn.cursor() as cur:
            cur.execute("UPDATE sys_role SET status=0 WHERE role_code='reader'")
        assert client.get("/catalog/search").status_code == 403
        print("PASS: real search, ISBN lookup, permissions, disabled role, repair rollback, re-shelf, borrowed move, full shelf")
    finally:
        if conn is not None:
            conn.close()
        if owned:
            subprocess.run([str(base / "bin/mysqladmin.exe"), "--no-defaults", "-h127.0.0.1", f"-P{port}", "-uroot", "shutdown"],
                           capture_output=True, timeout=30, creationflags=FLAGS)
        if server is not None and server.poll() is None:
            server.terminate()
            server.wait(timeout=30)
        if data.resolve().parent != Path(tempfile.gettempdir()).resolve() or not data.name.startswith("library-stage5-"):
            raise RuntimeError(f"拒绝清理非测试目录: {data}")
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
