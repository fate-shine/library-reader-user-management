# -*- coding: utf-8 -*-
"""
图书管理系统 —— 第一部分：读者管理与用户管理
Flask + PyMySQL + MySQL 8.0
运行：  python app.py     （默认 http://127.0.0.1:5000）
"""
import os
from datetime import date

import pymysql
from flask import (Flask, abort, flash, g, redirect, render_template,
                   request, session, url_for)
from werkzeug.security import check_password_hash, generate_password_hash

from config import DB_CONFIG, APP_TITLE
from circulation_report import monthly_trend, parse_month, shift_month

app = Flask(__name__)
app.secret_key = "libmgmt-reader-user-2026"
app.jinja_env.trim_blocks = True
app.jinja_env.lstrip_blocks = True


# --------------------------------------------------------------------------
# 数据库访问
# --------------------------------------------------------------------------
def get_conn():
    if "conn" not in g:
        g.conn = pymysql.connect(autocommit=True, cursorclass=pymysql.cursors.DictCursor, **DB_CONFIG)
    return g.conn


@app.teardown_appcontext
def close_conn(exc):
    conn = g.pop("conn", None)
    if conn is not None:
        conn.close()


def q(sql, args=None):
    cur = get_conn().cursor()
    cur.execute(sql, args or ())
    rows = cur.fetchall()
    cur.close()
    return rows


def one(sql, args=None):
    rows = q(sql, args)
    return rows[0] if rows else None


def ex(sql, args=None):
    cur = get_conn().cursor()
    try:
        n = cur.execute(sql, args or ())
    finally:
        cur.close()
    return n


def call_proc(name, in_args, out_names):
    """调用带 OUT 参数的存储过程，返回 (ok, {out_name: value} / {'error': msg})"""
    conn = get_conn()
    cur = conn.cursor(pymysql.cursors.Cursor)
    placeholders = ",".join(["%s"] * len(in_args))
    outs = "".join([",@" + n for n in out_names])
    try:
        cur.execute("CALL %s(%s%s)" % (name, placeholders, outs), in_args)
        while cur.nextset():
            pass
        cur.execute("SELECT " + ",".join(["@" + n for n in out_names]))
        row = cur.fetchone()
        return True, dict(zip(out_names, row)) if row else {}
    except pymysql.MySQLError as e:
        msg = str(e.args[1]) if len(e.args) > 1 else str(e)
        return False, {"error": msg}
    finally:
        cur.close()


# --------------------------------------------------------------------------
# 登录态与权限
# --------------------------------------------------------------------------
@app.before_request
def load_login_user():
    g.user = None
    g.roles = []
    g.perms = []
    uid = session.get("uid")
    if uid:
        u = one("SELECT * FROM sys_user WHERE user_id=%s", (uid,))
        if u and u["status"] == "正常":
            g.user = u
            g.roles = q("""SELECT r.role_id, r.role_code, r.role_name
                             FROM sys_user_role ur JOIN sys_role r ON r.role_id = ur.role_id
                            WHERE ur.user_id = %s""", (uid,))
            g.perms = [x["perm_code"] for x in q("""
                SELECT DISTINCT p.perm_code
                  FROM sys_user_role ur
                  JOIN sys_role_permission rp ON rp.role_id = ur.role_id
                  JOIN sys_permission p ON p.perm_id = rp.perm_id
                 WHERE ur.user_id = %s AND p.status = 1""", (uid,))]


def login_required(fn):
    from functools import wraps

    @wraps(fn)
    def wrapper(*a, **kw):
        if not g.user:
            return redirect(url_for("login", next=request.path))
        return fn(*a, **kw)

    return wrapper


def perm_required(code):
    from functools import wraps

    def deco(fn):
        @wraps(fn)
        def wrapper(*a, **kw):
            if not g.user:
                return redirect(url_for("login", next=request.path))
            if code not in g.perms:
                abort(403)
            return fn(*a, **kw)

        return wrapper

    return deco


def is_staff():
    return ("reader:register" in g.perms) or ("user:view" in g.perms and "reader:edit" in g.perms)


@app.context_processor
def inject_globals():
    return dict(app_title=APP_TITLE, today=date.today())


@app.errorhandler(403)
def forbidden(e):
    return render_template("403.html"), 403


