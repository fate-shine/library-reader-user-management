# 高校图书馆图书管理系统

数据库课程设计（2026-2027-1）。Web 应用使用 Python Flask、PyMySQL 和 MySQL 的 `libdb`。读者账号与借书证、书目与馆藏单册、预约与借还、罚款与缴费通过同一套权限和操作日志衔接。

**已有数据库请先看[增量升级与联调说明](docs/Flask联调与升级.md)。** `db/all_in_one.sql` 只用于新建或重置演示库，会删除原有 `libdb` 并重建演示账号。

## 功能概览

| 模块 | 功能 |
|---|---|
| 用户管理 | 用户账号增删改查/停用启用、角色管理、33 项功能权限、用户单个/批量分配角色 |
| 读者管理 | 读者注册与身份认证、读者档案检索与维护、读者类型（等级）调整、读者注销 |
| 借书证管理 | 开证、挂失、解挂、补办（须归还图书并缴清罚款）、借书证状态流转日志 |
| 规则配置 | 读者类型借阅参数与可借图书分类、逾期/损坏/丢失处罚规则、罚款试算 |
| 画像与标签 | 基于借阅历史生成读者画像、标签分类维护、自动匹配与手动标注 |
| 读者自助 | 读者本人查看档案、借阅权限、画像与借书证记录（仅本人，越权返回 403） |
| 中图法分类 | 分类层级维护（自动层级、循环校验、引用保护），与书目/借阅规则关联 |
| 书目管理 | ISBN 规范化与校验位校验、新增/修改书目、按 ISBN/题名/作者/分类检索、登记馆藏 |
| 馆藏单册 | 馆藏号按年自动分配（CP-年份-六位序号）、区-架-层架位与容量校验、确认入库/上架/移架/下架/注销、单册档案 |
| 预约到书 | 预约排队（优先级）、按分类/ISBN/状态查询、按预约数量排序发书、到书通知（分配副本并生成取书截止日） |
| 借阅与续借 | 读者编号或借书证号验证、预约核销、续借、按读者类别及部门班级筛选、本人记录与统计、打印及 CSV 导出 |
| 归还与缴费 | 完好归还待入库、损坏转待修复、丢失退出流通、逾期开单与原单缴费登记 |
| 馆藏检索 | 按书名/作者/ISBN/条码/分类（含下级）组合检索，显示每册在架/借出/预约保留等状态与所在区、架、层 |
| 馆藏统计 | 分类占比扇形图与柱状图、分类树明细、近 30 天热门借阅分类排行、分区/书架层分布、月度流通率环比同比、库存快照、打印 |
| 借阅排行与推荐 | 图书借阅畅销排行、读者聚类标签（偏好大类 + 借阅频次）、按偏好大类的热门书目推荐 |
| 操作日志与审计 | 公共操作日志自动记录操作人/动作/对象/结果（数据库触发器禁止改删），按关键字/结果/日期查询 |

![工作台](docs/screenshots/01-dashboard.png)
![读者详情](docs/screenshots/07-reader-detail.png)

## 技术栈

- **数据库**：MySQL 8.0（InnoDB、utf8mb4），共 27 张表（15 本模块 + 3 接口 + 9 编目馆藏）、29 个视图、11 个触发器、35 个存储过程、6 个函数、1 个预约释放事件、4 个数据库角色与 6 个账号
- **后端**：Python 3.13、Flask 3.x、PyMySQL、Jinja2
- **前端**：服务端渲染模板 + 原生 CSS（无前端框架依赖）
- **建模**：Microsoft Visio（陈氏 E-R 图、功能结构图、状态流转图）

## 目录结构

