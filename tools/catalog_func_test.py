# -*- coding: utf-8 -*-
"""编目 · 馆藏模块功能测试：对运行中的 Flask 程序模拟页面表单提交，验证真实数据库上的业务规则。

前置：已按 db/01→08 初始化数据库并启动 app（默认 http://127.0.0.1:5000，
可用环境变量 CATALOG_TEST_BASE 覆盖）。用例按顺序执行，依赖 08 脚本的演示数据基线
（CP-2026-000012~000015 留给本测试登记、D-03-1 容量 2 用于满架校验）。
"""
import os
from datetime import date
import sys
import urllib.parse
import urllib.request
import http.cookiejar

BASE = os.environ.get("CATALOG_TEST_BASE", "http://127.0.0.1:5000")
ISBN = "9787040001402"   # 由 12 位前缀 978704000140 计算校验位得到


def isbn13(prefix12):
    total = sum(int(d) * (1 if i % 2 == 0 else 3) for i, d in enumerate(prefix12))
    return prefix12 + str((10 - total % 10) % 10)


class Session:
    def __init__(self):
        self.cj = http.cookiejar.CookieJar()
        self.op = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self.cj))

    def _open(self, req):
        try:
            r = self.op.open(req, timeout=30)
            return r.status, r.read().decode("utf-8", "ignore")
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode("utf-8", "ignore")

    def get(self, path):
        return self._open(BASE + path)

    def post(self, path, data=None):
        body = urllib.parse.urlencode(data or {}, doseq=True).encode("utf-8")
        return self._open(urllib.request.Request(BASE + path, data=body))


fails = 0


def check(name, ok, extra=""):
    global fails
    print(("  [OK] " if ok else "  [FAIL] ") + name + (" | " + extra if extra else ""))
    if not ok:
        fails += 1
    return ok


def flash_of(html):
    """提取页面 flash 文本，便于失败时定位。"""
    i = html.find('class="flash')
    return html[i:i + 160].replace("\n", " ") if i >= 0 else "(no flash)"


