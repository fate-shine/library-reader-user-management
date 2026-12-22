# -*- coding: utf-8 -*-
"""
图书管理系统 —— 第一部分：读者管理与用户管理
Flask + PyMySQL + MySQL 8.0
运行：  python app.py     （默认 http://127.0.0.1:5000）
"""
import csv
import io
import os
from datetime import date, datetime

import pymysql
from flask import (Flask, Response, abort, flash, g, jsonify, redirect,
                   render_template, request, session, url_for)
from werkzeug.security import check_password_hash, generate_password_hash

from config import DB_CONFIG, APP_TITLE
from circulation_report import monthly_trend, parse_month, shift_month
from inventory_report import (build_category_tree, descendants, isbn13_valid,
                              normalize_isbn, stock_rate_rows, with_share)

app = Flask(__name__)
app.secret_key = os.environ.get("LIBDB_SECRET_KEY") or os.urandom(32)
app.jinja_env.trim_blocks = True
app.jinja_env.lstrip_blocks = True

# 馆藏单册状态字典（与 book_copy.status 枚举一致）
COPY_STATUSES = [
    ("PENDING_STORAGE", "待入库", "b-gray"),
    ("PENDING_SHELF", "待上架", "b-orange"),
    ("ON_SHELF", "在架", "b-green"),
    ("BORROWED", "借出", "b-blue"),
    ("RESERVED", "预约保留", "b-purple"),
    ("PENDING_REPAIR", "待修复", "b-orange"),
    ("LOST", "丢失", "b-red"),
    ("DAMAGED", "损坏", "b-red"),
    ("REMOVED", "已注销", "b-gray"),
]
COPY_STATUS_MAP = {code: (name, cls) for code, name, cls in COPY_STATUSES}
MOVE_TYPE_NAMES = {"PUT_ON": "上架", "MOVE": "移架", "TAKE_OFF": "下架", "REMOVE": "注销"}


def copy_status_name(code):
    return COPY_STATUS_MAP.get(code, (code or "-", "b-gray"))[0]


def copy_status_class(code):
    return COPY_STATUS_MAP.get(code, (code, "b-gray"))[1]


def move_type_name(code):
    return MOVE_TYPE_NAMES.get(code, code or "-")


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


def log_op(action, object_type, object_key=None, detail=None, result="SUCCESS"):
    """写公共操作日志（sys_operation_log 只追加）。日志写入失败不影响主业务。"""
    try:
        u = getattr(g, "user", None)
        ex("""INSERT INTO sys_operation_log
                (user_id, actor_name, action, object_type, object_key, result, detail)
              VALUES (%s, %s, %s, %s, %s, %s, %s)""",
           (u["user_id"] if u else None, u["real_name"] if u else None, action, object_type,
            None if object_key is None else str(object_key)[:100], result,
            None if detail is None else str(detail)[:500]))
    except Exception as e:  # 日志异常不得阻断业务
        app.logger.warning("写操作日志失败：%s", e)


def run_proc(name, in_args, out_names):
    """调用本模块新增的存储过程：失败时过程内 SIGNAL 45000，消息直接提示到页面。"""
    ok, res = call_proc(name, in_args, out_names)
    if ok:
        msg = res.get("msg") or "操作成功"
    else:
        msg = res.get("error") or "操作失败"
    flash(msg, "success" if ok else "error")
    return ok, res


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
                            WHERE ur.user_id = %s AND r.status = 1""", (uid,))
            g.perms = [x["perm_code"] for x in q("""
                SELECT DISTINCT p.perm_code
                  FROM sys_user_role ur
                  JOIN sys_role_permission rp ON rp.role_id = ur.role_id
                  JOIN sys_role r ON r.role_id = ur.role_id AND r.status = 1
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
    return dict(app_title=APP_TITLE, today=date.today(),
                copy_statuses=COPY_STATUSES, copy_status_name=copy_status_name,
                copy_status_class=copy_status_class, move_type_name=move_type_name)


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
        if not u and account:
            u = one("SELECT * FROM sys_user WHERE campus_uid=%s", (account,))
        # 借书证登录与流通使用相同的有效期边界。
        if not u and account:
            card = one("""SELECT user_id FROM library_card WHERE card_no=%s AND status='正常'
                           AND (expire_date IS NULL OR expire_date>=CURDATE())""", (account,))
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
            return redirect(nxt if nxt and nxt.startswith("/") and not nxt.startswith(("//", "/\\")) else url_for("dashboard"))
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
        if "borrow:lend" in g.perms:
            return redirect(url_for("borrow_lend"))
        if "stock:manage" in g.perms and "book:view" in g.perms:
            return redirect(url_for("catalog_search"))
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
    catalog = None
    if "book:view" in g.perms:
        catalog = one("""
            SELECT (SELECT COUNT(*) FROM book_title)                        AS title_cnt,
                   (SELECT COUNT(*) FROM book_copy)                         AS copy_cnt,
                   (SELECT COUNT(*) FROM book_copy WHERE status='ON_SHELF') AS on_shelf,
                   (SELECT COUNT(*) FROM book_copy WHERE status='BORROWED') AS borrowed,
                   (SELECT COUNT(*) FROM book_copy
                     WHERE status IN ('PENDING_STORAGE','PENDING_SHELF','PENDING_REPAIR')) AS pending,
                   (SELECT COUNT(*) FROM reservation WHERE status='WAITING') AS waiting_reserve""")
    return render_template("dashboard.html", stats=stats, logs=logs,
                           outstanding=outstanding, type_stat=type_stat, catalog=catalog)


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
                log_op("用户.新增账号", "sys_user", new_id, "新增用户 %s（%s）" % (login_name, real_name))
                flash("用户建档成功（用户编号 %s），已同步记录登录日志与角色授权" % new_id, "success")
                return redirect(url_for("users"))
            except pymysql.MySQLError as e:
                msg = e.args[1] if len(e.args) > 1 else str(e)
                log_op("用户.新增账号", "sys_user", login_name, msg, "FAIL")
                flash("建档失败：" + msg, "error")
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
            log_op("用户.修改信息", "sys_user", uid, "修改用户 %s 的基础信息" % u["login_name"])
            flash("用户信息已更新", "success")
            return redirect(url_for("users"))
        except pymysql.MySQLError as e:
            msg = e.args[1] if len(e.args) > 1 else str(e)
            log_op("用户.修改信息", "sys_user", uid, msg, "FAIL")
            flash("更新失败：" + msg, "error")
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
        log_op("用户.启停账号", "sys_user", uid, "账号 %s：%s → %s" % (u["login_name"], u["status"], new))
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
    msg = res.get("msg") or res.get("error", "操作失败")
    log_op("用户.分配角色", "sys_user", uid, "角色 %s：%s" % (rid, msg), "SUCCESS" if ok else "FAIL")
    flash(msg, "success" if ok else "error")
    return redirect(request.referrer or url_for("users"))


@app.route("/users/<int:uid>/roles/<int:rid>/delete", methods=["POST"])
@perm_required("user:assign_role")
def user_revoke_role(uid, rid):
    ex("DELETE FROM sys_user_role WHERE user_id=%s AND role_id=%s", (uid, rid))
    log_op("用户.撤销角色", "sys_user", uid, "撤销角色授权 role_id=%s" % rid)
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
    msg = res.get("msg") or res.get("error", "操作失败")
    log_op("用户.批量分配角色", "sys_user", ",".join(ids)[:100], "角色 %s：%s" % (rid, msg), "SUCCESS" if ok else "FAIL")
    flash(msg, "success" if ok else "error")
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
            log_op("角色.新增", "sys_role", code, "新增角色「%s」" % name)
            flash("角色「%s」创建成功，请继续为其分配功能权限" % name, "success")
        except pymysql.MySQLError as e:
            msg = e.args[1] if len(e.args) > 1 else str(e)
            log_op("角色.新增", "sys_role", code, msg, "FAIL")
            flash("创建失败：" + msg, "error")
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
        log_op("角色.修改", "sys_role", rid, "保存角色信息「%s」" % f.get("role_name", "").strip())
        flash("角色信息已保存", "success")
    except pymysql.MySQLError as e:
        msg = e.args[1] if len(e.args) > 1 else str(e)
        log_op("角色.修改", "sys_role", rid, msg, "FAIL")
        flash("保存失败：" + msg, "error")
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
        log_op("角色.分配权限", "sys_role", rid, "保存 %d 项功能权限" % len(ids))
        flash("已保存该角色的功能权限（共 %d 项）" % len(ids), "success")
    except pymysql.MySQLError as e:
        conn.rollback()
        msg = e.args[1] if len(e.args) > 1 else str(e)
        log_op("角色.分配权限", "sys_role", rid, msg, "FAIL")
        flash("保存失败：" + msg, "error")
    finally:
        cur.close()
    return redirect(url_for("role_detail", rid=rid))


