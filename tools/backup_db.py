# -*- coding: utf-8 -*-
"""数据库逻辑备份：调用 mysqldump 导出 libdb 的结构、数据、视图、触发器、存储过程/函数与事件。

用法示例：
  python tools/backup_db.py --host 127.0.0.1 --port 3306 --user root --password 你的密码
  python tools/backup_db.py --gzip                       # 额外生成 .gz 压缩包
  LIBDB_BACKUP_PASSWORD=xxx python tools/backup_db.py    # 也可用环境变量避免命令里出现密码

说明：
- 默认备份到仓库下 backups/libdb_YYYYmmdd_HHMMSS.sql；backups/ 已加入 .gitignore，不随仓库提交。
- 备份文件使用 --databases 形式，含 CREATE DATABASE IF NOT EXISTS `libdb` 与 USE `libdb`，可直接用 restore_db.py 恢复。
- 建议在与业务低峰期执行（--single-transaction 对 InnoDB 表做一致性快照，不锁表）。
"""
import argparse
import gzip
import os
import shutil
import subprocess
import sys
import time
from datetime import datetime
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
CANDIDATES = [
    r"D:/MySQL/MySQL Server 8.0/bin/mysqldump.exe",
    r"C:/Program Files/MySQL/MySQL Server 8.0/bin/mysqldump.exe",
    "/usr/bin/mysqldump",
    "/usr/local/mysql/bin/mysqldump",
]


def find_tool(name, env_name):
    """定位 mysql / mysqldump 客户端：环境变量 → PATH → 常见安装路径。"""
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


def main():
    parser = argparse.ArgumentParser(description="备份 libdb（mysqldump）")
    parser.add_argument("--host", default=os.environ.get("LIBDB_HOST", "127.0.0.1"))
    parser.add_argument("--port", type=int, default=int(os.environ.get("LIBDB_PORT", "3306")))
    parser.add_argument("--user", default=os.environ.get("LIBDB_BACKUP_USER", "root"))
    parser.add_argument("--password", default=os.environ.get("LIBDB_BACKUP_PASSWORD", ""))
    parser.add_argument("--database", default=os.environ.get("LIBDB_NAME", "libdb"))
    parser.add_argument("--out-dir", default=str(ROOT / "backups"))
    parser.add_argument("--gzip", action="store_true", help="备份后再生成 .gz 压缩包")
    args = parser.parse_args()

    mysqldump = find_tool("mysqldump", "MYSQLDUMP")
    if not mysqldump:
        print("未找到 mysqldump，请安装 MySQL 客户端或用环境变量 MYSQLDUMP 指定路径", file=sys.stderr)
        return 2

    out_dir = Path(args.out_dir)
    out_dir.mkdir(parents=True, exist_ok=True)
    stamp = datetime.now().strftime("%Y%m%d_%H%M%S")
    out = out_dir / ("%s_%s.sql" % (args.database, stamp))

    cmd = [
        mysqldump,
        "--host=" + args.host, "--port=%d" % args.port, "--user=" + args.user,
        "--default-character-set=utf8mb4", "--single-transaction", "--quick",
        "--routines", "--triggers", "--events", "--hex-blob",
        "--set-gtid-purged=OFF", "--column-statistics=0",
        "--databases", args.database,
        "--result-file=" + str(out),
    ]
    env = dict(os.environ)
    env["MYSQL_PWD"] = args.password
    t0 = time.time()
    proc = subprocess.run(cmd, env=env, capture_output=True, text=True, encoding="utf-8", errors="replace")
    if proc.returncode != 0:
        msg = (proc.stderr or proc.stdout or "").strip()
        # 老版本 mysqldump 不支持 --column-statistics，去掉后重试一次
        if "--column-statistics" in msg or "unknown variable" in msg.lower():
            cmd.remove("--column-statistics=0")
            proc = subprocess.run(cmd, env=env, capture_output=True, text=True, encoding="utf-8", errors="replace")
        if proc.returncode != 0:
            print("备份失败：" + (proc.stderr or proc.stdout or "").strip(), file=sys.stderr)
            if out.exists():
                out.unlink()
            return 1
    if not out.exists() or out.stat().st_size == 0:
        print("备份失败：未生成有效备份文件", file=sys.stderr)
        return 1

    size = out.stat().st_size
    print("备份完成：%s" % out)
    print("  数据库：%s@%s:%d    大小：%.1f KB    耗时：%.1fs" % (args.database, args.host, args.port, size / 1024.0, time.time() - t0))
    print("  包含：表结构 + 数据 + 视图 + 触发器 + 存储过程/函数 + 事件（--routines --triggers --events）")
    if args.gzip:
        gz = out.with_suffix(out.suffix + ".gz")
        with out.open("rb") as src, gzip.open(gz, "wb") as dst:
            shutil.copyfileobj(src, dst)
        print("  压缩包：%s（%.1f KB）" % (gz, gz.stat().st_size / 1024.0))
    print("恢复命令：python tools/restore_db.py %s --user root --password <密码>" % out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