# --------------------------------------------------------------------------
# 登录 / 退出 / 修改密码
# --------------------------------------------------------------------------
@app.route("/login", methods=["GET", "POST"])
def login():
    if request.method == "POST":
        account = request.form.get("account", "").strip()
        pwd = request.form.get("password", "")
        ip = request.remote_addr or "-"
        u = one("SELECT * FROM sys_user WHERE login_name=%s", (account,))
        # 支持用"绑定的借书证号"登录
        if not u and account:
            card = one("SELECT user_id FROM library_card WHERE card_no=%s AND status='正常'", (account,))
            if card:
                u = one("SELECT * FROM sys_user WHERE user_id=%s", (card["user_id"],))
        if not u:
            ex("INSERT INTO login_log(login_name,result,ip,message) VALUES(%s,'失败',%s,%s)",
               (account, ip, "账号不存在"))
            flash("账号或密码错误，请重新输入", "error")
        elif u["status"] != "正常":
            ex("INSERT INTO login_log(login_name,user_id,result,ip,message) VALUES(%s,%s,'失败',%s,%s)",
               (account, u["user_id"], ip, "账号状态:" + u["status"]))
            flash("账号状态为「%s」，无法登录，请联系系统管理员" % u["status"], "error")
        elif not check_password_hash(u["password_hash"], pwd):
            ex("INSERT INTO login_log(login_name,user_id,result,ip,message) VALUES(%s,%s,'失败',%s,%s)",
               (account, u["user_id"], ip, "密码错误"))
            flash("账号或密码错误，请重新输入", "error")
        else:
            ex("UPDATE sys_user SET last_login_at=NOW() WHERE user_id=%s", (u["user_id"],))
            ex("INSERT INTO login_log(login_name,user_id,result,ip,message) VALUES(%s,%s,'成功',%s,%s)",
               (account, u["user_id"], ip, "登录成功"))
            session.clear()
            session["uid"] = u["user_id"]
            nxt = request.args.get("next") or request.form.get("next")
            return redirect(nxt if nxt and nxt.startswith("/") else url_for("dashboard"))
    return render_template("login.html")


@app.route("/logout")
def logout():
    session.clear()
    flash("已安全退出", "success")
    return redirect(url_for("login"))


@app.route("/change-password", methods=["GET", "POST"])
@login_required
def change_password():
    if request.method == "POST":
        old = request.form.get("old", "")
        new = request.form.get("new", "")
        new2 = request.form.get("new2", "")
        if not check_password_hash(g.user["password_hash"], old):
            flash("当前密码验证失败，不能修改", "error")
        elif len(new) < 6:
            flash("新密码长度不能少于 6 位", "error")
        elif new != new2:
            flash("两次输入的新密码不一致", "error")
        else:
            ex("UPDATE sys_user SET password_hash=%s WHERE user_id=%s",
               (generate_password_hash(new, method="pbkdf2:sha256"), g.user["user_id"]))
            flash("密码修改成功，下次登录请使用新密码", "success")
            return redirect(url_for("dashboard"))
    return render_template("change_password.html")


# --------------------------------------------------------------------------
# 工作台
# --------------------------------------------------------------------------
@app.route("/")
@login_required
def dashboard():
    if not is_staff():
        return redirect(url_for("me"))
    stats = one("""
        SELECT
          (SELECT COUNT(*) FROM reader WHERE status='正常')                        AS reader_ok,
          (SELECT COUNT(*) FROM reader WHERE status='注销')                        AS reader_out,
          (SELECT COUNT(*) FROM sys_user WHERE status='正常')                      AS user_ok,
          (SELECT COUNT(*) FROM library_card WHERE status='正常')                  AS card_ok,
          (SELECT COUNT(*) FROM library_card WHERE status='挂失')                  AS card_lost,
          (SELECT COUNT(*) FROM library_card WHERE status='补办中')                AS card_reissue,
          (SELECT COUNT(*) FROM sys_role)                                          AS role_cnt,
          (SELECT COUNT(*) FROM tag WHERE status=1)                                AS tag_cnt,
          (SELECT COUNT(*) FROM reader_type WHERE status=1)                        AS type_cnt
    """)
    logs = q("""SELECT * FROM v_card_event_log ORDER BY event_id DESC LIMIT 8""")
    outstanding = q("""SELECT * FROM v_reader_outstanding
                        WHERE unreturned_count > 0 OR unpaid_count > 0
                        ORDER BY unpaid_count DESC, unreturned_count DESC LIMIT 6""")
    type_stat = q("""
        SELECT rt.type_name, COUNT(r.reader_id) AS cnt
          FROM reader_type rt LEFT JOIN reader r ON r.type_id = rt.type_id AND r.status='正常'
         GROUP BY rt.type_id, rt.type_name ORDER BY rt.type_id""")
    return render_template("dashboard.html", stats=stats, logs=logs,
                           outstanding=outstanding, type_stat=type_stat)


# --------------------------------------------------------------------------
# 用户管理
# --------------------------------------------------------------------------
@app.route("/users")
@perm_required("user:view")
def users():
    kw = request.args.get("kw", "").strip()
    status = request.args.get("status", "").strip()
    sql = "SELECT * FROM v_user_detail WHERE 1=1"
    args = []
    if kw:
        sql += " AND (login_name LIKE %s OR real_name LIKE %s OR phone LIKE %s OR email LIKE %s)"
        like = "%" + kw + "%"
        args += [like, like, like, like]
    if status:
        sql += " AND status = %s"
        args.append(status)
    sql += " ORDER BY user_id"
    rows = q(sql, args)
    roles = q("SELECT * FROM sys_role WHERE status=1 ORDER BY role_id")
    return render_template("users.html", rows=rows, roles=roles, kw=kw, status=status)