@app.route("/roles/<int:rid>/delete", methods=["POST"])
@perm_required("role:manage")
def role_delete(rid):
    try:
        ex("DELETE FROM sys_role WHERE role_id=%s", (rid,))
        log_op("角色.删除", "sys_role", rid, "删除角色 role_id=%s" % rid)
        flash("角色已删除", "success")
    except pymysql.MySQLError as e:
        msg = e.args[1] if len(e.args) > 1 else str(e)
        log_op("角色.删除", "sys_role", rid, msg, "FAIL")
        flash("删除被拒绝：" + msg, "error")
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
            log_op("读者.注册", "reader", res["reader_id"],
                   "注册读者，借书证号 %s" % res.get("card_no"))
            flash(res["msg"] + "（读者编号 %s，借书证号 %s）" % (res["reader_id"], res["card_no"]), "success")
            return redirect(url_for("reader_detail", rid=res["reader_id"]))
        msg = res.get("msg") or res.get("error", "注册失败")
        log_op("读者.注册", "reader", f.get("campus_no", ""), msg, "FAIL")
        flash(msg, "error")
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
            log_op("读者.修改信息", "reader", rid, "修改读者 %s 的基础信息" % rid)
            flash("读者信息已更新", "success")
            return redirect(url_for("reader_detail", rid=rid))
        except pymysql.MySQLError as e:
            msg = e.args[1] if len(e.args) > 1 else str(e)
            log_op("读者.修改信息", "reader", rid, msg, "FAIL")
            flash("更新失败：" + msg, "error")
    return render_template("reader_edit.html", r=r)


@app.route("/readers/<rid>/deregister", methods=["POST"])
@perm_required("reader:deregister")
def reader_deregister(rid):
    ok, res = call_proc("sp_deregister_reader", (rid, g.user["login_name"]), ("msg",))
    msg = res.get("msg") or res.get("error", "操作失败")
    ok = ok and msg.startswith("注销成功")
    log_op("读者.注销", "reader", rid, msg, "SUCCESS" if ok else "FAIL")
    flash(msg, "success" if ok else "error")
    return redirect(url_for("reader_detail", rid=rid))


@app.route("/readers/<rid>/type", methods=["POST"])
@perm_required("reader:edit")
def reader_change_type(rid):
    tid = request.form.get("type_id")
    if not tid:
        flash("请选择读者类型", "error")
    else:
        ok, res = call_proc("sp_change_reader_type", (rid, int(tid), g.user["login_name"]), ("msg",))
        msg = res.get("msg") or res.get("error", "操作失败")
        log_op("读者.调整类型", "reader", rid, "调整为 type_id=%s：%s" % (tid, msg), "SUCCESS" if ok else "FAIL")
        flash(msg, "success" if ok else "error")
    return redirect(url_for("reader_detail", rid=rid))


@app.route("/readers/<rid>/reissue", methods=["POST"])
@perm_required("card:reissue")
def reader_reissue(rid):
    ok, res = call_proc("sp_reissue_card", (rid, g.user["login_name"]), ("new_card", "msg"))
    msg = res.get("msg") or res.get("error", "操作失败")
    ok = ok and bool(res.get("new_card"))
    log_op("借书证.补办", "library_card", rid, "新证 %s：%s" % (res.get("new_card") or "-", msg), "SUCCESS" if ok else "FAIL")
    flash(msg, "success" if ok else "error")
    return redirect(url_for("reader_detail", rid=rid))


@app.route("/readers/<rid>/profile/refresh", methods=["POST"])
@perm_required("profile:refresh")
def reader_refresh_profile(rid):
    ok, res = call_proc("sp_refresh_profile", (rid,), ("msg",))
    msg = res.get("msg") or res.get("error", "操作失败")
    log_op("读者.刷新画像", "reader_profile", rid, msg, "SUCCESS" if ok else "FAIL")
    flash(msg, "success" if ok else "error")
    return redirect(request.referrer or url_for("reader_detail", rid=rid))


@app.route("/readers/<rid>/tags", methods=["POST"])
@perm_required("tag:assign")
def reader_add_tag(rid):
    tid = request.form.get("tag_id")
    if tid:
        ex("INSERT IGNORE INTO reader_tag(reader_id,tag_id,source,tagged_by) VALUES(%s,%s,'手动',%s)",
           (rid, int(tid), g.user["login_name"]))
        log_op("读者.标注标签", "reader", rid, "手动标注 tag_id=%s" % tid)
        flash("标签已标注为读者", "success")
    return redirect(request.referrer or url_for("reader_detail", rid=rid))


@app.route("/readers/<rid>/tags/<int:tid>/delete", methods=["POST"])
@perm_required("tag:assign")
def reader_del_tag(rid, tid):
    ex("DELETE FROM reader_tag WHERE reader_id=%s AND tag_id=%s", (rid, tid))
    log_op("读者.移除标签", "reader", rid, "移除 tag_id=%s" % tid)
    flash("标签已移除", "success")
    return redirect(request.referrer or url_for("reader_detail", rid=rid))


# --------------------------------------------------------------------------
# 借书证
# --------------------------------------------------------------------------
def _manage_cards():
    return any(code in g.perms for code in ("card:issue", "card:report_lost", "card:reissue"))


@app.route("/cards")
@perm_required("card:view")
def cards():
    status = request.args.get("status", "").strip()
    kw = request.args.get("kw", "").strip()
    sql = "SELECT * FROM v_card_status WHERE 1=1"
    args = []
    if not _manage_cards():
        sql += " AND user_id=%s"
        args.append(g.user["user_id"])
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
    msg = res.get("msg") or res.get("error", "操作失败")
    log_op("借书证.挂失", "library_card", card_no, msg, "SUCCESS" if ok else "FAIL")
    flash(msg, "success" if ok else "error")
    return redirect(request.referrer or url_for("cards"))


@app.route("/cards/<card_no>/unreport", methods=["POST"])
@perm_required("card:report_lost")
def card_unreport(card_no):
    ok, res = call_proc("sp_unreport_card", (card_no, g.user["login_name"]), ("msg",))
    msg = res.get("msg") or res.get("error", "操作失败")
    log_op("借书证.解挂", "library_card", card_no, msg, "SUCCESS" if ok else "FAIL")
    flash(msg, "success" if ok else "error")
    return redirect(request.referrer or url_for("cards"))


@app.route("/cards/log")
@perm_required("card:view")
def card_log():
    if _manage_cards():
        rows = q("SELECT * FROM v_card_event_log ORDER BY event_id DESC LIMIT 100")
    else:
        rows = q("""SELECT * FROM v_card_event_log WHERE reader_id=%s
                    ORDER BY event_id DESC LIMIT 100""", (_my_reader_id(),))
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
        log_op("规则.修改借阅规则", "reader_type", tid,
               "最大可借 %s 册 / 最长 %s 天" % (f.get("max_borrow"), f.get("max_days")))
        flash("借阅规则已保存并即时生效（触发器已校验参数合法性）", "success")
    except pymysql.MySQLError as e:
        msg = e.args[1] if len(e.args) > 1 else str(e)
        log_op("规则.修改借阅规则", "reader_type", tid, msg, "FAIL")
        flash("保存失败：" + msg, "error")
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
        log_op("规则.可借分类", "reader_type", tid, "可借分类 %d 个：%s" % (len(codes), ",".join(codes)[:200]))
        flash("可借图书分类已更新（共 %d 类）" % len(codes), "success")
    except pymysql.MySQLError as e:
        conn.rollback()
        msg = e.args[1] if len(e.args) > 1 else str(e)
        log_op("规则.可借分类", "reader_type", tid, msg, "FAIL")
        flash("保存失败：" + msg, "error")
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
        log_op("规则.修改处罚规则", "penalty_rule", pid, "计费方式 %s，费率 %s" % (f.get("calc_mode"), f.get("rate")))
        flash("处罚规则已更新", "success")
    except pymysql.MySQLError as e:
        msg = e.args[1] if len(e.args) > 1 else str(e)
        log_op("规则.修改处罚规则", "penalty_rule", pid, msg, "FAIL")
        flash("保存失败：" + msg, "error")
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
            log_op("标签.新增", "tag", name, "新增标签「%s」" % name)
            flash("标签「%s」已创建" % name, "success")
        except pymysql.MySQLError as e:
            msg = e.args[1] if len(e.args) > 1 else str(e)
            log_op("标签.新增", "tag", name, msg, "FAIL")
            flash("创建失败：" + msg, "error")
    return redirect(url_for("tags"))


