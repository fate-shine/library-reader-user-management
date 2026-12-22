# -*- coding: utf-8 -*-
"""编目 · 馆藏模块测试（不依赖数据库）：
- inventory_report 纯函数：ISBN 规范化/校验、分类树、分类后代、占比、月度流通率与环比同比；
- Flask 路由：馆藏统计报表页、馆藏检索页、操作日志页、权限拦截（用替身替换 q/one）。
"""
import sys
import unittest
from unittest.mock import patch
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))

from inventory_report import (build_category_tree, descendants, isbn13_valid,
                              normalize_isbn, stock_rate_rows, with_share)
import app as webapp


class InventoryReportTest(unittest.TestCase):
    def test_normalize_isbn(self):
        self.assertEqual(normalize_isbn(" 978-7-04-000110-5 "), "9787040001105")
        self.assertEqual(normalize_isbn("978 7 04 000110 5"), "9787040001105")
        self.assertEqual(normalize_isbn("978—7—04—000110—5"), "9787040001105")
        self.assertEqual(normalize_isbn(None), "")

    def test_isbn13_valid(self):
        self.assertTrue(isbn13_valid("9787040001105"))
        self.assertTrue(isbn13_valid("9787506001915"))
        self.assertFalse(isbn13_valid("9787040001106"))   # 校验位错误
        self.assertFalse(isbn13_valid("978704000110"))    # 12 位
        self.assertFalse(isbn13_valid("978704000110X"))   # 非数字
        self.assertFalse(isbn13_valid(""))

    def test_stock_rate_rows(self):
        borrows = {"2025-03": 2, "2025-12": 4, "2026-01": 6, "2026-03": 5}
        snaps = {"2025-03": 50, "2025-12": 50, "2026-01": 100, "2026-02": 0, "2026-03": 100}
        rows = stock_rate_rows(borrows, snaps, "2026-01", "2026-03")
        self.assertEqual([r["month"] for r in rows], ["2026-01", "2026-02", "2026-03"])
        # 2026-01：6 / 100 = 6.00%；上月取区间外的 2025-12：4 / 50 = 8.00%；上年同月无快照
        r0 = rows[0]
        self.assertEqual((r0["borrows"], r0["stock"], r0["rate"], r0["prev_rate"]), (6, 100, 6.0, 8.0))
        self.assertEqual(r0["mom"], -25.0)
        self.assertIsNone(r0["last_year_rate"])
        self.assertIsNone(r0["yoy"])
        # 2026-02：快照为 0 视为无基数
        r1 = rows[1]
        self.assertEqual((r1["borrows"], r1["stock"], r1["rate"], r1["prev_rate"]), (0, 0, None, 6.0))
        self.assertIsNone(r1["mom"])
        # 2026-03：5 / 100 = 5.00%，上年同月 2 / 50 = 4.00% → 同比 +25%
        r2 = rows[2]
        self.assertEqual((r2["rate"], r2["prev_rate"], r2["last_year_rate"]), (5.0, None, 4.0))
        self.assertIsNone(r2["mom"])
        self.assertEqual(r2["yoy"], 25.0)

    def test_stock_rate_range_validation(self):
        for start, end in [("2026-13", "2026-13"), ("2026-3", "2026-04"),
                           ("2026-05", "2026-04"), ("2020-01", "2026-01")]:
            with self.subTest(start=start, end=end), self.assertRaises(ValueError):
                stock_rate_rows({}, {}, start, end)

    def test_build_category_tree_and_descendants(self):
        rows = [
            {"category_code": "I", "category_name": "文学", "parent_code": None},
            {"category_code": "T", "category_name": "工业技术", "parent_code": None},
            {"category_code": "TP", "category_name": "自动化技术、计算机技术", "parent_code": "T"},
            {"category_code": "TP3", "category_name": "计算技术、计算机技术", "parent_code": "TP"},
            {"category_code": "O1", "category_name": "数学", "parent_code": "O"},  # 上级缺失按根处理
        ]
        tree = build_category_tree(rows)
        self.assertEqual([c["category_code"] for c in tree], ["I", "O1", "T", "TP", "TP3"])
        self.assertEqual([c["depth"] for c in tree], [0, 0, 0, 1, 2])
        self.assertEqual(set(descendants(rows, "T")), {"T", "TP", "TP3"})
        self.assertEqual(descendants(rows, "I"), ["I"])

    def test_with_share(self):
        rows = with_share([{"total_copies": 30}, {"total_copies": 10}])
        self.assertEqual([r["share"] for r in rows], [75.0, 25.0])
        zero = with_share([{"total_copies": 0}])
        self.assertIsNone(zero[0]["share"])
        # 不修改入参
        self.assertNotIn("share", {"total_copies": 30})


