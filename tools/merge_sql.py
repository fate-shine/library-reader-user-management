# -*- coding: utf-8 -*-
"""把 db/ 下的分步脚本合并为一份可一次执行的总脚本 db/all_in_one.sql。

合并顺序（与初始化顺序一致）：
  01_schema → 02_seed → 03_views → 04_triggers → 05_procedures → 06_privileges → 08_cataloging
（07_test.sql 是验收测试脚本，不并入总脚本。）

用法：
  python tools/merge_sql.py                 # 生成 db/all_in_one.sql
  python tools/merge_sql.py --out 其他路径.sql
  python tools/merge_sql.py --check         # 只检查分脚本是否齐全，不写文件
"""
import argparse
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DB_DIR = ROOT / "db"
FILES = [
    ("01_schema.sql", "数据库与基本表（物理结构设计）"),
    ("02_seed.sql", "初始数据（角色/权限/读者/借书证/规则/标签/样例借阅）"),
    ("03_views.sql", "视图"),
    ("04_triggers.sql", "触发器"),
    ("05_procedures.sql", "存储过程与函数"),
    ("06_privileges.sql", "安全控制：数据库角色、账号与访问权限"),
    ("08_cataloging.sql", "编目与馆藏管理（分类/书目/馆藏单册/架位/预约/库存快照/操作日志）"),
    ("09_recommend.sql", "借阅排行与读者聚类推荐（视图）"),
    ("10_repair_completion.sql", "馆藏修复完成与待上架交接"),
    ("10_borrow.sql", "流通管理：预约与借阅（借阅办理/续借/预约核销与超时释放/借阅查询统计）"),
]
HEADER = """-- =============================================================
-- 图书管理系统 · 数据库总脚本（由 tools/merge_sql.py 自动合并，请勿手工修改）
-- DBMS: MySQL 8.0    字符集: utf8mb4    引擎: InnoDB
-- 组成：{parts}
-- 用法：mysql -uroot -p --default-character-set=utf8mb4 < db/all_in_one.sql
-- 说明：01_schema.sql 含 DROP DATABASE IF EXISTS libdb，重复执行会清空并重建数据库；
--       07_test.sql 为验收测试脚本，不并入本总脚本。
-- =============================================================

SET NAMES utf8mb4;
"""


def build():
    missing = [name for name, _ in FILES if not (DB_DIR / name).is_file()]
    if missing:
        raise SystemExit("缺少分脚本：" + ", ".join(missing))
    chunks = [HEADER.format(parts="、".join(name for name, _ in FILES) + "（07_test.sql 除外）")]
    for name, desc in FILES:
        text = (DB_DIR / name).read_text(encoding="utf-8").strip("\n")
        chunks.append("\n-- =============================================================\n"
                      "-- >>>>> 文件：%s —— %s\n"
                      "-- =============================================================\n\n%s\n" % (name, desc, text))
    return "\n".join(chunks).rstrip("\n") + "\n"


def main():
    parser = argparse.ArgumentParser(description="合并 db 分脚本为总脚本")
    parser.add_argument("--out", default=str(DB_DIR / "all_in_one.sql"), help="输出文件（默认 db/all_in_one.sql）")
    parser.add_argument("--check", action="store_true", help="只检查分脚本是否齐全")
    args = parser.parse_args()
    if args.check:
        missing = [name for name, _ in FILES if not (DB_DIR / name).is_file()]
        print("分脚本齐全" if not missing else "缺少：" + ", ".join(missing))
        return 0 if not missing else 1
    out = Path(args.out)
    text = build()
    out.write_text(text, encoding="utf-8", newline="\n")
    print("已生成 %s（%d 个分脚本，%.1f KB）" % (out, len(FILES), out.stat().st_size / 1024.0))
    return 0


if __name__ == "__main__":
    sys.exit(main())
