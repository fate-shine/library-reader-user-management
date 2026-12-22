"""阶段 5 检索、辅助编目和修复交接的路由回归测试。"""
import sys
import unittest
from pathlib import Path
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "app"))
import app as webapp


USER = {"user_id": 1, "status": "正常", "real_name": "管理员", "login_name": "admin"}


class Stage5CatalogTest(unittest.TestCase):
    def setUp(self):
        webapp.app.config.update(TESTING=True)
        self.client = webapp.app.test_client()
        with self.client.session_transaction() as session:
            session["uid"] = 1

    def query(self, sql, args=None):
        if "FROM sys_user_role ur JOIN sys_role" in sql:
            return []
        if "JOIN sys_role_permission" in sql:
            return [{"perm_code": code} for code in ("book:view", "book:manage", "stock:manage")]
        if "FROM book_category" in sql:
            return [{"category_code": "T", "category_name": "技术", "parent_code": None, "cls_level": 1}]
        if "FROM v_book_catalog" in sql:
            self.last_sql, self.last_args = sql, args
            return []
        raise AssertionError(sql)

    def one(self, sql, args=None):
        if "FROM sys_user WHERE user_id" in sql:
            return USER
        if "COUNT(*) AS total" in sql:
            return {"total": 45}
        if "FROM book_title WHERE isbn" in sql:
            return {"isbn": "9787040001105", "title": "本地样例", "author": "作者", "publisher": "出版社",
                    "pub_date": None, "category_code": "T", "price": "10", "summary": "简介"}
        raise AssertionError(sql)

    def test_search_uses_sort_whitelist_and_database_pagination(self):
        with patch.object(webapp, "q", side_effect=self.query), patch.object(webapp, "one", side_effect=self.one):
            response = self.client.get("/catalog/search?kw=abc&category=T&sort=available&page=2")
        self.assertEqual(response.status_code, 200)
        self.assertIn("第 2 页", response.get_data(as_text=True))
        self.assertIn("available_copies DESC", self.last_sql)
        self.assertEqual(tuple(self.last_args[-2:]), (20, 20))
        self.assertIn("下一页", response.get_data(as_text=True))

    def test_search_invalid_page_or_sort_returns_400(self):
        with patch.object(webapp, "q", side_effect=self.query), patch.object(webapp, "one", side_effect=self.one):
            for path in ("/catalog/search?page=0", "/catalog/search?page=abc", "/catalog/search?sort=title;drop"):
                self.assertEqual(self.client.get(path).status_code, 400)

    def test_isbn_lookup_uses_normalized_parameter(self):
        with patch.object(webapp, "q", side_effect=self.query), patch.object(webapp, "one", side_effect=self.one) as one:
            response = self.client.get("/catalog/isbn-lookup?isbn=978-7-04-000110-5")
        self.assertEqual(response.status_code, 200)
        self.assertEqual(response.get_json()["title"], "本地样例")
        self.assertEqual(one.call_args.args[1], ("9787040001105",))

    def test_repair_requires_stock_permission_and_calls_procedure(self):
        with patch.object(webapp, "q", side_effect=self.query), patch.object(webapp, "one", side_effect=self.one), \
             patch.object(webapp, "run_proc", return_value=(True, {"msg": "已确认修复"})) as run:
            response = self.client.post("/catalog/copies/CP-1/repair-complete")
        self.assertEqual(response.status_code, 302)
        run.assert_called_once_with("sp_copy_repair_complete", ("CP-1", 1), ("msg",))
        def no_permissions(sql, args=None):
            if "JOIN sys_role_permission" in sql:
                return []
            return self.query(sql, args)
        with patch.object(webapp, "q", side_effect=no_permissions), patch.object(webapp, "one", side_effect=self.one):
            self.assertEqual(self.client.post("/catalog/copies/CP-1/repair-complete").status_code, 403)

    def test_disabled_role_permissions_are_not_loaded(self):
        def query(sql, args=None):
            if "FROM sys_user_role ur JOIN sys_role" in sql:
                return []
            if "JOIN sys_role_permission" in sql:
                return [] if "r.status = 1" in sql else [{"perm_code": "stock:manage"}]
            raise AssertionError(sql)
        with patch.object(webapp, "q", side_effect=query), patch.object(webapp, "one", side_effect=self.one), \
             patch.object(webapp, "run_proc", return_value=(True, {"msg": "ok"})):
            self.assertEqual(self.client.post("/catalog/copies/CP-1/repair-complete").status_code, 403)


if __name__ == "__main__":
    unittest.main()