@app.route("/tags/<int:tid>/update", methods=["POST"])
@perm_required("tag:manage")
def tag_update(tid):
    f = request.form
    try:
        ex("UPDATE tag SET tag_name=%s, tag_category=%s, description=%s, status=%s WHERE tag_id=%s",
           (f.get("tag_name", "").strip(), f.get("tag_category"), f.get("description") or None,
            int(f.get("status", 1)), tid))
        log_op("标签.修改", "tag", tid, "更新标签「%s」" % f.get("tag_name", "").strip())
        flash("标签已更新", "success")
    except pymysql.MySQLError as e:
        msg = e.args[1] if len(e.args) > 1 else str(e)
        log_op("标签.修改", "tag", tid, msg, "FAIL")
        flash("更新失败：" + msg, "error")
    return redirect(url_for("tags"))


@app.route("/tags/<int:tid>/delete", methods=["POST"])
@perm_required("tag:manage")
def tag_delete(tid):
    try:
        ex("DELETE FROM tag WHERE tag_id=%s", (tid,))
        log_op("标签.删除", "tag", tid, "删除标签 tag_id=%s" % tid)
        flash("标签已删除（关联的读者标签同步解除）", "success")
    except pymysql.MySQLError as e:
        msg = e.args[1] if len(e.args) > 1 else str(e)
        log_op("标签.删除", "tag", tid, msg, "FAIL")
        flash("删除失败：" + msg, "error")
    return redirect(url_for("tags"))


@app.route("/profiles")
@perm_required("profile:view")
def profiles():
    can_view_all = "profile:refresh" in g.perms or "tag:assign" in g.perms
    rows = q("""SELECT r.reader_id, r.reader_name, r.dept, rt.type_name,
                       p.borrow_total, p.year_borrow, p.prefer_category, p.avg_days, p.late_count, p.profile_text,
                       IFNULL((SELECT GROUP_CONCAT(t.tag_name ORDER BY t.tag_id SEPARATOR '、')
                                 FROM reader_tag rtg JOIN tag t ON t.tag_id=rtg.tag_id
                                WHERE rtg.reader_id=r.reader_id), '') AS tag_list
                  FROM reader r
                  JOIN reader_type rt ON rt.type_id = r.type_id
                  LEFT JOIN reader_profile p ON p.reader_id = r.reader_id
                 WHERE r.status = '正常'
                   AND (%s OR r.user_id=%s)
                 ORDER BY r.reader_id""", (can_view_all, g.user["user_id"]))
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


# --------------------------------------------------------------------------
# 编目管理 · 公共辅助
# --------------------------------------------------------------------------
def _to_float(v, default=0.0):
    try:
        return float(v)
    except (TypeError, ValueError):
        return default


def _to_int(v, default=0):
    try:
        return int(v)
    except (TypeError, ValueError):
        return default


def _valid_date(v):
    if not v:
        return False
    try:
        datetime.strptime(v, "%Y-%m-%d")
        return True
    except ValueError:
        return False


def _book_form_data(f):
    return {
        "isbn": f.get("isbn", "").strip(), "title": f.get("title", "").strip(),
        "author": f.get("author", "").strip(), "publisher": f.get("publisher", "").strip(),
        "pub_date": f.get("pub_date", "").strip(), "category_code": f.get("category_code", "").strip(),
        "price": f.get("price", ""), "summary": f.get("summary", "").strip(),
    }


def _all_categories():
    return build_category_tree(q("SELECT category_code, category_name, parent_code, cls_level FROM book_category ORDER BY category_code"))


# --------------------------------------------------------------------------
# 编目管理 · 分类（中图法）
# --------------------------------------------------------------------------
@app.route("/catalog/categories")
@perm_required("book:view")
def catalog_categories():
    rows = build_category_tree(q("SELECT * FROM v_category_stock ORDER BY category_code"))
    return render_template("catalog_categories.html", rows=rows)


@app.route("/catalog/categories/new", methods=["POST"])
@perm_required("catalog:manage")
def catalog_category_add():
    f = request.form
    run_proc("sp_category_add", (f.get("code", "").strip(), f.get("name", "").strip(),
                                 f.get("parent", "").strip() or None,
                                 f.get("description", "").strip() or None,
                                 g.user["user_id"]), ("msg",))
    return redirect(url_for("catalog_categories"))


@app.route("/catalog/categories/<code>/edit", methods=["GET", "POST"])
@perm_required("catalog:manage")
def catalog_category_edit(code):
    cat = one("SELECT * FROM v_category_stock WHERE category_code=%s", (code,))
    if not cat:
        abort(404)
    if request.method == "POST":
        f = request.form
        run_proc("sp_category_update", (code, f.get("name", "").strip(),
                                        f.get("parent", "").strip() or None,
                                        f.get("description", "").strip() or None,
                                        g.user["user_id"]), ("msg",))
        return redirect(url_for("catalog_category_edit", code=code))
    rows = build_category_tree(q("SELECT * FROM v_category_stock ORDER BY category_code"))
    excluded = set(descendants(rows, code))
    parents = [r for r in rows if r["category_code"] not in excluded]
    return render_template("catalog_category_edit.html", cat=cat, parents=parents)


@app.route("/catalog/categories/<code>/delete", methods=["POST"])
@perm_required("catalog:manage")
def catalog_category_delete(code):
    run_proc("sp_category_delete", (code, g.user["user_id"]), ("msg",))
    return redirect(url_for("catalog_categories"))


# --------------------------------------------------------------------------
# 编目管理 · 书目
# --------------------------------------------------------------------------
@app.route("/catalog/books")
@perm_required("book:view")
def catalog_books():
    if not any(code in g.perms for code in ("book:manage", "catalog:manage", "stock:manage")):
        abort(403)
    kw = request.args.get("kw", "").strip()
    cat = request.args.get("category", "").strip()
    cats = _all_categories()
    sql = "SELECT * FROM v_book_catalog WHERE 1=1"
    args = []
    if kw:
        like = "%" + kw + "%"
        sql += " AND (title LIKE %s OR author LIKE %s OR isbn LIKE %s OR publisher LIKE %s)"
        args += [like, like, like, like]
    if cat:
        codes = descendants(cats, cat)
        sql += " AND category_code IN (%s)" % ",".join(["%s"] * len(codes))
        args += codes
    sql += " ORDER BY category_code, isbn"
    rows = q(sql, args)
    return render_template("catalog_books.html", rows=rows, cats=cats, kw=kw, cat=cat)


@app.route("/catalog/books/new", methods=["GET", "POST"])
@perm_required("book:manage")
def catalog_book_new():
    cats = _all_categories()
    if request.method == "POST":
        f = request.form
        try:
            price = float(f.get("price") or 0)
        except ValueError:
            price = -1
        ok, res = call_proc("sp_book_save", (
            f.get("isbn", ""), f.get("title", "").strip(), f.get("author", "").strip() or None,
            f.get("publisher", "").strip() or None, f.get("pub_date") or None,
            f.get("category_code", "").strip(), price, f.get("summary", "").strip() or None,
            g.user["user_id"]), ("isbn_out", "mode", "msg"))
        if ok:
            flash("%s（ISBN %s）" % (res.get("msg"), res.get("isbn_out")), "success")
            return redirect(url_for("catalog_book_detail", isbn=res["isbn_out"]))
        flash(res.get("error") or "保存失败", "error")
        return render_template("catalog_book_form.html", mode="new", book=_book_form_data(f), cats=cats)
    return render_template("catalog_book_form.html", mode="new", book=None, cats=cats)


@app.route("/catalog/isbn-lookup")
@perm_required("book:manage")
def catalog_isbn_lookup():
    isbn = normalize_isbn(request.args.get("isbn", ""))
    if not isbn13_valid(isbn):
        return jsonify(error="ISBN 校验失败，请输入有效的 13 位 ISBN"), 400
    book = one("""SELECT isbn,title,author,publisher,pub_date,category_code,price,summary
                    FROM book_title WHERE isbn=%s""", (isbn,))
    if not book:
        return jsonify(error="本地书目库未找到，请手动录入"), 404
    result = dict(book)
    result["pub_date"] = book["pub_date"].isoformat() if book["pub_date"] else ""
    result["price"] = str(book["price"]) if book["price"] is not None else ""
    return jsonify(result)


