# -*- coding: utf-8 -*-
"""数据库连接配置。
默认连接本机 3306 的 MySQL 8.0（libdb 库，应用账号 libapp）。
如需换端口/账号，可用环境变量覆盖：LIBDB_HOST / LIBDB_PORT / LIBDB_USER / LIBDB_PASSWORD / LIBDB_NAME
"""
import os

DB_CONFIG = {
    "host": os.environ.get("LIBDB_HOST", "127.0.0.1"),
    "port": int(os.environ.get("LIBDB_PORT", "3306")),
    "user": os.environ.get("LIBDB_USER", "libapp"),
    "password": os.environ.get("LIBDB_PASSWORD", "Lib@2026"),
    "database": os.environ.get("LIBDB_NAME", "libdb"),
    "charset": "utf8mb4",
}

APP_TITLE = "图书管理系统 · 读者管理与用户管理"