@app.route("/users/new", methods=["GET", "POST"])
@perm_required("user:add")
def user_new():
    roles = q("SELECT * FROM sys_role WHERE status=1 ORDER BY role_id")
    if request.method == "POST":
        f = request.form
        real_name = f.get("real_name", "").strip()
        login_name = f.get("login_name", "").strip()
        pwd = f.get("password", "")
        if not real_name or not login_name or len(pwd) < 6:
            flash("姓名、登录账号必填，初始密码不少于 6 位", "error")
        elif one("SELECT 1 AS x FROM sys_user WHERE login_name=%s", (login_name,)):
            flash("登录账号「%s」已存在，不能重复建档" % login_name, "error")
        else:
            try:
                ex("""INSERT INTO sys_user(login_name,password_hash,real_name,identity_type,phone,email,status,campus_uid)
                      VALUES(%s,%s,%s,%s,%s,%s,'正常',%s)""",
                   (login_name, generate_password_hash(pwd, method="pbkdf2:sha256"), real_name,
                    f.get("identity_type", "学生"), f.get("phone") or None, f.get("email") or None,
                    f.get("campus_uid") or None))
                new_id = one("SELECT LAST_INSERT_ID() AS id")["id"]
                rid = f.get("role_id")
                if rid:
                    ex("INSERT IGNORE INTO sys_user_role(user_id,role_id,assigned_by) VALUES(%s,%s,%s)",
                       (new_id, rid, g.user["login_name"]))
                flash("用户建档成功（用户编号 %s），已同步记录登录日志与角色授权" % new_id, "success")
                return redirect(url_for("users"))
            except pymysql.MySQLError as e:
                flash("建档失败：" + (e.args[1] if len(e.args) > 1 else str(e)), "error")
    return render_template("user_form.html", mode="new", user=None, roles=roles)


@app.route("/users/<int:uid>/edit", methods=["GET", "POST"])
@perm_required("user:edit")
def user_edit(uid):
    u = one("SELECT * FROM sys_user WHERE user_id=%s", (uid,))
    if not u:
        abort(404)
    if request.method == "POST":
        f = request.form
        try:
            ex("""UPDATE sys_user SET real_name=%s, identity_type=%s, phone=%s, email=%s, campus_uid=%s
                  WHERE user_id=%s""",
               (f.get("real_name", "").strip(), f.get("identity_type", u["identity_type"]),
                f.get("phone") or None, f.get("email") or None, f.get("campus_uid") or None, uid))
            flash("用户信息已更新", "success")
            return redirect(url_for("users"))
        except pymysql.MySQLError as e:
            flash("更新失败：" + (e.args[1] if len(e.args) > 1 else str(e)), "error")
    return render_template("user_form.html", mode="edit", user=u, roles=[])


@app.route("/users/<int:uid>/toggle", methods=["POST"])
@perm_required("user:edit")
def user_toggle(uid):
    u = one("SELECT * FROM sys_user WHERE user_id=%s", (uid,))
    if not u:
        abort(404)
    if u["status"] == "注销":
        flash("该账号已随读者注销而失效，不能直接启用", "error")
    else:
        new = "停用" if u["status"] == "正常" else "正常"
        ex("UPDATE sys_user SET status=%s WHERE user_id=%s", (new, uid))
        flash("账号「%s」已置为「%s」" % (u["login_name"], new), "success")
    return redirect(request.referrer or url_for("users"))


@app.route("/users/<int:uid>/roles", methods=["POST"])
@perm_required("user:assign_role")
def user_grant_role(uid):
    rid = request.form.get("role_id")
    if not rid:
        flash("请选择要分配的角色", "error")
        return redirect(request.referrer or url_for("users"))
    ok, res = call_proc("sp_grant_role", (uid, int(rid), g.user["login_name"]), ("msg",))
    flash(res.get("msg") or res.get("error", "操作失败"), "success" if ok else "error")
    return redirect(request.referrer or url_for("users"))


@app.route("/users/<int:uid>/roles/<int:rid>/delete", methods=["POST"])
@perm_required("user:assign_role")
def user_revoke_role(uid, rid):
    ex("DELETE FROM sys_user_role WHERE user_id=%s AND role_id=%s", (uid, rid))
    flash("已撤销该用户的角色授权", "success")
    return redirect(request.referrer or url_for("users"))