@app.route("/catalog/books/<isbn>/edit", methods=["GET", "POST"])
@perm_required("book:manage")
def catalog_book_edit(isbn):
    book = one("SELECT * FROM book_title WHERE isbn=%s", (isbn,))
    if not book:
        abort(404)
    cats = _all_categories()
    if request.method == "POST":
        f = request.form
        try:
            price = float(f.get("price") or 0)
        except ValueError:
            price = -1
        ok, res = call_proc("sp_book_save", (
            isbn, f.get("title", "").strip(), f.get("author", "").strip() or None,
            f.get("publisher", "").strip() or None, f.get("pub_date") or None,
            f.get("category_code", "").strip(), price, f.get("summary", "").strip() or None,
            g.user["user_id"]), ("isbn_out", "mode", "msg"))
        if ok:
            flash(res.get("msg"), "success")
            return redirect(url_for("catalog_book_detail", isbn=isbn))
        flash(res.get("error") or "保存失败", "error")
        data = _book_form_data(f)
        data["isbn"] = isbn
        return render_template("catalog_book_form.html", mode="edit", book=data, cats=cats)
    return render_template("catalog_book_form.html", mode="edit", book=book, cats=cats)


def _visible_reservations(field, value):
    # 书目和单册对读者开放，排队记录仍按当前账号隔离。
    can_view_all = "stock:manage" in g.perms or "borrow:reserve" in g.perms
    return q(f"""SELECT * FROM v_reservation_detail WHERE {field}=%s
                 AND (%s OR reader_id=%s)
                 ORDER BY FIELD(status,'WAITING','NOTIFIED','PICKED','EXPIRED','CANCELLED'),
                          priority, reserve_id""", (value, can_view_all, None if can_view_all else _my_reader_id()))


@app.route("/catalog/books/<isbn>")
@perm_required("book:view")
def catalog_book_detail(isbn):
    book = one("SELECT * FROM v_book_catalog WHERE isbn=%s", (isbn,))
    if not book:
        abort(404)
    copies = q("SELECT * FROM v_book_copy_detail WHERE isbn=%s ORDER BY copy_id", (isbn,))
    reservations = _visible_reservations("isbn", isbn)
    return render_template("catalog_book_detail.html", book=book, copies=copies, reservations=reservations)


@app.route("/catalog/books/<isbn>/copies", methods=["POST"])
@perm_required("catalog:manage")
def catalog_book_add_copies(isbn):
    f = request.form
    ok, res = call_proc("sp_copy_add", (isbn, _to_int(f.get("count"), 1),
                                        f.get("remark", "").strip() or None, g.user["user_id"]),
                        ("barcodes", "msg"))
    flash(res.get("msg") if ok else (res.get("error") or "登记失败"), "success" if ok else "error")
    return redirect(url_for("catalog_book_detail", isbn=isbn))


# --------------------------------------------------------------------------
# 编目管理 · 馆藏单册（上架 / 移架 / 下架 / 注销 / 档案）
# --------------------------------------------------------------------------
@app.route("/catalog/copies")
@perm_required("book:view")
def catalog_copies():
    kw = request.args.get("kw", "").strip()
    status = request.args.get("status", "").strip()
    cat = request.args.get("category", "").strip()
    cats = _all_categories()
    sql = "SELECT * FROM v_book_copy_detail WHERE 1=1"
    args = []
    if kw:
        like = "%" + kw + "%"
        sql += " AND (barcode LIKE %s OR title LIKE %s OR isbn LIKE %s)"
        args += [like, like, like]
    if status:
        sql += " AND status=%s"
        args.append(status)
    if cat:
        codes = descendants(cats, cat)
        sql += " AND category_code IN (%s)" % ",".join(["%s"] * len(codes))
        args += codes
    sql += """ ORDER BY FIELD(status,'PENDING_STORAGE','PENDING_SHELF','PENDING_REPAIR','ON_SHELF',
                                'RESERVED','BORROWED','LOST','DAMAGED','REMOVED'), copy_id"""
    rows = q(sql, args)
    shelves = q("SELECT * FROM v_shelf_usage ORDER BY area_code, rack_no, layer_no")
    return render_template("catalog_copies.html", rows=rows, shelves=shelves, cats=cats,
                           kw=kw, status=status, cat=cat)


@app.route("/catalog/copies/<barcode>")
@perm_required("book:view")
def catalog_copy_detail(barcode):
    cp = one("SELECT * FROM v_book_copy_detail WHERE barcode=%s", (barcode,))
    if not cp:
        abort(404)
    moves = q("SELECT * FROM v_copy_movement_log WHERE barcode=%s ORDER BY move_date DESC, move_id DESC", (barcode,))
    holds = _visible_reservations("copy_id", cp["copy_id"])
    return render_template("catalog_copy_detail.html", cp=cp, moves=moves, holds=holds)


@app.route("/catalog/copies/<barcode>/confirm-storage", methods=["POST"])
@perm_required("stock:manage")
def catalog_copy_confirm(barcode):
    run_proc("sp_copy_confirm_storage", (barcode, g.user["user_id"]), ("msg",))
    return redirect(request.referrer or url_for("catalog_copies"))


@app.route("/catalog/copies/<barcode>/repair-complete", methods=["POST"])
@perm_required("stock:manage")
def catalog_copy_repair_complete(barcode):
    run_proc("sp_copy_repair_complete", (barcode, g.user["user_id"]), ("msg",))
    return redirect(url_for("catalog_copies"))


@app.route("/catalog/copies/<barcode>/put-on", methods=["POST"])
@perm_required("stock:manage")
def catalog_copy_put_on(barcode):
    run_proc("sp_put_on_shelf", (barcode, request.form.get("shelf_code", ""), g.user["user_id"]), ("msg",))
    return redirect(request.referrer or url_for("catalog_copies"))


@app.route("/catalog/copies/<barcode>/move", methods=["POST"])
@perm_required("stock:manage")
def catalog_copy_move(barcode):
    run_proc("sp_move_copy", (barcode, request.form.get("shelf_code", ""), g.user["user_id"]), ("msg",))
    return redirect(request.referrer or url_for("catalog_copies"))


@app.route("/catalog/copies/<barcode>/take-off", methods=["POST"])
@perm_required("stock:manage")
def catalog_copy_take_off(barcode):
    run_proc("sp_take_off_shelf", (barcode, request.form.get("remark", "").strip() or None,
                                   g.user["user_id"]), ("msg",))
    return redirect(request.referrer or url_for("catalog_copies"))


@app.route("/catalog/copies/<barcode>/remove", methods=["POST"])
@perm_required("stock:manage")
def catalog_copy_remove(barcode):
    run_proc("sp_remove_copy", (barcode, request.form.get("reason", "").strip() or None,
                                g.user["user_id"]), ("msg",))
    return redirect(request.referrer or url_for("catalog_copies"))


# --------------------------------------------------------------------------
# 编目管理 · 馆藏分区与书架（区-架-层 / 容量）
# --------------------------------------------------------------------------
@app.route("/catalog/areas")
@perm_required("stock:manage")
def catalog_areas():
    areas = q("""SELECT a.*,
                        (SELECT COUNT(*) FROM shelf s WHERE s.area_id = a.area_id) AS shelf_cnt,
                        (SELECT IFNULL(SUM(s.capacity), 0) FROM shelf s WHERE s.area_id = a.area_id) AS capacity,
                        (SELECT COUNT(*) FROM book_copy cp JOIN shelf s ON s.shelf_id = cp.shelf_id
                          WHERE s.area_id = a.area_id) AS occupied
                   FROM library_area a ORDER BY a.area_code""")
    shelves = q("SELECT * FROM v_shelf_usage ORDER BY area_code, rack_no, layer_no")
    return render_template("catalog_areas.html", areas=areas, shelves=shelves)


@app.route("/catalog/areas/save", methods=["POST"])
@perm_required("stock:manage")
def catalog_area_save():
    f = request.form
    run_proc("sp_area_save", (_to_int(f.get("area_id"), 0), f.get("area_code", "").strip(),
                              f.get("area_name", "").strip(), f.get("location", "").strip() or None,
                              1 if f.get("is_hot") == "1" else 0, g.user["user_id"]), ("msg",))
    return redirect(url_for("catalog_areas"))


