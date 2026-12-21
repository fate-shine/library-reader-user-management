"""按自然月计算流通次数及同比、环比。"""
from datetime import date
import re


def parse_month(value):
    if not re.fullmatch(r"\d{4}-\d{2}", value or ""):
        raise ValueError("月份格式应为 YYYY-MM")
    try:
        return date(int(value[:4]), int(value[5:]), 1)
    except ValueError as exc:
        raise ValueError("月份无效") from exc


def shift_month(month, amount):
    index = month.year * 12 + month.month - 1 + amount
    year, zero_month = divmod(index, 12)
    return date(year, zero_month + 1, 1)


def monthly_trend(counts, start, end):
    first, last = parse_month(start), parse_month(end)
    months = (last.year - first.year) * 12 + last.month - first.month + 1
    if not 1 <= months <= 36:
        raise ValueError("开始月份不能晚于结束月份，范围最多 36 个月")

    def count(month):
        return counts.get(month.strftime("%Y-%m"), 0)

    def change(current, baseline):
        return round((current - baseline) * 100 / baseline, 2) if baseline else None

    rows = []
    for offset in range(months):
        month = shift_month(first, offset)
        current, previous, last_year = count(month), count(shift_month(month, -1)), count(shift_month(month, -12))
        rows.append({"month": month.strftime("%Y-%m"), "count": current,
                     "previous": previous, "last_year": last_year,
                     "mom": change(current, previous), "yoy": change(current, last_year)})
    return rows