@app.route("/users/batch-role", methods=["POST"])
@perm_required("user:assign_role")
def user_batch_role():
    ids = request.form.getlist("user_ids")
    rid = request.form.get("role_id")
    if not ids or not rid:
        flash("请勾选用户并选择角色", "error")
        return redirect(url_for("users"))
    ok, res = call_proc("sp_batch_grant_role",
                        (int(rid), ",".join(ids), g.user["login_name"]), ("cnt", "msg"))
    flash(res.get("msg") or res.get("error", "操作失败"), "success" if ok else "error")
    return redirect(url_for("users"))


# --------------------------------------------------------------------------
# 角色 / 功能权限
# --------------------------------------------------------------------------
@app.route("/roles")
@perm_required("role:view")
def roles():
    rows = q("SELECT * FROM v_role_detail ORDER BY role_id")
    return render_template("roles.html", rows=rows)


@app.route("/roles/new", methods=["POST"])
@perm_required("role:manage")
def role_new():
    f = request.form
    name = f.get("role_name", "").strip()
    code = f.get("role_code", "").strip()
    if not name or not code:
        flash("角色名称与角色编码必填", "error")
    else:
        try:
            ex("INSERT INTO sys_role(role_code,role_name,description) VALUES(%s,%s,%s)",
               (code, name, f.get("description") or None))
            flash("角色「%s」创建成功，请继续为其分配功能权限" % name, "success")
        except pymysql.MySQLError as e:
            flash("创建失败：" + (e.args[1] if len(e.args) > 1 else str(e)), "error")
    return redirect(url_for("roles"))


@app.route("/roles/<int:rid>")
@perm_required("role:view")
def role_detail(rid):
    role = one("SELECT * FROM v_role_detail WHERE role_id=%s", (rid,))
    if not role:
        abort(404)
    perms = q("SELECT * FROM sys_permission WHERE status=1 ORDER BY module, perm_id")
    mine = {x["perm_id"] for x in q("SELECT perm_id FROM sys_role_permission WHERE role_id=%s", (rid,))}
    modules = []
    for p in perms:
        if not modules or modules[-1]["name"] != p["module"]:
            modules.append({"name": p["module"], "perms": []})
        modules[-1]["perms"].append(p)
    members = q("""SELECT u.user_id, u.login_name, u.real_name, u.status, ur.assigned_at
                     FROM sys_user_role ur JOIN sys_user u ON u.user_id = ur.user_id
                    WHERE ur.role_id=%s ORDER BY u.user_id""", (rid,))
    return render_template("role_detail.html", role=role, modules=modules, mine=mine, members=members)


@app.route("/roles/<int:rid>/update", methods=["POST"])
@perm_required("role:manage")
def role_update(rid):
    f = request.form
    try:
        ex("UPDATE sys_role SET role_name=%s, description=%s, status=%s WHERE role_id=%s",
           (f.get("role_name", "").strip(), f.get("description") or None,
            int(f.get("status", 1)), rid))
        flash("角色信息已保存", "success")
    except pymysql.MySQLError as e:
        flash("保存失败：" + (e.args[1] if len(e.args) > 1 else str(e)), "error")
    return redirect(url_for("role_detail", rid=rid))


@app.route("/roles/<int:rid>/perms", methods=["POST"])
@perm_required("perm:assign")
def role_perms(rid):
    ids = request.form.getlist("perm_ids")
    conn = get_conn()
    cur = conn.cursor()
    try:
        conn.begin()
        cur.execute("DELETE FROM sys_role_permission WHERE role_id=%s", (rid,))
        for pid in ids:
            cur.execute("INSERT INTO sys_role_permission(role_id,perm_id,granted_by) VALUES(%s,%s,%s)",
                        (rid, int(pid), g.user["login_name"]))
        conn.commit()
        flash("已保存该角色的功能权限（共 %d 项）" % len(ids), "success")
    except pymysql.MySQLError as e:
        conn.rollback()
        flash("保存失败：" + (e.args[1] if len(e.args) > 1 else str(e)), "error")
    finally:
        cur.close()
    return redirect(url_for("role_detail", rid=rid))


@app.route("/roles/<int:rid>/delete", methods=["POST"])
@perm_required("role:manage")
def role_delete(rid):
    try:
        ex("DELETE FROM sys_role WHERE role_id=%s", (rid,))
        flash("角色已删除", "success")
    except pymysql.MySQLError as e:
        flash("删除被拒绝：" + (e.args[1] if len(e.args) > 1 else str(e)), "error")
    return redirect(url_for("roles"))


@app.route("/permissions")
@perm_required("perm:view")
def permissions():
    perms = q("SELECT * FROM sys_permission ORDER BY module, perm_id")
    modules = []
    for p in perms:
        if not modules or modules[-1]["name"] != p["module"]:
            modules.append({"name": p["module"], "perms": []})
        modules[-1]["perms"].append(p)
    return render_template("permissions.html", modules=modules)


