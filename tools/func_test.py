# -*- coding: utf-8 -*-
"""Flask 程序功能测试：模拟页面表单提交，验证各写操作（业务规则 / 存储过程 / 触发器）。"""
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


fails = 0


def check(name, ok, extra=""):
    global fails
    print(("  [OK] " if ok else "  [FAIL] ") + name + (" | " + extra if extra else ""))
    if not ok:
        fails += 1


def main():
    s = Session()
    s.post("/login", {"account": "admin", "password": "admin123"})

    # 1 借书证挂失 / 解挂（存储过程 + 触发器审计）
    code, html = s.post("/cards/C20260001/report-lost", {"reason": "读者到馆报失"})
    check("挂失 C20260001", "挂失成功" in html)
    code, html = s.get("/cards/log")
    check("日志出现挂失记录", "挂失" in html and "C20260001" in html)
    code, html = s.post("/cards/C20260001/unreport", {})
    check("解挂 C20260001", "解挂成功" in html)

    # 2 重复挂失应失败
    s.post("/cards/C20260001/report-lost", {"reason": "x"})
    code, html = s.post("/cards/C20260001/report-lost", {"reason": "x"})
    check("重复挂失被拒绝", "只有正常状态的借书证可以挂失" in html)
    s.post("/cards/C20260001/unreport", {})

    # 3 补办：有未还图书 → 拒绝
    code, html = s.post("/readers/R20260003/reissue", {})
    check("补办 R20260003 被拒绝(有未还)", "册图书未归还" in html)

    # 4 补办：已还清 → 成功
    code, html = s.post("/readers/R20260007/reissue", {})
    check("补办 R20260007 成功", "补办成功" in html)

    # 5 新读者注册（事务：账号+读者+借书证）
    code, html = s.post("/readers/new", {
        "reader_name": "测试读者", "gender": "女", "dept": "信息工程学院", "major": "通信工程",
        "class_name": "通信251", "campus_no": "2025010188", "phone": "13911112222",
        "type_id": "1", "password": "123456", "verified": "1"})
    check("注册新读者 2025010188", "注册成功" in html and "R2026" in html)
    code, html = s.post("/readers/new", {
        "reader_name": "重复读者", "gender": "男", "dept": "x", "major": "x", "class_name": "x",
        "campus_no": "2025010188", "phone": "", "type_id": "1", "password": "123456", "verified": "1"})
    check("重复学号注册被拒绝", "已存在用户账号" in html)
    code, html = s.post("/readers/new", {
        "reader_name": "未验证", "gender": "男", "dept": "x", "major": "x", "class_name": "x",
        "campus_no": "2025010177", "phone": "", "type_id": "1", "password": "123456", "verified": "0"})
    check("未通过身份验证被拒绝", "未通过身份验证" in html)

    # 6 调整读者类型
    code, html = s.post("/readers/R20260001/type", {"type_id": "2"})
    check("R20260001 调整为研究生", "调整为「研究生」" in html)
    code, html = s.post("/readers/R20260001/type", {"type_id": "1"})
    check("R20260001 调回本科生", "调整为「本科生」" in html)

    # 7 借阅规则修改（触发器校验）
    code, html = s.post("/rules/1/update", {"max_borrow": "6", "max_days": "30", "max_renew": "1",
                                            "renew_days": "15", "max_reserve": "2", "reserve_keep_days": "3",
                                            "remark": "全日制本科生"})
    check("修改本科生最大可借册数=6", "借阅规则已保存" in html)
    code, html = s.post("/rules/1/update", {"max_borrow": "5", "max_days": "999", "max_renew": "1",
                                            "renew_days": "15", "max_reserve": "2", "reserve_keep_days": "3",
                                            "remark": "全日制本科生"})
    check("非法借阅期限被触发器拒绝", "1~365" in html or "保存失败" in html)
    s.post("/rules/1/update", {"max_borrow": "5", "max_days": "30", "max_renew": "1",
                               "renew_days": "15", "max_reserve": "2", "reserve_keep_days": "3",
                               "remark": "全日制本科生"})

    # 8 可借图书分类
    code, html = s.post("/rules/4/categories", {"categories": ["I", "K", "Z"]})
    check("校外访客可借分类保持 3 类", "可借图书分类已更新" in html)

    # 9 处罚规则修改 + 非法值被拒
    code, html = s.post("/penalties/1/update", {"calc_mode": "按天", "rate": "0.10", "min_amount": "0",
                                                "max_amount": "50", "status": "1"})
    check("处罚规则保存", "处罚规则已更新" in html)
    code, html = s.post("/penalties/1/update", {"calc_mode": "按比例", "rate": "150", "min_amount": "0",
                                                "max_amount": "50", "status": "1"})
    check("比例>100% 被 CHECK/触发器拒绝", "保存失败" in html)
    s.post("/penalties/1/update", {"calc_mode": "按天", "rate": "0.10", "min_amount": "0",
                                   "max_amount": "50", "status": "1"})

    # 10 标签标注 / 移除
    code, html = s.post("/readers/R20260001/tags", {"tag_id": "7"})
    check("手动标注标签", "标签已标注" in html)
    code, html = s.post("/readers/R20260001/tags/7/delete", {})
    check("移除标签", "标签已移除" in html)

    # 11 用户停用/启用
    code, html = s.post("/users/14/toggle", {})
    check("停用用户 高梦琪", "已置为「停用」" in html)
    code, html = s.post("/users/14/toggle", {})
    check("重新启用用户", "已置为「正常」" in html)

    # 12 单个角色分配（已拥有应提示）
    code, html = s.post("/users/5/roles", {"role_id": "5"})
    check("重复分配角色提示", "已拥有此角色" in html)

    # 13 批量角色分配 → 撤销
    code, html = s.post("/users/batch-role", {"user_ids": ["5", "6"], "role_id": "5"})
    check("批量分配(已拥有→0条)", "新增 0 条" in html)
    code, html = s.get("/roles/5")
    check("角色详情可打开", code == 200 and "角色成员" in html)

    # 14 角色权限保存（流通管理员 13 项）
    code, html = s.post("/roles/3/perms", {"perm_ids": [str(i) for i in range(1, 33)]})
    check("保存角色权限(全选32项)", "共 32 项" in html)
    code, html = s.post("/roles/3/delete", {})
    check("删除内置角色被触发器拒绝", "内置角色不允许删除" in html)

    # 15 读者注销（前面注册的测试读者：无未还图书）
    code, html = s.get("/readers?kw=2025010188")
    import re
    m = re.search(r"(R2026\d{4})", html)
    rid = m.group(1) if m else None
    check("找到新注册读者", rid is not None, str(rid))
    if rid:
        code, html = s.post("/readers/%s/deregister" % rid, {})
        check("注销读者成功(级联失效)", "注销成功" in html and "已注销" in html)
        code, html = s.post("/readers/%s/reissue" % rid, {})
        check("已注销读者不能补办", "没有有效的借书证" in html or "不能补办" in html)

    # 16 有未还图书的读者注销应被拒绝
    code, html = s.post("/readers/R20260003/deregister", {})
    check("R20260003 注销被拒绝(有未还)", "册图书未归还" in html)

    # 17 画像刷新
    code, html = s.post("/readers/R20260004/profile/refresh", {})
    check("刷新画像 R20260004", "画像已刷新" in html)

    print("\nFAILS =", fails)
    sys.exit(1 if fails else 0)


if __name__ == "__main__":
    main()
