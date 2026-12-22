# -*- coding: utf-8 -*-
"""阶段 5 并发测试：多线程同时抢借同一馆藏单册（王圣川：流通管理·借阅）

验证目标
--------
`sp_borrow_book` 把「资格校验 + 状态校验 + 写入」全部放在同一事务内，
并用 `SELECT ... FOR UPDATE` 锁住目标 `book_copy` 行。本脚本用
`threading.Barrier` 让 N 个读者线程在同一时刻调用该过程抢借同一
馆藏条码，断言：

1. 恰好 1 个线程借书成功（返回 borrow_id 与应还日期提示）；
2. 其余线程收到明确的失败提示（如「该书已被借出」），不会出现脏数据；
3. 数据库侧：`borrow_record` 只有 1 条该条码的「借出」记录，
   `book_copy.status = 'BORROWED'` 且 `shelf_id IS NULL`。

用法
----
先按 `01 → 02 → 03 → 04 → 05 → 06 → 08 → 09 → 10` 初始化 `libdb`，然后在仓库根目录执行：

    python tools/test_borrow_concurrency.py
    python tools/test_borrow_concurrency.py --threads 8
    python tools/test_borrow_concurrency.py --barcode CP-2026-000001 --threads 4
    LIBDB_PORT=3307 python tools/test_borrow_concurrency.py

说明：脚本默认在结束时**自动恢复现场**（删掉本次测试产生的借阅记录、
把单册还原为在架与原有架位）；操作日志由数据库触发器保护不可删除，
会保留在 `sys_operation_log` 中。加 `--keep` 可保留借出结果供人工查看。
连接配置复用 `app/config.py`（可用 LIBDB_HOST/LIBDB_PORT/LIBDB_USER/
LIBDB_PASSWORD/LIBDB_NAME 环境变量覆盖）。
"""
import argparse
import os
import sys
import threading
from pathlib import Path

import pymysql

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "app"))
from config import DB_CONFIG  # noqa: E402


def connect():
    cfg = dict(DB_CONFIG)
    cfg["cursorclass"] = pymysql.cursors.DictCursor
    cfg["autocommit"] = True
    return pymysql.connect(**cfg)


def pick_copy(conn, barcode=None):
    cur = conn.cursor()
    sql = ("SELECT copy_id, barcode, isbn, status, shelf_id FROM book_copy "
           "WHERE status='ON_SHELF' AND {cond} ORDER BY copy_id LIMIT 1")
    if barcode:
        cur.execute(sql.format(cond="barcode=%s"), (barcode,))
    else:
        cur.execute(sql.format(cond="1=1"))
    row = cur.fetchone()
    cur.close()
    if not row:
        raise SystemExit("未找到可借的在架单册（status='ON_SHELF'），请先检查初始数据%s"
                         % ("：%s" % barcode if barcode else ""))
    return row


def pick_operator(conn):
    cur = conn.cursor()
    cur.execute("SELECT user_id FROM sys_user WHERE status='正常' ORDER BY user_id LIMIT 1")
    row = cur.fetchone()
    cur.close()
    if not row:
        raise SystemExit("sys_user 中没有可用操作员")
    return row["user_id"]


def pick_readers(conn, isbn, barcode, limit):
    """挑选 limit 个满足前置条件（证件有效、无超期、无欠款、未达上限、分类允许）的读者。"""
    cur = conn.cursor()
    cur.execute("SELECT category_code FROM book_title WHERE isbn=%s", (isbn,))
    cat = cur.fetchone()
    if not cat:
        raise SystemExit("书目 %s 不存在" % isbn)
    cur.execute(
        """SELECT v.reader_id, v.reader_name
             FROM v_reader_borrow_check v
            WHERE v.card_valid = 1
              AND v.overdue_cnt = 0
              AND v.unpaid_cnt = 0
              AND v.holding_cnt < v.max_borrow
              AND EXISTS (SELECT 1 FROM reader_type_category rtc
                           WHERE rtc.type_id = v.type_id AND rtc.category_code = LEFT(%s, 1))
              AND NOT EXISTS (SELECT 1 FROM borrow_record br
                               WHERE br.reader_id = v.reader_id AND br.barcode = %s)
            ORDER BY v.reader_id LIMIT %s""",
        (cat["category_code"], barcode, limit),
    )
    rows = cur.fetchall()
    cur.close()
    if len(rows) < limit:
        raise SystemExit("满足借阅条件的读者不足：需要 %d 人，仅找到 %d 人（%s）"
                         % (limit, len(rows), ",".join(r["reader_id"] for r in rows)))
    return rows


def worker(idx, reader_id, barcode, operator, barrier, results):
    conn = None
    try:
        conn = connect()
        cur = conn.cursor()
        barrier.wait(timeout=20)  # 所有线程对齐后同时发出 CALL，制造真实锁竞争
        cur.execute("CALL sp_borrow_book(%s, %s, %s, @bid, @msg)",
                    (reader_id, barcode, operator))
        while cur.nextset():
            pass
        cur.execute("SELECT @bid AS bid, @msg AS msg")
        row = cur.fetchone() or {}
        results[idx] = {"reader_id": reader_id, "ok": True,
                        "borrow_id": row.get("bid"), "msg": row.get("msg")}
        cur.close()
    except pymysql.MySQLError as e:
        msg = e.args[1] if len(e.args) > 1 else str(e)
        results[idx] = {"reader_id": reader_id, "ok": False, "borrow_id": None, "msg": msg}
    except Exception as e:  # noqa: BLE001 - 测试脚本需收集任意异常
        results[idx] = {"reader_id": reader_id, "ok": False, "borrow_id": None,
                        "msg": "异常: %r" % (e,)}
    finally:
        if conn is not None:
            conn.close()
        if idx not in results:
            results[idx] = {"reader_id": reader_id, "ok": False, "borrow_id": None,
                            "msg": "线程超时/未执行"}


