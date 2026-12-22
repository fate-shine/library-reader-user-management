"""仅由 test_stage5_mysql.py 在一次性 libdb 实例中调用。"""
from concurrent.futures import ThreadPoolExecutor
import csv
from html import unescape
import io
import re
from threading import Barrier
import unittest

import pymysql


def check_circulation(webapp, conn):
    def client(uid):
        c = webapp.app.test_client()
        with c.session_transaction() as session:
            session["uid"] = uid
        return c

    def sql(statement, *args):
        with conn.cursor() as cur:
            cur.execute(statement, args)
            return cur.fetchone()

    def post(c, path, **data):
        response = c.post(path, data=data, follow_redirects=True)
        assert response.status_code == 200, (path, response.status_code)
        return response.get_data(as_text=True)

    clerk, admin, reader = client(3), client(1), client(5)

    class Circulation(unittest.TestCase):
        def test_access(self):
            for route, other in [("/cards", "C20260002"), ("/cards/log", "C20260003"),
                                 ("/profiles", "R20260002"), ("/catalog/books/9787506001915", "R20260002"),
                                 ("/borrow/records?reader_id=R20260002", "R20260002"),
                                 ("/borrow/stats?isbn=9787040001105", "R20260002")]:
                with self.subTest(route=route):
                    response = reader.get(route)
                    self.assertEqual(response.status_code, 200)
                    self.assertFalse(other in response.get_data(as_text=True), route)
            self.assertEqual(reader.post("/borrow/reserve/1/cancel").status_code, 403)
            for path in ["/borrow/lend", "/borrow/return", "/borrow/fines/1/pay"]:
                self.assertEqual(reader.post(path).status_code, 403)
            self.assertEqual(reader.get("/borrow/fines").status_code, 403)
            self.assertEqual(client(4).get("/borrow/return").status_code, 403)
            self.assertEqual(client(4).post("/borrow/fines/1/pay").status_code, 403)
            self.assertEqual(client(4).get("/borrow/reserve").status_code, 403)
            sql("UPDATE sys_role SET status=0 WHERE role_code='reader'")
            try:
                for route in ("/borrow/records", "/borrow/stats", "/borrow/reserve",
                              "/borrow/records.csv", "/borrow/stats/books.csv",
                              "/borrow/stats/readers.csv", "/borrow/stats/history.csv"):
                    self.assertEqual(reader.get(route).status_code, 403)
                self.assertEqual(reader.post("/borrow/reserve/new", data={"isbn": "9787040001105"}).status_code, 403)
            finally:
                sql("UPDATE sys_role SET status=1 WHERE role_code='reader'")

        def test_cancel_handoff(self):
            post(admin, "/catalog/reservations/notify", isbn="9787506001915")
            post(client(6), "/borrow/reserve/1/cancel")
            self.assertEqual(sql("SELECT status FROM reservation WHERE reserve_id=1"), ("CANCELLED",))
            self.assertEqual(sql("SELECT status,copy_id FROM reservation WHERE reserve_id=2"), ("NOTIFIED", 3))

        def test_card_and_eligibility(self):
            c = webapp.app.test_client()
            self.assertEqual(c.post("/login", data={"account": "S2023010101", "password": "123456"}).status_code, 302)
            c.get("/logout")
            sql("UPDATE library_card SET expire_date=CURDATE()-INTERVAL 1 DAY WHERE card_no='C20260011'")
            self.assertEqual(c.post("/login", data={"account": "C20260011", "password": "123456"}).status_code, 200)
            for rid in ["R20260003", "R20260008", "R20260011"]:
                post(admin, "/catalog/reservations/new", reader_id=rid, isbn="9787040001105")
                self.assertEqual(sql("SELECT COUNT(*) FROM reservation WHERE reader_id=%s AND isbn='9787040001105'", rid), (0,))
            sql("UPDATE borrow_record SET due_date=CURDATE()-INTERVAL 1 DAY WHERE barcode='I-001004'")
            for url in ["/borrow/reserve/new", "/catalog/reservations/new"]:
                html = post(clerk if "borrow" in url else admin, url, reader_id="R20260010", isbn="9787040001105")
                self.assertIn("超期未还", html)
            self.assertIn("超期未还", post(clerk, "/borrow/lend", reader_id="R20260010", barcode="CP-2026-000006"))
            self.assertEqual(sql("SELECT overdue_cnt FROM v_reader_borrow_check WHERE reader_id='R20260010'"), (1,))

        def test_concurrent_borrow(self):
            barrier = Barrier(2)
            def borrow(rid):
                with pymysql.connect(**webapp.DB_CONFIG, autocommit=True) as db, db.cursor() as cur:
                    barrier.wait(timeout=10)
                    try:
                        cur.callproc("sp_borrow_book", (rid, "CP-2026-000002", 3, None, None))
                        return "成功"
                    except pymysql.MySQLError as exc:
                        return exc.args[1]
            with ThreadPoolExecutor(2) as pool:
                results = list(pool.map(borrow, ["R20260004", "R20260005"]))
            self.assertCountEqual(results, ["成功", "借书失败：该书已被借出"])
            self.assertEqual(sql("SELECT COUNT(*) FROM borrow_record WHERE barcode='CP-2026-000002'"), (1,))

        def test_csv_exports(self):
            def download(c, url):
                response = c.get(url)
                self.assertEqual(response.status_code, 200)
                self.assertEqual(response.mimetype, "text/csv")
                self.assertTrue(response.data.startswith(b"\xef\xbb\xbf"))
                return list(csv.DictReader(io.StringIO(response.data.decode("utf-8-sig"))))

            with self.subTest("按页面条件导出"):
                page = clerk.get("/borrow/records?group=计算机254&status=已还").get_data(as_text=True)
                self.assertIn("window.print()", page)
                href = re.search(r'href="([^"]*/borrow/records\.csv[^"]*)"', page)
                self.assertIsNotNone(href)
                rows = download(clerk, unescape(href.group(1)))
                self.assertEqual(len(rows), 3)
                self.assertEqual({(r["读者编号"], r["状态"]) for r in rows}, {("R20260002", "已还")})

            isbn = "9787040001105"
            stats = "/borrow/stats"
            self.assertIn("window.print()", reader.get(stats + "?isbn=" + isbn).get_data(as_text=True))
            for url in ("/borrow/records.csv?reader_id=R20260002", stats + "/readers.csv",
                        stats + "/history.csv?isbn=" + isbn):
                with self.subTest(url=url):
                    mine = download(reader, url)
                    self.assertEqual({r["读者编号"] for r in mine}, {"R20260001"})
                    if url.startswith(stats):
                        self.assertEqual({r["学号/工号"] for r in mine}, {"2023010101"})
                    self.assertIn("R20260002", {r["读者编号"] for r in download(clerk, url)})
            for c, count in ((clerk, "3"), (reader, "1")):
                books = download(c, stats + "/books.csv")
                book = next(r for r in books if r["ISBN"] == isbn)
                self.assertTrue(book["作者"])
                self.assertEqual(book["被借册次"], count)

        def test_handoff(self):
            isbn, bc = "9787121001710", "CP-2026-000005"
            for rid in ("R20260006", "R20260009"):
                post(clerk, "/borrow/reserve/new", reader_id=rid, isbn=isbn)
            shelf = sql("SELECT shelf_code FROM v_shelf_usage WHERE remaining>0 LIMIT 1")[0]
            post(admin, f"/catalog/copies/{bc}/put-on", shelf_code=shelf)
            assigned = """SELECT r.reader_id FROM reservation r JOIN book_copy c USING(copy_id)
                           WHERE c.barcode=%s AND c.status='RESERVED' AND r.status='NOTIFIED'"""
            self.assertEqual(sql(assigned, bc), ("R20260006",))
            self.assertFalse("R20260006" in reader.get(f"/catalog/copies/{bc}").get_data(as_text=True))
            sql("UPDATE reservation SET due_date=CURDATE()-INTERVAL 1 DAY WHERE isbn=%s AND status='NOTIFIED'", isbn)
            self.assertIn("过期", post(clerk, "/borrow/lend", reader_id="R20260006", barcode=bc))
            post(clerk, "/borrow/reserve/release")
            self.assertEqual(sql(assigned, bc), ("R20260009",))
            self.assertIn("他人预约", post(clerk, "/borrow/lend", reader_id="R20260006", barcode=bc))
            self.assertIn("借书成功", post(clerk, "/borrow/lend", reader_id="R20260009", barcode=bc))
            self.assertEqual(sql("SELECT status FROM reservation WHERE isbn=%s AND reader_id='R20260009'", isbn), ("PICKED",))

        def test_overdue_payment(self):
            bc = "TP-000301"
            args = dict(barcode=bc, borrow_id=10, condition="完好")
            for _ in range(2):
                self.assertIn("未缴", post(clerk, "/borrow/return", **args))
            self.assertEqual(sql("SELECT COUNT(*), MIN(fine_id) FROM fine WHERE borrow_id=10"), (1, 1))
            self.assertEqual(sql("SELECT status FROM book_copy WHERE barcode=%s", bc), ("BORROWED",))
            self.assertIn("缴费成功", post(clerk, "/borrow/fines/1/pay", pay_method="校园卡"))
            self.assertIn("已缴", post(clerk, "/borrow/fines/1/pay", pay_method="现金"))
            self.assertEqual(sql("SELECT paid_amount=amount, pay_method FROM fine WHERE fine_id=1"), (1, "校园卡"))
            sql("UPDATE borrow_record SET due_date=due_date-INTERVAL 1 DAY WHERE borrow_id=10")
            post(clerk, "/borrow/return", **args)
            self.assertEqual(sql("SELECT status FROM book_copy WHERE barcode=%s", bc), ("PENDING_STORAGE",))
            self.assertEqual(sql("SELECT unpaid_count, unreturned_count FROM v_reader_outstanding WHERE reader_id='R20260003'"), (0, 0))
            post(admin, f"/catalog/copies/{bc}/confirm-storage")
            self.assertEqual(sql("SELECT status FROM book_copy WHERE barcode=%s", bc), ("PENDING_SHELF",))

        def test_new_overdue_and_loss(self):
            bc = "TP-001103"
            sql("UPDATE borrow_record SET due_date=CURDATE()-INTERVAL 2 DAY WHERE borrow_id=36")
            args = dict(barcode=bc, borrow_id=36, condition="丢失")
            for _ in range(2):
                self.assertIn("未缴", post(clerk, "/borrow/return", **args))
            fid, amount = sql("SELECT fine_id,amount FROM fine WHERE borrow_id=36")
            self.assertEqual(str(amount), "0.10")
            post(clerk, f"/borrow/fines/{fid}/pay", pay_method="扫码")
            post(clerk, "/borrow/return", **args)
            self.assertEqual(sql("SELECT status FROM book_copy WHERE barcode=%s", bc), ("LOST",))
            self.assertEqual(sql("SELECT COUNT(*),SUM(status='未缴') FROM fine WHERE borrow_id=36"), (2, 1))
            self.assertIn("未缴罚款", post(admin, "/readers/R20260011/deregister"))
            self.assertEqual(sql("SELECT status FROM reader WHERE reader_id='R20260011'"), ("正常",))
            post(admin, f"/catalog/copies/{bc}/repair-complete")
            self.assertEqual(sql("SELECT status FROM book_copy WHERE barcode=%s", bc), ("LOST",))

        def test_return_and_repair(self):
            bc = "CP-2026-000001"
            self.assertIn("借书成功", post(clerk, "/borrow/lend", reader_id="C20260001", barcode=bc))
            self.assertEqual(sql("SELECT COUNT(*) FROM sys_operation_log WHERE action='流通.借书' AND object_key=%s", bc), (1,))
            bid = sql("SELECT borrow_id FROM borrow_record WHERE barcode=%s", bc)[0]
            self.assertIn("续借成功", post(clerk, "/borrow/renew", borrow_id=bid))
            args = dict(barcode=bc, borrow_id=bid, condition="损坏")
            sql("CREATE TRIGGER fail_return BEFORE INSERT ON sys_operation_log FOR EACH ROW SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='test failure'")
            try:
                post(clerk, "/borrow/return", **args)
            finally:
                sql("DROP TRIGGER fail_return")
            self.assertEqual(sql("SELECT status FROM book_copy WHERE barcode=%s", bc), ("BORROWED",))
            self.assertEqual(sql("SELECT COUNT(*) FROM fine WHERE borrow_id=%s", bid), (0,))
            self.assertIn("还书成功", post(clerk, "/borrow/return", **args))
            post(clerk, "/borrow/return", **args)
            self.assertEqual(sql("SELECT status FROM book_copy WHERE barcode=%s", bc), ("PENDING_REPAIR",))
            fid, violation = sql("SELECT fine_id,violation FROM fine WHERE borrow_id=%s", bid)
            self.assertEqual(violation, "损坏")
            self.assertIn("未缴罚款", post(clerk, "/borrow/reserve/new", reader_id="R20260001", isbn="9787040001105"))
            post(clerk, f"/borrow/fines/{fid}/pay", pay_method="现金")
            post(admin, f"/catalog/copies/{bc}/repair-complete")
            shelf = sql("SELECT shelf_code FROM v_shelf_usage WHERE remaining>0 LIMIT 1")[0]
            post(admin, f"/catalog/copies/{bc}/put-on", shelf_code=shelf)
            self.assertEqual(sql("SELECT status FROM book_copy WHERE barcode=%s", bc), ("ON_SHELF",))

    result = unittest.TextTestRunner(verbosity=2).run(unittest.defaultTestLoader.loadTestsFromTestCase(Circulation))
    if not result.wasSuccessful():
        raise AssertionError("流通联调未通过")