@app.route("/catalog/shelves/new", methods=["POST"])
@perm_required("stock:manage")
def catalog_shelf_add():
    f = request.form
    run_proc("sp_shelf_add", (f.get("area_code", "").strip(), f.get("rack_no", "").strip(),
                              f.get("layer_no", "").strip(), _to_int(f.get("capacity"), 0),
                              g.user["user_id"]), ("msg",))
    return redirect(url_for("catalog_areas"))


@app.route("/catalog/shelves/<int:shelf_id>/capacity", methods=["POST"])
@perm_required("stock:manage")
def catalog_shelf_capacity(shelf_id):
    run_proc("sp_shelf_update_capacity", (shelf_id, _to_int(request.form.get("capacity"), 0),
                                          g.user["user_id"]), ("msg",))
    return redirect(url_for("catalog_areas"))


# --------------------------------------------------------------------------
# 编目管理 · 预约到书按册分配通知
# --------------------------------------------------------------------------
@app.route("/catalog/reservations")
@perm_required("stock:manage")
def catalog_reservations():
    status = request.args.get("status", "").strip()
    kw = request.args.get("kw", "").strip()
    cat = request.args.get("category", "").strip()
    cats = _all_categories()
    sql = ("SELECT v.*, b.category_code, c.category_name FROM v_reservation_detail v"
           " JOIN book_title b ON b.isbn = v.isbn"
           " JOIN book_category c ON c.category_code = b.category_code WHERE 1=1")
    args = []
    if status:
        sql += " AND v.status=%s"
        args.append(status)
    if kw:
        like = "%" + kw + "%"
        sql += " AND (v.title LIKE %s OR v.isbn LIKE %s OR v.reader_name LIKE %s OR v.barcode LIKE %s)"
        args += [like, like, like, like]
    if cat:
        codes = descendants(cats, cat)
        sql += " AND b.category_code IN (%s)" % ",".join(["%s"] * len(codes))
        args += codes
    sql += """ ORDER BY FIELD(v.status,'WAITING','NOTIFIED','PICKED','EXPIRED','CANCELLED'),
                        v.isbn, v.priority, v.reserve_id"""
    rows = q(sql, args)
    # 按书目汇总预约需求：待分配数量 + 当前在架可分配册数，按预约数量降序（预约越多越优先配书）
    notify_list = q("""SELECT b.isbn, b.title, b.category_code,
                              IFNULL(SUM(rv.status = 'WAITING'), 0) AS waiting,
                              IFNULL(SUM(rv.status = 'NOTIFIED'), 0) AS notified,
                              IFNULL(SUM(rv.status = 'WAITING' AND rd.block_reason IS NULL), 0) AS can_notify,
                              (SELECT COUNT(*) FROM book_copy cp WHERE cp.isbn = b.isbn AND cp.status = 'ON_SHELF') AS on_shelf
                         FROM reservation rv
                         JOIN book_title b ON b.isbn = rv.isbn
                         JOIN v_circulation_eligibility rd ON rd.reader_id = rv.reader_id
                        GROUP BY b.isbn, b.title, b.category_code
                       HAVING waiting > 0
                        ORDER BY can_notify DESC, waiting DESC, b.isbn""")
    readers = q("SELECT reader_id, reader_name FROM reader WHERE status='正常' ORDER BY reader_id")
    books = q("SELECT isbn, title FROM book_title ORDER BY title")
    return render_template("catalog_reservations.html", rows=rows, notify_list=notify_list, readers=readers,
                           books=books, status=status, kw=kw, cat=cat, cats=cats)


@app.route("/catalog/reservations/new", methods=["POST"])
@perm_required("stock:manage")
def catalog_reservation_add():
    f = request.form
    run_proc("sp_reserve_add", (f.get("reader_id", "").strip(), f.get("isbn", "").strip(),
                                g.user["user_id"]), ("msg",))
    return redirect(url_for("catalog_reservations"))


@app.route("/catalog/reservations/notify", methods=["POST"])
@perm_required("stock:manage")
def catalog_reservation_notify():
    isbn = request.form.get("isbn", "").strip()
    ok, res = call_proc("sp_notify_reservation", (isbn, g.user["user_id"]), ("cnt", "msg"))
    flash(res.get("msg") if ok else (res.get("error") or "分配失败"), "success" if ok else "error")
    return redirect(url_for("catalog_reservations"))


# --------------------------------------------------------------------------
# 馆藏检索（所有拥有 book:view 的用户，含读者本人）
# --------------------------------------------------------------------------
@app.route("/catalog/search")
@perm_required("book:view")
def catalog_search():
    kw = request.args.get("kw", "").strip()
    cat = request.args.get("category", "").strip()
    only_avail = request.args.get("available") == "1"
    sort = request.args.get("sort", "title")
    sort_options = {"title": "b.title ASC, b.isbn ASC",
                    "newest": "b.pub_date DESC, b.isbn ASC",
                    "available": "b.available_copies DESC, b.isbn ASC"}
    try:
        page = int(request.args.get("page", "1"))
    except ValueError:
        abort(400, "页码无效")
    if page < 1 or page > 100000 or sort not in sort_options:
        abort(400, "页码或排序方式无效")
    page_size = 20
    cats = _all_categories()
    sql = "SELECT b.* FROM v_book_catalog b WHERE 1=1"
    args = []
    if kw:
        like = "%" + kw + "%"
        sql += (" AND (b.title LIKE %s OR b.author LIKE %s OR b.isbn LIKE %s"
                " OR EXISTS (SELECT 1 FROM book_copy cp WHERE cp.isbn = b.isbn AND cp.barcode LIKE %s))")
        args += [like, like, like, like]
    if cat:
        codes = descendants(cats, cat)
        sql += " AND b.category_code IN (%s)" % ",".join(["%s"] * len(codes))
        args += codes
    if only_avail:
        sql += " AND b.available_copies > 0"
    count_row = one("SELECT COUNT(*) AS total FROM (" + sql + ") matched", args)
    total = count_row["total"]
    sql += " ORDER BY " + sort_options[sort] + " LIMIT %s OFFSET %s"
    books = q(sql, args + [page_size, (page - 1) * page_size])
    copies_by_isbn = {}
    if books:
        isbns = [b["isbn"] for b in books]
        ph = ",".join(["%s"] * len(isbns))
        for cp in q("SELECT * FROM v_book_copy_detail WHERE isbn IN (%s) ORDER BY barcode" % ph, isbns):
            copies_by_isbn.setdefault(cp["isbn"], []).append(cp)
    return render_template("catalog_search.html", books=books, copies_by_isbn=copies_by_isbn,
                           cats=cats, kw=kw, cat=cat, only_avail=only_avail,
                           page=page, page_size=page_size, total=total, sort=sort)