def main():
    ap = argparse.ArgumentParser(description="多线程抢借同一馆藏单册并发测试")
    ap.add_argument("--barcode", default="", help="指定在架馆藏条码；默认取第一本在架单册")
    ap.add_argument("--threads", type=int, default=6, help="并发抢借线程数（默认 6）")
    ap.add_argument("--keep", action="store_true", help="保留借出结果，不自动恢复现场")
    args = ap.parse_args()

    if args.threads < 2:
        ap.error("--threads 至少为 2")

    conn = connect()
    copy = pick_copy(conn, args.barcode.strip() or None)
    operator = pick_operator(conn)
    readers = pick_readers(conn, copy["isbn"], copy["barcode"], args.threads)
    cur = conn.cursor()
    cur.execute("SELECT COUNT(*) AS c FROM borrow_record WHERE barcode=%s AND status IN ('借出','逾期')",
                (copy["barcode"],))
    active_before = cur.fetchone()["c"]
    print("目标馆藏: %s（copy_id=%s，status=%s，shelf_id=%s，既有在借=%s）"
          % (copy["barcode"], copy["copy_id"], copy["status"], copy["shelf_id"], active_before))
    print("参与读者(%d 人): %s" % (len(readers), ", ".join(
        "%s %s" % (r["reader_id"], r["reader_name"]) for r in readers)))
    print("经办操作员 user_id=%s；等待所有线程就绪后同时 CALL sp_borrow_book ...\n" % operator)

    barrier = threading.Barrier(len(readers))
    results = {}
    threads = []
    for i, r in enumerate(readers):
        t = threading.Thread(target=worker, args=(i, r["reader_id"], copy["barcode"],
                                                  operator, barrier, results),
                             name="borrow-%s" % r["reader_id"])
        threads.append(t)
        t.start()
    for t in threads:
        t.join(timeout=40)

    # ---------- 结果逐条打印 ----------
    print("%-4s %-12s %-8s %-10s %s" % ("序号", "读者编号", "结果", "借阅号", "数据库返回信息"))
    print("-" * 100)
    ok_ids = []
    for i in sorted(results):
        r = results[i]
        flag = "成功" if r["ok"] else "失败"
        if r["ok"] and r["borrow_id"]:
            ok_ids.append(r["borrow_id"])
        print("%-4d %-12s %-8s %-10s %s"
              % (i + 1, r["reader_id"], flag, r["borrow_id"] or "-", r["msg"]))

    # ---------- 断言 ----------
    fails = []
    ok_results = [r for r in results.values() if r["ok"]]
    if len(ok_results) != 1:
        fails.append("期望恰好 1 个线程借书成功，实际成功 %d 个" % len(ok_results))
    if len(results) != len(readers):
        fails.append("存在未完成结果的线程：期望 %d，实际 %d" % (len(readers), len(results)))

    cur.execute("SELECT COUNT(*) AS c FROM borrow_record WHERE barcode=%s AND status IN ('借出','逾期')",
                (copy["barcode"],))
    active_after = cur.fetchone()["c"]
    cur.execute("SELECT status, shelf_id FROM book_copy WHERE copy_id=%s", (copy["copy_id"],))
    copy_after = cur.fetchone()
    if active_after != active_before + 1:
        fails.append("borrow_record 有效借出记录数异常：期望 %d，实际 %d"
                     % (active_before + 1, active_after))
    if copy_after["status"] != "BORROWED":
        fails.append("book_copy 状态异常：期望 BORROWED，实际 %s" % copy_after["status"])
    if copy_after["shelf_id"] is not None:
        fails.append("book_copy.shelf_id 应清空，实际 %s" % copy_after["shelf_id"])
    if ok_ids:
        cur.execute("SELECT COUNT(*) AS c FROM borrow_record WHERE borrow_id=%s",
                    (ok_ids[0],))
        if cur.fetchone()["c"] != 1:
            fails.append("成功线程返回的 borrow_id=%s 在 borrow_record 中不存在" % ok_ids[0])

    print("-" * 100)
    print("数据库核对：借阅记录有效条数 %d → %d；book_copy.status=%s，shelf_id=%s"
          % (active_before, active_after, copy_after["status"], copy_after["shelf_id"]))

    # ---------- 恢复现场 ----------
    if not args.keep:
        try:
            for bid in ok_ids:
                cur.execute("DELETE FROM borrow_record WHERE borrow_id=%s", (bid,))
            cur.execute("UPDATE book_copy SET status='ON_SHELF', shelf_id=%s WHERE copy_id=%s",
                        (copy["shelf_id"], copy["copy_id"]))
            print("已恢复现场：删除本次借阅记录 %s，单册 %s 还原为 ON_SHELF(架位 %s)"
                  % (ok_ids, copy["barcode"], copy["shelf_id"]))
        except pymysql.MySQLError as e:
            fails.append("恢复现场失败，请手工检查：%s" % (e,))
    else:
        print("--keep 已指定：保留本次借出结果（馆藏 %s 处于 BORROWED）" % copy["barcode"])

    cur.close()
    conn.close()

    print()
    if fails:
        print("测试结论：FAIL")
        for f in fails:
            print("  [FAIL] " + f)
        return 1
    print("测试结论：PASS —— %d 个并发请求中仅 1 人借书成功，其余被正确拦截，数据一致"
          % len(readers))
    return 0


if __name__ == "__main__":
    sys.exit(main())