# --------------------------------------------------------------------------
# 读者管理
# --------------------------------------------------------------------------
@app.route("/readers")
@perm_required("reader:view")
def readers():
    if "reader:register" not in g.perms:
        return redirect(url_for("me"))
    kw = request.args.get("kw", "").strip()
    tid = request.args.get("type", "").strip()
    status = request.args.get("status", "").strip()
    sql = "SELECT * FROM v_reader_detail WHERE 1=1"
    args = []
    if kw:
        sql += " AND (reader_id LIKE %s OR reader_name LIKE %s OR campus_no LIKE %s OR dept LIKE %s)"
        like = "%" + kw + "%"
        args += [like, like, like, like]
    if tid:
        sql += " AND type_id=%s"
        args.append(tid)
    if status:
        sql += " AND reader_status=%s"
        args.append(status)
    sql += " ORDER BY reader_id"
    rows = q(sql, args)
    types = q("SELECT * FROM reader_type ORDER BY type_id")
    return render_template("readers.html", rows=rows, types=types, kw=kw, tid=tid, status=status)


@app.route("/readers/new", methods=["GET", "POST"])
@perm_required("reader:register")
def reader_new():
    types = q("SELECT * FROM reader_type WHERE status=1 ORDER BY type_id")
    if request.method == "POST":
        f = request.form
        if f.get("verified") != "1":
            flash("未通过身份验证，不能完成注册", "error")
            return render_template("reader_register.html", types=types)
        args = (f.get("reader_name", "").strip(), f.get("gender", "未知"), f.get("dept") or None,
                f.get("major") or None, f.get("class_name") or None, f.get("campus_no", "").strip(),
                f.get("phone") or None, int(f.get("type_id", 1)),
                generate_password_hash(f.get("password", "123456"), method="pbkdf2:sha256"),
                g.user["login_name"])
        ok, res = call_proc("sp_register_reader", args, ("reader_id", "card_no", "msg"))
        if ok and res.get("reader_id"):
            flash(res["msg"] + "（读者编号 %s，借书证号 %s）" % (res["reader_id"], res["card_no"]), "success")
            return redirect(url_for("reader_detail", rid=res["reader_id"]))
        flash(res.get("msg") or res.get("error", "注册失败"), "error")
    return render_template("reader_register.html", types=types)


@app.route("/readers/<rid>")
@perm_required("reader:view")
def reader_detail(rid):
    r = one("SELECT * FROM v_reader_detail WHERE reader_id=%s", (rid,))
    if not r:
        abort(404)
    if "reader:register" not in g.perms and r["user_id"] != g.user["user_id"]:
        abort(403)
    right = one("SELECT * FROM v_reader_borrow_right WHERE reader_id=%s", (rid,))
    out = one("SELECT * FROM v_reader_outstanding WHERE reader_id=%s", (rid,))
    prof = one("SELECT * FROM reader_profile WHERE reader_id=%s", (rid,))
    tags = q("""SELECT t.tag_id, t.tag_name, t.tag_category, rt.source, rt.tagged_by, rt.tagged_at
                  FROM reader_tag rt JOIN tag t ON t.tag_id = rt.tag_id
                 WHERE rt.reader_id=%s ORDER BY t.tag_id""", (rid,))
    all_tags = q("SELECT * FROM tag WHERE status=1 ORDER BY tag_id")
    types = q("SELECT * FROM reader_type WHERE status=1 ORDER BY type_id")
    events = q("SELECT * FROM v_card_event_log WHERE reader_id=%s ORDER BY event_id DESC LIMIT 10", (rid,))
    return render_template("reader_detail.html", r=r, right=right, out=out, prof=prof,
                           tags=tags, all_tags=all_tags, types=types, events=events)


@app.route("/readers/<rid>/edit", methods=["GET", "POST"])
@perm_required("reader:edit")
def reader_edit(rid):
    r = one("SELECT * FROM v_reader_detail WHERE reader_id=%s", (rid,))
    if not r:
        abort(404)
    if request.method == "POST":
        f = request.form
        try:
            ex("""UPDATE reader SET reader_name=%s, gender=%s, dept=%s, major=%s, class_name=%s,
                         phone=%s, email=%s WHERE reader_id=%s""",
               (f.get("reader_name", "").strip(), f.get("gender", "未知"), f.get("dept") or None,
                f.get("major") or None, f.get("class_name") or None, f.get("phone") or None,
                f.get("email") or None, rid))
            ex("UPDATE sys_user SET real_name=%s, phone=%s WHERE user_id=%s",
               (f.get("reader_name", "").strip(), f.get("phone") or None, r["user_id"]))
            flash("读者信息已更新", "success")
            return redirect(url_for("reader_detail", rid=rid))
        except pymysql.MySQLError as e:
            flash("更新失败：" + (e.args[1] if len(e.args) > 1 else str(e)), "error")
    return render_template("reader_edit.html", r=r)