```
library-reader-user-management/
├─ app/                      Flask 应用
│  ├─ app.py                 路由、权限装饰器、事务与存储过程调用
│  ├─ config.py              数据库连接配置（环境变量可覆盖）
│  ├─ circulation_report.py  月度借阅趋势计算（纯函数）
│  ├─ inventory_report.py    馆藏统计与流通率计算（纯函数）
│  ├─ templates/             Jinja2 页面模板
│  └─ static/style.css
├─ db/                       数据库脚本（按下面的初始化顺序执行）
│  ├─ 01_schema.sql          建库 + 18 张表 + 约束/索引
│  ├─ 02_seed.sql            初始数据（权限项、角色、读者类型、读者、借书证、规则、样例）
│  ├─ 03_views.sql           12 个子模式视图
│  ├─ 04_triggers.sql        8 个触发器
│  ├─ 05_procedures.sql      9 个存储过程 + 1 个函数
│  ├─ 06_privileges.sql      数据库角色与账号（最小授权）
│  ├─ 07_test.sql            事务与业务规则测试（9 组用例）
│  ├─ 08_cataloging.sql      编目与馆藏：9 张新表、5 函数、7 视图、3 触发器、18 存储过程、演示数据、权限
│  ├─ 09_recommend.sql       借阅排行与读者聚类推荐（4 个视图 + 授权）
│  ├─ 10_repair_completion.sql 修复完成后转待上架
│  ├─ 10_borrow.sql          借阅、续借、取消预约与超时释放
│  ├─ 10_borrow_test.sql     借阅测试，单独执行
│  ├─ 11_return.sql          还书、赔偿与原单缴费登记
│  └─ all_in_one.sql         由 tools/merge_sql.py 合并的 11 个初始化脚本
├─ docs/
│  ├─ images/                E-R 图、功能结构图、状态流转图（PNG）
│  ├─ visio/                 Visio 源文件（.vsdx，可编辑）
│  ├─ screenshots/           程序界面截图
│  ├─ 管腾飞-阶段1需求与数据库设计.md / 管腾飞-实施进度.md
│  └─ 方靖凯-编目与馆藏模块设计与实施说明.md
├─ tools/
│  ├─ smoke_test.py          页面冒烟测试
│  ├─ func_test.py           读者/用户管理表单功能测试
│  ├─ catalog_func_test.py   编目/馆藏/预约/报表/日志表单功能测试
│  ├─ test_circulation_report.py / test_catalog_logic.py   单元测试
│  ├─ test_stage5_mysql.py / circulation_checks.py   隔离库联调
│  ├─ test_borrow_concurrency.py   多读者并发借同一册
│  ├─ merge_sql.py           合并总脚本
│  ├─ backup_db.py           逻辑备份（mysqldump）
│  └─ restore_db.py          从备份恢复（mysql）
├─ requirements.txt
└─ README.md
```

## 快速开始

### 1. 新建演示库（目标 MySQL 8.0）

下列重定向命令适用于 Windows CMD 或 Bash。在 PowerShell 中可进入 mysql 客户端后执行 `source db/all_in_one.sql`。全新安装时选择分步导入或总脚本其中一种。

```bash
mysql -h127.0.0.1 -P3306 -uroot -p --default-character-set=utf8mb4 < db/01_schema.sql
mysql -h127.0.0.1 -P3306 -uroot -p --default-character-set=utf8mb4 < db/02_seed.sql
mysql -h127.0.0.1 -P3306 -uroot -p --default-character-set=utf8mb4 < db/03_views.sql
mysql -h127.0.0.1 -P3306 -uroot -p --default-character-set=utf8mb4 < db/04_triggers.sql
mysql -h127.0.0.1 -P3306 -uroot -p --default-character-set=utf8mb4 < db/05_procedures.sql
mysql -h127.0.0.1 -P3306 -uroot -p --default-character-set=utf8mb4 < db/06_privileges.sql
mysql -h127.0.0.1 -P3306 -uroot -p --default-character-set=utf8mb4 < db/08_cataloging.sql
mysql -h127.0.0.1 -P3306 -uroot -p --default-character-set=utf8mb4 < db/09_recommend.sql
mysql -h127.0.0.1 -P3306 -uroot -p --default-character-set=utf8mb4 < db/10_repair_completion.sql
mysql -h127.0.0.1 -P3306 -uroot -p --default-character-set=utf8mb4 < db/10_borrow.sql
mysql -h127.0.0.1 -P3306 -uroot -p --default-character-set=utf8mb4 < db/11_return.sql
```