# --------------------------------------------------------------------------
# 馆藏统计与流通率报表（图表 + 表格 + 打印）
# --------------------------------------------------------------------------
@app.route("/reports/stock")
@perm_required("report:view")
def catalog_report():
    current = date.today().replace(day=1)
    start = request.args.get("start") or shift_month(current, -5).strftime("%Y-%m")
    end = request.args.get("end") or current.strftime("%Y-%m")
    try:
        stock_rate_rows({}, {}, start, end)  # 先校验参数
        first = shift_month(parse_month(start), -12)
        after_last = shift_month(parse_month(end), 1)
    except ValueError as exc:
        abort(400, str(exc))

    top = with_share(q("SELECT * FROM v_top_category_stock ORDER BY total_copies DESC, top_code"))
    total_row = one("""SELECT COUNT(DISTINCT b.isbn) AS title_cnt, COUNT(cp.copy_id) AS total_copies,
                              IFNULL(SUM(cp.status = 'ON_SHELF'), 0) AS on_shelf,
                              IFNULL(SUM(cp.status = 'BORROWED'), 0) AS borrowed,
                              IFNULL(SUM(cp.status = 'RESERVED'), 0) AS reserved,
                              IFNULL(SUM(cp.status NOT IN ('ON_SHELF', 'BORROWED', 'RESERVED')), 0) AS other_copies
                         FROM book_title b LEFT JOIN book_copy cp ON cp.isbn = b.isbn""")
    cats_tree = [c for c in build_category_tree(q("SELECT * FROM v_category_stock ORDER BY category_code"))
                 if (c["title_cnt"] or 0) > 0 or (c["total_copies"] or 0) > 0]
    borrow_map = {r["ym"]: r["cnt"] for r in q(
        """SELECT DATE_FORMAT(borrow_date, '%%Y-%%m') AS ym, COUNT(*) AS cnt
             FROM borrow_record WHERE borrow_date >= %s AND borrow_date < %s
            GROUP BY DATE_FORMAT(borrow_date, '%%Y-%%m')""", (first, after_last))}
    snap_map = {r["snap_month"]: r["available_copies"] for r in q(
        """SELECT snap_month, available_copies FROM inventory_snapshot
            WHERE scope = 'ALL' AND snap_month >= %s AND snap_month <= %s""",
        (first.strftime("%Y-%m"), end))}
    rows = stock_rate_rows(borrow_map, snap_map, start, end)
    max_total = max([(t["total_copies"] or 0) for t in top], default=0)
    max_rate = max([r["rate"] for r in rows if r["rate"] is not None], default=0)
    snap_months = q("""SELECT snap_month, taken_at, total_copies, available_copies
                         FROM inventory_snapshot WHERE scope = 'ALL'
                        ORDER BY snap_month DESC LIMIT 6""")
    # 近 30 天热门借阅分类排序（按借出册次降序）
    hot30 = q("""SELECT br.category_code, c.category_name, COUNT(*) AS cnt
                   FROM borrow_record br JOIN book_category c ON c.category_code = br.category_code
                  WHERE br.borrow_date >= DATE_SUB(CURDATE(), INTERVAL 30 DAY)
                  GROUP BY br.category_code, c.category_name
                  ORDER BY cnt DESC, br.category_code LIMIT 10""")
    max_hot = max([h["cnt"] for h in hot30], default=0)
    # 分区 / 书架层图书分布
    area_rows = q("""SELECT a.area_id, a.area_code, a.area_name, a.is_hot,
                            COUNT(cp.copy_id) AS total_copies,
                            IFNULL(SUM(cp.status = 'ON_SHELF'), 0) AS on_shelf,
                            IFNULL(SUM(cp.status = 'BORROWED'), 0) AS borrowed,
                            IFNULL(SUM(cp.status = 'RESERVED'), 0) AS reserved
                       FROM library_area a
                       LEFT JOIN shelf s ON s.area_id = a.area_id
                       LEFT JOIN book_copy cp ON cp.shelf_id = s.shelf_id
                      GROUP BY a.area_id, a.area_code, a.area_name, a.is_hot
                      ORDER BY a.area_code""")
    cap_map = {r["area_id"]: r for r in q(
        """SELECT area_id, COUNT(*) AS shelf_cnt, IFNULL(SUM(capacity), 0) AS capacity,
                  IFNULL(SUM(occupied), 0) AS occupied
             FROM v_shelf_usage GROUP BY area_id""")}
    for a in area_rows:
        c = cap_map.get(a["area_id"], {})
        a["shelf_cnt"] = c.get("shelf_cnt", 0)
        a["capacity"] = c.get("capacity", 0)
        a["occupied"] = c.get("occupied", 0)
    layer_rows = q("""SELECT area_code, area_name, layer_no, COUNT(*) AS shelf_cnt,
                             IFNULL(SUM(capacity), 0) AS capacity, IFNULL(SUM(occupied), 0) AS occupied
                        FROM v_shelf_usage
                       GROUP BY area_code, area_name, layer_no
                       ORDER BY area_code, layer_no""")
    return render_template("catalog_report.html", top=top, total_row=total_row, cats_tree=cats_tree,
                           rows=rows, start=start, end=end, max_total=max_total, max_rate=max_rate,
                           snap_months=snap_months, hot30=hot30, max_hot=max_hot, area_rows=area_rows,
                           layer_rows=layer_rows)


@app.route("/reports/stock/snapshot", methods=["POST"])
@perm_required("stock:manage")
def catalog_report_snapshot():
    month = request.form.get("month") or date.today().strftime("%Y-%m")
    run_proc("sp_take_inventory_snapshot", (month, g.user["user_id"]), ("msg",))
    return redirect(url_for("catalog_report"))


# --------------------------------------------------------------------------
# 借阅排行与读者聚类推荐（基于 borrow_record 流通数据）
# --------------------------------------------------------------------------
@app.route("/reports/reading")
@perm_required("report:view")
def reading_report():
    rank = q("""SELECT * FROM v_book_borrow_rank WHERE borrow_cnt > 0
                 ORDER BY borrow_cnt DESC, isbn LIMIT 10""")
    clusters = q("""SELECT * FROM v_reader_cluster
                     ORDER BY total_cnt DESC, pref_share DESC, reader_id""")
    cluster_summary = q("""SELECT cluster_tag, COUNT(*) AS reader_cnt, ROUND(AVG(total_cnt), 1) AS avg_borrow
                             FROM v_reader_cluster GROUP BY cluster_tag
                            ORDER BY reader_cnt DESC, cluster_tag""")
    rec_rows = q("SELECT * FROM v_reader_recommend ORDER BY reader_id, rec_no")
    recs = []
    by_reader = {}
    for r in rec_rows:
        item = by_reader.get(r["reader_id"])
        if item is None:
            item = {"reader_id": r["reader_id"], "reader_name": r["reader_name"],
                    "cluster_tag": r["cluster_tag"], "items": []}
            by_reader[r["reader_id"]] = item
            recs.append(item)
        item["items"].append(r)
    max_borrow = max([r["borrow_cnt"] for r in rank], default=0)
    max_total = max([c["total_cnt"] for c in clusters], default=0)
    max_cluster_cnt = max([c["reader_cnt"] for c in cluster_summary], default=0)
    return render_template("reading_report.html", rank=rank, clusters=clusters, cluster_summary=cluster_summary,
                           recs=recs, max_borrow=max_borrow, max_total=max_total, max_cluster_cnt=max_cluster_cnt)


# --------------------------------------------------------------------------
# 系统审计 · 公共操作日志查询
# --------------------------------------------------------------------------
@app.route("/oplog")
@perm_required("log:view")
def oplog():
    kw = request.args.get("kw", "").strip()
    result = request.args.get("result", "").strip()
    dfrom = request.args.get("date_from", "").strip()
    dto = request.args.get("date_to", "").strip()
    sql = "SELECT * FROM sys_operation_log WHERE 1=1"
    args = []
    if kw:
        like = "%" + kw + "%"
        sql += " AND (action LIKE %s OR object_type LIKE %s OR object_key LIKE %s OR actor_name LIKE %s OR detail LIKE %s)"
        args += [like, like, like, like, like]
    if result:
        sql += " AND result=%s"
        args.append(result)
    if _valid_date(dfrom):
        sql += " AND op_time >= %s"
        args.append(dfrom + " 00:00:00")
    if _valid_date(dto):
        sql += " AND op_time <= %s"
        args.append(dto + " 23:59:59")
    sql += " ORDER BY log_id DESC LIMIT 200"
    rows = q(sql, args)
    return render_template("oplog.html", rows=rows, kw=kw, result=result, dfrom=dfrom, dto=dto)


# --------------------------------------------------------------------------
# 流通管理 · 预约与借阅（王圣川：借阅办理/续借、预约管理、借阅查询统计）
# --------------------------------------------------------------------------
RESERVE_STATUS_NAMES = {"WAITING": "排队中", "NOTIFIED": "已通知待取", "PICKED": "已取书",
                        "EXPIRED": "超期失效", "CANCELLED": "已取消"}
RESERVE_STATUS_CLS = {"WAITING": "b-orange", "NOTIFIED": "b-blue", "PICKED": "b-green",
                      "EXPIRED": "b-gray", "CANCELLED": "b-gray"}
BORROW_STATUS_CLS = {"借出": "b-blue", "已还": "b-green", "逾期": "b-red"}


def reserve_status_name(code):
    return RESERVE_STATUS_NAMES.get(code, code or "-")


def reserve_status_class(code):
    return RESERVE_STATUS_CLS.get(code, "b-gray")


def borrow_status_class(code):
    return BORROW_STATUS_CLS.get(code, "b-gray")


def _circ_staff():
    """是否为流通/报表馆员（可查看全量借阅、借阅统计与代办预约）"""
    return ("borrow:lend" in g.perms) or ("borrow:return" in g.perms) or ("report:view" in g.perms)


def _my_reader_id():
    """当前登录账号绑定的读者编号；非读者或未绑定返回 None"""
    r = one("SELECT reader_id FROM v_reader_detail WHERE user_id=%s", (g.user["user_id"],))
    return r["reader_id"] if r else None


def _self_service_reader():
    """只有拥有读者查询权限且实际绑定读者的账号才可自助流通。"""
    rid = _my_reader_id() if "reader:view" in g.perms else None
    if not rid:
        abort(403)
    return rid


