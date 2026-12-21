# -*- coding: utf-8 -*-
"""数据库恢复：用 mysql 客户端把 backup_db.py 生成的 .sql 备份导入 MySQL。

用法示例：
  python tools/restore_db.py backups/libdb_20261221_160000.sql --host 127.0.0.1 --port 3306 --user root --password 你的密码
  python tools/restore_db.py backups/libdb_20261221_160000.sql.gz --yes --password xxx

说明：
- 恢复是覆盖性操作：备份内含 CREATE DATABASE IF NOT EXISTS + DROP TABLE IF EXISTS + CREATE TABLE + 数据，
  会覆盖目标库中的同名对象。执行前请确认目标实例与备份来源一致，默认要求交互输入 YES 确认（--yes 可跳过）。
- 恢复后会自动统计目标库的表、视图、存储过程/函数、触发器数量，便于与备份时核对。
"""
import argparse
import gzip
import os
import re
import shutil
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CANDIDATES = [
    r"D:/MySQL/MySQL Server 8.0/bin/mysql.exe",
    r"C:/Program Files/MySQL/MySQL Server 8.0/bin/mysql.exe",
    "/usr/bin/mysql",
    "/usr/local/mysql/bin/mysql",
]


def find_tool(name, env_name):
    p = os.environ.get(env_name)
    if p and Path(p).is_file():
        return p
    p = shutil.which(name)
    if p:
        return p
    for c in CANDIDATES:
        if c.endswith(name + ".exe") or c.endswith("/" + name):
            if Path(c).is_file():
                return c
    return None


def dump_db_name(path):
    """从备份头部的 CREATE DATABASE 语句识别库名，识别不到则用 libdb。"""
    try:
        with path.open("r", encoding="utf-8", errors="ignore") as f:
            for _ in range(60):
                line = f.readline()
                if not line:
                    break
                m = re.search(r"CREATE DATABASE.*?`([^`]+)`", line)
                if m:
                    return m.group(1)
    except OSError:
        pass
    return "libdb"


def main():
    parser = argparse.ArgumentParser(description="从 .sql 备份恢复 libdb（mysql 客户端）")
    parser.add_argument("file", help="备份文件路径（.sql 或 .sql.gz）")
    parser.add_argument("--host", default=os.environ.get("LIBDB_HOST", "127.0.0.1"))
    parser.add_argument("--port", type=int, default=int(os.environ.get("LIBDB_PORT", "3306")))
    parser.add_argument("--user", default=os.environ.get("LIBDB_BACKUP_USER", "root"))
    parser.add_argument("--password", default=os.environ.get("LIBDB_BACKUP_PASSWORD", ""))
    parser.add_argument("--yes", action="store_true", help="跳过交互确认（脚本化调用时使用）")
    args = parser.parse_args()

    src = Path(args.file)
    if not src.is_file():
        print("备份文件不存在：%s" % src, file=sys.stderr)
        return 2
    mysql = find_tool("mysql", "MYSQL")
    if not mysql:
        print("未找到 mysql 客户端，请安装 MySQL 客户端或用环境变量 MYSQL 指定路径", file=sys.stderr)
        return 2

    is_gz = src.suffix.lower() == ".gz"
    read_path = src
    tmp = None
    if is_gz:
        tmp = tempfile.NamedTemporaryFile(prefix="libdb_restore_", suffix=".sql", delete=False)
        tmp.close()
        with gzip.open(src, "rb") as fin, open(tmp.name, "wb") as fout:
            shutil.copyfileobj(fin, fout)
        read_path = Path(tmp.name)
    dbname = dump_db_name(read_path)

    if not args.yes:
        print("即将把备份 %s 恢复到 %s:%d 的数据库 `%s`。" % (src.name, args.host, args.port, dbname))
        print("该操作会覆盖目标库中的同名表/视图/存储过程/触发器，且不可撤销。")
        answer = input("确认恢复请输入 YES：").strip()
        if answer != "YES":
            print("已取消恢复。")
            if tmp:
                Path(tmp.name).unlink(missing_ok=True)
            return 1

    env = dict(os.environ)
    env["MYSQL_PWD"] = args.password
    cmd = [mysql, "--host=" + args.host, "--port=%d" % args.port, "--user=" + args.user,
           "--default-character-set=utf8mb4"]
    with read_path.open("rb") as fin:
        proc = subprocess.run(cmd, stdin=fin, env=env, capture_output=True, encoding="utf-8", errors="replace")
    if tmp:
        Path(tmp.name).unlink(missing_ok=True)
    if proc.returncode != 0:
        print("恢复失败：" + (proc.stderr or proc.stdout or "").strip(), file=sys.stderr)
        return 1

    # 恢复后统计对象数量，便于核对
    sql = ("SELECT (SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='%s' AND table_type='BASE TABLE') AS tables_cnt,"
           " (SELECT COUNT(*) FROM information_schema.views WHERE table_schema='%s') AS views_cnt,"
           " (SELECT COUNT(*) FROM information_schema.routines WHERE routine_schema='%s') AS routines_cnt,"
           " (SELECT COUNT(*) FROM information_schema.triggers WHERE trigger_schema='%s') AS triggers_cnt;"
           ) % (dbname, dbname, dbname, dbname)
    chk = subprocess.run([mysql, "--host=" + args.host, "--port=%d" % args.port, "--user=" + args.user,
                          "--default-character-set=utf8mb4", "--batch", "--skip-column-names", "-e", sql],
                         env=env, capture_output=True, text=True, encoding="utf-8", errors="replace")
    print("恢复完成：%s → %s:%d `%s`" % (src.name, args.host, args.port, dbname))
    if chk.returncode == 0 and chk.stdout.strip():
        vals = chk.stdout.strip().split("\t")
        if len(vals) == 4:
            print("  对象统计：基本表 %s 个，视图 %s 个，存储过程/函数 %s 个，触发器 %s 个" % tuple(vals))
    print("  提示：若备份来自其他环境，恢复后可用应用账号登录验证；如需重新授权执行 db/06_privileges.sql 即可（幂等）。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
