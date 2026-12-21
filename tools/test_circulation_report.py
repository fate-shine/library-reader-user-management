"""自然月同比、环比计算测试，不依赖数据库。"""
import sys
import unittest
from unittest.mock import patch
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))

from circulation_report import monthly_trend
import app as webapp


class MonthlyTrendTest(unittest.TestCase):
    def test_missing_months_and_year_comparison(self):
        counts = {"2024-12": 4, "2025-01": 3, "2025-03": 2,
                  "2025-12": 8, "2026-01": 6, "2026-03": 5}
        rows = monthly_trend(counts, "2026-01", "2026-03")
        self.assertEqual([r["month"] for r in rows], ["2026-01", "2026-02", "2026-03"])
        self.assertEqual((rows[0]["previous"], rows[0]["last_year"]), (8, 3))
        self.assertEqual((rows[0]["mom"], rows[0]["yoy"]), (-25.0, 100.0))
        self.assertEqual((rows[1]["count"], rows[1]["previous"], rows[1]["last_year"]), (0, 6, 0))
        self.assertEqual(rows[1]["mom"], -100.0)
        self.assertIsNone(rows[1]["yoy"])
        self.assertEqual(rows[2]["last_year"], 2)
        self.assertIsNone(rows[2]["mom"])
        self.assertEqual(rows[2]["yoy"], 150.0)

    def test_invalid_or_reversed_range(self):
        for start, end in [("2026-13", "2026-13"), ("2026-3", "2026-04"),
                           ("2026-05", "2026-04")]:
            with self.subTest(start=start, end=end), self.assertRaises(ValueError):
                monthly_trend({}, start, end)

    def test_range_is_bounded(self):
        with self.assertRaises(ValueError):
            monthly_trend({}, "2020-01", "2026-01")


class ReportPageTest(unittest.TestCase):
    def setUp(self):
        webapp.app.config.update(TESTING=True)
        self.client = webapp.app.test_client()
        with self.client.session_transaction() as session:
            session["uid"] = 1

    def query(self, sql, args=None):
        if "FROM sys_user_role ur JOIN sys_role" in sql:
            return []
        if "FROM sys_user_role ur" in sql:
            return [{"perm_code": "report:view"}]
        if "FROM book_category" in sql:
            return [{"category_code": "T", "category_name": "工业技术"}]
        if "FROM borrow_record" in sql:
            self.assertEqual(args[0].isoformat(), "2025-01-01")
            self.assertEqual(args[1].isoformat(), "2026-04-01")
            self.assertEqual(args[2], "T")
            return [{"ym": "2025-01", "amount": 3}, {"ym": "2026-01", "amount": 6}]
        raise AssertionError(sql)

    @patch.object(webapp, "one", return_value={"user_id": 1, "status": "正常", "real_name": "测试", "login_name": "test"})
    def test_renders_chart_table_and_print(self, _):
        with patch.object(webapp, "q", side_effect=self.query):
            response = self.client.get("/reports/circulation?start=2026-01&end=2026-03&category=T")
        self.assertEqual(response.status_code, 200)
        self.assertIn("100.00%", response.get_data(as_text=True))
        self.assertIn("window.print()", response.get_data(as_text=True))
        self.assertIn("2026-02", response.get_data(as_text=True))

    @patch.object(webapp, "one", return_value={"user_id": 1, "status": "正常", "real_name": "测试", "login_name": "test"})
    def test_bad_date_and_category_rejected(self, _):
        with patch.object(webapp, "q", side_effect=self.query):
            self.assertEqual(self.client.get("/reports/circulation?start=bad&end=2026-03").status_code, 400)
            self.assertEqual(self.client.get("/reports/circulation?category=NO").status_code, 400)

    @patch.object(webapp, "one", return_value={"user_id": 1, "status": "正常", "real_name": "测试", "login_name": "test"})
    def test_permission_required(self, _):
        with patch.object(webapp, "q", return_value=[]):
            response = self.client.get("/reports/circulation")
        self.assertEqual(response.status_code, 403)


if __name__ == "__main__":
    unittest.main()