def _csv_response(filename, headers, rows):
    """生成带 UTF-8 BOM 的 CSV 下载响应（Excel 直接打开中文不乱码）。"""
    buf = io.StringIO()
    writer = csv.writer(buf)
    writer.writerow(headers)
    for row in rows:
        writer.writerow(["" if v is None else v for v in row])
    return Response("\ufeff" + buf.getvalue(), content_type="text/csv; charset=utf-8",
                    headers={"Content-Disposition": "attachment; filename=" + filename})


@app.context_processor
def inject_borrow_globals():
    return dict(reserve_status_name=reserve_status_name, reserve_status_class=reserve_status_class,
                borrow_status_class=borrow_status_class)


# --------------------------------------------------------------------------
# 借阅办理工作台（馆员）：读者身份验证 + 扫描馆藏 + 借书/续借
# --------------------------------------------------------------------------
def _circulation_proc(name, args, outputs, action, table, key):
    # 成功日志已在业务事务内写入，Flask 只补记未成功的操作。
    ok, result = run_proc(name, (*args, g.user["user_id"]), outputs)
    if not ok:
        log_op(action, table, key, result.get("error"), "FAIL")
    return ok


@app.route("/borrow/lend", methods=["GET", "POST"])
@perm_required("borrow:lend")
def borrow_lend():
    form = request.form if request.method == "POST" else request.args
    reader_id = form.get("reader_id", "").strip()
    barcode = form.get("barcode", "").strip()
    reader_info = copy_info = None
    holding = []
    if reader_id:
        reader_info = one("""SELECT * FROM v_reader_borrow_check
                             WHERE reader_id=%s OR card_no=%s""", (reader_id, reader_id))
        if not reader_info:
            flash("未找到读者编号或借书证号 %s" % reader_id, "error")
        else:
            reader_id = reader_info["reader_id"]
            holding = q("""SELECT * FROM v_borrow_detail
                            WHERE reader_id=%s AND status IN ('借出','逾期')
                            ORDER BY due_date, borrow_id""", (reader_id,))
    if barcode:
        copy_info = one("SELECT * FROM v_book_copy_detail WHERE barcode=%s", (barcode,))
        if not copy_info:
            flash("未找到馆藏条码 %s" % barcode, "error")

    if request.method == "POST":
        if not reader_id or not barcode:
            flash("请先输入读者编号或证号与馆藏条码", "error")
        elif reader_info and copy_info:
            ok = _circulation_proc("sp_borrow_book", (reader_id, barcode), ("borrow_id", "msg"),
                                   "流通.借书", "borrow_record", barcode)
            if ok:
                return redirect(url_for("borrow_lend", reader_id=reader_id))

    recent = q("""SELECT * FROM v_borrow_detail
                   WHERE status IN ('借出','逾期') ORDER BY borrow_id DESC LIMIT 20""")
    return render_template("borrow_lend.html", reader_id=reader_id, barcode=barcode,
                           reader_info=reader_info, copy_info=copy_info, holding=holding, recent=recent)


@app.route("/borrow/renew", methods=["POST"])
@perm_required("borrow:lend")
def borrow_renew():
    try:
        bid = int(request.form.get("borrow_id", ""))
    except (TypeError, ValueError):
        flash("借阅记录编号无效", "error")
        return redirect(url_for("borrow_lend"))
    _circulation_proc("sp_renew_book", (bid,), ("msg",), "流通.续借", "borrow_record", bid)
    return redirect(url_for("borrow_lend", reader_id=request.form.get("reader_id", "")))


# --------------------------------------------------------------------------
# 扫码归还与原单缴费登记
# --------------------------------------------------------------------------
@app.route("/borrow/return", methods=["GET", "POST"])
@perm_required("borrow:return")
def borrow_return():
    form = request.form if request.method == "POST" else request.args
    barcode = form.get("barcode", "").strip()
    if request.method == "POST":
        bid = form.get("borrow_id", type=int)
        condition = form.get("condition")
        if not bid or not barcode or condition not in ("完好", "损坏", "丢失"):
            flash("请重新核对在借记录和完整性检查结果", "error")
        else:
            _circulation_proc("sp_return_book", (bid, barcode, condition), ("msg",),
                              "流通.还书", "borrow_record", bid)
        return redirect(url_for("borrow_return", barcode=barcode))

    loan = last_damage = None
    if barcode:
        loan = one("""SELECT b.*, c.status AS copy_status, c.price,
                             f.fine_id, f.status AS fine_status, f.amount-f.paid_amount AS balance,
                             IF(b.overdue_days>0, fn_calc_penalty(r.type_id,'逾期',b.overdue_days,c.price),0) AS estimate
                        FROM v_borrow_detail b JOIN reader r ON r.reader_id=b.reader_id
                        JOIN v_book_copy_detail c ON c.barcode=b.barcode
                        LEFT JOIN fine f ON f.borrow_id=b.borrow_id AND f.violation='逾期'
                       WHERE b.barcode=%s ORDER BY b.borrow_id DESC LIMIT 1""", (barcode,))
        last_damage = one("""SELECT return_date FROM borrow_record WHERE barcode=%s
                              AND return_condition='损坏' ORDER BY borrow_id DESC LIMIT 1""", (barcode,))
    return render_template("borrow_return.html", barcode=barcode, loan=loan, last_damage=last_damage)


@app.route("/borrow/fines")
@perm_required("fine:manage")
def borrow_fines():
    kw = request.args.get("kw", "").strip()
    sql = """SELECT f.*, r.reader_name, b.barcode, b.status AS loan_status, u.real_name
               FROM fine f JOIN reader r ON r.reader_id=f.reader_id
               LEFT JOIN borrow_record b ON b.borrow_id=f.borrow_id
               LEFT JOIN sys_user u ON u.user_id=f.operator_id"""
    if kw:
        sql += " WHERE f.reader_id=%s OR r.reader_name=%s OR b.barcode=%s"
    rows = q(sql + " ORDER BY f.status, f.fine_id DESC", (kw, kw, kw) if kw else ())
    return render_template("borrow_fines.html", rows=rows, kw=kw)


@app.route("/borrow/fines/<int:fid>/pay", methods=["POST"])
@perm_required("fine:manage")
def borrow_pay(fid):
    method = request.form.get("pay_method")
    if method in ("现金", "扫码", "校园卡"):
        _circulation_proc("sp_pay_fine", (fid, method), ("msg",), "流通.缴费", "fine", fid)
    else:
        flash("请选择有效的缴费方式", "error")
    return redirect(url_for("borrow_fines", kw=request.form.get("kw", "")))


# --------------------------------------------------------------------------
# 预约管理（读者自助 + 管理员代办；取消预约；释放过期预约）
# --------------------------------------------------------------------------
@app.route("/borrow/reserve")
@login_required
def borrow_reserve():
    is_staff = "borrow:reserve" in g.perms
    my_reader = None if is_staff else _self_service_reader()
    status = request.args.get("status", "").strip()
    kw = request.args.get("kw", "").strip()
    sql = "SELECT * FROM v_reservation_detail WHERE 1=1"
    args = []
    if not is_staff:
        sql += " AND reader_id=%s"
        args.append(my_reader)
    else:
        if kw:
            like = "%" + kw + "%"
            sql += " AND (title LIKE %s OR isbn LIKE %s OR reader_name LIKE %s OR barcode LIKE %s)"
            args += [like, like, like, like]
        if status:
            sql += " AND status=%s"
            args.append(status)
    sql += """ ORDER BY FIELD(status,'WAITING','NOTIFIED','PICKED','EXPIRED','CANCELLED'),
                        isbn, priority, reserve_id"""
    rows = q(sql, args)
    readers = q("SELECT reader_id, reader_name FROM reader WHERE status='正常' ORDER BY reader_id") if is_staff else []
    books = q("SELECT isbn, title FROM book_title ORDER BY title")
    return render_template("borrow_reserve.html", rows=rows, is_staff=is_staff, my_reader=my_reader,
                           readers=readers, books=books, status=status, kw=kw)


@app.route("/borrow/reserve/new", methods=["POST"])
@login_required
def borrow_reserve_new():
    is_staff = "borrow:reserve" in g.perms
    reader_id = request.form.get("reader_id", "").strip()
    isbn = request.form.get("isbn", "").strip()
    if not is_staff:
        reader_id = _self_service_reader()
    if not reader_id or not isbn:
        flash("请选择读者与书目", "error")
    else:
        _circulation_proc("sp_reserve_add", (reader_id, isbn), ("msg",), "流通.登记预约", "reservation", isbn)
    return redirect(url_for("borrow_reserve"))


