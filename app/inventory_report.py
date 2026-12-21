# -*- coding: utf-8 -*-
"""馆藏统计与流通率计算（纯函数，不依赖数据库，便于单元测试）。

口径说明：
- 流通率(%) = 当月借出册次 ÷ 当月库存快照中的在架可流通册数 × 100；
  分母来自 inventory_snapshot（scope='ALL'）的 available_copies，没有快照的月份记“无基数”；
- 环比 / 同比为流通率的相对增长率(%)，基期为 0 或缺失时返回 None（页面显示“无基数”）。
"""
from circulation_report import parse_month, shift_month


def normalize_isbn(raw):
    """去除连接符、空格并转大写（与数据库 fn_normalize_isbn 口径一致）。"""
    if raw is None:
        return ""
    return raw.strip().upper().replace("-", "").replace(" ", "").replace("　", "").replace("—", "")


def isbn13_valid(isbn):
    """校验 13 位 ISBN 校验位（与数据库 fn_isbn13_valid 口径一致）。"""
    if not isbn or len(isbn) != 13 or not isbn.isdigit():
        return False
    total = sum(int(d) * (1 if i % 2 == 0 else 3) for i, d in enumerate(isbn[:12]))
    return (10 - total % 10) % 10 == int(isbn[12])


def stock_rate_rows(borrow_counts, snapshots, start, end):
    """按自然月计算借出册次、可流通馆藏（快照）、流通率及环比/同比。

    borrow_counts: {'YYYY-MM': 当月借出册次}
    snapshots:     {'YYYY-MM': 当月快照的在架可流通册数（ALL）}
    """
    first, last = parse_month(start), parse_month(end)
    months = (last.year - first.year) * 12 + last.month - first.month + 1
    if not 1 <= months <= 36:
        raise ValueError("开始月份不能晚于结束月份，范围最多 36 个月")

    def borrows(month):
        return borrow_counts.get(month.strftime("%Y-%m"), 0)

    def rate(month):
        stock = snapshots.get(month.strftime("%Y-%m"))
        if not stock:
            return None
        return round(borrows(month) * 100.0 / stock, 2)

    def growth(current, base):
        if current is None or base in (None, 0):
            return None
        return round((current - base) * 100.0 / base, 2)

    rows = []
    for offset in range(months):
        month = shift_month(first, offset)
        cur = rate(month)
        prev = rate(shift_month(month, -1))
        last_year = rate(shift_month(month, -12))
        rows.append({
            "month": month.strftime("%Y-%m"),
            "borrows": borrows(month),
            "stock": snapshots.get(month.strftime("%Y-%m")),
            "rate": cur,
            "prev_rate": prev,
            "last_year_rate": last_year,
            "mom": growth(cur, prev),
            "yoy": growth(cur, last_year),
        })
    return rows


def build_category_tree(rows):
    """把扁平分类行整理为带 depth 的先序列表（按分类号排序，父在前、子在后）。"""
    by_code = {r["category_code"]: dict(r, depth=0) for r in rows}
    children, roots = {}, []
    for code, row in by_code.items():
        parent = row.get("parent_code")
        if parent and parent in by_code:
            children.setdefault(parent, []).append(code)
        else:
            roots.append(code)
    out = []

    def walk(code, depth):
        row = by_code[code]
        row["depth"] = depth
        out.append(row)
        for child in sorted(children.get(code, [])):
            walk(child, depth + 1)

    for root in sorted(roots):
        walk(root, 0)
    return out


def descendants(rows, code):
    """返回某分类及其全部下级分类号（用于书目/检索按分类筛选）。"""
    children = {}
    for r in rows:
        children.setdefault(r.get("parent_code"), []).append(r["category_code"])
    out, stack, seen = [], [code], set()
    while stack:
        cur = stack.pop()
        if cur in seen:
            continue
        seen.add(cur)
        out.append(cur)
        stack.extend(children.get(cur, []))
    return out


def with_share(rows, total_key="total_copies"):
    """补充占比字段 share（百分比，保留 2 位；合计为 0 时为 None）。"""
    total = sum((r.get(total_key) or 0) for r in rows)
    out = []
    for r in rows:
        item = dict(r)
        item["share"] = round((r.get(total_key) or 0) * 100.0 / total, 2) if total else None
        out.append(item)
    return out