USER = {"user_id": 1, "status": "正常", "real_name": "系统管理员", "login_name": "admin"}


class CatalogPageTest(unittest.TestCase):
    def setUp(self):
        webapp.app.config.update(TESTING=True)
        self.client = webapp.app.test_client()
        with self.client.session_transaction() as session:
            session["uid"] = 1

    def make_query(self, perms, catalog_books=None, copies=None, oplogs=None, extra=None):
        def query(sql, args=None):
            if "FROM sys_user_role ur JOIN sys_role r" in sql:
                return []
            if "JOIN sys_role_permission" in sql:
                return [{"perm_code": p} for p in perms]
            if extra and extra(sql, args) is not None:
                return extra(sql, args)
            if "FROM v_top_category_stock" in sql:
                return [
                    {"top_code": "I", "top_name": "文学", "title_cnt": 1, "total_copies": 30,
                     "on_shelf": 20, "borrowed": 8, "reserved": 1, "other_copies": 1},
                    {"top_code": "T", "top_name": "工业技术", "title_cnt": 1, "total_copies": 10,
                     "on_shelf": 6, "borrowed": 4, "reserved": 0, "other_copies": 0},
                ]
            if "COUNT(DISTINCT b.isbn)" in sql:
                return [{"title_cnt": 2, "total_copies": 40, "on_shelf": 26, "borrowed": 12,
                         "reserved": 1, "other_copies": 1}]
            if "FROM v_category_stock" in sql:
                return [
                    {"category_code": "I", "category_name": "文学", "parent_code": None, "cls_level": 1,
                     "title_cnt": 1, "total_copies": 30, "on_shelf": 20, "borrowed": 8, "reserved": 1, "other_copies": 1},
                    {"category_code": "T", "category_name": "工业技术", "parent_code": None, "cls_level": 1,
                     "title_cnt": 1, "total_copies": 10, "on_shelf": 6, "borrowed": 4, "reserved": 0, "other_copies": 0},
                ]
            if "FROM borrow_record WHERE borrow_date" in sql:
                return [{"ym": "2025-03", "cnt": 2}, {"ym": "2025-12", "cnt": 4},
                        {"ym": "2026-01", "cnt": 6}, {"ym": "2026-03", "cnt": 5}]
            if "FROM inventory_snapshot" in sql and "LIMIT 6" in sql:
                return [{"snap_month": "2026-01", "taken_at": None, "total_copies": 110, "available_copies": 100}]
            if "FROM inventory_snapshot" in sql:
                return [{"snap_month": "2025-03", "available_copies": 50},
                        {"snap_month": "2025-12", "available_copies": 50},
                        {"snap_month": "2026-01", "available_copies": 100},
                        {"snap_month": "2026-02", "available_copies": 0},
                        {"snap_month": "2026-03", "available_copies": 100}]
            if "FROM borrow_record br JOIN book_category" in sql:
                return [{"category_code": "TP311.13", "category_name": "数据库", "cnt": 4}]
            if "FROM library_area a" in sql:
                return [{"area_id": 1, "area_code": "D", "area_name": "工业技术书库", "is_hot": 1,
                         "total_copies": 20, "on_shelf": 12, "borrowed": 8, "reserved": 0}]
            if "FROM v_shelf_usage GROUP BY area_id" in sql:
                return [{"area_id": 1, "shelf_cnt": 2, "capacity": 30, "occupied": 20}]
            if "FROM v_shelf_usage" in sql:
                return [{"area_code": "D", "area_name": "工业技术书库", "layer_no": 1,
                         "shelf_cnt": 2, "capacity": 30, "occupied": 20}]
            if "FROM book_category" in sql:
                return [{"category_code": "I", "category_name": "文学", "parent_code": None, "cls_level": 1},
                        {"category_code": "TP", "category_name": "计算机", "parent_code": None, "cls_level": 1}]
            if "FROM v_book_catalog" in sql:
                return catalog_books or []
            if "FROM v_book_copy_detail" in sql:
                return copies or []
            if "FROM sys_operation_log" in sql:
                return oplogs or []
            if "FROM v_book_borrow_rank" in sql:
                return [{"isbn": "9787040001105", "title": "数据库系统概论（第6版）", "author": "王珊",
                         "category_code": "TP311.13", "category_name": "数据库", "borrow_cnt": 3,
                         "reader_cnt": 3, "rank_no": 1}]
            if "FROM v_reader_cluster" in sql and "GROUP BY cluster_tag" in sql:
                return [{"cluster_tag": "T 工业技术偏好型·高频", "reader_cnt": 1, "avg_borrow": 6.0}]
            if "FROM v_reader_cluster" in sql:
                return [{"reader_id": "R20260004", "reader_name": "周文博", "top_code": "T", "top_name": "工业技术",
                         "top_borrow_cnt": 6, "pref_share": 100.0, "total_cnt": 6, "freq_level": "高频",
                         "cluster_label": "T 工业技术偏好型", "cluster_tag": "T 工业技术偏好型·高频"}]
            if "FROM v_reader_recommend" in sql:
                return [{"reader_id": "R20260004", "reader_name": "周文博", "cluster_tag": "T 工业技术偏好型·高频",
                         "isbn": "9787040018103", "title": "操作系统概念", "author": "Silberschatz",
                         "category_code": "TP316", "category_name": "操作系统", "hot_score": 1, "rec_no": 1}]
            raise AssertionError(sql)
        return query

    def make_one(self, total_row=None):
        def fake_one(sql, args=None):
            if "FROM sys_user WHERE user_id" in sql:
                return USER
            if "COUNT(*) AS total" in sql:
                return {"total": 1}
            if "COUNT(DISTINCT b.isbn)" in sql:
                return total_row or {"title_cnt": 2, "total_copies": 40, "on_shelf": 26, "borrowed": 12,
                                     "reserved": 1, "other_copies": 1}
            if "FROM v_book_catalog WHERE isbn" in sql:
                return None
            raise AssertionError(sql)
        return fake_one

    # ---------------- 馆藏统计与流通率 ----------------
    def test_stock_report_page_renders_charts_table_and_print(self):
        perms = ["report:view"]
        with patch.object(webapp, "q", side_effect=self.make_query(perms)), \
             patch.object(webapp, "one", side_effect=self.make_one()):
            resp = self.client.get("/reports/stock?start=2026-01&end=2026-03")
        self.assertEqual(resp.status_code, 200)
        html = resp.get_data(as_text=True)
        for kw in ["馆藏统计与流通率", "conic-gradient", "近 30 天热门借阅分类排行", "数据库",
                   "工业技术书库", "2026-02", "无基数", "window.print()", "75.00%", "25.00%",
                   "6.00%", "-25.00%", "+25.00%", "第 1 层"]:
            self.assertIn(kw, html, kw)

    def test_stock_report_bad_month_is_400(self):
        perms = ["report:view"]
        with patch.object(webapp, "q", side_effect=self.make_query(perms)), \
             patch.object(webapp, "one", side_effect=self.make_one()):
            resp = self.client.get("/reports/stock?start=2026-05&end=2026-03")
        self.assertEqual(resp.status_code, 400)

    def test_stock_report_requires_report_view(self):
        with patch.object(webapp, "q", side_effect=self.make_query([])), \
             patch.object(webapp, "one", side_effect=self.make_one()):
            resp = self.client.get("/reports/stock")
        self.assertEqual(resp.status_code, 403)

    # ---------------- 馆藏检索（多条件 + 架位显示） ----------------
    def test_search_shows_status_and_shelf_location(self):
        perms = ["book:view"]
        books = [{"isbn": "9787506001915", "title": "活着", "author": "余华", "publisher": "作家出版社",
                  "pub_date": None, "category_code": "I247.5", "category_name": "当代小说", "price": 20.0,
                  "total_copies": 2, "available_copies": 1, "borrowed_copies": 1, "reserved_copies": 0,
                  "other_copies": 0, "shelf_codes": "D-01-2"}]
        copies = [
            {"barcode": "CP-2026-000003", "isbn": "9787506001915", "status": "ON_SHELF",
             "shelf_code": "D-01-2", "area_code": "D", "area_name": "工业技术书库", "location": "一层东侧",
             "entry_date": "2026-09-01", "remark": None},
            {"barcode": "CP-2026-000004", "isbn": "9787506001915", "status": "BORROWED",
             "shelf_code": None, "area_code": None, "area_name": None, "location": None,
             "entry_date": "2026-09-01", "remark": None},
        ]
        with patch.object(webapp, "q", side_effect=self.make_query(perms, catalog_books=books, copies=copies)), \
             patch.object(webapp, "one", side_effect=self.make_one()):
            resp = self.client.get("/catalog/search?kw=%E6%B4%BB%E7%9D%80")
        self.assertEqual(resp.status_code, 200)
        html = resp.get_data(as_text=True)
        for kw in ["活着", "余华", "CP-2026-000003", "D-01-2", "工业技术书库", "在架", "借出"]:
            self.assertIn(kw, html, kw)

    # ---------------- 操作日志 ----------------
    def test_oplog_renders_and_requires_log_view(self):
        rows = [{"log_id": 9, "op_time": None, "user_id": 1, "actor_name": "系统管理员",
                 "action": "编目.馆藏上架", "object_type": "馆藏单册", "object_key": "CP-2026-000012",
                 "result": "SUCCESS", "detail": "上架到 D-01-2"}]
        with patch.object(webapp, "q", side_effect=self.make_query(["log:view"], oplogs=rows)), \
             patch.object(webapp, "one", side_effect=self.make_one()):
            ok = self.client.get("/oplog?kw=%E4%B8%8A%E6%9E%B6&result=SUCCESS")
        self.assertEqual(ok.status_code, 200)
        html = ok.get_data(as_text=True)
        for kw in ["公共操作日志", "编目.馆藏上架", "CP-2026-000012", "系统管理员"]:
            self.assertIn(kw, html, kw)
        with patch.object(webapp, "q", side_effect=self.make_query([])), \
             patch.object(webapp, "one", side_effect=self.make_one()):
            self.assertEqual(self.client.get("/oplog").status_code, 403)

    # ---------------- 借阅排行与读者聚类推荐 ----------------
    def test_reading_report_renders_rank_cluster_and_recommend(self):
        with patch.object(webapp, "q", side_effect=self.make_query(["report:view"])), \
             patch.object(webapp, "one", side_effect=self.make_one()):
            resp = self.client.get("/reports/reading")
        self.assertEqual(resp.status_code, 200)
        html = resp.get_data(as_text=True)
        for kw in ["借阅排行与读者聚类推荐", "数据库系统概论（第6版）", "T 工业技术偏好型·高频",
                   "周文博", "操作系统概念", "读者推荐结果"]:
            self.assertIn(kw, html, kw)
        with patch.object(webapp, "q", side_effect=self.make_query([])), \
             patch.object(webapp, "one", side_effect=self.make_one()):
            self.assertEqual(self.client.get("/reports/reading").status_code, 403)

    # ---------------- 写操作权限拦截 ----------------
    def test_stock_actions_require_stock_manage(self):
        with patch.object(webapp, "q", side_effect=self.make_query(["book:view"])), \
             patch.object(webapp, "one", side_effect=self.make_one()):
            self.assertEqual(self.client.post("/catalog/copies/CP-2026-000012/confirm-storage").status_code, 403)
            self.assertEqual(self.client.post("/catalog/copies/CP-2026-000013/put-on", data={"shelf_code": "D-01-2"}).status_code, 403)
            self.assertEqual(self.client.get("/catalog/reservations").status_code, 403)
            self.assertEqual(self.client.get("/oplog").status_code, 403)

    def test_category_manage_requires_catalog_manage(self):
        with patch.object(webapp, "q", side_effect=self.make_query(["book:view"])), \
             patch.object(webapp, "one", side_effect=self.make_one()):
            self.assertEqual(self.client.post("/catalog/categories/new", data={"code": "X1", "name": "x"}).status_code, 403)
            self.assertEqual(self.client.get("/catalog/books/new").status_code, 403)


if __name__ == "__main__":
    unittest.main()