@app.route("/borrow/reserve/<int:rid>/cancel", methods=["POST"])
@login_required
def borrow_reserve_cancel(rid):
    is_staff = "borrow:reserve" in g.perms
    my_reader = None if is_staff else _self_service_reader()
    rv = one("SELECT reader_id FROM reservation WHERE reserve_id=%s", (rid,))
    if not rv:
        flash("预约单不存在", "error")
        return redirect(url_for("borrow_reserve"))
    if not is_staff and rv["reader_id"] != my_reader:
        abort(403)
    _circulation_proc("sp_cancel_reservation", (rid,), ("msg",), "流通.取消预约", "reservation", rid)
    return redirect(url_for("borrow_reserve"))


@app.route("/borrow/reserve/release", methods=["POST"])
@perm_required("borrow:reserve")
def borrow_reserve_release():
    _circulation_proc("sp_release_expired_reservations", (), ("cnt", "msg"), "流通.释放过期预约", "reservation", None)
    return redirect(url_for("borrow_reserve"))


# --------------------------------------------------------------------------
# 借阅记录综合查询（馆员全量多条件；读者登录后自动锁定仅查本人）
# --------------------------------------------------------------------------
def _query_borrow_records():
    """按当前请求参数查询借阅记录；返回 (rows, 页面筛选条件)。

    权限隔离：非流通馆员（读者）一律强制追加 reader_id 条件，忽略传入的
    kw / reader_id / status / group，防止越权查看他人借阅记录。
    """
    is_staff = _circ_staff()
    kw = request.args.get("kw", "").strip()
    reader_id = request.args.get("reader_id", "").strip()
    status = request.args.get("status", "").strip()
    group = request.args.get("group", "").strip()
    dfrom = request.args.get("date_from", "").strip()
    dto = request.args.get("date_to", "").strip()
    sql = "SELECT * FROM v_borrow_detail WHERE 1=1"
    args = []
    if not is_staff:
        sql += " AND reader_id=%s"
        args.append(_self_service_reader())
        kw = reader_id = status = group = ""
    else:
        if kw:
            like = "%" + kw + "%"
            sql += " AND (reader_name LIKE %s OR book_title LIKE %s OR barcode LIKE %s OR isbn LIKE %s)"
            args += [like, like, like, like]
        if group:
            sql += " AND (dept LIKE %s OR class_name LIKE %s OR type_name LIKE %s)"
            args += ["%" + group + "%"] * 3
        if reader_id:
            sql += " AND reader_id=%s"
            args.append(reader_id)
        if status:
            sql += " AND status=%s"
            args.append(status)
    if _valid_date(dfrom):
        sql += " AND borrow_date >= %s"
        args.append(dfrom)
    if _valid_date(dto):
        sql += " AND borrow_date <= %s"
        args.append(dto)
    sql += " ORDER BY borrow_id DESC LIMIT 500"
    rows = q(sql, args)
    return rows, dict(is_staff=is_staff, kw=kw, group=group, reader_id=reader_id, status=status,
                      dfrom=dfrom, dto=dto)


@app.route("/borrow/records")
@login_required
def borrow_records():
    rows, ctx = _query_borrow_records()
    return render_template("borrow_records.html", rows=rows, **ctx)


@app.route("/borrow/records.csv")
@login_required
def borrow_records_csv():
    """导出当前筛选条件下的借阅记录 CSV（复用同一查询与权限隔离逻辑）。"""
    rows, ctx = _query_borrow_records()
    headers = ["借阅号", "读者编号", "读者", "读者类别", "部门", "班级", "书名", "ISBN", "条码",
               "图书分类", "借出日期", "应还日期", "实还日期", "续借次数", "状态", "超期天数"]
    data = [(r["borrow_id"], r["reader_id"], r["reader_name"], r["type_name"], r["dept"],
             r["class_name"], r["book_title"], r["isbn"], r["barcode"], r["category_name"],
             r["borrow_date"], r["due_date"], r["return_date"] or "", r["renew_count"],
             r["status"], r["overdue_days"]) for r in rows]
    return _csv_response("borrow_records.csv", headers, data)


# --------------------------------------------------------------------------
# 借阅史与借阅次数统计（图书被借史 + 按读者/图书统计；读者仅查本人）
# --------------------------------------------------------------------------
def _borrow_stats_data():
    """按当前登录身份取统计与借阅史数据；读者仅返回本人相关记录。"""
    is_staff = _circ_staff()
    my_reader = None if is_staff else _self_service_reader()
    isbn = request.args.get("isbn", "").strip()

    if is_staff:
        book_stat = q("""SELECT * FROM v_book_borrow_stat
                          ORDER BY borrow_cnt DESC, isbn LIMIT 30""")
        reader_stat = q("""SELECT * FROM v_reader_borrow_stat
                            ORDER BY borrow_total DESC, reader_id LIMIT 50""")
    else:
        book_stat = q("""SELECT b.isbn, b.title, b.author, b.category_code, b.category_name,
                                 COUNT(*) AS borrow_cnt, 1 AS reader_cnt
                            FROM v_book_borrow_history h JOIN v_book_catalog b ON b.isbn=h.isbn
                           WHERE h.reader_id=%s
                           GROUP BY b.isbn, b.title, b.author, b.category_code, b.category_name
                           ORDER BY borrow_cnt DESC, b.isbn""", (my_reader,))
        reader_stat = q("SELECT * FROM v_reader_borrow_stat WHERE reader_id=%s", (my_reader,))

    book_hist = []
    if isbn:
        if is_staff:
            book_hist = q("""SELECT * FROM v_book_borrow_history WHERE isbn=%s
                              ORDER BY borrow_date DESC, borrow_id DESC""", (isbn,))
        else:
            book_hist = q("""SELECT * FROM v_book_borrow_history
                              WHERE isbn=%s AND reader_id=%s
                              ORDER BY borrow_date DESC, borrow_id DESC""", (isbn, my_reader))

    return dict(is_staff=is_staff, my_reader=my_reader, isbn=isbn,
                book_stat=book_stat, reader_stat=reader_stat, book_hist=book_hist)


@app.route("/borrow/stats")
@login_required
def borrow_stats():
    return render_template("borrow_stats.html", **_borrow_stats_data())


@app.route("/borrow/stats/books.csv")
@login_required
def borrow_stats_books_csv():
    """导出图书借阅次数排行 CSV（读者仅导出本人借过的书）。"""
    ctx = _borrow_stats_data()
    headers = ["ISBN", "书名", "作者", "分类代码", "分类名称", "被借册次", "借阅人数"]
    data = [(b["isbn"], b["title"], b["author"] or "", b["category_code"], b["category_name"],
             b["borrow_cnt"], b["reader_cnt"]) for b in ctx["book_stat"]]
    return _csv_response("borrow_book_stat.csv", headers, data)


@app.route("/borrow/stats/readers.csv")
@login_required
def borrow_stats_readers_csv():
    """导出读者借阅次数统计 CSV（读者仅导出本人一行）。"""
    ctx = _borrow_stats_data()
    headers = ["读者编号", "读者姓名", "学号/工号", "部门", "班级", "读者类别",
               "累计借阅", "在借", "超期", "已还", "续借合计"]
    data = [(r["reader_id"], r["reader_name"], r["campus_no"], r["dept"], r["class_name"],
             r["type_name"], r["borrow_total"], r["holding_cnt"], r["overdue_cnt"],
             r["returned_cnt"], r["renew_total"]) for r in ctx["reader_stat"]]
    return _csv_response("borrow_reader_stat.csv", headers, data)


@app.route("/borrow/stats/history.csv")
@login_required
def borrow_stats_history_csv():
    """导出指定 ISBN 的图书被借阅史 CSV（读者仅导出本人记录）。"""
    ctx = _borrow_stats_data()
    headers = ["借阅号", "ISBN", "书名", "作者", "条码", "读者编号", "读者", "学号/工号",
               "借出日期", "应还日期", "实还日期", "续借次数", "状态"]
    data = [(h["borrow_id"], h["isbn"], h["title"], h["author"] or "", h["barcode"],
             h["reader_id"], h["reader_name"], h["campus_no"], h["borrow_date"],
             h["due_date"], h["return_date"] or "", h["renew_count"], h["status"])
            for h in ctx["book_hist"]]
    return _csv_response("borrow_book_history.csv", headers, data)


if __name__ == "__main__":
    port = int(os.environ.get("APP_PORT", "5000"))
    app.run(host="127.0.0.1", port=port, debug=False)