@app.route("/readers/<rid>/deregister", methods=["POST"])
@perm_required("reader:deregister")
def reader_deregister(rid):
    ok, res = call_proc("sp_deregister_reader", (rid, g.user["login_name"]), ("msg",))
    flash(res.get("msg") or res.get("error", "操作失败"), "success" if ok else "error")
    return redirect(url_for("reader_detail", rid=rid))


@app.route("/readers/<rid>/type", methods=["POST"])
@perm_required("reader:edit")
def reader_change_type(rid):
    tid = request.form.get("type_id")
    if not tid:
        flash("请选择读者类型", "error")
    else:
        ok, res = call_proc("sp_change_reader_type", (rid, int(tid), g.user["login_name"]), ("msg",))
        flash(res.get("msg") or res.get("error", "操作失败"), "success" if ok else "error")
    return redirect(url_for("reader_detail", rid=rid))


@app.route("/readers/<rid>/reissue", methods=["POST"])
@perm_required("card:reissue")
def reader_reissue(rid):
    ok, res = call_proc("sp_reissue_card", (rid, g.user["login_name"]), ("new_card", "msg"))
    flash(res.get("msg") or res.get("error", "操作失败"), "success" if ok else "error")
    return redirect(url_for("reader_detail", rid=rid))


@app.route("/readers/<rid>/profile/refresh", methods=["POST"])
@perm_required("profile:refresh")
def reader_refresh_profile(rid):
    ok, res = call_proc("sp_refresh_profile", (rid,), ("msg",))
    flash(res.get("msg") or res.get("error", "操作失败"), "success" if ok else "error")
    return redirect(request.referrer or url_for("reader_detail", rid=rid))


@app.route("/readers/<rid>/tags", methods=["POST"])
@perm_required("tag:assign")
def reader_add_tag(rid):
    tid = request.form.get("tag_id")
    if tid:
        ex("INSERT IGNORE INTO reader_tag(reader_id,tag_id,source,tagged_by) VALUES(%s,%s,'手动',%s)",
           (rid, int(tid), g.user["login_name"]))
        flash("标签已标注为读者", "success")
    return redirect(request.referrer or url_for("reader_detail", rid=rid))


@app.route("/readers/<rid>/tags/<int:tid>/delete", methods=["POST"])
@perm_required("tag:assign")
def reader_del_tag(rid, tid):
    ex("DELETE FROM reader_tag WHERE reader_id=%s AND tag_id=%s", (rid, tid))
    flash("标签已移除", "success")
    return redirect(request.referrer or url_for("reader_detail", rid=rid))


# --------------------------------------------------------------------------
# 借书证
# --------------------------------------------------------------------------
@app.route("/cards")
@perm_required("card:view")
def cards():
    status = request.args.get("status", "").strip()
    kw = request.args.get("kw", "").strip()
    sql = "SELECT * FROM v_card_status WHERE 1=1"
    args = []
    if status:
        sql += " AND status=%s"
        args.append(status)
    if kw:
        sql += " AND (card_no LIKE %s OR reader_name LIKE %s OR reader_id LIKE %s)"
        like = "%" + kw + "%"
        args += [like, like, like]
    sql += " ORDER BY reader_id, card_no"
    rows = q(sql, args)
    return render_template("cards.html", rows=rows, status=status, kw=kw)


@app.route("/cards/<card_no>/report-lost", methods=["POST"])
@perm_required("card:report_lost")
def card_report_lost(card_no):
    reason = request.form.get("reason", "").strip() or "读者报失"
    ok, res = call_proc("sp_report_card_lost", (card_no, g.user["login_name"], reason), ("msg",))
    flash(res.get("msg") or res.get("error", "操作失败"), "success" if ok else "error")
    return redirect(request.referrer or url_for("cards"))


@app.route("/cards/<card_no>/unreport", methods=["POST"])
@perm_required("card:report_lost")
def card_unreport(card_no):
    ok, res = call_proc("sp_unreport_card", (card_no, g.user["login_name"]), ("msg",))
    flash(res.get("msg") or res.get("error", "操作失败"), "success" if ok else "error")
    return redirect(request.referrer or url_for("cards"))


@app.route("/cards/log")
@perm_required("card:view")
def card_log():
    rows = q("SELECT * FROM v_card_event_log ORDER BY event_id DESC LIMIT 100")
    return render_template("card_log.html", rows=rows)


