# -*- coding: utf-8 -*-
"""Flask 程序冒烟测试：用 urllib 模拟登录并遍历主要页面，检查 HTTP 状态与关键内容。"""
import re
import sys
import urllib.parse
import urllib.request
import http.cookiejar

BASE = "http://127.0.0.1:5000"


class Session:
    def __init__(self):
        self.cj = http.cookiejar.CookieJar()
        self.op = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(self.cj))

    def get(self, path):
        try:
            r = self.op.open(BASE + path)
            return r.status, r.read().decode("utf-8", "ignore")
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode("utf-8", "ignore")

    def post(self, path, data):
        body = urllib.parse.urlencode(data, doseq=True).encode("utf-8")
        try:
            r = self.op.open(BASE + path, body)
            return r.status, r.read().decode("utf-8", "ignore")
        except urllib.error.HTTPError as e:
            return e.code, e.read().decode("utf-8", "ignore")


def check(name, ok, extra=""):
    print(("  [OK] " if ok else "  [FAIL] ") + name + (" | " + extra if extra else ""))
    return ok


def main():
    fails = 0
    s = Session()
    code, html = s.get("/login")
    fails += not check("GET /login", code == 200 and "图书管理系统" in html)

    code, html = s.post("/login", {"account": "admin", "password": "admin123"})
    fails += not check("POST /login (admin)", code == 200 and "工作台" in html)

    pages = [
        ("/", ["工作台", "读者类型分布", "最近借书证变更"]),
        ("/users", ["用户账号管理", "批量分配角色"]),
        ("/users/new", ["新增用户账号"]),
        ("/users/5/edit", ["编辑用户信息"]),
        ("/roles", ["角色管理", "系统管理员"]),
        ("/roles/2", ["角色详情", "功能权限分配"]),
        ("/permissions", ["功能权限项", "reader:register"]),
        ("/readers", ["读者档案", "陈思远"]),
        ("/readers/new", ["读者注册与认证"]),
        ("/readers/R20260001", ["陈思远", "借阅权限", "读者画像", "读者标签"]),
        ("/readers/R20260001/edit", ["编辑读者信息"]),
        ("/cards", ["借书证管理", "C20260001"]),
        ("/cards/log", ["借书证变更日志"]),
        ("/rules", ["借阅规则管理", "可借图书类型"]),
        ("/penalties", ["处罚规则管理"]),
        ("/penalties?t=1&v=%E9%80%BE%E6%9C%9F&n=10&p=59.00", ["试算结果", "1.00"]),
        ("/tags", ["读者标签管理"]),
        ("/profiles", ["读者画像", "陈思远"]),
        ("/me", ["我的图书馆"]),
        ("/change-password", ["修改密码"]),
    ]
    for path, keys in pages:
        code, html = s.get(path)
        ok = code == 200 and all(k in html for k in keys)
        fails += not check("GET " + path, ok, "HTTP %s" % code)
        if "Traceback" in html or "Traceback (most recent" in html:
            print("     >>> 页面出现异常堆栈")

    # 403 控制：读者账号访问用户管理
    s2 = Session()
    s2.post("/login", {"account": "2023010101", "password": "123456"})
    code, html = s2.get("/users")
    fails += not check("读者访问 /users 应 403", code == 403)
    code, html = s2.get("/readers")
    fails += not check("读者访问 /readers 应重定向到 /me", code == 200 and "我的图书馆" in html)
    code, html = s2.get("/me")
    fails += not check("读者 /me 显示本人信息", code == 200 and "陈思远" in html and "R20260001" in html)
    code, html = s2.get("/readers/R20260002")
    fails += not check("读者查看他人档案应 403", code == 403)

    # 借书证号登录
    s3 = Session()
    code, html = s3.post("/login", {"account": "C20260001", "password": "123456"})
    fails += not check("借书证号 C20260001 登录", code == 200 and "我的图书馆" in html)

    print("\nFAILS =", fails)
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