def main():
    assert isbn13("978704000140") == ISBN

    s = Session()
    code, html = s.post("/login", {"account": "admin", "password": "admin123"})
    check("管理员登录", code == 200 and "工作台" in html)

    # ---------- 1. 页面可访问 ----------
    pages = [
        ("/", ["馆藏总册数", "在架可借"]),
        ("/catalog/categories", ["中图法分类", "TP311.13"]),
        ("/catalog/categories/TP311/edit", ["编辑分类 TP311"]),
        ("/catalog/books", ["书目管理", "活着"]),
        ("/catalog/books/new", ["新增书目"]),
        ("/catalog/books/9787506001915", ["活着", "馆藏单册", "预约排队"]),
        ("/catalog/books/9787506001915/edit", ["编辑书目"]),
        ("/catalog/copies", ["馆藏单册", "CP-2026-000001"]),
        ("/catalog/copies/CP-2026-000001", ["单册档案", "架位变动与状态流转档案"]),
        ("/catalog/areas", ["分区与书架", "D-03-1"]),
        ("/catalog/reservations", ["预约到书通知", "陈思远"]),
        ("/catalog/search?" + urllib.parse.urlencode({"kw": "红楼梦"}), ["馆藏检索", "红楼梦"]),
        ("/catalog/search?" + urllib.parse.urlencode({"kw": "活着"}), ["活着", "在架"]),
        ("/catalog/search?" + urllib.parse.urlencode({"category": "TP", "available": "1"}), ["馆藏检索", "在架"]),
        ("/reports/stock", ["馆藏统计与流通率", "conic-gradient", "近 30 天热门借阅分类排行", "不同区", "无基数"]),
        ("/reports/reading", ["借阅排行与读者聚类推荐", "图书借阅畅销排行", "读者聚类标签分布", "读者推荐结果"]),
        ("/oplog", ["公共操作日志", "分类"]),
    ]
    for path, kws in pages:
        code, html = s.get(path)
        miss = [k for k in kws if k not in html]
        check("GET " + urllib.parse.unquote(path), code == 200 and not miss,
              ("缺:" + ",".join(miss)) if miss else "")

    # ---------- 2. 中图法分类 ----------
    code, html = s.post("/catalog/categories/new", {"code": "TP311.1", "name": "程序设计基础", "parent": "TP311", "description": "算法与程序设计"})
    check("新增分类 TP311.1", "分类 TP311.1 程序设计基础 已创建" in html, flash_of(html))
    code, html = s.post("/catalog/categories/new", {"code": "TP311.1", "name": "重复分类", "parent": "TP311", "description": ""})
    check("重复分类被拒绝", "已存在，不能重复创建" in html, flash_of(html))
    code, html = s.post("/catalog/categories/new", {"code": "tp-1", "name": "非法分类号", "parent": "", "description": ""})
    check("非法分类号被拒绝", "分类号格式不正确" in html, flash_of(html))
    code, html = s.post("/catalog/categories/TP311/edit", {"name": "程序设计语言与编译", "parent": "TP311.13", "description": ""})
    check("分类挂到自身下级被拒绝（循环层级）", "循环层级" in html, flash_of(html))
    code, html = s.post("/catalog/categories/TP311.1/edit", {"name": "程序设计基础（修订）", "parent": "TP311", "description": "算法与程序设计"})
    check("修改分类名称", "分类 TP311.1 已更新" in html, flash_of(html))
    code, html = s.post("/catalog/categories/TP311/delete", {})
    check("有下级分类的分类不可删除", "仍有下级分类" in html, flash_of(html))
    code, html = s.post("/catalog/categories/TP311.1/delete", {})
    check("无引用的分类可删除", "分类 TP311.1 已删除" in html, flash_of(html))
    code, html = s.post("/catalog/categories/new", {"code": "TP311.1", "name": "程序设计基础", "parent": "TP311", "description": "算法与程序设计"})
    check("重新创建分类 TP311.1", "已创建" in html, flash_of(html))

    # ---------- 3. 书目（ISBN 规范化 / 校验位 / 新增 / 修改） ----------
    code, html = s.post("/catalog/books/new", {"isbn": "978-7-04-000140-1", "title": "校验位错误", "author": "", "publisher": "", "pub_date": "", "category_code": "TP311.1", "price": "45", "summary": ""})
    check("ISBN 校验位错误被拒绝", "ISBN 校验失败" in html, flash_of(html))
    code, html = s.post("/catalog/books/new", {"isbn": "978-7-04-000140-2", "title": "编译原理（第4版）", "author": "陈火旺", "publisher": "国防工业出版社", "pub_date": "2009-01-01", "category_code": "TP311.1", "price": "45.00", "summary": "编译原理经典教材"})
    check("新增书目（连接符 ISBN 自动规范化）", "书目《编译原理（第4版）》已登记（ISBN 9787040001402）" in html and ISBN in html, flash_of(html))
    code, html = s.post("/catalog/books/" + ISBN + "/edit", {"title": "编译原理（第4版）", "author": "陈火旺 等", "publisher": "国防工业出版社", "pub_date": "2009-01-01", "category_code": "TP311", "price": "46.50", "summary": "编译原理经典教材（修订）"})
    check("修改书目", "编译原理（第4版）》已更新" in html, flash_of(html))
    code, html = s.post("/catalog/books/new", {"isbn": ISBN, "title": "编译原理（第4版）", "author": "陈火旺", "publisher": "国防工业出版社", "pub_date": "2009-01-01", "category_code": "TP311", "price": "46.50", "summary": ""})
    check("同一 ISBN 再次保存视为修改（不重复建目）", "已更新" in html, flash_of(html))

    # ---------- 4. 馆藏登记：馆藏号自动生成 ----------
    code, html = s.post("/catalog/books/%s/copies" % ISBN, {"count": "25", "remark": "超限"})
    check("单次登记 25 册被拒绝", "1~20" in html, flash_of(html))
    code, html = s.post("/catalog/books/%s/copies" % ISBN, {"count": "4", "remark": "功能测试"})
    year = date.today().year
    first = 12 if year == 2026 else 1
    codes = [f"CP-{year}-{seq:06d}" for seq in range(first, first + 4)]
    ok = all(bc in html for bc in codes)
    check("登记 4 册并自动分配当年馆藏号", ok and "已登记 4 册" in html, flash_of(html))

    # ---------- 5. 上架 / 满架 / 移架 / 下架 / 注销 ----------
    B12, B13, B14, B15 = codes
    code, html = s.post("/catalog/copies/%s/put-on" % B12, {"shelf_code": "D-03-1"})
    check("待入库单册直接上架被拒绝", "尚未确认入库" in html, flash_of(html))
    for b in (B12, B13, B14, B15):
        code, html = s.post("/catalog/copies/%s/confirm-storage" % b, {})
        check("确认入库 " + b, "已确认入库，转为待上架" in html, flash_of(html))
    code, html = s.post("/catalog/copies/%s/put-on" % B12, {"shelf_code": "D-03-1"})
    check("上架 D-03-1（第 1 册）", "已上架至 D-03-1" in html, flash_of(html))
    code, html = s.post("/catalog/copies/%s/put-on" % B13, {"shelf_code": "D-03-1"})
    check("上架 D-03-1（第 2 册，架位占满）", "已上架至 D-03-1" in html, flash_of(html))
    code, html = s.post("/catalog/copies/%s/put-on" % B14, {"shelf_code": "D-03-1"})
    check("满架 D-03-1 上架被拒绝", "已满（容量 2 册，已占用 2 册）" in html, flash_of(html))
    code, html = s.post("/catalog/copies/%s/put-on" % B14, {"shelf_code": "D-01-2"})
    check("上架 D-01-2", "已上架至 D-01-2" in html, flash_of(html))
    code, html = s.post("/catalog/copies/%s/move" % B14, {"shelf_code": "D-03-1"})
    check("移架到满架位被拒绝", "已满" in html, flash_of(html))
    code, html = s.post("/catalog/copies/%s/move" % B14, {"shelf_code": "D-02-1"})
    check("移架 D-01-2 → D-02-1", "已移架至 D-02-1" in html, flash_of(html))
    code, html = s.post("/catalog/copies/%s/move" % B14, {"shelf_code": "D-02-1"})
    check("同架位移架被拒绝", "无需移架" in html, flash_of(html))
    code, html = s.post("/catalog/copies/%s/take-off" % B14, {"remark": "功能测试下架"})
    check("下架单册（转为待上架）", "已下架" in html and "待上架" in html, flash_of(html))
    code, html = s.post("/catalog/copies/%s/remove" % B15, {"reason": "功能测试注销"})
    check("注销单册", "已注销" in html, flash_of(html))
    code, html = s.post("/catalog/copies/%s/remove" % B15, {"reason": "重复注销"})
    check("重复注销被拒绝", "无需重复操作" in html, flash_of(html))

    # ---------- 6. 分区 / 书架 / 容量 ----------
    code, html = s.post("/catalog/areas/save", {"area_id": "0", "area_code": "E", "area_name": "临时测试区", "location": "测试楼", "is_hot": "1"})
    check("新增分区 E", "分区 E 临时测试区 已创建" in html, flash_of(html))
    code, html = s.post("/catalog/areas/save", {"area_id": "0", "area_code": "E", "area_name": "重复区", "location": "", "is_hot": "0"})
    check("重复分区被拒绝", "已存在" in html, flash_of(html))
    code, html = s.post("/catalog/shelves/new", {"area_code": "E", "rack_no": "01", "layer_no": "1", "capacity": "5"})
    check("新增架位 E-01-1", "架位 E-01-1 已创建（容量 5 册）" in html, flash_of(html))
    code, html = s.post("/catalog/shelves/new", {"area_code": "E", "rack_no": "01", "layer_no": "1", "capacity": "5"})
    check("重复架位被拒绝", "已存在" in html, flash_of(html))
    # 查询 D-03-1 的 shelf_id 后调整容量：占位 2 册，容量调到 1 应被拒绝
    code, html = s.get("/catalog/areas")
    import re
    m = re.search(r'/catalog/shelves/(\d+)/capacity', html)
    sid = None
    # 通过页面表格定位 D-03-1 对应的表单：按行查找
    for row in html.split("<tr>"):
        if "D-03-1" in row:
            mm = re.search(r'/catalog/shelves/(\d+)/capacity', row)
            if mm:
                sid = mm.group(1)
    if sid:
        code, html = s.post("/catalog/shelves/%s/capacity" % sid, {"capacity": "1"})
        check("容量小于当前占位被拒绝", "容量不能小于当前占位册数（2 册）" in html, flash_of(html))
        code, html = s.post("/catalog/shelves/%s/capacity" % sid, {"capacity": "3"})
        check("扩大架位容量 D-03-1 → 3", "容量已调整为 3 册" in html, flash_of(html))
    else:
        check("定位 D-03-1 的 shelf_id", False, "页面未找到 D-03-1 行")

    # ---------- 7. 预约排队与到书通知 ----------
    code, html = s.post("/catalog/reservations/new", {"reader_id": "R20260001", "isbn": "9787506001915"})
    check("登记预约《活着》（排队第 3 位）", "已登记预约《活着》，排队第 3 位" in html, flash_of(html))
    code, html = s.post("/catalog/reservations/new", {"reader_id": "R20260001", "isbn": "9787506001915"})
    check("同一读者重复预约被拒绝", "不能重复预约" in html, flash_of(html))
    code, html = s.post("/catalog/reservations/notify", {"isbn": "9787506001915"})
    check("按排队顺序为《活着》分配 1 册并通知", "已为 1 位预约读者分配单册并发出发书通知" in html and "已通知待取" in html, flash_of(html))
    code, html = s.post("/catalog/reservations/notify", {"isbn": "9787506001915"})
    check("无在架副本时再次通知被拒绝", "没有可通知的预约" in html, flash_of(html))
    code, html = s.post("/catalog/reservations/notify", {"isbn": "9787111000518"})
    check("无在架副本的书目通知被拒绝", "没有可通知的预约" in html, flash_of(html))
    code, html = s.get("/catalog/reservations?status=NOTIFIED")
    check("预约列表按状态筛选（已通知待取）", "已通知待取" in html and "陈思远" in html)
    code, html = s.get("/catalog/copies?status=RESERVED")
    m = re.search(r'(CP-2026-\d{6})', html)
    check("检索页显示预约保留状态与所在架位", "预约保留" in html and m is not None)
    if m:
        code, html = s.get("/catalog/copies/" + m.group(1))
        check("被预约保留的单册档案显示预约分配记录", all(k in html for k in ["预约分配记录", "NOTIFIED", "R20260002"]))

    # ---------- 8. 馆藏统计快照 ----------
    code, html = s.post("/reports/stock/snapshot", {"month": "2026-12"})
    check("生成 2026-12 库存快照", "2026-12 库存快照已生成" in html and "2026-12" in html, flash_of(html))
    code, html = s.get("/reports/stock?start=2026-10&end=2026-12")
    check("报表含 2026-12 快照与流通率", "2026-12" in html and "流通率" in html)

    # ---------- 9. 验收：检索新书显示架位与状态 ----------
    code, html = s.get("/catalog/search?" + urllib.parse.urlencode({"kw": "编译原理"}))
    check("检索新书：在架/待上架/已注销与架位 D-03-1", all(k in html for k in ["编译原理（第4版）", "D-03-1", "在架", "待上架", "已注销"]))
    code, html = s.get("/catalog/copies/" + B14)
    check("单册档案含上架/移架/下架记录", all(k in html for k in ["上架", "移架", "下架", "D-02-1"]))

    # ---------- 10. 公共操作日志 ----------
    code, html = s.get("/oplog")
    actions = ["编目.新增分类", "编目.修改分类", "编目.删除分类", "编目.新增书目", "编目.修改书目",
               "编目.登记馆藏", "编目.确认入库", "编目.馆藏上架", "编目.馆藏移架", "编目.馆藏下架",
               "编目.馆藏注销", "编目.新增分区", "编目.新增架位", "编目.调整架位容量",
               "编目.新增预约", "编目.预约到书通知", "报表.库存快照"]
    miss = [a for a in actions if a not in html]
    check("操作日志记录了全部编目动作与操作人", not miss and "系统管理员" in html, ("缺:" + ",".join(miss)) if miss else "")
    code, html = s.get("/oplog?kw=" + urllib.parse.quote("馆藏上架") + "&result=SUCCESS")
    check("操作日志按关键字与结果筛选", "馆藏上架" in html and "系统管理员" in html)
    s.post("/roles/1/delete", {})   # 内置角色删除失败 → 产生一条 FAIL 日志
    code, html = s.get("/oplog?result=FAIL")
    check("操作日志按失败结果筛选", "badge b-red" in html and "角色.删除" in html)

    # ---------- 11. 分层账号与读者权限隔离 ----------
    rd = Session()
    code, html = rd.post("/login", {"account": "2023010101", "password": "123456"})
    check("读者登录", code == 200 and "工作台" in html)
    code, html = rd.get("/catalog/search")
    check("读者可馆藏检索", code == 200 and "馆藏检索" in html)
    code, html = rd.get("/catalog/books/9787506001915")
    check("读者可查看书目详情", code == 200 and "活着" in html)
    code, html = rd.get("/oplog")
    check("读者访问操作日志 403", code == 403)
    code, html = rd.get("/reports/stock")
    check("读者访问馆藏统计报表 403", code == 403)
    code, html = rd.get("/reports/reading")
    check("读者访问借阅排行与推荐报表 403", code == 403)
    code, html = rd.post("/catalog/copies/%s/confirm-storage" % B14, {})
    check("读者执行馆藏写操作 403", code == 403)
    code, html = rd.get("/catalog/books/new")
    check("读者访问书目管理 403", code == 403)

    cat = Session()
    code, html = cat.post("/login", {"account": "lib_cat", "password": "123456"})
    check("编目管理员 lib_cat 登录", code == 200 and "工作台" in html)
    code, html = cat.get("/catalog/categories")
    check("编目管理员可维护分类", code == 200 and "中图法分类" in html)
    code, html = cat.post("/catalog/books/new", {"isbn": "978-7-04-000140-2", "title": "编译原理（第4版）", "author": "陈火旺 等", "publisher": "国防工业出版社", "pub_date": "2009-01-01", "category_code": "TP311", "price": "46.50", "summary": ""})
    check("编目管理员可新增/修改书目", "已更新" in html, flash_of(html))
    code, html = cat.get("/reports/stock")
    check("编目管理员可查看馆藏统计报表", code == 200 and "馆藏统计与流通率" in html)
    code, html = cat.get("/oplog")
    check("编目管理员无操作日志查看权限 403（仅系统管理员 log:view）", code == 403)

    print("\n结果：%s" % ("全部通过" if fails == 0 else "失败 %d 项" % fails))
    return 1 if fails else 0


if __name__ == "__main__":
    sys.exit(main())