# --------------------------------------------------------------------------
# 借阅规则 / 处罚规则
# --------------------------------------------------------------------------
@app.route("/rules")
@perm_required("rule:view")
def rules():
    types = q("SELECT * FROM v_reader_type_rule ORDER BY type_id")
    cats = q("SELECT * FROM book_category ORDER BY category_code")
    chosen = {}
    for x in q("SELECT * FROM reader_type_category"):
        chosen.setdefault(x["type_id"], set()).add(x["category_code"])
    return render_template("rules.html", types=types, cats=cats, chosen=chosen)


@app.route("/rules/<int:tid>/update", methods=["POST"])
@perm_required("rule:manage")
def rule_update(tid):
    f = request.form
    try:
        ex("""UPDATE reader_type SET max_borrow=%s, max_days=%s, max_renew=%s, renew_days=%s,
                     max_reserve=%s, reserve_keep_days=%s, remark=%s WHERE type_id=%s""",
           (int(f.get("max_borrow", 5)), int(f.get("max_days", 30)), int(f.get("max_renew", 1)),
            int(f.get("renew_days", 15)), int(f.get("max_reserve", 2)), int(f.get("reserve_keep_days", 3)),
            f.get("remark") or None, tid))
        flash("借阅规则已保存并即时生效（触发器已校验参数合法性）", "success")
    except pymysql.MySQLError as e:
        flash("保存失败：" + (e.args[1] if len(e.args) > 1 else str(e)), "error")
    return redirect(url_for("rules"))


@app.route("/rules/<int:tid>/categories", methods=["POST"])
@perm_required("rule:manage")
def rule_categories(tid):
    codes = request.form.getlist("categories")
    conn = get_conn()
    cur = conn.cursor()
    try:
        conn.begin()
        cur.execute("DELETE FROM reader_type_category WHERE type_id=%s", (tid,))
        for c in codes:
            cur.execute("INSERT INTO reader_type_category(type_id,category_code) VALUES(%s,%s)", (tid, c))
        conn.commit()
        flash("可借图书分类已更新（共 %d 类）" % len(codes), "success")
    except pymysql.MySQLError as e:
        conn.rollback()
        flash("保存失败：" + (e.args[1] if len(e.args) > 1 else str(e)), "error")
    finally:
        cur.close()
    return redirect(url_for("rules"))


@app.route("/penalties")
@perm_required("rule:view")
def penalties():
    rows = q("SELECT * FROM v_penalty_detail ORDER BY type_id, rule_id")
    types = q("SELECT * FROM reader_type ORDER BY type_id")
    calc = None
    calc_type = calc_violation = ""
    calc_n = request.args.get("n", "10")
    calc_p = request.args.get("p", "59.00")
    if request.args.get("t") and request.args.get("v"):
        t = int(request.args["t"])
        v = request.args["v"]
        info = one("SELECT type_name FROM reader_type WHERE type_id=%s", (t,))
        calc_type = info["type_name"] if info else "-"
        calc_violation = v
        try:
            calc = one("SELECT fn_calc_penalty(%s,%s,%s,%s) AS amt", (t, v, float(calc_n or 0), float(calc_p or 0)))["amt"]
        except Exception:
            calc = None
    return render_template("penalties.html", rows=rows, types=types, calc=calc,
                           calc_type=calc_type, calc_violation=calc_violation,
                           calc_n=calc_n, calc_p=calc_p)


@app.route("/penalties/<int:pid>/update", methods=["POST"])
@perm_required("penalty:manage")
def penalty_update(pid):
    f = request.form
    try:
        ex("""UPDATE penalty_rule SET calc_mode=%s, rate=%s, min_amount=%s, max_amount=%s, status=%s
              WHERE rule_id=%s""",
           (f.get("calc_mode"), float(f.get("rate", 0)), float(f.get("min_amount") or 0),
            float(f.get("max_amount")) if f.get("max_amount") else None, int(f.get("status", 1)), pid))
        flash("处罚规则已更新", "success")
    except pymysql.MySQLError as e:
        flash("保存失败：" + (e.args[1] if len(e.args) > 1 else str(e)), "error")
    return redirect(url_for("penalties"))


# --------------------------------------------------------------------------
# 标签 / 画像
# --------------------------------------------------------------------------
@app.route("/tags")
@perm_required("tag:manage")
def tags():
    rows = q("""SELECT t.*, (SELECT COUNT(*) FROM reader_tag rt WHERE rt.tag_id=t.tag_id) AS used
                  FROM tag t ORDER BY t.tag_id""")
    return render_template("tags.html", rows=rows)


@app.route("/tags/new", methods=["POST"])
@perm_required("tag:manage")
def tag_new():
    f = request.form
    name = f.get("tag_name", "").strip()
    if not name:
        flash("标签名称不能为空", "error")
    else:
        try:
            ex("INSERT INTO tag(tag_name,tag_category,description) VALUES(%s,%s,%s)",
               (name, f.get("tag_category", "兴趣标签"), f.get("description") or None))
            flash("标签「%s」已创建" % name, "success")
        except pymysql.MySQLError as e:
            flash("创建失败：" + (e.args[1] if len(e.args) > 1 else str(e)), "error")
    return redirect(url_for("tags"))