> 也可以直接执行合并后的总脚本一次完成（01~06、08、09、两份 10 业务脚本、11）：
> `mysql -h127.0.0.1 -P3306 -uroot -p --default-character-set=utf8mb4 < db/all_in_one.sql`
> （`python tools/merge_sql.py` 可在修改分脚本后重新生成；`01_schema.sql` 含 `DROP DATABASE IF EXISTS libdb`，重复执行会重建数据库）

> `06_privileges.sql` 会创建程序使用的应用账号 `libapp`（密码 `Lib@2026`，仅允许 127.0.0.1 连接）；`08_cataloging.sql` 还会创建编目管理员的数据库角色 `r_catalog_admin` 与账号 `catalog_admin@localhost`（密码 `Catalog@2026`，最小授权）。

### 2. 启动程序

在项目根目录使用 Windows CMD。新建演示库使用默认配置时可以省略四行 `set` 命令。

```bat
python -m pip install -r requirements.txt
set "LIBDB_HOST=127.0.0.1"
set "LIBDB_PORT=3306"
set "LIBDB_USER=libapp"
set "LIBDB_PASSWORD=Lib@2026"
python app/app.py
```

打开 [本机图书管理系统](http://127.0.0.1:5000)。默认每次启动生成新的会话密钥，重启后需重新登录。多进程运行应在环境变量 `LIBDB_SECRET_KEY` 中配置一致的随机密钥。

### 3. 演示账号

| 账号 | 密码 | 身份 |
|---|---|---|
| `admin` | `admin123` | 系统管理员（全部功能） |
| `lib_reader` | `123456` | 读者管理员 |
| `lib_circ` | `123456` | 流通管理员（借还、预约、缴费、挂失与解挂） |
| `lib_cat` | `123456` | 编目管理员（分类/书目/馆藏/预约/报表，无操作日志查看权限） |
| `2023010101` / 借书证号 `C20260001` | `123456` | 读者本人（馆藏检索、自助预约、本人记录与画像） |

> 数据库层另有 `catalog_admin@localhost` / `Catalog@2026`（角色 `r_catalog_admin`），用于验证“编目管理员”数据库账号的最小授权，与程序登录账号 `lib_cat` 对应同一业务角色。

> 演示数据说明：`R20260003` 赵一鸣有 1 册未还 + 3.30 元未缴罚款（补办被拒）；`R20260008` 何佳怡已还清无欠款（补办成功）；`R20260012` 以后为运行时生成。
> 新建演示库的正常在借样例以导入日为基准。画像可从「读者画像」刷新。升级保留已有记录及真实应还日。

## 数据库设计要点

### 概念结构（陈氏 E-R 图）

![读者管理子模块 E-R 图](docs/images/ER2-读者管理子模块.png)

- 用户管理：用户 —(担任, M:N)— 角色 —(拥有, M:N)— 功能权限
- 读者管理：读者 —(属于, N:1)— 读者类型 —(可借, M:N)— 图书分类；读者类型 —(适用, 1:N)— 处罚规则；读者 —(持有, 1:N)— 借书证 —(产生, 1:N)— 借书证变更日志；读者 —(标注, M:N)— 标签；读者 —(生成, 1:1)— 读者画像
- 三张 E-R 图（用户管理子模块 / 读者管理子模块 / 系统总体）的源文件在 `docs/visio/陈氏ER图-读者与用户管理模块.vsdx`

![系统总体 E-R 图](docs/images/ER3-系统总体.png)

### 逻辑与物理结构

- **读者与用户模块的 15 个关系模式**均达 3NF/BCNF；读者类型参数独立成表，避免冗余与更新异常
- **函数唯一索引**保证"同一读者/同一用户同一时刻只有一张非注销借书证"：
  `UNIQUE KEY uk_active_reader ((IF(status <> '注销', reader_id, NULL)))`
- **11 类用户定义约束**：手机号正则、参数范围、处罚比例≤100%、封顶≥起罚等（CHECK + 触发器双重校验）
- **子模式视图**：`v_reader_detail`（屏蔽密码）、`v_reader_borrow_right`（借阅权限+剩余可借）、`v_reader_outstanding`（未还/未缴，补办前置校验）、`v_reader_tag_list`、`v_reader_profile_view`、`v_card_status` 等 12 个
- **触发器**：借书证状态变化自动写 `card_event` 审计日志；读者注销联动账号与借书证失效；内置角色禁止删除
- **存储过程/函数**：`sp_register_reader`（账号+角色+读者+借书证，单事务）、`sp_reissue_card`（行锁+前置校验+旧证注销+新证启用）、`sp_deregister_reader`、`sp_batch_grant_role`、`sp_refresh_profile`（画像+自动标签）、`fn_calc_penalty`（罚款试算）等
- **安全**：密码 PBKDF2-SHA256 摘要存储；登录日志 `login_log`；应用层 `@perm_required` 按权限编码控制；数据库层分角色授权

![借书证状态流转图](docs/images/fig4-5-借书证状态流转图.png)

## 界面一览

| | |
|---|---|
| ![读者档案](docs/screenshots/06-readers.png) | ![借书证管理](docs/screenshots/08-cards.png) |
| ![借阅规则](docs/screenshots/09-rules.png) | ![处罚规则与试算](docs/screenshots/10-penalties.png) |
| ![角色权限分配](docs/screenshots/04-role-perms.png) | ![读者画像](docs/screenshots/12-profiles.png) |

## 测试

```bash
python tools/smoke_test.py    # 需先启动程序：页面与权限边界
python tools/func_test.py     # 30 项表单功能与异常分支（会修改数据，跑完请重建演示数据）
python tools/catalog_func_test.py   # 编目/馆藏/预约/报表/日志 81 项表单功能测试（建议先执行 db/all_in_one.sql 重置）
# 数据库层：db/07_test.sql（9 组事务与规则用例，逐条 CALL 并观察 OUT 参数）；db/08_cataloging.sql 内含演示数据与约束
python -m unittest discover -s tools -p "test_*.py"   # 25 个单元测试：月度趋势、流通率、ISBN、分类树、页面渲染与权限拦截
```

### 备份与恢复

```bash
python tools/backup_db.py --host 127.0.0.1 --port 3306 --user root --password 你的密码 --gzip
python tools/restore_db.py backups/libdb_YYYYmmdd_HHMMSS.sql.gz --host 127.0.0.1 --port 3306 --user root --password 你的密码
```

- `backup_db.py` 以 `mysqldump --single-transaction --routines --triggers --events --databases libdb` 导出结构、数据、视图、触发器、存储过程/函数与事件，文件保存在 `backups/`（不入库）。
- `restore_db.py` 先交互确认（脚本化可加 `--yes`），恢复后自动统计表、视图、存储过程/函数、触发器的数量。

### 月度借阅趋势（管腾飞，阶段性成果）

登录具有 `report:view` 权限的账号，在「统计报表 → 月度借阅趋势」查看图表、表格与打印页面。统计使用现有 `libdb.borrow_record` 接口表，以借出次数为指标；补齐无借阅的自然月，按照上月和上年同月计算环比、同比，分母为零时显示“无基数”。流通率另见「馆藏统计与流通率」，其分母来自对应月份的库存快照。

阶段 1 的需求、ER、关系模式和物理设计见 `docs/管腾飞-阶段1需求与数据库设计.md`；未完成项及接口风险见 `docs/管腾飞-实施进度.md`。

### 预约与借还

| 菜单 | 路径 | 说明 |
|---|---|---|
| 借阅办理与预约 | `/borrow/lend`、`/borrow/reserve` | 证号或读者编号验证、借书、续借、预约与取书核销 |
| 借阅记录与统计 | `/borrow/records`、`/borrow/stats` | 按当前筛选条件导出记录，按图书、读者或指定 ISBN 导出统计及借阅史。读者仅看本人数据 |
| 还书与缴费 | `/borrow/return`、`/borrow/fines` | 完好归还待入库、损坏转待修复、丢失退出流通、逾期开单与原单缴费登记 |

### 编目 · 馆藏 · 统计与审计（方靖凯）

| 菜单 | 路径 | 说明 |
|---|---|---|
| 馆藏检索 | `/catalog/search` | 书名/作者/ISBN/条码/分类（含下级）组合检索，显示每册状态与所在区、架、层 |
| 书目管理 | `/catalog/books` | 书目检索、新增/编辑（ISBN 规范化 + 校验位校验）、详情、登记馆藏 |
| 馆藏单册 | `/catalog/copies` | 状态筛选、确认入库、上架（容量校验）、移架、下架、注销、单册档案 |
| 中图法分类 | `/catalog/categories` | 分类树维护：自动层级、循环校验、引用保护 |
| 分区与书架 | `/catalog/areas` | 分区（热门区标记）、书架层与容量调整、占用率 |
| 预约到书通知 | `/catalog/reservations` | 预约登记、按分类/状态查询、按预约数量排序发书、到书通知 |
| 馆藏统计与流通率 | `/reports/stock` | 一级大类占比扇形图/柱状图、分类树明细、近 30 天热门借阅分类排行、分区与架层分布、月度流通率环比同比、月度快照、打印 |
| 借阅排行与推荐 | `/reports/reading` | 借阅畅销排行 TOP10、读者聚类标签分布与明细、读者推荐结果 |
| 操作日志 | `/oplog` | 关键字/结果/日期查询公共操作日志（仅 `log:view`） |

- 流通率口径：当月借出册次 ÷ 当月库存快照（`inventory_snapshot`，`scope='ALL'`）在架可流通册数 × 100；环比/同比按自然月，基期为 0 或缺失显示“无基数”。快照由报表页“生成 / 重算该月快照”调用 `sp_take_inventory_snapshot` 生成。
- 演示数据：中图法 51 个分类节点、33 种书目、47 册馆藏（`CP-2026-000001~000011` 演示单册 + 36 册与借阅记录对齐的馆藏；`CP-2026-000012~000015` 留给上架/移架/注销测试）、4 个分区 14 个架位（`D-03-1` 容量 2 用于满架校验）、3 条预约（《活着》2 人排队、《深入理解计算机系统》暂无在架副本）、2026-09~2026-11 三个月的 ALL 与一级大类快照。
- 详细表结构、状态机、存储过程清单、任务对照与已知限制见 [`docs/方靖凯-编目与馆藏模块设计与实施说明.md`](docs/方靖凯-编目与馆藏模块设计与实施说明.md)。

## 说明

- 本项目为课程设计作品，仅用于学习与交流；演示数据为虚构。
- [联调说明](docs/Flask联调与升级.md)包含已有库升级、借还操作、实测范围与未覆盖事项。

## 团队资料（整组数据库设计汇总）

`团队资料/图书管理系统数据库/` 是小组成员的整组数据库设计成果，可直接对照查看本模块（读者管理与用户管理）在整个图书管理系统中的位置：

- 数据库名 `library_db`（MySQL 8.4 / utf8mb4）：15 张基本表、10 个视图、4 个函数、15 个存储过程、3 个触发器
- `SQL脚本/`：01 建表 → 02 视图/函数/存储过程/触发器 → 03 演示数据 → 04 分模块验证 → 05 业务流程联调 → 06 补充书目与推荐过程
- `《系统规划报告》图书管理系统.docx`、`README-设计说明.md`、`提交记录.md`、`task.md`
- `截图/`：数据库对象总览、表结构、借阅/罚款/流通/统计/聚类推荐等 17 张运行截图
- `课程资料/`：题目、报告模板、评分表、任务规划与大纲、六讲讲解笔记

> Web 应用只连接 `db/` 对应的 `libdb`。`团队资料/` 中的 `library_db` 是早期设计资料，两套脚本不能混用。