@app.route("/tags/<int:tid>/update", methods=["POST"])
@perm_required("tag:manage")
def tag_update(tid):
    f = request.form
    try:
        ex("UPDATE tag SET tag_name=%s, tag_category=%s, description=%s, status=%s WHERE tag_id=%s",
           (f.get("tag_name", "").strip(), f.get("tag_category"), f.get("description") or None,
            int(f.get("status", 1)), tid))
        flash("标签已更新", "success")
    except pymysql.MySQLError as e:
        flash("更新失败：" + (e.args[1] if len(e.args) > 1 else str(e)), "error")
    return redirect(url_for("tags"))


@app.route("/tags/<int:tid>/delete", methods=["POST"])
@perm_required("tag:manage")
def tag_delete(tid):
    try:
        ex("DELETE FROM tag WHERE tag_id=%s", (tid,))
        flash("标签已删除（关联的读者标签同步解除）", "success")
    except pymysql.MySQLError as e:
        flash("删除失败：" + (e.args[1] if len(e.args) > 1 else str(e)), "error")
    return redirect(url_for("tags"))


@app.route("/profiles")
@perm_required("profile:view")
def profiles():
    rows = q("""SELECT r.reader_id, r.reader_name, r.dept, rt.type_name,
                       p.borrow_total, p.year_borrow, p.prefer_category, p.avg_days, p.late_count, p.profile_text,
                       IFNULL((SELECT GROUP_CONCAT(t.tag_name ORDER BY t.tag_id SEPARATOR '、')
                                 FROM reader_tag rtg JOIN tag t ON t.tag_id=rtg.tag_id
                                WHERE rtg.reader_id=r.reader_id), '') AS tag_list
                  FROM reader r
                  JOIN reader_type rt ON rt.type_id = r.type_id
                  LEFT JOIN reader_profile p ON p.reader_id = r.reader_id
                 WHERE r.status = '正常'
                 ORDER BY r.reader_id""")
    return render_template("profiles.html", rows=rows)


# --------------------------------------------------------------------------
# 读者自助
# --------------------------------------------------------------------------
@app.route("/reports/circulation")
@perm_required("report:view")
def circulation_report():
    current = date.today().replace(day=1)
    start = request.args.get("start", shift_month(current, -11).strftime("%Y-%m"))
    end = request.args.get("end", current.strftime("%Y-%m"))
    category = request.args.get("category", "").strip()
    categories = q("SELECT category_code, category_name FROM book_category ORDER BY category_code")
    if category and category not in {c["category_code"] for c in categories}:
        abort(400, "分类不存在")
    try:
        monthly_trend({}, start, end)  # validate before querying
        first = shift_month(parse_month(start), -12)
        after_last = shift_month(parse_month(end), 1)
    except ValueError as exc:
        abort(400, str(exc))
    sql = """SELECT DATE_FORMAT(borrow_date, '%%Y-%%m') AS ym, COUNT(*) AS amount
               FROM borrow_record WHERE borrow_date >= %s AND borrow_date < %s"""
    args = [first, after_last]
    if category:
        sql += " AND category_code = %s"
        args.append(category)
    sql += " GROUP BY DATE_FORMAT(borrow_date, '%%Y-%%m')"
    counts = {row["ym"]: row["amount"] for row in q(sql, args)}
    rows = monthly_trend(counts, start, end)
    return render_template("circulation_report.html", rows=rows, start=start, end=end,
                           category=category, categories=categories,
                           max_count=max((r["count"] for r in rows), default=0))


@app.route("/me")
@login_required
def me():
    r = one("SELECT * FROM v_reader_detail WHERE user_id=%s", (g.user["user_id"],))
    if not r:
        return render_template("me.html", r=None, right=None, tags=[], prof=None, events=[])
    right = one("SELECT * FROM v_reader_borrow_right WHERE reader_id=%s", (r["reader_id"],))
    prof = one("SELECT * FROM reader_profile WHERE reader_id=%s", (r["reader_id"],))
    tags = q("""SELECT t.tag_name, t.tag_category, rt.source
                  FROM reader_tag rt JOIN tag t ON t.tag_id=rt.tag_id
                 WHERE rt.reader_id=%s ORDER BY t.tag_id""", (r["reader_id"],))
    events = q("SELECT * FROM v_card_event_log WHERE reader_id=%s ORDER BY event_id DESC LIMIT 10",
               (r["reader_id"],))
    return render_template("me.html", r=r, right=right, tags=tags, prof=prof, events=events)


if __name__ == "__main__":
    port = int(os.environ.get("APP_PORT", "5000"))
    app.run(host="127.0.0.1", port=port, debug=False)
