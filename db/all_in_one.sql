-- =============================================================
-- 图书管理系统 · 数据库总脚本（由 tools/merge_sql.py 自动合并，请勿手工修改）
-- DBMS: MySQL 8.0    字符集: utf8mb4    引擎: InnoDB
-- 组成：01_schema.sql、02_seed.sql、03_views.sql、04_triggers.sql、05_procedures.sql、06_privileges.sql、08_cataloging.sql、09_recommend.sql、10_repair_completion.sql、10_borrow.sql、11_return.sql（07_test.sql 除外）
-- 用法：mysql -uroot -p --default-character-set=utf8mb4 < db/all_in_one.sql
-- 说明：01_schema.sql 含 DROP DATABASE IF EXISTS libdb，重复执行会清空并重建数据库；
--       07_test.sql 为验收测试脚本，不并入本总脚本。
-- =============================================================

SET NAMES utf8mb4;


-- =============================================================
-- >>>>> 文件：01_schema.sql —— 数据库与基本表（物理结构设计）
-- =============================================================

-- =============================================================
-- 图书管理系统 · 第一部分：读者管理与用户管理
-- 01 数据库与基本表（物理结构设计）
-- DBMS: MySQL 8.0   字符集: utf8mb4   引擎: InnoDB
-- 说明：标注【接口表】的表由其他分工模块负责维护，本模块只读引用，
--       字段与表名为全组约定的第一版接口。
-- =============================================================

DROP DATABASE IF EXISTS libdb;
CREATE DATABASE libdb DEFAULT CHARACTER SET utf8mb4 COLLATE utf8mb4_general_ci;
USE libdb;

-- 0.【接口表·编目管理】中图法图书分类（提前建立，供 reader_type_category 外键引用）
CREATE TABLE book_category (
  category_code CHAR(1)     NOT NULL COMMENT '中图法大类代码',
  category_name VARCHAR(30) NOT NULL COMMENT '类名',
  parent_code   CHAR(1)     NULL     COMMENT '上位类',
  description   VARCHAR(200) NULL    COMMENT '类目说明',
  PRIMARY KEY (category_code)
) ENGINE=InnoDB COMMENT='【接口表·编目管理】图书分类表';

-- =============================================================
-- 一、用户管理模块
-- =============================================================

-- 1. 功能权限项表
CREATE TABLE sys_permission (
  perm_id      INT          NOT NULL AUTO_INCREMENT COMMENT '权限编号',
  perm_code    VARCHAR(50)  NOT NULL COMMENT '权限编码，格式 模块:操作',
  perm_name    VARCHAR(50)  NOT NULL COMMENT '权限名称',
  module       VARCHAR(30)  NOT NULL COMMENT '所属功能模块',
  description  VARCHAR(200) NULL     COMMENT '权限说明',
  status       TINYINT      NOT NULL DEFAULT 1 COMMENT '1启用 0停用',
  PRIMARY KEY (perm_id),
  UNIQUE KEY uk_perm_code (perm_code),
  CONSTRAINT chk_perm_status CHECK (status IN (0,1))
) ENGINE=InnoDB COMMENT='功能权限项表';

-- 2. 角色表
CREATE TABLE sys_role (
  role_id      INT          NOT NULL AUTO_INCREMENT COMMENT '角色编号',
  role_code    VARCHAR(30)  NOT NULL COMMENT '角色编码',
  role_name    VARCHAR(50)  NOT NULL COMMENT '角色名称',
  description  VARCHAR(200) NULL     COMMENT '角色描述',
  is_builtin   TINYINT      NOT NULL DEFAULT 0 COMMENT '1内置角色(不可删除) 0自定义',
  status       TINYINT      NOT NULL DEFAULT 1 COMMENT '1启用 0停用',
  created_at   DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '创建时间',
  PRIMARY KEY (role_id),
  UNIQUE KEY uk_role_code (role_code),
  UNIQUE KEY uk_role_name (role_name),
  CONSTRAINT chk_role_status CHECK (status IN (0,1))
) ENGINE=InnoDB COMMENT='角色表';

-- 3. 角色—权限关联表（多对多）
CREATE TABLE sys_role_permission (
  role_id      INT         NOT NULL COMMENT '角色编号',
  perm_id      INT         NOT NULL COMMENT '权限编号',
  granted_by   VARCHAR(30) NULL     COMMENT '授权人',
  granted_at   DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '授权时间',
  PRIMARY KEY (role_id, perm_id),
  CONSTRAINT fk_rp_role FOREIGN KEY (role_id) REFERENCES sys_role (role_id) ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT fk_rp_perm FOREIGN KEY (perm_id) REFERENCES sys_permission (perm_id) ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB COMMENT='角色权限关联表';

-- 4. 用户账号表（所有获授权使用系统的角色：管理员、馆员、读者）
CREATE TABLE sys_user (
  user_id       INT          NOT NULL AUTO_INCREMENT COMMENT '用户编号',
  login_name    VARCHAR(30)  NOT NULL COMMENT '登录账号（学校统一用户ID/学工号）',
  password_hash VARCHAR(200) NOT NULL COMMENT '密码摘要（PBKDF2-SHA256，绝不存明文）',
  real_name     VARCHAR(30)  NOT NULL COMMENT '姓名',
  identity_type VARCHAR(10)  NOT NULL DEFAULT '学生' COMMENT '身份类型',
  phone         VARCHAR(20)  NULL     COMMENT '手机号',
  email         VARCHAR(50)  NULL     COMMENT '电子邮箱',
  status        ENUM('正常','停用','注销') NOT NULL DEFAULT '正常' COMMENT '账号状态',
  campus_uid    VARCHAR(30)  NULL     COMMENT '学校统一认证ID',
  last_login_at DATETIME     NULL     COMMENT '最后登录时间',
  created_at    DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '建档时间',
  updated_at    DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP COMMENT '更新时间',
  PRIMARY KEY (user_id),
  UNIQUE KEY uk_login_name (login_name),
  UNIQUE KEY uk_campus_uid (campus_uid),
  CONSTRAINT chk_user_identity CHECK (identity_type IN ('学生','教师','职工','校外')),
  CONSTRAINT chk_user_phone CHECK (phone IS NULL OR phone REGEXP '^1[3-9][0-9]{9}$')
) ENGINE=InnoDB COMMENT='用户账号表';

-- 5. 用户—角色关联表（多对多）
CREATE TABLE sys_user_role (
  user_id      INT         NOT NULL COMMENT '用户编号',
  role_id      INT         NOT NULL COMMENT '角色编号',
  assigned_by  VARCHAR(30) NULL     COMMENT '分配人',
  assigned_at  DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '分配时间',
  PRIMARY KEY (user_id, role_id),
  CONSTRAINT fk_ur_user FOREIGN KEY (user_id) REFERENCES sys_user (user_id) ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT fk_ur_role FOREIGN KEY (role_id) REFERENCES sys_role (role_id) ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB COMMENT='用户角色关联表';

-- =============================================================
-- 二、读者管理模块
-- =============================================================

-- 6. 读者类型表（等级类别 + 借阅规则参数）
CREATE TABLE reader_type (
  type_id           INT          NOT NULL AUTO_INCREMENT COMMENT '类型编号',
  type_name         VARCHAR(30)  NOT NULL COMMENT '类型名称（本科生/研究生/教职工/校外访客）',
  max_borrow        SMALLINT     NOT NULL DEFAULT 5  COMMENT '最大可借册数',
  max_days          SMALLINT     NOT NULL DEFAULT 30 COMMENT '单本最长借阅天数',
  max_renew         TINYINT      NOT NULL DEFAULT 1  COMMENT '最大续借次数',
  renew_days        SMALLINT     NOT NULL DEFAULT 15 COMMENT '每次续借天数',
  max_reserve       TINYINT      NOT NULL DEFAULT 2  COMMENT '最大预约册数',
  reserve_keep_days SMALLINT     NOT NULL DEFAULT 3  COMMENT '预约保留天数',
  status            TINYINT      NOT NULL DEFAULT 1  COMMENT '1启用 0停用',
  remark            VARCHAR(200) NULL     COMMENT '备注',
  PRIMARY KEY (type_id),
  UNIQUE KEY uk_type_name (type_name),
  CONSTRAINT chk_rt_status CHECK (status IN (0,1)),
  CONSTRAINT chk_rt_borrow CHECK (max_borrow BETWEEN 0 AND 50),
  CONSTRAINT chk_rt_days   CHECK (max_days BETWEEN 1 AND 365),
  CONSTRAINT chk_rt_renew  CHECK (max_renew BETWEEN 0 AND 5),
  CONSTRAINT chk_rt_rdays  CHECK (renew_days BETWEEN 0 AND 180)
) ENGINE=InnoDB COMMENT='读者类型表（含借阅规则）';

-- 7. 读者类型—可借图书分类关联表（借阅规则之"可借阅的图书类型"）
CREATE TABLE reader_type_category (
  type_id        INT      NOT NULL COMMENT '读者类型编号',
  category_code  CHAR(1)  NOT NULL COMMENT '中图法大类代码 A-Z',
  PRIMARY KEY (type_id, category_code),
  CONSTRAINT fk_rtc_type FOREIGN KEY (type_id) REFERENCES reader_type (type_id) ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT fk_rtc_cat  FOREIGN KEY (category_code) REFERENCES book_category (category_code) ON UPDATE CASCADE
) ENGINE=InnoDB COMMENT='读者类型可借图书分类表';

-- 8. 读者表（借阅服务对象）
CREATE TABLE reader (
  reader_id     VARCHAR(20) NOT NULL COMMENT '读者编号 R+年份+序号',
  reader_name   VARCHAR(30) NOT NULL COMMENT '姓名',
  gender        ENUM('男','女','未知') NOT NULL DEFAULT '未知' COMMENT '性别',
  dept          VARCHAR(60) NULL     COMMENT '所属学院/单位',
  major         VARCHAR(60) NULL     COMMENT '专业',
  class_name    VARCHAR(30) NULL     COMMENT '班级',
  campus_no     VARCHAR(20) NOT NULL COMMENT '学号/工号',
  type_id       INT         NOT NULL COMMENT '读者类型编号',
  phone         VARCHAR(20) NULL     COMMENT '手机号',
  email         VARCHAR(50) NULL     COMMENT '电子邮箱',
  register_date DATE        NOT NULL DEFAULT (CURRENT_DATE) COMMENT '注册日期',
  status        ENUM('正常','注销') NOT NULL DEFAULT '正常' COMMENT '读者状态',
  user_id       INT         NULL     COMMENT '关联的用户账号（1:1）',
  PRIMARY KEY (reader_id),
  UNIQUE KEY uk_campus_no (campus_no),
  UNIQUE KEY uk_reader_user (user_id),
  KEY idx_reader_name (reader_name),
  KEY idx_reader_dept (dept),
  KEY idx_reader_type (type_id),
  CONSTRAINT fk_reader_type FOREIGN KEY (type_id) REFERENCES reader_type (type_id) ON UPDATE CASCADE,
  CONSTRAINT fk_reader_user FOREIGN KEY (user_id) REFERENCES sys_user (user_id) ON DELETE SET NULL ON UPDATE CASCADE,
  CONSTRAINT chk_reader_phone CHECK (phone IS NULL OR phone REGEXP '^1[3-9][0-9]{9}$')
) ENGINE=InnoDB COMMENT='读者表';

-- 9. 借书证表
CREATE TABLE library_card (
  card_no      VARCHAR(20) NOT NULL COMMENT '借书证号',
  reader_id    VARCHAR(20) NOT NULL COMMENT '持证读者编号',
  user_id      INT         NOT NULL COMMENT '绑定用户编号（1:1）',
  status       ENUM('正常','挂失','补办中','注销') NOT NULL DEFAULT '正常' COMMENT '借书证状态',
  issue_date   DATE        NOT NULL COMMENT '发证日期',
  expire_date  DATE        NULL     COMMENT '有效期至',
  prev_card_no VARCHAR(20) NULL     COMMENT '补办来源的旧证号',
  issue_clerk  VARCHAR(30) NULL     COMMENT '经办馆员',
  remark       VARCHAR(200) NULL    COMMENT '备注',
  updated_at   DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (card_no),
  KEY idx_card_reader (reader_id),
  KEY idx_card_user (user_id),
  KEY idx_card_prev (prev_card_no),
  -- 同一读者、同一用户同一时刻只能有一张"非注销"的借书证（函数索引）
  UNIQUE KEY uk_active_reader ((IF(status <> '注销', reader_id, NULL))),
  UNIQUE KEY uk_active_user   ((IF(status <> '注销', user_id,   NULL))),
  CONSTRAINT fk_card_reader FOREIGN KEY (reader_id) REFERENCES reader (reader_id) ON UPDATE CASCADE,
  CONSTRAINT fk_card_user   FOREIGN KEY (user_id)   REFERENCES sys_user (user_id) ON UPDATE CASCADE,
  CONSTRAINT fk_card_prev   FOREIGN KEY (prev_card_no) REFERENCES library_card (card_no) ON UPDATE CASCADE
) ENGINE=InnoDB COMMENT='借书证表';

-- 10. 借书证变更日志表
CREATE TABLE card_event (
  event_id      BIGINT      NOT NULL AUTO_INCREMENT COMMENT '日志编号',
  card_no       VARCHAR(20) NOT NULL COMMENT '借书证号',
  event_type    ENUM('开证','挂失','解挂','申请补办','补办完成','注销','状态变更') NOT NULL COMMENT '事件类型',
  before_status VARCHAR(10) NULL     COMMENT '变更前状态',
  after_status  VARCHAR(10) NOT NULL COMMENT '变更后状态',
  operator      VARCHAR(30) NOT NULL COMMENT '操作人',
  event_time    DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '发生时间',
  reason        VARCHAR(200) NULL    COMMENT '原因说明',
  PRIMARY KEY (event_id),
  KEY idx_event_card (card_no),
  KEY idx_event_time (event_time),
  CONSTRAINT fk_event_card FOREIGN KEY (card_no) REFERENCES library_card (card_no) ON UPDATE CASCADE
) ENGINE=InnoDB COMMENT='借书证状态变更日志表';

-- 11. 处罚规则表
CREATE TABLE penalty_rule (
  rule_id        INT          NOT NULL AUTO_INCREMENT COMMENT '规则编号',
  type_id        INT          NOT NULL COMMENT '适用读者类型',
  violation      ENUM('逾期','损坏','丢失') NOT NULL COMMENT '违规类型',
  calc_mode      ENUM('按天','按比例','固定金额') NOT NULL COMMENT '计费方式',
  rate           DECIMAL(8,2) NOT NULL COMMENT '按天:元/天 按比例:原价百分比 固定金额:元',
  min_amount     DECIMAL(8,2) NOT NULL DEFAULT 0.00 COMMENT '起罚金额',
  max_amount     DECIMAL(8,2) NULL     COMMENT '封顶金额',
  effective_date DATE         NOT NULL DEFAULT (CURRENT_DATE) COMMENT '生效日期',
  status         TINYINT      NOT NULL DEFAULT 1 COMMENT '1启用 0停用',
  remark         VARCHAR(200) NULL     COMMENT '备注',
  PRIMARY KEY (rule_id),
  UNIQUE KEY uk_penalty (type_id, violation, effective_date),
  CONSTRAINT fk_penalty_type FOREIGN KEY (type_id) REFERENCES reader_type (type_id) ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT chk_penalty_rate CHECK (rate > 0),
  CONSTRAINT chk_penalty_max  CHECK (max_amount IS NULL OR max_amount >= min_amount),
  CONSTRAINT chk_penalty_mode CHECK (calc_mode <> '按比例' OR rate <= 100)
) ENGINE=InnoDB COMMENT='处罚规则表';

-- 12. 标签表
CREATE TABLE tag (
  tag_id       INT          NOT NULL AUTO_INCREMENT COMMENT '标签编号',
  tag_name     VARCHAR(30)  NOT NULL COMMENT '标签名称',
  tag_category ENUM('兴趣标签','身份标签','行为标签') NOT NULL COMMENT '标签分类',
  description  VARCHAR(200) NULL     COMMENT '标签说明',
  status       TINYINT      NOT NULL DEFAULT 1 COMMENT '1启用 0停用',
  created_at   DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (tag_id),
  UNIQUE KEY uk_tag_name (tag_name)
) ENGINE=InnoDB COMMENT='读者标签表';

-- 13. 读者—标签关联表（多对多）
CREATE TABLE reader_tag (
  reader_id VARCHAR(20) NOT NULL COMMENT '读者编号',
  tag_id    INT         NOT NULL COMMENT '标签编号',
  source    ENUM('自动','手动') NOT NULL DEFAULT '手动' COMMENT '来源：画像自动匹配/馆员手动标注',
  tagged_by VARCHAR(30) NULL     COMMENT '标注人',
  tagged_at DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '标注时间',
  PRIMARY KEY (reader_id, tag_id),
  CONSTRAINT fk_rtag_reader FOREIGN KEY (reader_id) REFERENCES reader (reader_id) ON DELETE CASCADE ON UPDATE CASCADE,
  CONSTRAINT fk_rtag_tag    FOREIGN KEY (tag_id)    REFERENCES tag (tag_id) ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB COMMENT='读者标签关联表';

-- 14. 读者画像表（与读者 1:1）
CREATE TABLE reader_profile (
  reader_id       VARCHAR(20)  NOT NULL COMMENT '读者编号',
  borrow_total    INT          NOT NULL DEFAULT 0 COMMENT '累计借阅次数',
  year_borrow     INT          NOT NULL DEFAULT 0 COMMENT '近一年借阅次数',
  prefer_category VARCHAR(100) NULL     COMMENT '最常借图书分类',
  avg_days        DECIMAL(5,1) NULL     COMMENT '平均借阅天数',
  late_count      INT          NOT NULL DEFAULT 0 COMMENT '逾期次数',
  profile_text    VARCHAR(500) NULL     COMMENT '画像描述',
  updated_at      DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (reader_id),
  CONSTRAINT fk_profile_reader FOREIGN KEY (reader_id) REFERENCES reader (reader_id) ON DELETE CASCADE ON UPDATE CASCADE
) ENGINE=InnoDB COMMENT='读者画像表';

-- 15. 登录日志表
CREATE TABLE login_log (
  log_id     BIGINT      NOT NULL AUTO_INCREMENT COMMENT '日志编号',
  login_name VARCHAR(30) NULL     COMMENT '登录账号',
  user_id    INT         NULL     COMMENT '用户编号',
  result     ENUM('成功','失败') NOT NULL COMMENT '登录结果',
  ip         VARCHAR(45) NULL     COMMENT '来源IP',
  login_at   DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP,
  message    VARCHAR(100) NULL    COMMENT '说明',
  PRIMARY KEY (log_id),
  KEY idx_login_time (login_at),
  CONSTRAINT fk_login_user FOREIGN KEY (user_id) REFERENCES sys_user (user_id) ON DELETE SET NULL ON UPDATE CASCADE
) ENGINE=InnoDB COMMENT='登录日志表';

-- =============================================================
-- 三、【接口表】其他分工模块提供，本模块只读引用
-- =============================================================

-- 16.【接口表·编目管理】图书分类表见文件开头（已提前建立）
-- 17.【接口表·流通管理】借阅记录
CREATE TABLE borrow_record (
  borrow_id   BIGINT      NOT NULL AUTO_INCREMENT COMMENT '借阅流水号',
  reader_id   VARCHAR(20) NOT NULL COMMENT '读者编号',
  barcode     VARCHAR(30) NOT NULL COMMENT '馆藏条码',
  book_title  VARCHAR(100) NOT NULL COMMENT '书名（冗余，便于统计展示）',
  category_code CHAR(1)   NULL     COMMENT '图书分类（冗余）',
  borrow_date DATE        NOT NULL COMMENT '借出日期',
  due_date    DATE        NOT NULL COMMENT '应还日期',
  return_date DATE        NULL     COMMENT '实际归还日期',
  renew_count TINYINT     NOT NULL DEFAULT 0 COMMENT '已续借次数',
  status      ENUM('借出','已还','逾期') NOT NULL DEFAULT '借出' COMMENT '借阅状态',
  PRIMARY KEY (borrow_id),
  KEY idx_br_reader (reader_id),
  KEY idx_br_status (status),
  KEY idx_br_cat (category_code),
  CONSTRAINT fk_br_reader FOREIGN KEY (reader_id) REFERENCES reader (reader_id) ON UPDATE CASCADE
) ENGINE=InnoDB COMMENT='【接口表·流通管理】借阅记录表';

-- 18.【接口表·流通管理】罚款记录
CREATE TABLE fine (
  fine_id     BIGINT       NOT NULL AUTO_INCREMENT COMMENT '罚款单号',
  reader_id   VARCHAR(20)  NOT NULL COMMENT '读者编号',
  borrow_id   BIGINT       NULL     COMMENT '关联借阅流水',
  amount      DECIMAL(8,2) NOT NULL COMMENT '应缴金额',
  paid_amount DECIMAL(8,2) NOT NULL DEFAULT 0.00 COMMENT '已缴金额',
  status      ENUM('未缴','已缴') NOT NULL DEFAULT '未缴' COMMENT '缴费状态',
  created_at  DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  PRIMARY KEY (fine_id),
  KEY idx_fine_reader (reader_id),
  CONSTRAINT fk_fine_reader FOREIGN KEY (reader_id) REFERENCES reader (reader_id) ON UPDATE CASCADE,
  CONSTRAINT fk_fine_borrow FOREIGN KEY (borrow_id) REFERENCES borrow_record (borrow_id) ON DELETE SET NULL
) ENGINE=InnoDB COMMENT='【接口表·流通管理】罚款记录表';


-- =============================================================
-- >>>>> 文件：02_seed.sql —— 初始数据（角色/权限/读者/借书证/规则/标签/样例借阅）
-- =============================================================

-- =============================================================
-- 图书管理系统 · 第一部分：读者管理与用户管理
-- 02 初始数据（角色/权限/读者类型/读者/借书证/规则/标签/样例借阅）
-- =============================================================
USE libdb;

SET NAMES utf8mb4;

-- -------------------------------------------------------------
-- 1. 中图法 22 大类（接口表初始化）
-- -------------------------------------------------------------
INSERT INTO book_category (category_code, category_name, description) VALUES
('A','马克思主义、列宁主义、毛泽东思想、邓小平理论','经典著作及研究'),
('B','哲学、宗教','哲学理论、世界哲学、中国哲学、宗教'),
('C','社会科学总论','社会科学理论与方法、统计、管理学'),
('D','政治、法律','政治理论、国际政治、法学'),
('E','军事','军事理论、世界各国军事'),
('F','经济','经济学理论、各国经济、贸易'),
('G','文化、科学、教育、体育','文化事业、教育、体育'),
('H','语言、文字','语言学、汉语、常用外国语'),
('I','文学','文学理论、世界文学、中国文学、各国文学'),
('J','艺术','绘画、书法、音乐、影视艺术'),
('K','历史、地理','史学理论、中国史、世界史、地理'),
('N','自然科学总论','自然科学理论与方法'),
('O','数理科学和化学','数学、力学、物理学、化学'),
('P','天文学、地球科学','天文学、地球科学'),
('Q','生物科学','生物学说、植物学、动物学'),
('R','医药、卫生','预防医学、基础医学、临床医学'),
('S','农业科学','农业基础科学、农作物'),
('T','工业技术','计算机技术、电子技术、机械、建筑'),
('U','交通运输','综合运输、公路运输、铁路运输'),
('V','航空、航天','航空、航天技术'),
('X','环境科学、安全科学','环境科学基础理论、环境保护管理'),
('Z','综合性图书','丛书、百科全书、辞典、年鉴');

-- -------------------------------------------------------------
-- 2. 功能权限项（重点：用户管理 8 项 + 读者管理 16 项）
-- -------------------------------------------------------------
INSERT INTO sys_permission (perm_code, perm_name, module, description) VALUES
('user:view','用户查询','用户管理','按用户ID、姓名、联系方式查询用户记录'),
('user:add','用户新增','用户管理','录入新用户并生成唯一用户档案'),
('user:edit','用户编辑','用户管理','修改用户基础信息'),
('user:assign_role','用户角色分配','用户管理','为单个或批量用户分配角色'),
('role:view','角色查看','用户管理','查看角色列表及单个角色详情'),
('role:manage','角色维护','用户管理','创建、修改、删除角色'),
('perm:view','权限查看','用户管理','查看系统功能权限项'),
('perm:assign','角色权限分配','用户管理','将功能权限项分配给角色'),
('reader:view','读者查询','读者管理','按读者编号、姓名、学号工号查询读者'),
('reader:register','读者注册','读者管理','新读者注册、身份认证并关联统一用户ID'),
('reader:edit','读者信息维护','读者管理','修改读者基础信息与读者类型'),
('reader:deregister','读者注销','读者管理','注销读者，账号同步失效'),
('card:view','借书证查询','读者管理','查询借书证及绑定关系'),
('card:issue','借书证办理','读者管理','为读者发放新借书证'),
('card:report_lost','借书证挂失解挂','读者管理','挂失、解除挂失借书证'),
('card:reissue','借书证补办','读者管理','补办新证并注销旧证'),
('rule:view','借阅规则查看','读者管理','查看读者类型及借阅规则'),
('rule:manage','借阅规则维护','读者管理','修改读者类型借阅参数与可借图书类型'),
('penalty:manage','处罚规则维护','读者管理','配置逾期、损坏、丢失处罚标准'),
('profile:view','读者画像查看','读者管理','查看读者画像与阅读偏好'),
('profile:refresh','画像生成','读者管理','根据借阅历史生成/刷新画像'),
('tag:manage','标签管理','读者管理','维护标签及标签分类'),
('tag:assign','读者标签维护','读者管理','为读者自动匹配或手动标注标签'),
('book:view','书目查询','编目管理','检索书目信息'),
('book:manage','书目维护','编目管理','创建、更新书目'),
('catalog:manage','图书编目','编目管理','编目信息录入与馆藏号编制'),
('stock:manage','图书库存管理','编目管理','上架、下架、馆藏状态维护'),
('borrow:lend','借书办理','流通管理','为读者办理图书借出'),
('borrow:return','还书办理','流通管理','办理图书归还与完整性检查'),
('borrow:reserve','预约管理','流通管理','办理图书预约与排队'),
('fine:manage','罚款处理','流通管理','生成罚款单并记录缴费'),
('report:view','报表查询','查询统计','流通、馆藏统计报表查询');

-- -------------------------------------------------------------
-- 3. 角色
-- -------------------------------------------------------------
INSERT INTO sys_role (role_code, role_name, description, is_builtin) VALUES
('sys_admin','系统管理员','负责用户账号、角色与功能权限的全局维护',1),
('reader_admin','读者管理员','负责读者注册、读者信息、借书证与借阅规则维护',1),
('circ_admin','流通管理员','负责借还、预约、逾期与罚款处理',1),
('cat_admin','编目管理员','负责分类、书目、编目与库存管理',1),
('reader','读者','读者本人，可查询本人信息与借阅规则',1);

-- -------------------------------------------------------------
-- 4. 角色—权限授权
-- -------------------------------------------------------------
-- 4.1 系统管理员：全部权限
INSERT INTO sys_role_permission (role_id, perm_id, granted_by)
SELECT 1, perm_id, 'system' FROM sys_permission;

-- 4.2 读者管理员：用户管理(查询/新增/编辑/分配角色/角色查看/权限查看) + 读者管理全部 + 报表
INSERT INTO sys_role_permission (role_id, perm_id, granted_by)
SELECT 2, perm_id, 'admin' FROM sys_permission
WHERE perm_code IN ('user:view','user:add','user:edit','user:assign_role','role:view','perm:view','report:view')
   OR module = '读者管理';

-- 4.3 流通管理员
INSERT INTO sys_role_permission (role_id, perm_id, granted_by)
SELECT 3, perm_id, 'admin' FROM sys_permission
WHERE perm_code IN ('user:view','reader:view','card:view','card:report_lost','rule:view','profile:view','tag:assign',
                    'book:view','borrow:lend','borrow:return','borrow:reserve','fine:manage','report:view');

-- 4.4 编目管理员
INSERT INTO sys_role_permission (role_id, perm_id, granted_by)
SELECT 4, perm_id, 'admin' FROM sys_permission
WHERE perm_code IN ('book:view','book:manage','catalog:manage','stock:manage','report:view');

-- 4.5 读者：只读本人信息与规则
INSERT INTO sys_role_permission (role_id, perm_id, granted_by)
SELECT 5, perm_id, 'admin' FROM sys_permission
WHERE perm_code IN ('book:view','reader:view','rule:view','profile:view','card:view');

-- -------------------------------------------------------------
-- 5. 用户账号（密码：admin 为 admin123，其余均为 123456，PBKDF2-SHA256 摘要）
-- -------------------------------------------------------------
SET @h_admin = 'pbkdf2:sha256:1000000$qqG3B6rdNbuo2Jhr$88b2418971adf1dde59e9f30ce5121501f263cd331893d290a218bbf4b118a77';
SET @h_user  = 'pbkdf2:sha256:1000000$7OgEmT1iV078zZOP$eddcfe749e64bb4c6029c1dd5a69483b23f5279939c57478d55bc3d6d5c66d7b';

INSERT INTO sys_user (login_name, password_hash, real_name, identity_type, phone, email, status, campus_uid) VALUES
('admin',     @h_admin,'系统管理员','职工','13800000001','admin@haust.edu.cn','正常','U0001'),
('lib_reader',@h_user ,'王慧敏','职工','13800000002','wanghm@haust.edu.cn','正常','U0002'),
('lib_circ',  @h_user ,'李国强','职工','13800000003','ligq@haust.edu.cn','正常','U0003'),
('lib_cat',   @h_user ,'张编目','职工','13800000004','zhangbm@haust.edu.cn','正常','U0004'),
('2023010101',@h_user ,'陈思远','学生','13900000001','2023010101@stu.haust.edu.cn','正常','S2023010101'),
('2023010102',@h_user ,'林晓雨','学生','13900000002','2023010102@stu.haust.edu.cn','正常','S2023010102'),
('2023010103',@h_user ,'赵一鸣','学生','13900000003','2023010103@stu.haust.edu.cn','正常','S2023010103'),
('2022010201',@h_user ,'周文博','学生','13900000004','2022010201@stu.haust.edu.cn','正常','S2022010201'),
('T20190045', @h_user ,'孙明华','教师','13900000005','sunmh@haust.edu.cn','正常','T20190045'),
('T20180012', @h_user ,'吴雅琴','教师','13900000006','wuyq@haust.edu.cn','正常','T20180012'),
('V20260001', @h_user ,'郑海涛','校外','13900000007','zhenght@163.com','正常','V20260001'),
('2024010305',@h_user ,'何佳怡','学生','13900000008','2024010305@stu.haust.edu.cn','正常','S2024010305'),
('2021010210',@h_user ,'马骏','学生','13900000009','2021010210@stu.haust.edu.cn','正常','S2021010210'),
('2023010104',@h_user ,'高梦琪','学生','13900000010','2023010104@stu.haust.edu.cn','正常','S2023010104'),
('2022010202',@h_user ,'刘思彤','学生','13900000011','2022010202@stu.haust.edu.cn','正常','S2022010202');

-- 用户—角色：职工按岗位，读者统一"读者"角色；另给读者管理员一个"读者"角色外的管理角色
INSERT INTO sys_user_role (user_id, role_id, assigned_by) VALUES
(1,1,'system'),
(2,2,'admin'),
(3,3,'admin'),
(4,4,'admin'),
(5,5,'lib_reader'),(6,5,'lib_reader'),(7,5,'lib_reader'),(8,5,'lib_reader'),
(9,5,'lib_reader'),(10,5,'lib_reader'),(11,5,'lib_reader'),(12,5,'lib_reader'),
(13,5,'lib_reader'),(14,5,'lib_reader'),(15,5,'lib_reader');

-- -------------------------------------------------------------
-- 6. 读者类型（借阅规则参数）
-- -------------------------------------------------------------
INSERT INTO reader_type (type_name, max_borrow, max_days, max_renew, renew_days, max_reserve, reserve_keep_days, remark) VALUES
('本科生',   5, 30, 1, 15, 2, 3, '全日制本科生'),
('研究生',  10, 60, 2, 30, 3, 5, '硕士、博士研究生'),
('教职工',  15, 90, 2, 30, 5, 7, '在职教职工'),
('校外访客', 3, 15, 0,  0, 0, 0, '校外读者，仅可借阅部分类别');

-- -------------------------------------------------------------
-- 7. 读者类型可借图书分类
-- -------------------------------------------------------------
-- 本科生/研究生/教职工：全类可借
INSERT INTO reader_type_category (type_id, category_code)
SELECT t.type_id, c.category_code FROM reader_type t CROSS JOIN book_category c WHERE t.type_id IN (1,2,3);
-- 校外访客：仅 I 文学、K 历史地理、Z 综合性图书
INSERT INTO reader_type_category (type_id, category_code) VALUES (4,'I'),(4,'K'),(4,'Z');

-- -------------------------------------------------------------
-- 8. 读者
-- -------------------------------------------------------------
INSERT INTO reader (reader_id, reader_name, gender, dept, major, class_name, campus_no, type_id, phone, email, register_date, status, user_id) VALUES
('R20260001','陈思远','男','计算机科学与技术学院','软件工程','计算机251','2023010101',1,'13900000001','2023010101@stu.haust.edu.cn','2026-09-01','正常',5),
('R20260002','林晓雨','女','计算机科学与技术学院','计算机科学与技术','计算机254','2023010102',1,'13900000002','2023010102@stu.haust.edu.cn','2026-09-01','正常',6),
('R20260003','赵一鸣','男','信息工程学院','电子信息工程','电子251','2023010103',1,'13900000003','2023010103@stu.haust.edu.cn','2026-09-01','正常',7),
('R20260004','周文博','男','计算机科学与技术学院','计算机科学与技术','计研231','2022010201',2,'13900000004','2022010201@stu.haust.edu.cn','2026-09-02','正常',8),
('R20260005','孙明华','男','数学与统计学院','应用数学',NULL,'T20190045',3,'13900000005','sunmh@haust.edu.cn','2026-09-02','正常',9),
('R20260006','吴雅琴','女','外国语学院','英语',NULL,'T20180012',3,'13900000006','wuyq@haust.edu.cn','2026-09-02','正常',10),
('R20260007','郑海涛','男','校外','社会读者',NULL,'V20260001',4,'13900000007','zhenght@163.com','2026-09-05','正常',11),
('R20260008','何佳怡','女','计算机科学与技术学院','计算机科学与技术','计算机241','2024010305',1,'13900000008','2024010305@stu.haust.edu.cn','2026-09-05','正常',12),
('R20260009','马骏','男','计算机科学与技术学院','软件工程','软工研241','2021010210',2,'13900000009','2021010210@stu.haust.edu.cn','2026-09-06','正常',13),
('R20260010','高梦琪','女','人文学院','汉语言文学','汉语言251','2023010104',1,'13900000010','2023010104@stu.haust.edu.cn','2026-09-06','正常',14),
('R20260011','刘思彤','女','计算机科学与技术学院','计算机科学与技术','计研241','2022010202',2,'13900000011','2022010202@stu.haust.edu.cn','2026-09-08','正常',15);

-- -------------------------------------------------------------
-- 9. 借书证（一读者一张有效证；吴雅琴保留一张已注销的历史证）
-- -------------------------------------------------------------
INSERT INTO library_card (card_no, reader_id, user_id, status, issue_date, expire_date, prev_card_no, issue_clerk, remark) VALUES
('C20260001','R20260001',5,'正常','2026-09-01','2030-06-30',NULL,'王慧敏',NULL),
('C20260002','R20260002',6,'正常','2026-09-01','2030-06-30',NULL,'王慧敏',NULL),
('C20260003','R20260003',7,'挂失','2026-09-01','2030-06-30',NULL,'王慧敏','读者报失'),
('C20260004','R20260004',8,'正常','2026-09-02','2029-06-30',NULL,'王慧敏',NULL),
('C20260005','R20260005',9,'正常','2026-09-02','2031-12-31',NULL,'王慧敏',NULL),
('C20250006','R20260006',10,'注销','2025-09-01','2031-12-31',NULL,'王慧敏','补办后注销'),
('C20260006','R20260006',10,'正常','2026-10-08','2031-12-31','C20250006','王慧敏','遗失补办'),
('C20260007','R20260007',11,'正常','2026-09-05','2027-09-04',NULL,'王慧敏','校外读者年证'),
('C20260008','R20260008',12,'补办中','2026-09-05','2030-06-30',NULL,'王慧敏','已挂失，等待补办'),
('C20260009','R20260009',13,'正常','2026-09-06','2029-06-30',NULL,'王慧敏',NULL),
('C20260010','R20260010',14,'正常','2026-09-06','2030-06-30',NULL,'王慧敏',NULL),
('C20260011','R20260011',15,'正常','2026-09-08','2029-06-30',NULL,'王慧敏',NULL);

-- 借书证变更日志（历史事件）
INSERT INTO card_event (card_no, event_type, before_status, after_status, operator, event_time, reason) VALUES
('C20260003','挂失','正常','挂失','王慧敏','2026-11-20 09:15:00','读者到馆报失'),
('C20260008','挂失','正常','挂失','王慧敏','2026-12-05 10:20:00','读者线上提交挂失申请'),
('C20260008','申请补办','挂失','补办中','王慧敏','2026-12-06 14:30:00','挂失满7日后申请补办'),
('C20250006','注销','正常','注销','王慧敏','2026-10-08 09:00:00','遗失补办，旧证注销'),
('C20260006','开证','补办中','正常','王慧敏','2026-10-08 09:05:00','补办新证');

-- -------------------------------------------------------------
-- 10. 处罚规则（三种计费方式均有用例）
-- -------------------------------------------------------------
INSERT INTO penalty_rule (type_id, violation, calc_mode, rate, min_amount, max_amount, effective_date, remark) VALUES
(1,'逾期','按天',0.10,0.00,50.00,'2026-09-01','本科生逾期每天0.1元，封顶50元'),
(1,'损坏','按比例',20.00,5.00,200.00,'2026-09-01','按图书原价20%赔偿，最低5元'),
(1,'丢失','按比例',100.00,10.00,NULL,'2026-09-01','按图书原价全额赔偿'),
(2,'逾期','按天',0.05,0.00,30.00,'2026-09-01','研究生逾期每天0.05元，封顶30元'),
(2,'损坏','按比例',15.00,5.00,200.00,'2026-09-01','按图书原价15%赔偿'),
(2,'丢失','按比例',100.00,10.00,NULL,'2026-09-01','按图书原价全额赔偿'),
(3,'逾期','按天',0.05,0.00,30.00,'2026-09-01','教职工逾期每天0.05元，封顶30元'),
(3,'损坏','按比例',15.00,5.00,200.00,'2026-09-01','按图书原价15%赔偿'),
(3,'丢失','按比例',100.00,10.00,NULL,'2026-09-01','按图书原价全额赔偿'),
(4,'逾期','按天',0.20,0.00,100.00,'2026-09-01','校外读者逾期每天0.2元'),
(4,'损坏','按比例',30.00,10.00,300.00,'2026-09-01','按图书原价30%赔偿'),
(4,'丢失','固定金额',50.00,50.00,NULL,'2026-09-01','校外读者丢书固定赔偿50元');

-- -------------------------------------------------------------
-- 11. 标签
-- -------------------------------------------------------------
INSERT INTO tag (tag_name, tag_category, description) VALUES
('科研骨干','身份标签','承担科研项目、借阅专业文献频繁的教职工或研究生'),
('新生读者','身份标签','入学当年首次注册借阅的读者'),
('外文图书偏好者','兴趣标签','外文原版图书借阅占比高'),
('计算机类偏好','兴趣标签','T工业技术类（计算机）图书借阅占比高'),
('文学爱好者','兴趣标签','I文学类图书借阅占比高'),
('高频借阅','行为标签','近一年借阅次数超过10次'),
('哲学爱读者','兴趣标签','B哲学宗教类图书借阅占比高'),
('考研备考','行为标签','集中借阅考研相关图书');

INSERT INTO reader_tag (reader_id, tag_id, source, tagged_by) VALUES
('R20260001',4,'自动','system'),('R20260001',6,'自动','system'),
('R20260004',1,'手动','王慧敏'),('R20260004',4,'自动','system'),
('R20260008',2,'自动','system'),
('R20260010',5,'自动','system'),
('R20260002',3,'手动','王慧敏'),
('R20260009',1,'手动','王慧敏'),('R20260009',8,'手动','王慧敏'),
('R20260006',3,'自动','system'),
('R20260005',1,'手动','王慧敏');

-- -------------------------------------------------------------
-- 12. 借阅记录（接口表样例数据，供画像统计与补办校验使用）
-- -------------------------------------------------------------
-- 仅正常在借样例相对初始化日排期，保留借期长度，历史记录与逾期罚款单不变。
INSERT INTO borrow_record (reader_id, barcode, book_title, category_code, borrow_date, due_date, return_date, renew_count, status) VALUES
('R20260001','TP-000101','数据库系统概论（第6版）','T','2026-09-01','2026-10-01','2026-09-20',0,'已还'),
('R20260001','TP-000102','C程序设计（第5版）','T','2026-10-10','2026-11-09','2026-11-05',0,'已还'),
('R20260001','TP-000103','算法导论','T',DATE_SUB(CURDATE(),INTERVAL 25 DAY),DATE_ADD(CURDATE(),INTERVAL 5 DAY),NULL,0,'借出'),
('R20260001','TP-000104','MySQL必知必会','T',DATE_SUB(CURDATE(),INTERVAL 20 DAY),DATE_ADD(CURDATE(),INTERVAL 10 DAY),NULL,0,'借出'),
('R20260001','I-000101','活着','I',DATE_SUB(CURDATE(),INTERVAL 9 DAY),DATE_ADD(CURDATE(),INTERVAL 21 DAY),NULL,0,'借出'),
('R20260002','I-000201','红楼梦','I','2026-08-15','2026-09-14','2026-09-30',0,'已还'),
('R20260002','I-000202','傲慢与偏见','I','2026-09-18','2026-10-18','2026-10-15',0,'已还'),
('R20260002','TP-000201','数据库系统概论（第6版）','T','2026-10-20','2026-11-19','2026-11-18',0,'已还'),
('R20260002','H-000201','新概念英语（第四册）','H',DATE_SUB(CURDATE(),INTERVAL 15 DAY),DATE_ADD(CURDATE(),INTERVAL 15 DAY),NULL,0,'借出'),
('R20260003','TP-000301','深入理解计算机系统','T','2026-10-15','2026-11-14',NULL,0,'逾期'),
('R20260004','TP-000401','数据库系统实现','T','2026-07-01','2026-08-30','2026-08-20',1,'已还'),
('R20260004','TP-000402','机器学习','T','2026-08-05','2026-10-04','2026-09-28',0,'已还'),
('R20260004','TP-000403','深度学习','T','2026-09-10','2026-11-09','2026-10-30',0,'已还'),
('R20260004','TP-000404','数据挖掘导论','T','2026-10-12','2026-12-11','2026-12-01',0,'已还'),
('R20260004','TP-000405','高性能MySQL','T',DATE_SUB(CURDATE(),INTERVAL 37 DAY),DATE_ADD(CURDATE(),INTERVAL 23 DAY),NULL,0,'借出'),
('R20260004','TP-000406','分布式系统原理与范型','T',DATE_SUB(CURDATE(),INTERVAL 20 DAY),DATE_ADD(CURDATE(),INTERVAL 40 DAY),NULL,0,'借出'),
('R20260005','O-000501','数学分析（上册）','O','2026-09-03','2026-12-02','2026-11-20',0,'已还'),
('R20260005','O-000502','高等代数','O','2026-09-03','2026-12-02','2026-11-22',0,'已还'),
('R20260005','O-000503','概率论与数理统计','O',DATE_SUB(CURDATE(),INTERVAL 63 DAY),DATE_ADD(CURDATE(),INTERVAL 27 DAY),NULL,0,'借出'),
('R20260005','TP-000501','Python机器学习','T',DATE_SUB(CURDATE(),INTERVAL 30 DAY),DATE_ADD(CURDATE(),INTERVAL 60 DAY),NULL,0,'借出'),
('R20260006','H-000601','英语国家社会与文化入门','H','2026-09-10','2026-12-09','2026-12-01',0,'已还'),
('R20260006','H-000602','圣经故事（英汉对照）','H','2026-09-25','2026-12-24','2026-12-10',0,'已还'),
('R20260006','H-000603','剑桥商务英语','H',DATE_SUB(CURDATE(),INTERVAL 39 DAY),DATE_ADD(CURDATE(),INTERVAL 51 DAY),NULL,0,'借出'),
('R20260007','I-000701','平凡的世界','I','2026-09-20','2026-10-05','2026-10-03',0,'已还'),
('R20260008','I-000801','朝花夕拾','I','2026-09-10','2026-10-10','2026-10-08',0,'已还'),
('R20260008','TP-000801','程序设计基础','T','2026-11-02','2026-12-02','2026-11-28',0,'已还'),
('R20260009','TP-000901','软件工程导论','T','2026-10-01','2026-11-30','2026-11-25',0,'已还'),
('R20260009','TP-000902','设计模式','T','2026-10-15','2026-12-14','2026-12-01',0,'已还'),
('R20260009','TP-000903','考研数学复习全书','T',DATE_SUB(CURDATE(),INTERVAL 35 DAY),DATE_ADD(CURDATE(),INTERVAL 25 DAY),NULL,0,'借出'),
('R20260010','I-001001','边城','I','2026-09-12','2026-10-12','2026-10-09',0,'已还'),
('R20260010','I-001002','围城','I','2026-10-10','2026-11-09','2026-11-08',0,'已还'),
('R20260010','I-001003','平凡的世界','I','2026-11-12','2026-12-12','2026-12-05',0,'已还'),
('R20260010','I-001004','百年孤独','I',DATE_SUB(CURDATE(),INTERVAL 15 DAY),DATE_ADD(CURDATE(),INTERVAL 15 DAY),NULL,0,'借出'),
('R20260011','TP-001101','数据库系统概论（第6版）','T','2026-10-20','2026-11-19','2026-11-18',0,'已还'),
('R20260011','TP-001102','计算机网络（第7版）','T','2026-11-08','2026-12-08','2026-12-03',0,'已还'),
('R20260011','TP-001103','操作系统概念','T',DATE_SUB(CURDATE(),INTERVAL 12 DAY),DATE_ADD(CURDATE(),INTERVAL 18 DAY),NULL,0,'借出');

-- -------------------------------------------------------------
-- 13. 罚款记录（赵一鸣有未缴逾期罚款；林晓雨已缴）
-- -------------------------------------------------------------
INSERT INTO fine (reader_id, borrow_id, amount, paid_amount, status, created_at) VALUES
('R20260003', 10, 3.30, 0.00, '未缴', '2026-12-17 09:00:00'),
('R20260002', 6, 1.60, 1.60, '已缴', '2026-10-01 10:00:00');


-- =============================================================
-- >>>>> 文件：03_views.sql —— 视图
-- =============================================================

-- =============================================================
-- 图书管理系统 · 第一部分：读者管理与用户管理
-- 03 外模式（子模式视图）设计
-- 作用：按"用户/读者/馆员"不同视角裁剪与屏蔽敏感字段（如密码摘要），
--       并封装多表连接与聚合统计，作为应用程序的访问接口。
-- =============================================================
USE libdb;

-- -------------------------------------------------------------
-- V1 读者完整信息视图（子模式①：读者管理界面使用，屏蔽密码）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_detail AS
SELECT r.reader_id,
       r.reader_name,
       r.gender,
       r.dept,
       r.major,
       r.class_name,
       r.campus_no,
       r.type_id,
       rt.type_name,
       r.phone,
       r.email,
       r.register_date,
       r.status                      AS reader_status,
       r.user_id,
       u.login_name,
       u.status                      AS account_status,
       c.card_no,
       c.status                      AS card_status,
       c.issue_date,
       c.expire_date
FROM reader r
JOIN reader_type rt ON rt.type_id = r.type_id
LEFT JOIN sys_user u ON u.user_id = r.user_id
LEFT JOIN library_card c ON c.reader_id = r.reader_id AND c.status <> '注销';

-- -------------------------------------------------------------
-- V2 用户—角色—权限视图（子模式②：登录鉴权与权限管理）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_user_role_perm AS
SELECT u.user_id,
       u.login_name,
       u.real_name,
       u.status      AS user_status,
       ro.role_id,
       ro.role_name,
       p.perm_id,
       p.perm_code,
       p.perm_name,
       p.module
FROM sys_user u
LEFT JOIN sys_user_role ur ON ur.user_id = u.user_id
LEFT JOIN sys_role ro ON ro.role_id = ur.role_id
LEFT JOIN sys_role_permission rp ON rp.role_id = ro.role_id
LEFT JOIN sys_permission p ON p.perm_id = rp.perm_id;

-- -------------------------------------------------------------
-- V3 用户详情视图（含角色聚合，供用户管理列表）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_user_detail AS
SELECT u.user_id,
       u.login_name,
       u.real_name,
       u.identity_type,
       u.phone,
       u.email,
       u.status,
       u.campus_uid,
       u.last_login_at,
       u.created_at,
       IFNULL(GROUP_CONCAT(DISTINCT ro.role_name ORDER BY ro.role_id SEPARATOR '、'), '') AS role_names,
       COUNT(DISTINCT ur.role_id) AS role_count
FROM sys_user u
LEFT JOIN sys_user_role ur ON ur.user_id = u.user_id
LEFT JOIN sys_role ro ON ro.role_id = ur.role_id
GROUP BY u.user_id, u.login_name, u.real_name, u.identity_type, u.phone, u.email,
         u.status, u.campus_uid, u.last_login_at, u.created_at;

-- -------------------------------------------------------------
-- V4 角色详情视图（角色名称、描述、关联用户数、权限数）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_role_detail AS
SELECT ro.role_id,
       ro.role_code,
       ro.role_name,
       ro.description,
       ro.is_builtin,
       ro.status,
       (SELECT COUNT(*) FROM sys_user_role ur WHERE ur.role_id = ro.role_id)        AS user_count,
       (SELECT COUNT(*) FROM sys_role_permission rp WHERE rp.role_id = ro.role_id)  AS perm_count
FROM sys_role ro;

-- -------------------------------------------------------------
-- V5 读者借阅权限视图（子模式③：读者类型 + 借阅参数 + 当前可借余量）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_borrow_right AS
SELECT r.reader_id,
       r.reader_name,
       r.campus_no,
       r.status                              AS reader_status,
       rt.type_id,
       rt.type_name,
       rt.max_borrow,
       rt.max_days,
       rt.max_renew,
       rt.renew_days,
       rt.max_reserve,
       rt.reserve_keep_days,
       (SELECT GROUP_CONCAT(rtc.category_code ORDER BY rtc.category_code SEPARATOR ',')
          FROM reader_type_category rtc WHERE rtc.type_id = rt.type_id) AS allowed_categories,
       (SELECT COUNT(*) FROM borrow_record b
         WHERE b.reader_id = r.reader_id AND b.status IN ('借出','逾期')) AS current_borrowed,
       rt.max_borrow - (SELECT COUNT(*) FROM borrow_record b
         WHERE b.reader_id = r.reader_id AND b.status IN ('借出','逾期')) AS remain_borrow
FROM reader r
JOIN reader_type rt ON rt.type_id = r.type_id;

-- -------------------------------------------------------------
-- V6 借书证状态视图（子模式④：借书证管理界面）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_card_status AS
SELECT c.card_no,
       c.reader_id,
       r.reader_name,
       r.campus_no,
       c.user_id,
       u.login_name,
       c.status,
       c.issue_date,
       c.expire_date,
       c.prev_card_no,
       c.issue_clerk,
       c.remark
FROM library_card c
JOIN reader r ON r.reader_id = c.reader_id
JOIN sys_user u ON u.user_id = c.user_id;

-- -------------------------------------------------------------
-- V7 借书证变更日志视图
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_card_event_log AS
SELECT e.event_id,
       e.card_no,
       c.reader_id,
       r.reader_name,
       e.event_type,
       e.before_status,
       e.after_status,
       e.operator,
       e.event_time,
       e.reason
FROM card_event e
JOIN library_card c ON c.card_no = e.card_no
JOIN reader r ON r.reader_id = c.reader_id;

-- -------------------------------------------------------------
-- V8 读者标签视图（子模式⑤：画像与标签界面）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_tag_list AS
SELECT r.reader_id,
       r.reader_name,
       r.dept,
       r.campus_no,
       COUNT(t.tag_id) AS tag_count,
       IFNULL(GROUP_CONCAT(CONCAT(t.tag_name, '(', t.tag_category, ')')
                            ORDER BY t.tag_id SEPARATOR '、'), '') AS tag_list
FROM reader r
LEFT JOIN reader_tag rtg ON rtg.reader_id = r.reader_id
LEFT JOIN tag t ON t.tag_id = rtg.tag_id AND t.status = 1
GROUP BY r.reader_id, r.reader_name, r.dept, r.campus_no;

-- -------------------------------------------------------------
-- V9 读者画像视图（子模式⑥：读者本人/馆员查看画像）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_profile_view AS
SELECT r.reader_id,
       r.reader_name,
       r.dept,
       rt.type_name,
       p.borrow_total,
       p.year_borrow,
       p.prefer_category,
       p.avg_days,
       p.late_count,
       p.profile_text,
       p.updated_at
FROM reader r
JOIN reader_type rt ON rt.type_id = r.type_id
LEFT JOIN reader_profile p ON p.reader_id = r.reader_id;

-- -------------------------------------------------------------
-- V10 读者欠账视图（借书证补办前置校验：未还册数 + 未缴罚款）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_outstanding AS
SELECT r.reader_id,
       r.reader_name,
       r.campus_no,
       (SELECT COUNT(*) FROM borrow_record b
         WHERE b.reader_id = r.reader_id AND b.status IN ('借出','逾期')) AS unreturned_count,
       (SELECT COUNT(*) FROM fine f
         WHERE f.reader_id = r.reader_id AND f.status = '未缴') AS unpaid_count,
       (SELECT IFNULL(SUM(f.amount - f.paid_amount), 0) FROM fine f
         WHERE f.reader_id = r.reader_id AND f.status = '未缴') AS unpaid_amount
FROM reader r;

-- -------------------------------------------------------------
-- V11 读者类型规则明细视图（类型 + 可借大类名称 + 处罚规则）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_type_rule AS
SELECT rt.type_id,
       rt.type_name,
       rt.max_borrow,
       rt.max_days,
       rt.max_renew,
       rt.renew_days,
       rt.max_reserve,
       rt.reserve_keep_days,
       rt.status,
       rt.remark,
       IFNULL((SELECT GROUP_CONCAT(CONCAT(c.category_code, ' ', c.category_name) ORDER BY c.category_code SEPARATOR '；')
                 FROM reader_type_category rtc
                 JOIN book_category c ON c.category_code = rtc.category_code
                WHERE rtc.type_id = rt.type_id), '') AS allowed_category_text,
       IFNULL((SELECT GROUP_CONCAT(CONCAT(pr.violation, '：', pr.calc_mode, pr.rate, '元') ORDER BY pr.violation SEPARATOR '；')
                 FROM penalty_rule pr WHERE pr.type_id = rt.type_id AND pr.status = 1), '') AS penalty_text
FROM reader_type rt;

-- -------------------------------------------------------------
-- V12 处罚规则明细视图
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_penalty_detail AS
SELECT pr.rule_id,
       pr.type_id,
       rt.type_name,
       pr.violation,
       pr.calc_mode,
       pr.rate,
       pr.min_amount,
       pr.max_amount,
       pr.effective_date,
       pr.status,
       pr.remark
FROM penalty_rule pr
JOIN reader_type rt ON rt.type_id = pr.type_id;


-- =============================================================
-- >>>>> 文件：04_triggers.sql —— 触发器
-- =============================================================

-- =============================================================
-- 图书管理系统 · 第一部分：读者管理与用户管理
-- 04 触发器（业务规则校验 + 审计日志）
-- =============================================================
USE libdb;

-- -------------------------------------------------------------
-- T1 借书证插入：自动记录"开证/补办完成"日志，并校验绑定合法性
-- -------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_card_before_insert;
DROP TRIGGER IF EXISTS trg_card_after_insert;
DELIMITER $$

CREATE TRIGGER trg_card_before_insert
BEFORE INSERT ON library_card
FOR EACH ROW
BEGIN
  DECLARE v_reader_status VARCHAR(10);
  DECLARE v_reader_uid    INT;
  DECLARE v_user_status   VARCHAR(10);

  SELECT status, user_id INTO v_reader_status, v_reader_uid
    FROM reader WHERE reader_id = NEW.reader_id;
  IF v_reader_status IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书证绑定的读者不存在';
  END IF;
  IF v_reader_status = '注销' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '已注销读者不能办理借书证';
  END IF;
  -- 借书证号与用户ID必须一对一绑定到读者本人账号
  IF v_reader_uid IS NULL OR v_reader_uid <> NEW.user_id THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书证必须绑定读者本人的用户账号';
  END IF;
  SELECT status INTO v_user_status FROM sys_user WHERE user_id = NEW.user_id;
  IF v_user_status <> '正常' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '用户账号非正常状态，不能办理借书证';
  END IF;
END$$

CREATE TRIGGER trg_card_after_insert
AFTER INSERT ON library_card
FOR EACH ROW
BEGIN
  INSERT INTO card_event (card_no, event_type, before_status, after_status, operator, reason)
  VALUES (NEW.card_no,
          CASE WHEN NEW.prev_card_no IS NOT NULL THEN '补办完成' ELSE '开证' END,
          NEW.prev_card_no,
          NEW.status,
          IFNULL(@app_user, 'system'),
          CONCAT('发放借书证，经办人：', IFNULL(NEW.issue_clerk, '-'),
                 CASE WHEN NEW.prev_card_no IS NOT NULL THEN CONCAT('，旧证 ', NEW.prev_card_no, ' 已注销') ELSE '' END));
END$$
DELIMITER ;

-- -------------------------------------------------------------
-- T2 借书证状态变更：自动写审计日志（状态驱动，不依赖应用自觉）
-- -------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_card_status_audit;
DELIMITER $$
CREATE TRIGGER trg_card_status_audit
AFTER UPDATE ON library_card
FOR EACH ROW
BEGIN
  IF OLD.status <> NEW.status THEN
    INSERT INTO card_event (card_no, event_type, before_status, after_status, operator, reason)
    VALUES (NEW.card_no,
            CASE
              WHEN NEW.status = '挂失' THEN '挂失'
              WHEN NEW.status = '注销' THEN '注销'
              WHEN NEW.status = '补办中' THEN '申请补办'
              WHEN NEW.status = '正常' AND OLD.status = '挂失' THEN '解挂'
              WHEN NEW.status = '正常' AND OLD.status = '补办中' THEN '补办完成'
              ELSE '状态变更'
            END,
            OLD.status,
            NEW.status,
            IFNULL(@app_user, 'system'),
            CONCAT('状态由「', OLD.status, '」变更为「', NEW.status, '」',
                   IF(@app_reason IS NULL, '', CONCAT('，原因：', @app_reason))));
  END IF;
END$$
DELIMITER ;

-- -------------------------------------------------------------
-- T3 读者注销：账号同步失效、名下借书证同步注销（级联由触发器兜底）
-- -------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_reader_deregister;
DELIMITER $$
CREATE TRIGGER trg_reader_deregister
AFTER UPDATE ON reader
FOR EACH ROW
BEGIN
  IF NEW.status = '注销' AND OLD.status <> '注销' THEN
    IF NEW.user_id IS NOT NULL THEN
      UPDATE sys_user SET status = '注销' WHERE user_id = NEW.user_id AND status <> '注销';
    END IF;
    UPDATE library_card SET status = '注销', remark = '读者注销，借书证失效'
     WHERE reader_id = NEW.reader_id AND status <> '注销';
  END IF;
END$$
DELIMITER ;

-- -------------------------------------------------------------
-- T4 读者类型参数合法性校验
-- -------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_reader_type_before;
DELIMITER $$
CREATE TRIGGER trg_reader_type_before
BEFORE INSERT ON reader_type
FOR EACH ROW
BEGIN
  IF NEW.max_days < 1 OR NEW.max_days > 365 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借阅期限必须在 1~365 天之间';
  END IF;
  IF NEW.max_borrow > 50 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '最大可借册数不能超过 50 册';
  END IF;
  IF NEW.max_renew > 0 AND NEW.renew_days = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '允许续借时，续借天数必须大于 0';
  END IF;
END$$

CREATE TRIGGER trg_reader_type_before_upd
BEFORE UPDATE ON reader_type
FOR EACH ROW
BEGIN
  IF NEW.max_days < 1 OR NEW.max_days > 365 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借阅期限必须在 1~365 天之间';
  END IF;
  IF NEW.max_borrow > 50 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '最大可借册数不能超过 50 册';
  END IF;
  IF NEW.max_renew > 0 AND NEW.renew_days = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '允许续借时，续借天数必须大于 0';
  END IF;
END$$
DELIMITER ;

-- -------------------------------------------------------------
-- T5 处罚规则合法性校验
-- -------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_penalty_before;
DELIMITER $$
CREATE TRIGGER trg_penalty_before
BEFORE INSERT ON penalty_rule
FOR EACH ROW
BEGIN
  IF NEW.calc_mode = '按比例' AND NEW.rate > 100 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '按比例计费时，比例不能超过 100%';
  END IF;
  IF NEW.calc_mode = '按天' AND NEW.rate > 10 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '按天计费时，单日罚金不能超过 10 元';
  END IF;
  IF NEW.max_amount IS NOT NULL AND NEW.max_amount < NEW.min_amount THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '封顶金额不能小于起罚金额';
  END IF;
END$$
DELIMITER ;

-- -------------------------------------------------------------
-- T6 内置角色保护：禁止删除内置角色
-- -------------------------------------------------------------
DROP TRIGGER IF EXISTS trg_role_before_delete;
DELIMITER $$
CREATE TRIGGER trg_role_before_delete
BEFORE DELETE ON sys_role
FOR EACH ROW
BEGIN
  IF OLD.is_builtin = 1 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '内置角色不允许删除';
  END IF;
END$$
DELIMITER ;


-- =============================================================
-- >>>>> 文件：05_procedures.sql —— 存储过程与函数
-- =============================================================

-- =============================================================
-- 图书管理系统 · 第一部分：读者管理与用户管理
-- 05 存储过程与函数（事务处理 + 业务规则封装）
-- =============================================================
USE libdb;

-- -------------------------------------------------------------
-- 函数 F1：按处罚规则计算罚款金额
--   p_num  : 按天=逾期天数；按比例=损坏数量(不参与计算)；固定金额=忽略
--   p_price: 图书原价
-- -------------------------------------------------------------
DROP FUNCTION IF EXISTS fn_calc_penalty;
DELIMITER $$
CREATE FUNCTION fn_calc_penalty(p_type_id INT, p_violation VARCHAR(10), p_num DECIMAL(10,2), p_price DECIMAL(8,2))
RETURNS DECIMAL(10,2)
DETERMINISTIC
READS SQL DATA
BEGIN
  DECLARE v_mode VARCHAR(10);
  DECLARE v_rate DECIMAL(8,2);
  DECLARE v_min  DECIMAL(8,2);
  DECLARE v_max  DECIMAL(8,2);
  DECLARE v_amt  DECIMAL(10,2);

  SELECT calc_mode, rate, min_amount, max_amount
    INTO v_mode, v_rate, v_min, v_max
    FROM penalty_rule
   WHERE type_id = p_type_id AND violation = p_violation AND status = 1
   ORDER BY effective_date DESC LIMIT 1;

  IF v_mode IS NULL THEN
    RETURN 0.00;
  END IF;

  IF v_mode = '按天' THEN
    SET v_amt = p_num * v_rate;
  ELSEIF v_mode = '按比例' THEN
    SET v_amt = p_price * v_rate / 100;
  ELSE
    SET v_amt = v_rate;
  END IF;

  IF v_amt < v_min THEN SET v_amt = v_min; END IF;
  IF v_max IS NOT NULL AND v_amt > v_max THEN SET v_amt = v_max; END IF;
  RETURN ROUND(v_amt, 2);
END$$
DELIMITER ;

-- -------------------------------------------------------------
-- P1 读者注册：一次事务内完成 用户账号 + 读者 + 借书证 建档
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_register_reader;
DELIMITER $$
CREATE PROCEDURE sp_register_reader(
  IN  p_reader_name   VARCHAR(30),
  IN  p_gender        VARCHAR(4),
  IN  p_dept          VARCHAR(60),
  IN  p_major         VARCHAR(60),
  IN  p_class_name    VARCHAR(30),
  IN  p_campus_no     VARCHAR(20),
  IN  p_phone         VARCHAR(20),
  IN  p_type_id       INT,
  IN  p_password_hash VARCHAR(200),
  IN  p_clerk         VARCHAR(30),
  OUT p_reader_id     VARCHAR(20),
  OUT p_card_no       VARCHAR(20),
  OUT p_msg           VARCHAR(200)
)
BEGIN
  DECLARE v_identity VARCHAR(10);
  DECLARE v_uid      INT;
  DECLARE v_seq      INT;
  DECLARE v_cseq     INT;
  DECLARE v_type     VARCHAR(30);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
    SET p_reader_id = NULL;
    SET p_card_no = NULL;
  END;

  SET p_reader_id = NULL;
  SET p_card_no = NULL;
  SET p_msg = NULL;

  IF p_campus_no IS NULL OR TRIM(p_campus_no) = '' THEN
    SET p_msg = '学号/工号不能为空';
  ELSEIF p_reader_name IS NULL OR TRIM(p_reader_name) = '' THEN
    SET p_msg = '姓名不能为空';
  ELSEIF p_password_hash IS NULL OR p_password_hash = '' THEN
    SET p_msg = '初始密码不能为空';
  ELSE
    START TRANSACTION;

    IF EXISTS (SELECT 1 FROM sys_user WHERE login_name = p_campus_no) THEN
      SET p_msg = '该学号/工号已存在用户账号，不能重复注册';
      ROLLBACK;
    ELSEIF EXISTS (SELECT 1 FROM reader WHERE campus_no = p_campus_no) THEN
      SET p_msg = '该学号/工号已注册读者';
      ROLLBACK;
    ELSE
      SELECT type_name INTO v_type FROM reader_type WHERE type_id = p_type_id AND status = 1;
      IF v_type IS NULL THEN
        SET p_msg = '读者类型不存在或已停用';
        ROLLBACK;
      ELSE
        SET v_identity = CASE WHEN p_type_id IN (1,2) THEN '学生'
                              WHEN p_type_id = 3 THEN '教师'
                              ELSE '校外' END;

        -- ① 建立用户账号：登录名 = 学号/工号，并关联学校统一身份ID
        INSERT INTO sys_user (login_name, password_hash, real_name, identity_type, phone, email, status, campus_uid)
        VALUES (p_campus_no, p_password_hash, p_reader_name, v_identity, p_phone,
                CONCAT(p_campus_no, '@stu.haust.edu.cn'), '正常', CONCAT('U', p_campus_no));
        SET v_uid = LAST_INSERT_ID();

        -- ② 授予"读者"角色
        INSERT INTO sys_user_role (user_id, role_id, assigned_by) VALUES (v_uid, 5, p_clerk);

        -- ③ 生成读者编号并建立读者档案
        SELECT IFNULL(MAX(CAST(RIGHT(reader_id, 4) AS UNSIGNED)), 0) + 1 INTO v_seq
          FROM reader WHERE reader_id LIKE CONCAT('R', YEAR(CURDATE()), '%');
        SET p_reader_id = CONCAT('R', YEAR(CURDATE()), LPAD(v_seq, 4, '0'));

        INSERT INTO reader (reader_id, reader_name, gender, dept, major, class_name, campus_no,
                            type_id, phone, email, register_date, status, user_id)
        VALUES (p_reader_id, p_reader_name, p_gender, p_dept, p_major, p_class_name, p_campus_no,
                p_type_id, p_phone, CONCAT(p_campus_no, '@stu.haust.edu.cn'), CURDATE(), '正常', v_uid);

        -- ④ 生成借书证号并开证（触发器自动写"开证"日志）
        SELECT IFNULL(MAX(CAST(RIGHT(card_no, 4) AS UNSIGNED)), 0) + 1 INTO v_cseq
          FROM library_card WHERE card_no LIKE CONCAT('C', YEAR(CURDATE()), '%');
        SET p_card_no = CONCAT('C', YEAR(CURDATE()), LPAD(v_cseq, 4, '0'));

        SET @app_user = p_clerk;
        INSERT INTO library_card (card_no, reader_id, user_id, status, issue_date, expire_date, issue_clerk)
        VALUES (p_card_no, p_reader_id, v_uid, '正常', CURDATE(),
                DATE_ADD(CURDATE(), INTERVAL 4 YEAR), p_clerk);
        SET @app_user = NULL;

        COMMIT;
        SET p_msg = '注册成功：已建立用户账号、读者档案并发放借书证';
      END IF;
    END IF;
  END IF;
END$$

-- -------------------------------------------------------------
-- P2 读者注销：校验未还图书 → 读者/账号/借书证同步失效
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_deregister_reader;
CREATE PROCEDURE sp_deregister_reader(
  IN  p_reader_id VARCHAR(20),
  IN  p_operator  VARCHAR(30),
  OUT p_msg       VARCHAR(200)
)
BEGIN
  DECLARE v_status     VARCHAR(10);
  DECLARE v_unreturned INT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
  END;

  SET p_msg = NULL;

  START TRANSACTION;
  SELECT status INTO v_status FROM reader WHERE reader_id = p_reader_id FOR UPDATE;

  IF v_status IS NULL THEN
    SET p_msg = '读者不存在';
    ROLLBACK;
  ELSEIF v_status = '注销' THEN
    SET p_msg = '该读者已注销';
    ROLLBACK;
  ELSE
    SELECT COUNT(*) INTO v_unreturned FROM borrow_record
     WHERE reader_id = p_reader_id AND status IN ('借出','逾期');
    IF v_unreturned > 0 THEN
      SET p_msg = CONCAT('尚有 ', v_unreturned, ' 册图书未归还，不能注销');
      ROLLBACK;
    ELSEIF EXISTS (SELECT 1 FROM fine WHERE reader_id=p_reader_id AND status='未缴') THEN
      SET p_msg = '尚有未缴罚款，请缴清后再注销';
      ROLLBACK;
    ELSE
      SET @app_user = p_operator;
      UPDATE reader SET status = '注销' WHERE reader_id = p_reader_id;
      SET @app_user = NULL;
      COMMIT;
      SET p_msg = '注销成功：读者、账号、借书证已同步失效';
    END IF;
  END IF;
END$$

-- -------------------------------------------------------------
-- P3 借书证挂失
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_report_card_lost;
CREATE PROCEDURE sp_report_card_lost(
  IN  p_card_no  VARCHAR(20),
  IN  p_operator VARCHAR(30),
  IN  p_reason   VARCHAR(200),
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE v_status VARCHAR(10);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
  END;

  SET p_msg = NULL;
  START TRANSACTION;
  SELECT status INTO v_status FROM library_card WHERE card_no = p_card_no FOR UPDATE;

  IF v_status IS NULL THEN
    SET p_msg = '借书证不存在';
    ROLLBACK;
  ELSEIF v_status <> '正常' THEN
    SET p_msg = CONCAT('当前状态为「', v_status, '」，只有正常状态的借书证可以挂失');
    ROLLBACK;
  ELSE
    SET @app_user = p_operator;
    SET @app_reason = IFNULL(p_reason, '读者报失');
    UPDATE library_card SET status = '挂失' WHERE card_no = p_card_no;
    SET @app_user = NULL;
    SET @app_reason = NULL;
    COMMIT;
    SET p_msg = '挂失成功：该证暂停借书功能，可凭有效身份证明解挂或申请补办';
  END IF;
END$$

-- -------------------------------------------------------------
-- P4 借书证解挂
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_unreport_card;
CREATE PROCEDURE sp_unreport_card(
  IN  p_card_no  VARCHAR(20),
  IN  p_operator VARCHAR(30),
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE v_status VARCHAR(10);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
  END;

  SET p_msg = NULL;
  START TRANSACTION;
  SELECT status INTO v_status FROM library_card WHERE card_no = p_card_no FOR UPDATE;

  IF v_status IS NULL THEN
    SET p_msg = '借书证不存在';
    ROLLBACK;
  ELSEIF v_status <> '挂失' THEN
    SET p_msg = CONCAT('当前状态为「', IFNULL(v_status,'-'), '」，只有挂失状态的借书证可以解挂');
    ROLLBACK;
  ELSE
    SET @app_user = p_operator;
    SET @app_reason = '证件找回，解除挂失';
    UPDATE library_card SET status = '正常' WHERE card_no = p_card_no;
    SET @app_user = NULL;
    SET @app_reason = NULL;
    COMMIT;
    SET p_msg = '解挂成功：借书证恢复正常使用';
  END IF;
END$$

-- -------------------------------------------------------------
-- P5 借书证补办：校验未还图书 + 未缴罚款 → 旧证注销 + 新证启用
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_reissue_card;
CREATE PROCEDURE sp_reissue_card(
  IN  p_reader_id VARCHAR(20),
  IN  p_operator  VARCHAR(30),
  OUT p_new_card  VARCHAR(20),
  OUT p_msg       VARCHAR(200)
)
BEGIN
  DECLARE v_old        VARCHAR(20);
  DECLARE v_os         VARCHAR(10);
  DECLARE v_unreturned INT;
  DECLARE v_unpaid     DECIMAL(10,2);
  DECLARE v_seq        INT;

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
    SET p_new_card = NULL;
  END;

  SET p_new_card = NULL;
  SET p_msg = NULL;

  START TRANSACTION;
  SELECT card_no, status INTO v_old, v_os
    FROM library_card
   WHERE reader_id = p_reader_id AND status <> '注销'
   FOR UPDATE;

  IF v_old IS NULL THEN
    SET p_msg = '该读者没有有效的借书证，无法补办';
    ROLLBACK;
  ELSE
    SELECT COUNT(*) INTO v_unreturned FROM borrow_record
     WHERE reader_id = p_reader_id AND status IN ('借出','逾期');
    SELECT IFNULL(SUM(amount - paid_amount), 0) INTO v_unpaid FROM fine
     WHERE reader_id = p_reader_id AND status = '未缴';

    IF v_unreturned > 0 THEN
      SET p_msg = CONCAT('尚有 ', v_unreturned, ' 册图书未归还，不能补办新证');
      ROLLBACK;
    ELSEIF v_unpaid > 0 THEN
      SET p_msg = CONCAT('尚有未缴罚款 ', v_unpaid, ' 元，请缴清后再补办新证');
      ROLLBACK;
    ELSE
      SET @app_user = p_operator;
      SET @app_reason = CONCAT('遗失补办，旧证 ', v_old, ' 注销');

      -- 旧证注销（触发器写审计日志）
      UPDATE library_card SET status = '注销' WHERE card_no = v_old;

      -- 生成新证号并启用新证（触发器写"补办完成"日志）
      SELECT IFNULL(MAX(CAST(RIGHT(card_no, 4) AS UNSIGNED)), 0) + 1 INTO v_seq
        FROM library_card WHERE card_no LIKE CONCAT('C', YEAR(CURDATE()), '%');
      SET p_new_card = CONCAT('C', YEAR(CURDATE()), LPAD(v_seq, 4, '0'));

      INSERT INTO library_card (card_no, reader_id, user_id, status, issue_date, expire_date,
                                prev_card_no, issue_clerk, remark)
      SELECT p_new_card, reader_id, user_id, '正常', CURDATE(),
             DATE_ADD(CURDATE(), INTERVAL 4 YEAR), v_old, p_operator, '遗失补办'
        FROM library_card WHERE card_no = v_old;

      SET @app_user = NULL;
      SET @app_reason = NULL;
      COMMIT;
      SET p_msg = CONCAT('补办成功：新证 ', p_new_card, ' 已启用，旧证 ', v_old, ' 已注销');
    END IF;
  END IF;
END$$

-- -------------------------------------------------------------
-- P6 调整读者类型（等级分类），新借阅规则即时生效
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_change_reader_type;
CREATE PROCEDURE sp_change_reader_type(
  IN  p_reader_id VARCHAR(20),
  IN  p_type_id   INT,
  IN  p_operator  VARCHAR(30),
  OUT p_msg       VARCHAR(200)
)
BEGIN
  DECLARE v_old      INT;
  DECLARE v_new_name VARCHAR(30);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
  END;

  SET p_msg = NULL;
  START TRANSACTION;
  SELECT type_id INTO v_old FROM reader WHERE reader_id = p_reader_id FOR UPDATE;

  IF v_old IS NULL THEN
    SET p_msg = '读者不存在';
    ROLLBACK;
  ELSEIF v_old = p_type_id THEN
    SET p_msg = '读者当前已是该类型，无需修改';
    ROLLBACK;
  ELSE
    SELECT type_name INTO v_new_name FROM reader_type WHERE type_id = p_type_id AND status = 1;
    IF v_new_name IS NULL THEN
      SET p_msg = '目标读者类型不存在或已停用';
      ROLLBACK;
    ELSE
      UPDATE reader SET type_id = p_type_id WHERE reader_id = p_reader_id;
      COMMIT;
      SET p_msg = CONCAT('读者类型已调整为「', v_new_name, '」，新借阅规则即时生效');
    END IF;
  END IF;
END$$

-- -------------------------------------------------------------
-- P7 单个用户分配角色
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_grant_role;
CREATE PROCEDURE sp_grant_role(
  IN  p_user_id  INT,
  IN  p_role_id  INT,
  IN  p_operator VARCHAR(30),
  OUT p_msg      VARCHAR(200)
)
BEGIN
  IF NOT EXISTS (SELECT 1 FROM sys_user WHERE user_id = p_user_id) THEN
    SET p_msg = '用户不存在';
  ELSEIF NOT EXISTS (SELECT 1 FROM sys_role WHERE role_id = p_role_id AND status = 1) THEN
    SET p_msg = '角色不存在或已停用';
  ELSE
    INSERT IGNORE INTO sys_user_role (user_id, role_id, assigned_by)
    VALUES (p_user_id, p_role_id, p_operator);
    IF ROW_COUNT() = 0 THEN
      SET p_msg = '该用户已拥有此角色';
    ELSE
      SET p_msg = '角色分配成功';
    END IF;
  END IF;
END$$

-- -------------------------------------------------------------
-- P8 批量用户分配角色（一次事务，p_user_ids 为逗号分隔的用户编号）
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_batch_grant_role;
CREATE PROCEDURE sp_batch_grant_role(
  IN  p_role_id  INT,
  IN  p_user_ids VARCHAR(500),
  IN  p_operator VARCHAR(30),
  OUT p_count    INT,
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
    SET p_count = 0;
  END;

  SET p_count = 0;
  SET p_msg = NULL;

  IF NOT EXISTS (SELECT 1 FROM sys_role WHERE role_id = p_role_id AND status = 1) THEN
    SET p_msg = '角色不存在或已停用';
  ELSE
    START TRANSACTION;
    INSERT IGNORE INTO sys_user_role (user_id, role_id, assigned_by)
    SELECT u.user_id, p_role_id, p_operator
      FROM sys_user u
     WHERE FIND_IN_SET(u.user_id, p_user_ids) > 0
       AND u.status = '正常';
    SET p_count = ROW_COUNT();
    COMMIT;
    SET p_msg = CONCAT('批量分配完成：新增 ', p_count, ' 条角色授权');
  END IF;
END$$

-- -------------------------------------------------------------
-- P9 生成 / 刷新读者画像，并按画像自动匹配标签
-- -------------------------------------------------------------
DROP PROCEDURE IF EXISTS sp_refresh_profile;
CREATE PROCEDURE sp_refresh_profile(
  IN  p_reader_id VARCHAR(20),
  OUT p_msg       VARCHAR(200)
)
BEGIN
  DECLARE v_name    VARCHAR(30);
  DECLARE v_type    VARCHAR(30);
  DECLARE v_dept    VARCHAR(60);
  DECLARE v_total   INT DEFAULT 0;
  DECLARE v_year    INT DEFAULT 0;
  DECLARE v_late    INT DEFAULT 0;
  DECLARE v_avg     DECIMAL(6,1);
  DECLARE v_cat     CHAR(1);
  DECLARE v_catname VARCHAR(30);
  DECLARE v_text    VARCHAR(500);

  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    GET DIAGNOSTICS CONDITION 1 p_msg = MESSAGE_TEXT;
  END;

  SET p_msg = NULL;

  SELECT r.reader_name, rt.type_name, r.dept
    INTO v_name, v_type, v_dept
    FROM reader r JOIN reader_type rt ON rt.type_id = r.type_id
   WHERE r.reader_id = p_reader_id;

  IF v_name IS NULL THEN
    SET p_msg = '读者不存在';
  ELSE
    START TRANSACTION;

    SELECT COUNT(*),
           IFNULL(SUM(b.borrow_date >= DATE_SUB(CURDATE(), INTERVAL 1 YEAR)), 0),
           IFNULL(SUM(b.status = '逾期' OR COALESCE(b.return_date, CURDATE()) > b.due_date), 0),
           ROUND(AVG(CASE WHEN b.return_date IS NOT NULL THEN DATEDIFF(b.return_date, b.borrow_date) END), 1)
      INTO v_total, v_year, v_late, v_avg
      FROM borrow_record b
     WHERE b.reader_id = p_reader_id;

    SELECT LEFT(b.category_code, 1), c.category_name
      INTO v_cat, v_catname
      FROM borrow_record b
      LEFT JOIN book_category c ON c.category_code = LEFT(b.category_code, 1)
     WHERE b.reader_id = p_reader_id AND b.category_code IS NOT NULL
     GROUP BY LEFT(b.category_code, 1), c.category_name
     ORDER BY COUNT(*) DESC, LEFT(b.category_code, 1)
     LIMIT 1;

    SET v_text = CONCAT(v_name, '（', v_type, '，', IFNULL(v_dept, '未填写单位'), '）：累计借阅 ', v_total,
                        ' 次，近一年 ', v_year, ' 次；偏好「', IFNULL(v_catname, '暂无数据'),
                        '」类图书；平均借阅 ', IFNULL(v_avg, 0), ' 天；逾期 ', v_late, ' 次。');

    INSERT INTO reader_profile (reader_id, borrow_total, year_borrow, prefer_category, avg_days, late_count, profile_text)
    VALUES (p_reader_id, v_total, v_year, v_catname, v_avg, v_late, v_text)
    ON DUPLICATE KEY UPDATE
      borrow_total = VALUES(borrow_total),
      year_borrow  = VALUES(year_borrow),
      prefer_category = VALUES(prefer_category),
      avg_days     = VALUES(avg_days),
      late_count   = VALUES(late_count),
      profile_text = VALUES(profile_text),
      updated_at   = CURRENT_TIMESTAMP;

    -- 先清除旧的"自动"标签，再按最新画像重新匹配（手动标签保留）
    DELETE FROM reader_tag WHERE reader_id = p_reader_id AND source = '自动';

    IF v_cat = 'T' THEN
      INSERT IGNORE INTO reader_tag (reader_id, tag_id, source, tagged_by) VALUES (p_reader_id, 4, '自动', 'system');
    ELSEIF v_cat = 'I' THEN
      INSERT IGNORE INTO reader_tag (reader_id, tag_id, source, tagged_by) VALUES (p_reader_id, 5, '自动', 'system');
    ELSEIF v_cat = 'B' THEN
      INSERT IGNORE INTO reader_tag (reader_id, tag_id, source, tagged_by) VALUES (p_reader_id, 7, '自动', 'system');
    END IF;

    IF v_cat = 'H' OR (SELECT COUNT(*) FROM borrow_record b WHERE b.reader_id = p_reader_id AND LEFT(b.category_code, 1) = 'H') >= 2 THEN
      INSERT IGNORE INTO reader_tag (reader_id, tag_id, source, tagged_by) VALUES (p_reader_id, 3, '自动', 'system');
    END IF;

    IF v_year >= 10 THEN
      INSERT IGNORE INTO reader_tag (reader_id, tag_id, source, tagged_by) VALUES (p_reader_id, 6, '自动', 'system');
    END IF;

    IF v_year >= 8 AND v_type IN ('研究生','教职工') THEN
      INSERT IGNORE INTO reader_tag (reader_id, tag_id, source, tagged_by) VALUES (p_reader_id, 1, '自动', 'system');
    END IF;

    COMMIT;
    SET p_msg = '画像已刷新，并完成标签自动匹配';
  END IF;
END$$
DELIMITER ;


-- =============================================================
-- >>>>> 文件：06_privileges.sql —— 安全控制：数据库角色、账号与访问权限
-- =============================================================

-- =============================================================
-- 图书管理系统 · 第一部分：读者管理与用户管理
-- 06 安全控制：数据库角色、账号与访问权限（最小授权原则）
-- 注：MySQL 的 GRANT 一次只能授权一个表对象，因此逐条书写。
-- =============================================================
USE libdb;

-- 清理旧定义，保证脚本可重复执行
DROP USER IF EXISTS 'libapp'@'127.0.0.1', 'reader_admin'@'localhost', 'clerk01'@'localhost',
                      'reader01'@'localhost', 'auditor'@'localhost';
DROP ROLE IF EXISTS 'r_reader_admin', 'r_reader_clerk', 'r_reader_self';

-- -------------------------------------------------------------
-- 1. 数据库角色（按岗位抽象权限）
-- -------------------------------------------------------------
CREATE ROLE 'r_reader_admin', 'r_reader_clerk', 'r_reader_self';

-- 1.1 读者管理员：读者管理模块全部权限 + 用户查询/角色分配
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.reader               TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.reader_type          TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.reader_type_category TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.penalty_rule         TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.library_card         TO 'r_reader_admin';
GRANT SELECT, INSERT                 ON libdb.card_event           TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.tag                  TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.reader_tag           TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE         ON libdb.reader_profile       TO 'r_reader_admin';
GRANT SELECT, INSERT, UPDATE         ON libdb.sys_user             TO 'r_reader_admin';
GRANT SELECT, INSERT, DELETE         ON libdb.sys_user_role        TO 'r_reader_admin';
GRANT SELECT ON libdb.borrow_record  TO 'r_reader_admin';
GRANT SELECT ON libdb.fine           TO 'r_reader_admin';
GRANT SELECT ON libdb.book_category  TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_detail      TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_borrow_right TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_tag_list    TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_profile_view TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_outstanding TO 'r_reader_admin';
GRANT SELECT ON libdb.v_card_status        TO 'r_reader_admin';
GRANT SELECT ON libdb.v_card_event_log     TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_type_rule   TO 'r_reader_admin';
GRANT SELECT ON libdb.v_penalty_detail     TO 'r_reader_admin';
GRANT SELECT ON libdb.v_user_role_perm     TO 'r_reader_admin';
GRANT SELECT ON libdb.v_user_detail        TO 'r_reader_admin';
GRANT SELECT ON libdb.v_role_detail        TO 'r_reader_admin';
GRANT EXECUTE ON libdb.* TO 'r_reader_admin';

-- 1.2 流通馆员（窗口）：可查读者、办挂失/解挂/补办，不能删改读者档案和用户账号
GRANT SELECT (user_id, login_name, real_name, status) ON libdb.sys_user TO 'r_reader_clerk';
GRANT SELECT ON libdb.reader               TO 'r_reader_clerk';
GRANT SELECT ON libdb.reader_type          TO 'r_reader_clerk';
GRANT SELECT ON libdb.reader_type_category TO 'r_reader_clerk';
GRANT SELECT ON libdb.penalty_rule         TO 'r_reader_clerk';
GRANT SELECT ON libdb.library_card         TO 'r_reader_clerk';
GRANT UPDATE (status, remark) ON libdb.library_card TO 'r_reader_clerk';
GRANT SELECT, INSERT ON libdb.card_event   TO 'r_reader_clerk';
GRANT SELECT ON libdb.tag                  TO 'r_reader_clerk';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.reader_tag TO 'r_reader_clerk';
GRANT SELECT ON libdb.borrow_record        TO 'r_reader_clerk';
GRANT SELECT ON libdb.fine                 TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_reader_detail       TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_reader_borrow_right TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_reader_tag_list     TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_reader_profile_view TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_reader_outstanding  TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_card_status         TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_card_event_log      TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_reader_type_rule    TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_report_card_lost TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_unreport_card    TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_reissue_card     TO 'r_reader_clerk';

-- 1.3 读者（本人）：只能读视图，看不到密码摘要与其他读者的内部字段
GRANT SELECT ON libdb.v_reader_detail       TO 'r_reader_self';
GRANT SELECT ON libdb.v_reader_borrow_right TO 'r_reader_self';
GRANT SELECT ON libdb.v_reader_tag_list     TO 'r_reader_self';
GRANT SELECT ON libdb.v_reader_profile_view TO 'r_reader_self';
GRANT SELECT ON libdb.v_reader_type_rule    TO 'r_reader_self';
GRANT SELECT ON libdb.v_card_status         TO 'r_reader_self';

-- -------------------------------------------------------------
-- 2. 登录账号
-- -------------------------------------------------------------
-- 2.1 应用账号（Flask 程序使用）
CREATE USER 'libapp'@'127.0.0.1' IDENTIFIED BY 'Lib@2026';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.* TO 'libapp'@'127.0.0.1';
GRANT EXECUTE ON libdb.* TO 'libapp'@'127.0.0.1';

-- 2.2 读者管理员
CREATE USER 'reader_admin'@'localhost' IDENTIFIED BY 'Reader@2026';
GRANT 'r_reader_admin' TO 'reader_admin'@'localhost';
SET DEFAULT ROLE ALL TO 'reader_admin'@'localhost';

-- 2.3 流通馆员
CREATE USER 'clerk01'@'localhost' IDENTIFIED BY 'Clerk@2026';
GRANT 'r_reader_clerk' TO 'clerk01'@'localhost';
SET DEFAULT ROLE ALL TO 'clerk01'@'localhost';

-- 2.4 读者本人
CREATE USER 'reader01'@'localhost' IDENTIFIED BY 'Self@2026';
GRANT 'r_reader_self' TO 'reader01'@'localhost';
SET DEFAULT ROLE ALL TO 'reader01'@'localhost';

-- 2.5 审计/报表账号（只读视图）
CREATE USER 'auditor'@'localhost' IDENTIFIED BY 'Audit@2026';
GRANT SELECT ON libdb.v_reader_detail       TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_reader_borrow_right TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_reader_tag_list     TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_reader_profile_view TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_reader_type_rule    TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_user_detail         TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_role_detail         TO 'auditor'@'localhost';

FLUSH PRIVILEGES;


-- =============================================================
-- >>>>> 文件：08_cataloging.sql —— 编目与馆藏管理（分类/书目/馆藏单册/架位/预约/库存快照/操作日志）
-- =============================================================

-- =============================================================
-- 图书管理系统 · 编目管理与馆藏库存（管腾飞分工：阶段 2~4 实现）
-- 08 编目、馆藏、分区架位、预约到书通知、库存快照与公共操作日志
-- DBMS: MySQL 8.0   引擎: InnoDB   字符集: utf8mb4
-- 前置：已按顺序执行 01_schema.sql ~ 06_privileges.sql
-- 说明：本脚本可重复执行（结构迁移带条件判断，新表 IF NOT EXISTS，
--       演示数据 INSERT IGNORE / ON DUPLICATE KEY UPDATE 不破坏已有业务数据）。
--       重新初始化请按 01 → 02 → 03 → 04 → 05 → 06 → 08 顺序执行（01 会重建库）。
-- =============================================================
USE libdb;
SET NAMES utf8mb4;

-- =============================================================
-- 一、结构迁移：中图法分类号扩位（CHAR(1) → VARCHAR(20)）并同步引用列
--     原 book_category 仅支持 22 个一级大类；为容纳 TP311.13 等细分
--     分类，必须同时迁移 reader_type_category 与 borrow_record 的引用列。
-- =============================================================
DROP PROCEDURE IF EXISTS tmp_migrate_catalog_columns;
DELIMITER $$
CREATE PROCEDURE tmp_migrate_catalog_columns()
BEGIN
  DECLARE v_len       INT DEFAULT 20;
  DECLARE v_has_level INT DEFAULT 1;
  DECLARE v_fk        INT DEFAULT 0;

  SELECT CHARACTER_MAXIMUM_LENGTH INTO v_len
    FROM information_schema.COLUMNS
   WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'book_category' AND COLUMN_NAME = 'category_code';

  IF v_len = 1 THEN
    SELECT COUNT(*) INTO v_fk FROM information_schema.TABLE_CONSTRAINTS
     WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'reader_type_category' AND CONSTRAINT_NAME = 'fk_rtc_cat';
    IF v_fk > 0 THEN
      ALTER TABLE reader_type_category DROP FOREIGN KEY fk_rtc_cat;
    END IF;
    ALTER TABLE book_category
      MODIFY category_code VARCHAR(20) NOT NULL COMMENT '中图法分类号：一级大类为单字母 A-Z，细分如 TP311.13',
      MODIFY parent_code   VARCHAR(20) NULL COMMENT '上位类分类号（一级大类为 NULL）';
    ALTER TABLE reader_type_category
      MODIFY category_code VARCHAR(20) NOT NULL COMMENT '中图法分类号（借阅规则按大类授权，对子类自动生效）';
    ALTER TABLE borrow_record
      MODIFY category_code VARCHAR(20) NULL COMMENT '图书分类（流通组冗余快照）';
    ALTER TABLE reader_type_category
      ADD CONSTRAINT fk_rtc_cat FOREIGN KEY (category_code) REFERENCES book_category (category_code) ON UPDATE CASCADE;
  END IF;

  SELECT COUNT(*) INTO v_has_level FROM information_schema.COLUMNS
   WHERE TABLE_SCHEMA = DATABASE() AND TABLE_NAME = 'book_category' AND COLUMN_NAME = 'cls_level';
  IF v_has_level = 0 THEN
    ALTER TABLE book_category
      ADD COLUMN cls_level TINYINT NOT NULL DEFAULT 1 COMMENT '分类层级：1一级大类 2二级 3三级 ...' AFTER parent_code;
    ALTER TABLE book_category ADD KEY idx_bc_parent (parent_code);
  END IF;

  SELECT COUNT(*) INTO v_fk FROM information_schema.TABLE_CONSTRAINTS
   WHERE CONSTRAINT_SCHEMA = DATABASE() AND TABLE_NAME = 'book_category' AND CONSTRAINT_NAME = 'fk_bc_parent';
  IF v_fk = 0 THEN
    ALTER TABLE book_category
      ADD CONSTRAINT fk_bc_parent FOREIGN KEY (parent_code) REFERENCES book_category (category_code) ON UPDATE CASCADE;
  END IF;
END$$
DELIMITER ;
CALL tmp_migrate_catalog_columns();
DROP PROCEDURE tmp_migrate_catalog_columns;

-- =============================================================
-- 二、新增基本表
-- =============================================================

-- 2.1 公共操作日志表（全组共用：关键业务追加写入，保留 >= 1 年）
CREATE TABLE IF NOT EXISTS sys_operation_log (
  log_id       BIGINT       NOT NULL AUTO_INCREMENT COMMENT '日志编号',
  op_time      DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '操作时间',
  user_id      INT          NULL     COMMENT '操作人用户编号（不删除历史，用户不存在时保留快照）',
  actor_name   VARCHAR(30)  NULL     COMMENT '操作人姓名快照',
  action       VARCHAR(50)  NOT NULL COMMENT '动作编码，如 编目.馆藏上架',
  object_type  VARCHAR(50)  NOT NULL COMMENT '操作对象类型，如 book_copy',
  object_key   VARCHAR(100) NULL     COMMENT '对象业务标识，如馆藏条码/分类号',
  result       VARCHAR(10)  NOT NULL DEFAULT 'SUCCESS' COMMENT '结果：SUCCESS / FAIL',
  detail       VARCHAR(500) NULL     COMMENT '脱敏摘要（严禁记录口令、密码摘要）',
  PRIMARY KEY (log_id),
  KEY idx_oplog_time_user (op_time, user_id),
  KEY idx_oplog_object (object_type, object_key),
  CONSTRAINT fk_oplog_user FOREIGN KEY (user_id) REFERENCES sys_user (user_id) ON DELETE RESTRICT ON UPDATE CASCADE,
  CONSTRAINT chk_oplog_result CHECK (result IN ('SUCCESS', 'FAIL'))
) ENGINE=InnoDB COMMENT='公共操作日志表（只追加，保留>=1年）';

-- 2.2 书目表（一种 ISBN 一条书目，可对应多册馆藏）
CREATE TABLE IF NOT EXISTS book_title (
  isbn          VARCHAR(20)  NOT NULL COMMENT 'ISBN（去除连接符后的 13 位书目标识）',
  title         VARCHAR(200) NOT NULL COMMENT '题名',
  author        VARCHAR(200) NULL     COMMENT '作者/编者',
  publisher     VARCHAR(100) NULL     COMMENT '出版社',
  pub_date      DATE         NULL     COMMENT '出版日期',
  category_code VARCHAR(20)  NOT NULL COMMENT '中图法分类号',
  price         DECIMAL(10,2) NOT NULL DEFAULT 0.00 COMMENT '定价（损坏/丢失赔偿基准）',
  cover_path    VARCHAR(200) NULL     COMMENT '封面照片路径',
  summary       VARCHAR(500) NULL     COMMENT '内容简介',
  created_at    DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '建档时间',
  updated_at    DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP COMMENT '更新时间',
  PRIMARY KEY (isbn),
  KEY idx_bt_category (category_code),
  KEY idx_bt_title (title),
  CONSTRAINT fk_bt_category FOREIGN KEY (category_code) REFERENCES book_category (category_code) ON UPDATE CASCADE,
  CONSTRAINT chk_bt_price CHECK (price >= 0)
) ENGINE=InnoDB COMMENT='书目表（ISBN 识别版本）';

-- 2.3 馆藏分区（阅览室/书库）
CREATE TABLE IF NOT EXISTS library_area (
  area_id    INT          NOT NULL AUTO_INCREMENT COMMENT '分区编号',
  area_code  VARCHAR(10)  NOT NULL COMMENT '分区编码（如 A、D）',
  area_name  VARCHAR(50)  NOT NULL COMMENT '分区名称',
  location   VARCHAR(100) NULL     COMMENT '位置说明',
  is_hot     TINYINT      NOT NULL DEFAULT 0 COMMENT '是否热门区：1 是 0 否',
  PRIMARY KEY (area_id),
  UNIQUE KEY uk_area_code (area_code),
  CONSTRAINT chk_area_hot CHECK (is_hot IN (0, 1))
) ENGINE=InnoDB COMMENT='馆藏分区（阅览室/书库）表';

-- 2.4 书架（区-架-层）
CREATE TABLE IF NOT EXISTS shelf (
  shelf_id   INT         NOT NULL AUTO_INCREMENT COMMENT '书架编号',
  shelf_code VARCHAR(20) NOT NULL COMMENT '架位编码 区-架-层，如 D-01-2',
  area_id    INT         NOT NULL COMMENT '所属分区',
  rack_no    VARCHAR(10) NOT NULL COMMENT '架号',
  layer_no   VARCHAR(10) NOT NULL COMMENT '层号',
  capacity   INT         NOT NULL DEFAULT 100 COMMENT '容量（册）',
  PRIMARY KEY (shelf_id),
  UNIQUE KEY uk_shelf_code (shelf_code),
  UNIQUE KEY uk_shelf_pos (area_id, rack_no, layer_no),
  CONSTRAINT fk_shelf_area FOREIGN KEY (area_id) REFERENCES library_area (area_id) ON UPDATE CASCADE,
  CONSTRAINT chk_shelf_capacity CHECK (capacity BETWEEN 1 AND 1000)
) ENGINE=InnoDB COMMENT='书架表（区-架-层）';

-- 2.5 馆藏单册（流通、架位、状态均以单册为单位；barcode 与 borrow_record.barcode 对应）
CREATE TABLE IF NOT EXISTS book_copy (
  copy_id     BIGINT      NOT NULL AUTO_INCREMENT COMMENT '馆藏记录编号',
  barcode     VARCHAR(30) NOT NULL COMMENT '馆藏条码/馆藏号（新书由 sp_alloc_barcode 生成 CP-年份-六位序号）',
  isbn        VARCHAR(20) NOT NULL COMMENT '所属书目 ISBN',
  status      ENUM('PENDING_STORAGE','PENDING_SHELF','ON_SHELF','BORROWED','RESERVED',
                   'PENDING_REPAIR','LOST','DAMAGED','REMOVED') NOT NULL DEFAULT 'PENDING_STORAGE'
              COMMENT '状态：待入库/待上架/在架/借出/预约保留/待修复/丢失/损坏/已注销',
  shelf_id    INT         NULL     COMMENT '当前实际占位架位；仅在架或预约保留时有值',
  entry_date  DATE        NOT NULL COMMENT '入库日期',
  remark      VARCHAR(200) NULL    COMMENT '备注',
  created_at  DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at  DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  PRIMARY KEY (copy_id),
  UNIQUE KEY uk_copy_barcode (barcode),
  KEY idx_copy_isbn (isbn),
  KEY idx_copy_status (status),
  KEY idx_copy_shelf (shelf_id),
  CONSTRAINT fk_copy_title FOREIGN KEY (isbn) REFERENCES book_title (isbn) ON UPDATE CASCADE,
  CONSTRAINT fk_copy_shelf FOREIGN KEY (shelf_id) REFERENCES shelf (shelf_id),
  -- 在架/预约保留必须有实际架位；其余状态清除架位（借出、下架、丢失、注销不占容量）
  CONSTRAINT chk_copy_shelf_status CHECK (
       (status IN ('ON_SHELF', 'RESERVED') AND shelf_id IS NOT NULL)
    OR (status NOT IN ('ON_SHELF', 'RESERVED') AND shelf_id IS NULL)
  )
) ENGINE=InnoDB COMMENT='馆藏单册表';

-- 2.6 书架变动备查档案（上架 / 移架 / 下架 / 注销）
CREATE TABLE IF NOT EXISTS shelf_movement (
  move_id       BIGINT      NOT NULL AUTO_INCREMENT COMMENT '变动流水号',
  copy_id       BIGINT      NOT NULL COMMENT '馆藏单册',
  move_type     ENUM('PUT_ON','MOVE','TAKE_OFF','REMOVE') NOT NULL COMMENT '上架/移架/下架/注销',
  from_shelf_id INT         NULL     COMMENT '原架位（上架时为 NULL）',
  to_shelf_id   INT         NULL     COMMENT '目标架位（下架、注销时为 NULL）',
  move_date     DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '变动时间',
  operator      INT         NULL     COMMENT '经办人（sys_user.user_id）',
  remark        VARCHAR(200) NULL    COMMENT '备注',
  PRIMARY KEY (move_id),
  KEY idx_sm_copy (copy_id, move_date),
  KEY idx_sm_date (move_date),
  CONSTRAINT fk_sm_copy FOREIGN KEY (copy_id) REFERENCES book_copy (copy_id) ON UPDATE CASCADE,
  CONSTRAINT fk_sm_from FOREIGN KEY (from_shelf_id) REFERENCES shelf (shelf_id),
  CONSTRAINT fk_sm_to   FOREIGN KEY (to_shelf_id)   REFERENCES shelf (shelf_id),
  CONSTRAINT fk_sm_operator FOREIGN KEY (operator) REFERENCES sys_user (user_id) ON DELETE SET NULL ON UPDATE CASCADE
) ENGINE=InnoDB COMMENT='书架变动备查档案表';

-- 2.7 馆藏号年份序号表（按年份加锁分配，禁止 MAX()+1 并发竞态）
CREATE TABLE IF NOT EXISTS hold_no_seq (
  seq_year CHAR(4) NOT NULL COMMENT '年份',
  last_seq INT     NOT NULL DEFAULT 0 COMMENT '当年已分配的最大序号',
  PRIMARY KEY (seq_year)
) ENGINE=InnoDB COMMENT='馆藏号年份序号表';

-- 2.8 新书预约表（按 ISBN 排队，到书后按册分配）
CREATE TABLE IF NOT EXISTS reservation (
  reserve_id INT          NOT NULL AUTO_INCREMENT COMMENT '预约单号',
  reader_id  VARCHAR(20)  NOT NULL COMMENT '预约读者',
  isbn       VARCHAR(20)  NOT NULL COMMENT '预约书目',
  apply_date DATE         NOT NULL COMMENT '申请日期',
  status     ENUM('WAITING','NOTIFIED','PICKED','EXPIRED','CANCELLED') NOT NULL DEFAULT 'WAITING'
             COMMENT '等待/已通知取书/已借走/逾期失效/已取消',
  copy_id    BIGINT       NULL     COMMENT '到书分配到的馆藏单册',
  notify_date DATE        NULL     COMMENT '到书通知日期',
  due_date   DATE         NULL     COMMENT '取书截止日期',
  priority   INT          NOT NULL DEFAULT 0 COMMENT '同一书目排队优先级（小者优先）',
  remark     VARCHAR(200) NULL     COMMENT '备注',
  created_at DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP,
  active_flag TINYINT GENERATED ALWAYS AS (IF(status IN ('WAITING', 'NOTIFIED'), 1, NULL)) STORED
             COMMENT '未办结标记：用于唯一约束“同一读者同一书目仅一条有效预约”',
  PRIMARY KEY (reserve_id),
  UNIQUE KEY uk_rv_active (reader_id, isbn, active_flag),
  KEY idx_rv_isbn_status (isbn, status),
  CONSTRAINT fk_rv_reader FOREIGN KEY (reader_id) REFERENCES reader (reader_id) ON UPDATE CASCADE,
  CONSTRAINT fk_rv_isbn FOREIGN KEY (isbn) REFERENCES book_title (isbn) ON UPDATE CASCADE,
  CONSTRAINT fk_rv_copy FOREIGN KEY (copy_id) REFERENCES book_copy (copy_id)
) ENGINE=InnoDB COMMENT='新书预约表（按册分配、到书通知）';

-- 2.9 馆藏库存月度快照（流通率分母来源，历史不可由当前库存反推）
CREATE TABLE IF NOT EXISTS inventory_snapshot (
  snap_month       CHAR(7) NOT NULL COMMENT '快照月份 YYYY-MM',
  scope            VARCHAR(20) NOT NULL DEFAULT 'ALL' COMMENT 'ALL=全馆；其余为一级大类代码',
  total_copies     INT NOT NULL DEFAULT 0 COMMENT '馆藏总册数',
  available_copies INT NOT NULL DEFAULT 0 COMMENT '在架可流通册数（ON_SHELF）',
  borrowed_copies  INT NOT NULL DEFAULT 0 COMMENT '借出册数（BORROWED）',
  other_copies     INT NOT NULL DEFAULT 0 COMMENT '其他状态册数（待入库/待上架/保留/待修/丢失/注销）',
  taken_at         DATETIME NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '快照生成时间',
  PRIMARY KEY (snap_month, scope)
) ENGINE=InnoDB COMMENT='馆藏库存月度快照表';

-- =============================================================
-- 三、函数
-- =============================================================
DROP FUNCTION IF EXISTS fn_normalize_isbn;
DROP FUNCTION IF EXISTS fn_isbn13_valid;
DROP FUNCTION IF EXISTS fn_category_top;
DROP FUNCTION IF EXISTS fn_shelf_occupied;
DROP FUNCTION IF EXISTS fn_reader_can_borrow_category;
DELIMITER $$

-- 3.1 规范化 ISBN：去连接符/空格并转大写
CREATE FUNCTION fn_normalize_isbn(p_raw VARCHAR(30))
RETURNS VARCHAR(20) DETERMINISTIC
BEGIN
  IF p_raw IS NULL THEN
    RETURN NULL;
  END IF;
  RETURN REPLACE(REPLACE(REPLACE(REPLACE(UPPER(TRIM(p_raw)), '-', ''), ' ', ''), '　', ''), '—', '');
END$$

-- 3.2 校验 13 位 ISBN 校验位（加权 1/3 求和）
CREATE FUNCTION fn_isbn13_valid(p_isbn VARCHAR(20))
RETURNS TINYINT DETERMINISTIC
BEGIN
  DECLARE i   INT DEFAULT 1;
  DECLARE v_sum INT DEFAULT 0;
  DECLARE v_chk INT DEFAULT 0;
  IF p_isbn IS NULL OR p_isbn NOT REGEXP '^[0-9]{13}$' THEN
    RETURN 0;
  END IF;
  WHILE i <= 12 DO
    SET v_sum = v_sum + CAST(SUBSTRING(p_isbn, i, 1) AS UNSIGNED) * IF(i % 2 = 1, 1, 3);
    SET i = i + 1;
  END WHILE;
  SET v_chk = (10 - (v_sum % 10)) % 10;
  RETURN IF(v_chk = CAST(RIGHT(p_isbn, 1) AS UNSIGNED), 1, 0);
END$$

-- 3.3 取分类的一级大类（沿 parent_code 上溯到根）
CREATE FUNCTION fn_category_top(p_code VARCHAR(20))
RETURNS VARCHAR(20) DETERMINISTIC READS SQL DATA
BEGIN
  DECLARE v_cur    VARCHAR(20) DEFAULT p_code;
  DECLARE v_parent VARCHAR(20) DEFAULT NULL;
  DECLARE v_guard  INT DEFAULT 0;
  WHILE v_cur IS NOT NULL AND v_guard < 20 DO
    SET v_parent = (SELECT parent_code FROM book_category WHERE category_code = v_cur);
    IF v_parent IS NULL THEN
      RETURN v_cur;
    END IF;
    SET v_cur = v_parent;
    SET v_guard = v_guard + 1;
  END WHILE;
  RETURN LEFT(p_code, 1);
END$$

-- 3.4 架位当前实际占位册数（在架 + 预约保留均占位）
CREATE FUNCTION fn_shelf_occupied(p_shelf_id INT)
RETURNS INT DETERMINISTIC READS SQL DATA
BEGIN
  DECLARE v_cnt INT DEFAULT 0;
  SELECT COUNT(*) INTO v_cnt FROM book_copy WHERE shelf_id = p_shelf_id;
  RETURN v_cnt;
END$$

-- 3.5 读者类型是否可借某分类（按大类授权对子类生效）
CREATE FUNCTION fn_reader_can_borrow_category(p_reader_id VARCHAR(20), p_category_code VARCHAR(20))
RETURNS TINYINT DETERMINISTIC READS SQL DATA
BEGIN
  DECLARE v_cnt INT DEFAULT 0;
  WITH RECURSIVE anc AS (
    SELECT category_code, parent_code FROM book_category WHERE category_code = p_category_code
    UNION ALL
    SELECT c.category_code, c.parent_code FROM book_category c JOIN anc ON c.category_code = anc.parent_code
  )
  SELECT COUNT(*) INTO v_cnt
    FROM anc
    JOIN reader r ON r.reader_id = p_reader_id
    JOIN reader_type_category rtc ON rtc.type_id = r.type_id AND rtc.category_code = anc.category_code;
  RETURN IF(v_cnt > 0, 1, 0);
END$$
DELIMITER ;

-- =============================================================
-- 四、视图（子模式：馆藏检索、册档、架位占用、分类库存、变动档案、预约）
-- =============================================================
CREATE OR REPLACE VIEW v_book_copy_detail AS
SELECT cp.copy_id, cp.barcode, cp.isbn, b.title, b.author, b.publisher, b.price,
       b.category_code, c.category_name, c.cls_level,
       cp.status, cp.shelf_id, s.shelf_code, s.rack_no, s.layer_no,
       s.area_id, a.area_code, a.area_name, a.location,
       cp.entry_date, cp.remark, cp.created_at, cp.updated_at
  FROM book_copy cp
  JOIN book_title b ON b.isbn = cp.isbn
  JOIN book_category c ON c.category_code = b.category_code
  LEFT JOIN shelf s ON s.shelf_id = cp.shelf_id
  LEFT JOIN library_area a ON a.area_id = s.area_id;

CREATE OR REPLACE VIEW v_book_catalog AS
SELECT b.isbn, b.title, b.author, b.publisher, b.pub_date, b.category_code, c.category_name,
       c.cls_level, b.price, b.summary,
       COUNT(cp.copy_id) AS total_copies,
       IFNULL(SUM(cp.status = 'ON_SHELF'), 0) AS available_copies,
       IFNULL(SUM(cp.status = 'BORROWED'), 0) AS borrowed_copies,
       IFNULL(SUM(cp.status = 'RESERVED'), 0) AS reserved_copies,
       IFNULL(SUM(cp.status NOT IN ('ON_SHELF', 'BORROWED', 'RESERVED')), 0) AS other_copies,
       (SELECT GROUP_CONCAT(DISTINCT s.shelf_code ORDER BY s.shelf_code SEPARATOR ',')
          FROM book_copy cp2 JOIN shelf s ON s.shelf_id = cp2.shelf_id
         WHERE cp2.isbn = b.isbn AND cp2.status IN ('ON_SHELF', 'RESERVED')) AS shelf_codes
  FROM book_title b
  JOIN book_category c ON c.category_code = b.category_code
  LEFT JOIN book_copy cp ON cp.isbn = b.isbn
 GROUP BY b.isbn, b.title, b.author, b.publisher, b.pub_date, b.category_code,
          c.category_name, c.cls_level, b.price, b.summary;

CREATE OR REPLACE VIEW v_shelf_usage AS
SELECT s.shelf_id, s.shelf_code, s.area_id, a.area_code, a.area_name, a.location, a.is_hot,
       s.rack_no, s.layer_no, s.capacity,
       (SELECT COUNT(*) FROM book_copy cp WHERE cp.shelf_id = s.shelf_id) AS occupied,
       s.capacity - (SELECT COUNT(*) FROM book_copy cp WHERE cp.shelf_id = s.shelf_id) AS remaining
  FROM shelf s
  JOIN library_area a ON a.area_id = s.area_id;

CREATE OR REPLACE VIEW v_category_stock AS
SELECT c.category_code, c.category_name, c.parent_code, c.cls_level, c.description,
       (SELECT COUNT(*) FROM book_title b WHERE b.category_code = c.category_code) AS title_cnt,
       COUNT(cp.copy_id) AS total_copies,
       IFNULL(SUM(cp.status = 'ON_SHELF'), 0) AS on_shelf,
       IFNULL(SUM(cp.status = 'BORROWED'), 0) AS borrowed,
       IFNULL(SUM(cp.status = 'RESERVED'), 0) AS reserved,
       IFNULL(SUM(cp.status NOT IN ('ON_SHELF', 'BORROWED', 'RESERVED')), 0) AS other_copies
  FROM book_category c
  LEFT JOIN book_title b ON b.category_code = c.category_code
  LEFT JOIN book_copy cp ON cp.isbn = b.isbn
 GROUP BY c.category_code, c.category_name, c.parent_code, c.cls_level, c.description;

CREATE OR REPLACE VIEW v_top_category_stock AS
SELECT LEFT(b.category_code, 1) AS top_code,
       tc.category_name AS top_name,
       COUNT(DISTINCT b.isbn) AS title_cnt,
       COUNT(cp.copy_id) AS total_copies,
       IFNULL(SUM(cp.status = 'ON_SHELF'), 0) AS on_shelf,
       IFNULL(SUM(cp.status = 'BORROWED'), 0) AS borrowed,
       IFNULL(SUM(cp.status = 'RESERVED'), 0) AS reserved,
       IFNULL(SUM(cp.status NOT IN ('ON_SHELF', 'BORROWED', 'RESERVED')), 0) AS other_copies
  FROM book_title b
  JOIN book_category tc ON tc.category_code = LEFT(b.category_code, 1)
  LEFT JOIN book_copy cp ON cp.isbn = b.isbn
 GROUP BY LEFT(b.category_code, 1), tc.category_name;

CREATE OR REPLACE VIEW v_copy_movement_log AS
SELECT m.move_id, m.copy_id, cp.barcode, cp.isbn, b.title,
       m.move_type, m.from_shelf_id, sf.shelf_code AS from_shelf_code,
       m.to_shelf_id, st.shelf_code AS to_shelf_code,
       m.move_date, m.operator, u.real_name AS operator_name, m.remark
  FROM shelf_movement m
  JOIN book_copy cp ON cp.copy_id = m.copy_id
  JOIN book_title b ON b.isbn = cp.isbn
  LEFT JOIN shelf sf ON sf.shelf_id = m.from_shelf_id
  LEFT JOIN shelf st ON st.shelf_id = m.to_shelf_id
  LEFT JOIN sys_user u ON u.user_id = m.operator;

CREATE OR REPLACE VIEW v_reservation_detail AS
SELECT rv.reserve_id, rv.reader_id, rd.reader_name, rv.isbn, b.title,
       rv.apply_date, rv.status, rv.copy_id, cp.barcode, cp.shelf_id, s.shelf_code,
       rv.notify_date, rv.due_date, rv.priority, rv.remark
  FROM reservation rv
  JOIN reader rd ON rd.reader_id = rv.reader_id
  JOIN book_title b ON b.isbn = rv.isbn
  LEFT JOIN book_copy cp ON cp.copy_id = rv.copy_id
  LEFT JOIN shelf s ON s.shelf_id = cp.shelf_id;

-- 资格按应还日即时判断。由 SELECT INTO 读取，避免在借阅记录索引上持有共享范围锁。
CREATE OR REPLACE VIEW v_circulation_eligibility AS
SELECT r.reader_id,
       CASE WHEN r.status<>'正常' OR NOT EXISTS (
                   SELECT 1 FROM library_card c WHERE c.reader_id=r.reader_id AND c.status='正常'
                   AND (c.expire_date IS NULL OR c.expire_date>=CURDATE()))
            THEN '借书证无效（未办理、已挂失或已过期）'
            WHEN EXISTS (SELECT 1 FROM fine f WHERE f.reader_id=r.reader_id AND f.status='未缴')
            THEN '存在未缴罚款，请先缴清'
            WHEN EXISTS (SELECT 1 FROM borrow_record b WHERE b.reader_id=r.reader_id
                         AND (b.status='逾期' OR (b.status='借出' AND b.due_date<CURDATE())))
            THEN '存在超期未还图书，请先归还'
       END AS block_reason
  FROM reader r;

-- =============================================================
-- 五、触发器
-- =============================================================
DROP TRIGGER IF EXISTS trg_oplog_no_update;
DROP TRIGGER IF EXISTS trg_oplog_no_delete;
DROP TRIGGER IF EXISTS trg_shelf_before_insert;
DELIMITER $$

-- 5.1 公共操作日志只允许追加，禁止修改（审计留痕）
CREATE TRIGGER trg_oplog_no_update
BEFORE UPDATE ON sys_operation_log
FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '操作日志只允许追加，禁止修改';
END$$

-- 5.2 公共操作日志禁止删除（保留期由备份归档制度保证）
CREATE TRIGGER trg_oplog_no_delete
BEFORE DELETE ON sys_operation_log
FOR EACH ROW
BEGIN
  SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '操作日志只允许追加，禁止删除';
END$$

-- 5.3 架位编码自动生成：区编码-架号-层号；并校验所属分区存在
CREATE TRIGGER trg_shelf_before_insert
BEFORE INSERT ON shelf
FOR EACH ROW
BEGIN
  DECLARE v_area_code VARCHAR(10);
  SET v_area_code = (SELECT area_code FROM library_area WHERE area_id = NEW.area_id);
  IF v_area_code IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '书架所属分区不存在';
  END IF;
  SET NEW.rack_no  = UPPER(TRIM(NEW.rack_no));
  SET NEW.layer_no = UPPER(TRIM(NEW.layer_no));
  IF NEW.shelf_code IS NULL OR TRIM(NEW.shelf_code) = '' THEN
    SET NEW.shelf_code = CONCAT(v_area_code, '-', NEW.rack_no, '-', NEW.layer_no);
  END IF;
END$$
DELIMITER ;

-- =============================================================
-- 六、存储过程
-- =============================================================
DROP PROCEDURE IF EXISTS sp_log_operation;
DROP PROCEDURE IF EXISTS sp_alloc_barcode;
DROP PROCEDURE IF EXISTS sp_category_add;
DROP PROCEDURE IF EXISTS sp_category_update;
DROP PROCEDURE IF EXISTS sp_category_delete;
DROP PROCEDURE IF EXISTS sp_book_save;
DROP PROCEDURE IF EXISTS sp_copy_add;
DROP PROCEDURE IF EXISTS sp_copy_confirm_storage;
DROP PROCEDURE IF EXISTS sp_put_on_shelf;
DROP PROCEDURE IF EXISTS sp_move_copy;
DROP PROCEDURE IF EXISTS sp_take_off_shelf;
DROP PROCEDURE IF EXISTS sp_remove_copy;
DROP PROCEDURE IF EXISTS sp_area_save;
DROP PROCEDURE IF EXISTS sp_shelf_add;
DROP PROCEDURE IF EXISTS sp_shelf_update_capacity;
DROP PROCEDURE IF EXISTS sp_assign_reservations;
DROP PROCEDURE IF EXISTS sp_reserve_add;
DROP PROCEDURE IF EXISTS sp_notify_reservation;
DROP PROCEDURE IF EXISTS sp_take_inventory_snapshot;
DELIMITER $$

-- 6.1 写公共操作日志（脱敏摘要；失败由调用方另行记录）
CREATE PROCEDURE sp_log_operation(
  IN p_user_id     INT,
  IN p_action      VARCHAR(50),
  IN p_object_type VARCHAR(50),
  IN p_object_key  VARCHAR(100),
  IN p_result      VARCHAR(10),
  IN p_detail      VARCHAR(500)
)
BEGIN
  DECLARE v_name VARCHAR(30);
  SET v_name = (SELECT real_name FROM sys_user WHERE user_id = p_user_id);
  INSERT INTO sys_operation_log (user_id, actor_name, action, object_type, object_key, result, detail)
  VALUES (p_user_id, v_name, p_action, p_object_type, p_object_key, IFNULL(p_result, 'SUCCESS'), LEFT(p_detail, 500));
END$$

-- 6.2 分配馆藏号：按年份维护序号，锁行分配，禁止 MAX()+1
--     （不自行提交事务，由调用方事务统一提交/回滚）
CREATE PROCEDURE sp_alloc_barcode(
  IN  p_operator  INT,
  OUT p_barcode   VARCHAR(30)
)
BEGIN
  DECLARE v_year CHAR(4) DEFAULT '';
  DECLARE v_seq  INT DEFAULT 0;
  DECLARE v_max  INT DEFAULT 0;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_seq = v_seq;

  SET v_year = DATE_FORMAT(CURDATE(), '%Y');
  -- 已存在的 CP-年份-编号 中最大序号，用于首次建立年份序列时安全接续
  SELECT COALESCE(MAX(CAST(SUBSTRING(barcode, 9) AS UNSIGNED)), 0) INTO v_max
    FROM book_copy
   WHERE barcode REGEXP CONCAT('^CP-', v_year, '-[0-9]{1,12}$');

  INSERT INTO hold_no_seq (seq_year, last_seq) VALUES (v_year, v_max)
    ON DUPLICATE KEY UPDATE seq_year = seq_year;

  SELECT last_seq INTO v_seq FROM hold_no_seq WHERE seq_year = v_year FOR UPDATE;
  SET v_seq = GREATEST(IFNULL(v_seq, 0), v_max) + 1;
  UPDATE hold_no_seq SET last_seq = v_seq WHERE seq_year = v_year;

  SET p_barcode = CONCAT('CP-', v_year, '-', LPAD(v_seq, 6, '0'));
END$$

-- 6.3 新增中图法分类（父分类不能为自身；层级自动计算）
CREATE PROCEDURE sp_category_add(
  IN  p_code     VARCHAR(20),
  IN  p_name     VARCHAR(60),
  IN  p_parent   VARCHAR(20),
  IN  p_desc     VARCHAR(200),
  IN  p_operator INT,
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE v_code   VARCHAR(20) DEFAULT '';
  DECLARE v_parent VARCHAR(20) DEFAULT NULL;
  DECLARE v_pname  VARCHAR(60) DEFAULT NULL;
  DECLARE v_level  TINYINT DEFAULT 1;
  DECLARE v_err    VARCHAR(128) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET v_code   = UPPER(TRIM(IFNULL(p_code, '')));
  SET v_parent = NULLIF(TRIM(IFNULL(p_parent, '')), '');
  START TRANSACTION;

  IF v_code = '' OR v_code NOT REGEXP '^[A-Z][0-9A-Z.]*$' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '分类号格式不正确：应以大写字母开头，仅含字母、数字和小数点，如 TP311.13';
  END IF;
  IF TRIM(IFNULL(p_name, '')) = '' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '分类名称不能为空';
  END IF;
  IF EXISTS (SELECT 1 FROM book_category WHERE category_code = v_code) THEN
    SET v_err = CONCAT('分类号 ', v_code, ' 已存在，不能重复创建');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;
  IF v_parent IS NOT NULL THEN
    SELECT category_name, cls_level INTO v_pname, v_level
      FROM book_category WHERE category_code = v_parent;
    IF v_pname IS NULL THEN
      SET v_err = CONCAT('上级分类 ', v_parent, ' 不存在');
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
    END IF;
    SET v_level = v_level + 1;
  ELSE
    SET v_level = 1;
  END IF;

  INSERT INTO book_category (category_code, category_name, parent_code, cls_level, description)
  VALUES (v_code, TRIM(p_name), v_parent, v_level, NULLIF(TRIM(IFNULL(p_desc, '')), ''));

  CALL sp_log_operation(p_operator, '编目.新增分类', 'book_category', v_code, 'SUCCESS',
       CONCAT('新增分类 ', v_code, ' ', TRIM(p_name), IFNULL(CONCAT('（上级 ', v_parent, '）'), '')));
  COMMIT;
  SET p_msg = CONCAT('分类 ', v_code, ' ', TRIM(p_name), ' 已创建');
END$$

-- 6.4 修改分类名称/上级/说明（分类号不可改；禁止把分类挂到自身或后代之下）
CREATE PROCEDURE sp_category_update(
  IN  p_code     VARCHAR(20),
  IN  p_name     VARCHAR(60),
  IN  p_parent   VARCHAR(20),
  IN  p_desc     VARCHAR(200),
  IN  p_operator INT,
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE v_code   VARCHAR(20) DEFAULT '';
  DECLARE v_parent VARCHAR(20) DEFAULT NULL;
  DECLARE v_cur    VARCHAR(20) DEFAULT NULL;
  DECLARE v_old    VARCHAR(20) DEFAULT NULL;
  DECLARE v_pname  VARCHAR(60) DEFAULT NULL;
  DECLARE v_err    VARCHAR(128) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET v_code   = UPPER(TRIM(IFNULL(p_code, '')));
  SET v_parent = NULLIF(TRIM(IFNULL(p_parent, '')), '');
  START TRANSACTION;

  SELECT parent_code INTO v_old FROM book_category WHERE category_code = v_code FOR UPDATE;
  IF v_old IS NULL AND NOT EXISTS (SELECT 1 FROM book_category WHERE category_code = v_code) THEN
    SET v_err = CONCAT('分类 ', v_code, ' 不存在');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;
  IF TRIM(IFNULL(p_name, '')) = '' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '分类名称不能为空';
  END IF;

  IF v_parent IS NOT NULL THEN
    IF v_parent = v_code THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '上级分类不能是自身';
    END IF;
    SELECT category_name INTO v_pname FROM book_category WHERE category_code = v_parent;
    IF v_pname IS NULL THEN
      SET v_err = CONCAT('上级分类 ', v_parent, ' 不存在');
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
    END IF;
    -- 沿新上级向上回溯，若遇到本分类说明形成了环（挂到自身后代之下）
    SET v_cur = v_parent;
    WHILE v_cur IS NOT NULL DO
      IF v_cur = v_code THEN
        SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '不能把分类挂到自身的下级分类之下（会形成循环层级）';
      END IF;
      SET v_cur = (SELECT parent_code FROM book_category WHERE category_code = v_cur);
    END WHILE;
  END IF;

  UPDATE book_category
     SET category_name = TRIM(p_name), parent_code = v_parent,
         description = NULLIF(TRIM(IFNULL(p_desc, '')), '')
   WHERE category_code = v_code;

  -- 重算全部层级（分类数量有限，一次递归更新即可）
  UPDATE book_category c
    JOIN (WITH RECURSIVE tree AS (
            SELECT category_code, 1 AS lvl FROM book_category WHERE parent_code IS NULL
            UNION ALL
            SELECT ch.category_code, t.lvl + 1 FROM book_category ch JOIN tree t ON ch.parent_code = t.category_code
          ) SELECT category_code, lvl FROM tree) x ON x.category_code = c.category_code
     SET c.cls_level = x.lvl;

  CALL sp_log_operation(p_operator, '编目.修改分类', 'book_category', v_code, 'SUCCESS',
       CONCAT('修改分类 ', v_code, ' ', TRIM(p_name), '，上级：', IFNULL(v_parent, '无')));
  COMMIT;
  SET p_msg = CONCAT('分类 ', v_code, ' 已更新');
END$$

-- 6.5 删除分类（被下级、书目、借阅规则或借阅历史引用时拒绝）
CREATE PROCEDURE sp_category_delete(
  IN  p_code     VARCHAR(20),
  IN  p_operator INT,
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE v_code  VARCHAR(20) DEFAULT '';
  DECLARE v_cnt   INT DEFAULT 0;
  DECLARE v_name  VARCHAR(60) DEFAULT NULL;
  DECLARE v_err   VARCHAR(128) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET v_code = UPPER(TRIM(IFNULL(p_code, '')));
  START TRANSACTION;

  SELECT category_name INTO v_name FROM book_category WHERE category_code = v_code FOR UPDATE;
  IF v_name IS NULL THEN
    SET v_err = CONCAT('分类 ', v_code, ' 不存在');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;
  IF EXISTS (SELECT 1 FROM book_category WHERE parent_code = v_code) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '该分类下仍有下级分类，请先删除或移走下级分类';
  END IF;
  SELECT COUNT(*) INTO v_cnt FROM book_title WHERE category_code = v_code;
  IF v_cnt > 0 THEN
    SET v_err = CONCAT('该分类下仍有 ', v_cnt, ' 种书目，不能删除');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;
  IF EXISTS (SELECT 1 FROM reader_type_category WHERE category_code = v_code) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '读者类型借阅规则引用了该分类，不能删除';
  END IF;
  IF EXISTS (SELECT 1 FROM borrow_record WHERE category_code = v_code) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借阅历史记录引用了该分类，不能删除';
  END IF;

  DELETE FROM book_category WHERE category_code = v_code;
  CALL sp_log_operation(p_operator, '编目.删除分类', 'book_category', v_code, 'SUCCESS',
       CONCAT('删除分类 ', v_code, ' ', v_name));
  COMMIT;
  SET p_msg = CONCAT('分类 ', v_code, ' 已删除');
END$$

-- 6.6 新增或修改书目（ISBN 规范化与校验位校验、分类存在性、定价非负）
CREATE PROCEDURE sp_book_save(
  IN  p_isbn       VARCHAR(30),
  IN  p_title      VARCHAR(200),
  IN  p_author     VARCHAR(200),
  IN  p_publisher  VARCHAR(100),
  IN  p_pub_date   DATE,
  IN  p_category   VARCHAR(20),
  IN  p_price      DECIMAL(10,2),
  IN  p_summary    VARCHAR(500),
  IN  p_operator   INT,
  OUT p_isbn_out   VARCHAR(20),
  OUT p_mode       VARCHAR(10),
  OUT p_msg        VARCHAR(200)
)
BEGIN
  DECLARE v_isbn  VARCHAR(20) DEFAULT NULL;
  DECLARE v_title VARCHAR(200) DEFAULT '';
  DECLARE v_cat   VARCHAR(20) DEFAULT NULL;
  DECLARE v_cname VARCHAR(60) DEFAULT NULL;
  DECLARE v_err   VARCHAR(128) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    SET p_isbn_out = NULL;
    RESIGNAL;
  END;

  SET v_isbn  = fn_normalize_isbn(p_isbn);
  SET v_title = TRIM(IFNULL(p_title, ''));
  SET v_cat   = NULLIF(TRIM(IFNULL(p_category, '')), '');
  START TRANSACTION;

  IF v_isbn IS NULL OR fn_isbn13_valid(v_isbn) = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = 'ISBN 校验失败：请输入 13 位 ISBN（可含连接符，校验位须正确）';
  END IF;
  IF v_title = '' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '题名不能为空';
  END IF;
  SELECT category_name INTO v_cname FROM book_category WHERE category_code = v_cat;
  IF v_cname IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '分类号不存在，请先维护中图法分类';
  END IF;
  IF p_price IS NULL OR p_price < 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '定价不能为空或负数';
  END IF;

  SET p_isbn_out = v_isbn;
  IF EXISTS (SELECT 1 FROM book_title WHERE isbn = v_isbn FOR UPDATE) THEN
    UPDATE book_title
       SET title = v_title, author = NULLIF(TRIM(IFNULL(p_author, '')), ''),
           publisher = NULLIF(TRIM(IFNULL(p_publisher, '')), ''), pub_date = p_pub_date,
           category_code = v_cat, price = p_price, summary = NULLIF(TRIM(IFNULL(p_summary, '')), '')
     WHERE isbn = v_isbn;
    SET p_mode = 'UPDATE';
    CALL sp_log_operation(p_operator, '编目.修改书目', 'book_title', v_isbn, 'SUCCESS',
         CONCAT('修改书目《', v_title, '》分类 ', v_cat, ' ', v_cname));
    SET p_msg = CONCAT('书目《', v_title, '》已更新');
  ELSE
    INSERT INTO book_title (isbn, title, author, publisher, pub_date, category_code, price, summary)
    VALUES (v_isbn, v_title, NULLIF(TRIM(IFNULL(p_author, '')), ''),
            NULLIF(TRIM(IFNULL(p_publisher, '')), ''), p_pub_date, v_cat, p_price,
            NULLIF(TRIM(IFNULL(p_summary, '')), ''));
    SET p_mode = 'INSERT';
    CALL sp_log_operation(p_operator, '编目.新增书目', 'book_title', v_isbn, 'SUCCESS',
         CONCAT('新增书目《', v_title, '》分类 ', v_cat, ' ', v_cname, ' 定价 ', p_price, ' 元'));
    SET p_msg = CONCAT('书目《', v_title, '》已登记');
  END IF;
  COMMIT;
END$$

-- 6.7 编目登记馆藏单册：批量新增 N 册（同一书目），自动分配馆藏号，状态待入库
CREATE PROCEDURE sp_copy_add(
  IN  p_isbn     VARCHAR(20),
  IN  p_count    INT,
  IN  p_remark   VARCHAR(200),
  IN  p_operator INT,
  OUT p_barcodes VARCHAR(500),
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE v_title VARCHAR(200) DEFAULT NULL;
  DECLARE v_code  VARCHAR(30) DEFAULT NULL;
  DECLARE v_codes VARCHAR(500) DEFAULT NULL;
  DECLARE i INT DEFAULT 1;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    SET p_barcodes = NULL;
    RESIGNAL;
  END;

  START TRANSACTION;
  SELECT title INTO v_title FROM book_title WHERE isbn = p_isbn FOR UPDATE;
  IF v_title IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '书目不存在，不能登记馆藏';
  END IF;
  IF p_count IS NULL OR p_count < 1 OR p_count > 20 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '单次登记册数须在 1~20 之间';
  END IF;

  WHILE i <= p_count DO
    CALL sp_alloc_barcode(p_operator, v_code);
    INSERT INTO book_copy (barcode, isbn, status, shelf_id, entry_date, remark)
    VALUES (v_code, p_isbn, 'PENDING_STORAGE', NULL, CURDATE(), NULLIF(TRIM(IFNULL(p_remark, '')), ''));
    SET v_codes = CONCAT(IFNULL(v_codes, ''), IF(i > 1, ',', ''), v_code);
    SET i = i + 1;
  END WHILE;

  CALL sp_log_operation(p_operator, '编目.登记馆藏', 'book_title', p_isbn, 'SUCCESS',
       CONCAT('《', v_title, '》登记馆藏 ', p_count, ' 册：', v_codes));
  COMMIT;
  SET p_barcodes = v_codes;
  SET p_msg = CONCAT('《', v_title, '》已登记 ', p_count, ' 册，馆藏号：', v_codes);
END$$

-- 6.8 确认入库：PENDING_STORAGE → PENDING_SHELF
CREATE PROCEDURE sp_copy_confirm_storage(
  IN  p_barcode  VARCHAR(30),
  IN  p_operator INT,
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE v_bc      VARCHAR(30) DEFAULT '';
  DECLARE v_copy_id BIGINT      DEFAULT NULL;
  DECLARE v_status  VARCHAR(20) DEFAULT NULL;
  DECLARE v_err     VARCHAR(128) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET v_bc = TRIM(IFNULL(p_barcode, ''));
  START TRANSACTION;
  SELECT copy_id, status INTO v_copy_id, v_status FROM book_copy WHERE barcode = v_bc FOR UPDATE;
  IF v_copy_id IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '馆藏单册不存在';
  END IF;
  IF v_status <> 'PENDING_STORAGE' THEN
    SET v_err = CONCAT('仅待入库（PENDING_STORAGE）的单册可确认入库，', v_bc, ' 当前状态为 ', v_status);
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  UPDATE book_copy SET status = 'PENDING_SHELF', shelf_id = NULL WHERE copy_id = v_copy_id;
  CALL sp_log_operation(p_operator, '编目.确认入库', 'book_copy', v_bc, 'SUCCESS',
       CONCAT('单册 ', v_bc, ' 验收确认，状态 PENDING_STORAGE → PENDING_SHELF'));
  COMMIT;
  SET p_msg = CONCAT('单册 ', v_bc, ' 已确认入库，转为待上架');
END$$

-- 6.9 上架：PENDING_SHELF → ON_SHELF（锁定目标架位并校验容量）
CREATE PROCEDURE sp_put_on_shelf(
  IN  p_barcode    VARCHAR(30),
  IN  p_shelf_code VARCHAR(20),
  IN  p_operator   INT,
  OUT p_msg        VARCHAR(200)
)
BEGIN
  DECLARE v_bc       VARCHAR(30) DEFAULT '';
  DECLARE v_sc       VARCHAR(20) DEFAULT '';
  DECLARE v_copy_id  BIGINT      DEFAULT NULL;
  DECLARE v_status   VARCHAR(20) DEFAULT NULL;
  DECLARE v_shelf_id INT         DEFAULT NULL;
  DECLARE v_cap      INT         DEFAULT 0;
  DECLARE v_isbn     VARCHAR(20);
  DECLARE v_count    INT DEFAULT 0;
  DECLARE v_occ      INT         DEFAULT 0;
  DECLARE v_err      VARCHAR(128) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET v_bc = TRIM(IFNULL(p_barcode, ''));
  SET v_sc = UPPER(TRIM(IFNULL(p_shelf_code, '')));
  START TRANSACTION;

  SELECT copy_id, status, isbn INTO v_copy_id, v_status, v_isbn FROM book_copy WHERE barcode = v_bc FOR UPDATE;
  IF v_copy_id IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '馆藏单册不存在';
  END IF;
  IF v_status = 'PENDING_STORAGE' THEN
    SET v_err = CONCAT('单册 ', v_bc, ' 尚未确认入库，请先执行“确认入库”再上架');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;
  IF v_status <> 'PENDING_SHELF' THEN
    SET v_err = CONCAT('仅待上架（PENDING_SHELF）的单册可上架，', v_bc, ' 当前状态为 ', v_status);
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  SELECT shelf_id, capacity INTO v_shelf_id, v_cap FROM shelf WHERE shelf_code = v_sc FOR UPDATE;
  IF v_shelf_id IS NULL THEN
    SET v_err = CONCAT('架位 ', v_sc, ' 不存在');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;
  SET v_occ = fn_shelf_occupied(v_shelf_id);
  IF v_occ >= v_cap THEN
    SET v_err = CONCAT('架位 ', v_sc, ' 已满（容量 ', v_cap, ' 册，已占用 ', v_occ, ' 册），请先移架或扩容');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  UPDATE book_copy SET status = 'ON_SHELF', shelf_id = v_shelf_id WHERE copy_id = v_copy_id;
  INSERT INTO shelf_movement (copy_id, move_type, from_shelf_id, to_shelf_id, operator, remark)
  VALUES (v_copy_id, 'PUT_ON', NULL, v_shelf_id, p_operator, '上架入库');

  CALL sp_log_operation(p_operator, '编目.馆藏上架', 'book_copy', v_bc, 'SUCCESS',
       CONCAT('单册 ', v_bc, ' 上架至 ', v_sc, '（占用 ', v_occ + 1, '/', v_cap, '）'));
  CALL sp_assign_reservations(v_isbn, v_copy_id, p_operator, v_count);
  COMMIT;
  SET p_msg = CONCAT('单册 ', v_bc, ' 已上架至 ', v_sc, IF(v_count>0, '，已为排队读者保留', ''));
END$$

-- 6.10 移架：ON_SHELF → 新架位（校验目标容量；原架位释放）
CREATE PROCEDURE sp_move_copy(
  IN  p_barcode    VARCHAR(30),
  IN  p_shelf_code VARCHAR(20),
  IN  p_operator   INT,
  OUT p_msg        VARCHAR(200)
)
BEGIN
  DECLARE v_bc        VARCHAR(30) DEFAULT '';
  DECLARE v_sc        VARCHAR(20) DEFAULT '';
  DECLARE v_copy_id   BIGINT      DEFAULT NULL;
  DECLARE v_status    VARCHAR(20) DEFAULT NULL;
  DECLARE v_old_shelf INT         DEFAULT NULL;
  DECLARE v_old_code  VARCHAR(20) DEFAULT NULL;
  DECLARE v_new_shelf INT         DEFAULT NULL;
  DECLARE v_cap       INT         DEFAULT 0;
  DECLARE v_occ       INT         DEFAULT 0;
  DECLARE v_err       VARCHAR(128) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET v_bc = TRIM(IFNULL(p_barcode, ''));
  SET v_sc = UPPER(TRIM(IFNULL(p_shelf_code, '')));
  START TRANSACTION;

  SELECT copy_id, status, shelf_id INTO v_copy_id, v_status, v_old_shelf
    FROM book_copy WHERE barcode = v_bc FOR UPDATE;
  IF v_copy_id IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '馆藏单册不存在';
  END IF;
  IF v_status <> 'ON_SHELF' THEN
    SET v_err = CONCAT('仅在架（ON_SHELF）的单册可移架，', v_bc, ' 当前状态为 ', v_status,
                       IF(v_status = 'RESERVED', '（预约保留中，需先取消保留）', ''));
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  SELECT shelf_id, capacity INTO v_new_shelf, v_cap FROM shelf WHERE shelf_code = v_sc FOR UPDATE;
  IF v_new_shelf IS NULL THEN
    SET v_err = CONCAT('目标架位 ', v_sc, ' 不存在');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;
  IF v_new_shelf = v_old_shelf THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '目标架位与原架位相同，无需移架';
  END IF;
  SET v_occ = fn_shelf_occupied(v_new_shelf);
  IF v_occ >= v_cap THEN
    SET v_err = CONCAT('目标架位 ', v_sc, ' 已满（容量 ', v_cap, ' 册，已占用 ', v_occ, ' 册）');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  SET v_old_code = (SELECT shelf_code FROM shelf WHERE shelf_id = v_old_shelf);
  UPDATE book_copy SET shelf_id = v_new_shelf WHERE copy_id = v_copy_id;
  INSERT INTO shelf_movement (copy_id, move_type, from_shelf_id, to_shelf_id, operator, remark)
  VALUES (v_copy_id, 'MOVE', v_old_shelf, v_new_shelf, p_operator,
          CONCAT('移架：', IFNULL(v_old_code, '-'), ' → ', v_sc));

  CALL sp_log_operation(p_operator, '编目.馆藏移架', 'book_copy', v_bc, 'SUCCESS',
       CONCAT('单册 ', v_bc, ' 移架：', IFNULL(v_old_code, '-'), ' → ', v_sc));
  COMMIT;
  SET p_msg = CONCAT('单册 ', v_bc, ' 已移架至 ', v_sc);
END$$

-- 6.11 下架：ON_SHELF → PENDING_SHELF（清除实际架位）
CREATE PROCEDURE sp_take_off_shelf(
  IN  p_barcode  VARCHAR(30),
  IN  p_remark   VARCHAR(200),
  IN  p_operator INT,
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE v_bc        VARCHAR(30) DEFAULT '';
  DECLARE v_copy_id   BIGINT      DEFAULT NULL;
  DECLARE v_status    VARCHAR(20) DEFAULT NULL;
  DECLARE v_old_shelf INT         DEFAULT NULL;
  DECLARE v_old_code  VARCHAR(20) DEFAULT NULL;
  DECLARE v_err       VARCHAR(128) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET v_bc = TRIM(IFNULL(p_barcode, ''));
  START TRANSACTION;
  SELECT copy_id, status, shelf_id INTO v_copy_id, v_status, v_old_shelf
    FROM book_copy WHERE barcode = v_bc FOR UPDATE;
  IF v_copy_id IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '馆藏单册不存在';
  END IF;
  IF v_status <> 'ON_SHELF' THEN
    SET v_err = CONCAT('仅在架（ON_SHELF）的单册可下架，', v_bc, ' 当前状态为 ', v_status);
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  SET v_old_code = (SELECT shelf_code FROM shelf WHERE shelf_id = v_old_shelf);
  UPDATE book_copy SET status = 'PENDING_SHELF', shelf_id = NULL WHERE copy_id = v_copy_id;
  INSERT INTO shelf_movement (copy_id, move_type, from_shelf_id, to_shelf_id, operator, remark)
  VALUES (v_copy_id, 'TAKE_OFF', v_old_shelf, NULL, p_operator,
          NULLIF(TRIM(IFNULL(p_remark, '')), ''));

  CALL sp_log_operation(p_operator, '编目.馆藏下架', 'book_copy', v_bc, 'SUCCESS',
       CONCAT('单册 ', v_bc, ' 自 ', IFNULL(v_old_code, '-'), ' 下架，转为待上架'));
  COMMIT;
  SET p_msg = CONCAT('单册 ', v_bc, ' 已下架（原架位 ', IFNULL(v_old_code, '-'), '），转为待上架');
END$$

-- 6.12 注销馆藏：→ REMOVED（在借/预约保留/已注销的不可注销）
CREATE PROCEDURE sp_remove_copy(
  IN  p_barcode  VARCHAR(30),
  IN  p_reason   VARCHAR(200),
  IN  p_operator INT,
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE v_bc        VARCHAR(30) DEFAULT '';
  DECLARE v_copy_id   BIGINT      DEFAULT NULL;
  DECLARE v_status    VARCHAR(20) DEFAULT NULL;
  DECLARE v_old_shelf INT         DEFAULT NULL;
  DECLARE v_err       VARCHAR(128) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET v_bc = TRIM(IFNULL(p_barcode, ''));
  START TRANSACTION;
  SELECT copy_id, status, shelf_id INTO v_copy_id, v_status, v_old_shelf
    FROM book_copy WHERE barcode = v_bc FOR UPDATE;
  IF v_copy_id IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '馆藏单册不存在';
  END IF;
  IF v_status = 'REMOVED' THEN
    SET v_err = CONCAT('单册 ', v_bc, ' 已注销，无需重复操作');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;
  IF v_status IN ('BORROWED', 'RESERVED') THEN
    SET v_err = CONCAT('单册 ', v_bc, ' 当前为 ', v_status, '，须先归还或取消预约保留后才能注销');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  UPDATE book_copy SET status = 'REMOVED', shelf_id = NULL WHERE copy_id = v_copy_id;
  INSERT INTO shelf_movement (copy_id, move_type, from_shelf_id, to_shelf_id, operator, remark)
  VALUES (v_copy_id, 'REMOVE', v_old_shelf, NULL, p_operator,
          CONCAT('注销：', IFNULL(NULLIF(TRIM(IFNULL(p_reason, '')), ''), '未填写原因')));

  CALL sp_log_operation(p_operator, '编目.馆藏注销', 'book_copy', v_bc, 'SUCCESS',
       CONCAT('单册 ', v_bc, ' 注销（原状态 ', v_status, '）：',
              IFNULL(NULLIF(TRIM(IFNULL(p_reason, '')), ''), '未填写原因')));
  COMMIT;
  SET p_msg = CONCAT('单册 ', v_bc, ' 已注销');
END$$

-- 6.13 新增或修改分区（p_area_id = 0 新增，> 0 修改）
CREATE PROCEDURE sp_area_save(
  IN  p_area_id   INT,
  IN  p_area_code VARCHAR(10),
  IN  p_area_name VARCHAR(50),
  IN  p_location  VARCHAR(100),
  IN  p_is_hot    TINYINT,
  IN  p_operator  INT,
  OUT p_msg       VARCHAR(200)
)
BEGIN
  DECLARE v_code  VARCHAR(10) DEFAULT '';
  DECLARE v_name  VARCHAR(50) DEFAULT '';
  DECLARE v_hot   TINYINT DEFAULT 0;
  DECLARE v_id    INT DEFAULT NULL;
  DECLARE v_err   VARCHAR(128) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET v_code = UPPER(TRIM(IFNULL(p_area_code, '')));
  SET v_name = TRIM(IFNULL(p_area_name, ''));
  SET v_hot  = IF(IFNULL(p_is_hot, 0) = 1, 1, 0);
  START TRANSACTION;

  IF v_name = '' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '分区名称不能为空';
  END IF;
  IF IFNULL(p_area_id, 0) = 0 THEN
    IF v_code = '' OR v_code NOT REGEXP '^[A-Z0-9]{1,10}$' THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '分区编码须为 1~10 位大写字母或数字，如 A、D2';
    END IF;
    IF EXISTS (SELECT 1 FROM library_area WHERE area_code = v_code) THEN
      SET v_err = CONCAT('分区编码 ', v_code, ' 已存在');
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
    END IF;
    INSERT INTO library_area (area_code, area_name, location, is_hot)
    VALUES (v_code, v_name, NULLIF(TRIM(IFNULL(p_location, '')), ''), v_hot);
    SET v_id = LAST_INSERT_ID();
    CALL sp_log_operation(p_operator, '编目.新增分区', 'library_area', v_code, 'SUCCESS',
         CONCAT('新增分区 ', v_code, ' ', v_name, IF(v_hot = 1, '（热门区）', '')));
    COMMIT;
    SET p_msg = CONCAT('分区 ', v_code, ' ', v_name, ' 已创建');
  ELSE
    SELECT area_code INTO v_code FROM library_area WHERE area_id = p_area_id FOR UPDATE;
    IF v_code IS NULL THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '分区不存在';
    END IF;
    UPDATE library_area
       SET area_name = v_name, location = NULLIF(TRIM(IFNULL(p_location, '')), ''), is_hot = v_hot
     WHERE area_id = p_area_id;
    CALL sp_log_operation(p_operator, '编目.修改分区', 'library_area', v_code, 'SUCCESS',
         CONCAT('修改分区 ', v_code, ' ', v_name, IF(v_hot = 1, '（热门区）', '')));
    COMMIT;
    SET p_msg = CONCAT('分区 ', v_code, ' 已更新');
  END IF;
END$$

-- 6.14 新增架位（区-架-层唯一；编码由触发器生成）
CREATE PROCEDURE sp_shelf_add(
  IN  p_area_code VARCHAR(10),
  IN  p_rack_no   VARCHAR(10),
  IN  p_layer_no  VARCHAR(10),
  IN  p_capacity  INT,
  IN  p_operator  INT,
  OUT p_msg       VARCHAR(200)
)
BEGIN
  DECLARE v_ac      VARCHAR(10) DEFAULT '';
  DECLARE v_rack    VARCHAR(10) DEFAULT '';
  DECLARE v_layer   VARCHAR(10) DEFAULT '';
  DECLARE v_area_id INT DEFAULT NULL;
  DECLARE v_shelf   INT DEFAULT NULL;
  DECLARE v_sc      VARCHAR(20) DEFAULT '';
  DECLARE v_err     VARCHAR(128) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET v_ac    = UPPER(TRIM(IFNULL(p_area_code, '')));
  SET v_rack  = UPPER(TRIM(IFNULL(p_rack_no, '')));
  SET v_layer = UPPER(TRIM(IFNULL(p_layer_no, '')));
  START TRANSACTION;

  SELECT area_id INTO v_area_id FROM library_area WHERE area_code = v_ac FOR UPDATE;
  IF v_area_id IS NULL THEN
    SET v_err = CONCAT('分区 ', v_ac, ' 不存在');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;
  IF v_rack = '' OR v_layer = '' OR v_rack NOT REGEXP '^[0-9A-Z]{1,10}$' OR v_layer NOT REGEXP '^[0-9A-Z]{1,10}$' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '架号、层号须为 1~10 位字母或数字（如 01、2、A1）';
  END IF;
  IF p_capacity IS NULL OR p_capacity < 1 OR p_capacity > 1000 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '架位容量须在 1~1000 册之间';
  END IF;
  IF EXISTS (SELECT 1 FROM shelf WHERE area_id = v_area_id AND rack_no = v_rack AND layer_no = v_layer) THEN
    SET v_err = CONCAT('架位 ', v_ac, '-', v_rack, '-', v_layer, ' 已存在');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  INSERT INTO shelf (area_id, rack_no, layer_no, capacity) VALUES (v_area_id, v_rack, v_layer, p_capacity);
  SET v_shelf = LAST_INSERT_ID();
  SET v_sc = (SELECT shelf_code FROM shelf WHERE shelf_id = v_shelf);

  CALL sp_log_operation(p_operator, '编目.新增架位', 'shelf', v_sc, 'SUCCESS',
       CONCAT('新增架位 ', v_sc, '，容量 ', p_capacity, ' 册'));
  COMMIT;
  SET p_msg = CONCAT('架位 ', v_sc, ' 已创建（容量 ', p_capacity, ' 册）');
END$$

-- 6.15 调整架位容量（不得小于当前占位册数）
CREATE PROCEDURE sp_shelf_update_capacity(
  IN  p_shelf_id INT,
  IN  p_capacity INT,
  IN  p_operator INT,
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE v_sc   VARCHAR(20) DEFAULT NULL;
  DECLARE v_occ  INT DEFAULT 0;
  DECLARE v_err  VARCHAR(128) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  START TRANSACTION;
  SELECT shelf_code INTO v_sc FROM shelf WHERE shelf_id = p_shelf_id FOR UPDATE;
  IF v_sc IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '架位不存在';
  END IF;
  IF p_capacity IS NULL OR p_capacity < 1 OR p_capacity > 1000 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '架位容量须在 1~1000 册之间';
  END IF;
  SET v_occ = fn_shelf_occupied(p_shelf_id);
  IF p_capacity < v_occ THEN
    SET v_err = CONCAT('容量不能小于当前占位册数（', v_occ, ' 册）');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  UPDATE shelf SET capacity = p_capacity WHERE shelf_id = p_shelf_id;
  CALL sp_log_operation(p_operator, '编目.调整架位容量', 'shelf', v_sc, 'SUCCESS',
       CONCAT('架位 ', v_sc, ' 容量调整为 ', p_capacity, ' 册（已占用 ', v_occ, ' 册）'));
  COMMIT;
  SET p_msg = CONCAT('架位 ', v_sc, ' 容量已调整为 ', p_capacity, ' 册');
END$$

-- 6.16 登记新书预约（同一读者同一书目仅一条有效预约；受 max_reserve 限制）
CREATE PROCEDURE sp_reserve_add(
  IN  p_reader_id VARCHAR(20),
  IN  p_isbn      VARCHAR(20),
  IN  p_operator  INT,
  OUT p_msg       VARCHAR(200)
)
BEGIN
  DECLARE v_title  VARCHAR(200) DEFAULT NULL;
  DECLARE v_max    INT DEFAULT 0;
  DECLARE v_active INT DEFAULT 0;
  DECLARE v_prio   INT DEFAULT 0;
  DECLARE v_key    VARCHAR(100) DEFAULT '';
  DECLARE v_err    VARCHAR(128) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  START TRANSACTION;
  SELECT rt.max_reserve INTO v_max FROM reader r JOIN reader_type rt ON rt.type_id=r.type_id
   WHERE r.reader_id=p_reader_id FOR UPDATE OF r;
  IF v_max IS NULL OR v_max=0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '读者不存在或该类型不允许预约';
  END IF;
  SELECT block_reason INTO v_err FROM v_circulation_eligibility WHERE reader_id=p_reader_id;
  IF v_err IS NOT NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;
  SELECT title INTO v_title FROM book_title WHERE isbn = p_isbn FOR UPDATE;
  IF v_title IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '书目不存在，不能预约';
  END IF;
  IF EXISTS (SELECT 1 FROM reservation WHERE reader_id = p_reader_id AND isbn = p_isbn AND active_flag = 1) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '该读者已预约此书目且尚未办结，不能重复预约';
  END IF;
  SELECT COUNT(*) INTO v_active FROM reservation WHERE reader_id = p_reader_id AND active_flag = 1;
  IF v_active >= IFNULL(v_max, 0) THEN
    SET v_err = CONCAT('该读者已达最大预约册数（', IFNULL(v_max, 0), ' 册）');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;
  SELECT IFNULL(MAX(priority), 0) + 1 INTO v_prio FROM reservation WHERE isbn = p_isbn AND status='WAITING';

  INSERT INTO reservation (reader_id, isbn, apply_date, status, priority, remark)
  VALUES (p_reader_id, p_isbn, CURDATE(), 'WAITING', v_prio, LEFT(CONCAT('预约《', v_title, '》'), 200));
  SET v_key = CONCAT(p_reader_id, '-', p_isbn);
  CALL sp_log_operation(p_operator, '编目.新增预约', 'reservation', v_key, 'SUCCESS',
       CONCAT('读者 ', p_reader_id, ' 预约《', v_title, '》，排队第 ', v_prio, ' 位'));
  COMMIT;
  SET p_msg = CONCAT('已登记预约《', LEFT(v_title, 165), '》，排队第 ', v_prio, ' 位');
END$$

-- 6.17 上架、释放和手动通知共用分配逻辑。调用方持有事务，指定单册时只分配这一册。
CREATE PROCEDURE sp_assign_reservations(
  IN p_isbn VARCHAR(20), IN p_copy_id BIGINT, IN p_operator INT, OUT p_cnt INT
)
BEGIN
  DECLARE v_rv     INT DEFAULT NULL;
  DECLARE v_reader VARCHAR(20) DEFAULT NULL;
  DECLARE v_rname  VARCHAR(30) DEFAULT NULL;
  DECLARE v_keep   INT DEFAULT 3;
  DECLARE v_copy   BIGINT DEFAULT NULL;
  DECLARE v_bc     VARCHAR(30) DEFAULT NULL;
  DECLARE v_due    DATE DEFAULT NULL;
  SET p_cnt = 0;
  notify_loop: LOOP
    SET v_rv = NULL; SET v_reader = NULL; SET v_copy = NULL; SET v_bc = NULL;
    -- 当前不合格的读者保留排队记录，但不占用单册
    SELECT rv.reserve_id, rv.reader_id INTO v_rv, v_reader
      FROM reservation rv
      JOIN v_circulation_eligibility e ON e.reader_id=rv.reader_id AND e.block_reason IS NULL
     WHERE rv.isbn = p_isbn AND rv.status = 'WAITING'
     ORDER BY rv.priority, rv.reserve_id
     LIMIT 1 FOR UPDATE;
    IF v_rv IS NULL THEN
      LEAVE notify_loop;
    END IF;

    SELECT cp.copy_id, cp.barcode INTO v_copy, v_bc
      FROM book_copy cp
     WHERE cp.isbn = p_isbn AND cp.status = 'ON_SHELF' AND (p_copy_id IS NULL OR cp.copy_id=p_copy_id)
     ORDER BY cp.copy_id
     LIMIT 1 FOR UPDATE;
    IF v_copy IS NULL THEN
      LEAVE notify_loop;
    END IF;

    SELECT rt.reserve_keep_days INTO v_keep
      FROM reservation rv
      JOIN reader r ON r.reader_id = rv.reader_id
      JOIN reader_type rt ON rt.type_id = r.type_id
     WHERE rv.reserve_id = v_rv;
    SET v_keep = IF(IFNULL(v_keep, 0) <= 0, 3, v_keep);
    SET v_due = DATE_ADD(CURDATE(), INTERVAL v_keep DAY);

    UPDATE book_copy SET status = 'RESERVED' WHERE copy_id = v_copy;
    UPDATE reservation
       SET status = 'NOTIFIED', copy_id = v_copy, notify_date = CURDATE(), due_date = v_due
     WHERE reserve_id = v_rv;

    SELECT reader_name INTO v_rname FROM reader WHERE reader_id = v_reader;
    CALL sp_log_operation(p_operator, '编目.预约到书通知', 'book_copy', v_bc, 'SUCCESS',
         CONCAT('预约单 ', v_rv, '：为读者 ', v_reader, ' ', v_rname, ' 分配单册 ', v_bc, '，保留至 ', v_due));
    SET p_cnt = p_cnt + 1;
    IF p_copy_id IS NOT NULL THEN LEAVE notify_loop; END IF;
  END LOOP;
END$$

CREATE PROCEDURE sp_notify_reservation(
  IN p_isbn VARCHAR(20), IN p_operator INT, OUT p_cnt INT, OUT p_msg VARCHAR(200)
)
BEGIN
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;
  START TRANSACTION;
  IF NOT EXISTS (SELECT 1 FROM book_title WHERE isbn=p_isbn) THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '书目不存在，无法分配预约';
  END IF;
  CALL sp_assign_reservations(p_isbn, NULL, p_operator, p_cnt);
  IF p_cnt = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '没有可通知的预约，或该书目暂无在架可分配的单册';
  END IF;
  COMMIT;
  SET p_msg = CONCAT('已为 ', p_cnt, ' 位预约读者分配单册并发出发书通知');
END$$

-- 6.18 生成指定月份的库存快照（全馆 + 各一级大类），供馆藏统计与流通率使用
CREATE PROCEDURE sp_take_inventory_snapshot(
  IN  p_month    CHAR(7),
  IN  p_operator INT,
  OUT p_msg      VARCHAR(200)
)
BEGIN
  DECLARE v_total INT DEFAULT 0;
  DECLARE v_avail INT DEFAULT 0;
  DECLARE v_err   VARCHAR(128) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  IF p_month IS NULL OR p_month NOT REGEXP '^[0-9]{4}-(0[1-9]|1[0-2])$' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '快照月份格式应为 YYYY-MM';
  END IF;
  START TRANSACTION;
  DELETE FROM inventory_snapshot WHERE snap_month = p_month;

  INSERT INTO inventory_snapshot (snap_month, scope, total_copies, available_copies, borrowed_copies, other_copies)
  SELECT p_month, 'ALL', COUNT(*),
         IFNULL(SUM(status = 'ON_SHELF'), 0), IFNULL(SUM(status = 'BORROWED'), 0),
         IFNULL(SUM(status NOT IN ('ON_SHELF', 'BORROWED')), 0)
    FROM book_copy;

  INSERT INTO inventory_snapshot (snap_month, scope, total_copies, available_copies, borrowed_copies, other_copies)
  SELECT p_month, LEFT(t.category_code, 1), COUNT(*),
         IFNULL(SUM(cp.status = 'ON_SHELF'), 0), IFNULL(SUM(cp.status = 'BORROWED'), 0),
         IFNULL(SUM(cp.status NOT IN ('ON_SHELF', 'BORROWED')), 0)
    FROM book_copy cp JOIN book_title t ON t.isbn = cp.isbn
   GROUP BY LEFT(t.category_code, 1);

  SELECT total_copies, available_copies INTO v_total, v_avail
    FROM inventory_snapshot WHERE snap_month = p_month AND scope = 'ALL';
  CALL sp_log_operation(p_operator, '报表.库存快照', 'inventory_snapshot', p_month, 'SUCCESS',
       CONCAT(p_month, ' 库存快照：馆藏 ', v_total, ' 册，在架可流通 ', v_avail, ' 册'));
  COMMIT;
  SET p_msg = CONCAT(p_month, ' 库存快照已生成：馆藏 ', v_total, ' 册，在架可流通 ', v_avail, ' 册');
END$$
DELIMITER ;

-- =============================================================
-- 七、演示数据（INSERT IGNORE / ON DUPLICATE KEY UPDATE，可重复执行）
-- =============================================================

-- 7.1 中图法细分分类（二级及以下；22 个一级大类已在 02_seed.sql）
INSERT IGNORE INTO book_category (category_code, category_name, parent_code, cls_level, description) VALUES
('TP','自动化技术、计算机技术','T',2,'计算机技术、自动化技术总论'),
('TP3','计算技术、计算机技术','TP',3,'计算机科学与技术基础'),
('TP31','计算机软件','TP3',4,'软件理论、程序设计、数据库、操作系统'),
('TP311','程序设计、软件工程','TP31',5,'程序设计方法与软件工程'),
('TP311.13','数据库','TP311',6,'数据库理论、数据库系统与技术'),
('TP312','程序语言、算法语言','TP31',5,'各类程序设计语言'),
('TP316','操作系统','TP31',5,'操作系统原理与实现'),
('TP393','计算机网络','TP31',5,'网络体系结构、协议与应用'),
('TP301','计算机理论','TP3',4,'计算机科学理论基础'),
('TP301.6','算法理论','TP301',5,'算法设计与分析'),
('TP18','人工智能理论','TP',3,'人工智能、机器学习与神经网络'),
('TP181','自动推理、机器学习','TP18',4,'机器学习方法与应用'),
('TP183','人工神经网络与计算','TP18',4,'神经网络、深度学习'),
('I2','中国文学','I',2,'中国各体文学'),
('I24','小说','I2',3,'中国小说'),
('I247','当代作品（1949年~）','I24',4,'建国后创作的小说'),
('I247.5','新体长篇、中篇小说','I247',5,'当代长篇小说、中篇小说'),
('I26','散文','I2',3,'中国散文'),
('I5','欧洲文学','I',2,'欧洲各国文学'),
('I561','英国文学','I5',3,'英国文学'),
('I7','美洲文学','I',2,'美洲各国文学'),
('I775','哥伦比亚文学','I7',3,'哥伦比亚文学'),
('H3','常用外国语','H',2,'英语、日语、俄语等常用外语'),
('H31','英语','H3',3,'英语学习、教材与读物'),
('O1','数学','O',2,'数学总论'),
('O13','高等数学','O1',3,'高等数学、微积分'),
('O15','代数、数论、组合理论','O1',3,'高等代数、线性代数'),
('O17','数学分析','O1',3,'数学分析、实变函数'),
('O21','概率论、数理统计','O1',3,'概率论与数理统计');

-- 7.2 馆藏分区
INSERT IGNORE INTO library_area (area_code, area_name, location, is_hot) VALUES
('A','社会科学阅览室','一楼东侧',0),
('B','自然科学阅览室','二楼东侧',0),
('C','文学艺术阅览室','三楼西侧',0),
('D','工业技术书库','四楼',1);

-- 7.3 书架（区-架-层；shelf_code 由触发器 trg_shelf_before_insert 生成）
INSERT IGNORE INTO shelf (area_id, rack_no, layer_no, capacity)
SELECT a.area_id, v.rack_no, v.layer_no, v.capacity
  FROM library_area a
  JOIN (SELECT 'A' AS area_code, '01' AS rack_no, '1' AS layer_no, 120 AS capacity
        UNION ALL SELECT 'A','01','2',120
        UNION ALL SELECT 'A','02','1',100
        UNION ALL SELECT 'B','01','1',100
        UNION ALL SELECT 'B','01','2',100
        UNION ALL SELECT 'B','02','1',80
        UNION ALL SELECT 'C','01','1',120
        UNION ALL SELECT 'C','01','2',120
        UNION ALL SELECT 'C','02','1',100
        UNION ALL SELECT 'D','01','1',150
        UNION ALL SELECT 'D','01','2',150
        UNION ALL SELECT 'D','02','1',150
        UNION ALL SELECT 'D','02','2',100
        UNION ALL SELECT 'D','03','1',2) v ON v.area_code = a.area_code;

-- 7.4 演示书目（33 种，覆盖 T/I/H/O 四个大类及其细分分类；ISBN 为示例编码，校验位合法）
INSERT IGNORE INTO book_title (isbn, title, author, publisher, pub_date, category_code, price, summary) VALUES
('9787040001105','数据库系统概论（第6版）','王珊、萨师煊','高等教育出版社','2023-03-01','TP311.13',59.00,'数据库系统概论经典教材'),
('9787302000211','C程序设计（第5版）','谭浩强','清华大学出版社','2017-08-01','TP312',45.00,'C 语言程序设计入门教材'),
('9787111000310','算法导论','Thomas H. Cormen 等','机械工业出版社','2013-01-01','TP301.6',128.00,'算法设计与分析经典著作'),
('9787115000415','MySQL必知必会','Ben Forta','人民邮电出版社','2009-01-01','TP311.13',39.00,'MySQL 入门与常用操作'),
('9787111000518','深入理解计算机系统','Randal E. Bryant 等','机械工业出版社','2016-11-01','TP3',139.00,'计算机系统底层原理'),
('9787111000617','数据库系统实现','Raghu Ramakrishnan 等','机械工业出版社','2010-05-01','TP311.13',69.00,'数据库管理系统实现原理'),
('9787302000716','机器学习','周志华','清华大学出版社','2016-01-01','TP181',88.00,'机器学习基础与经典算法'),
('9787115000811','深度学习','Ian Goodfellow 等','人民邮电出版社','2017-08-01','TP183',168.00,'深度学习理论与方法'),
('9787115000910','数据挖掘导论','Pang-Ning Tan 等','人民邮电出版社','2011-01-01','TP181',79.00,'数据挖掘基本概念与算法'),
('9787121001017','高性能MySQL','Baron Schwartz 等','电子工业出版社','2013-05-01','TP311.13',128.00,'MySQL 性能优化与运维'),
('9787302001119','分布式系统原理与范型','Andrew S. Tanenbaum 等','清华大学出版社','2008-09-01','TP3',69.00,'分布式系统原理'),
('9787111001218','Python机器学习','Sebastian Raschka','机械工业出版社','2018-01-01','TP181',79.00,'Python 机器学习实践'),
('9787302001317','程序设计基础','吴文虎','清华大学出版社','2010-03-01','TP312',35.00,'程序设计入门'),
('9787302001416','软件工程导论','张海藩','清华大学出版社','2013-08-01','TP311',45.00,'软件工程基础'),
('9787111001515','设计模式','Erich Gamma 等','机械工业出版社','2007-01-01','TP311',79.00,'面向对象设计模式'),
('9787801001610','考研数学复习全书','李永乐','国家行政学院出版社','2020-01-01','O13',68.00,'考研数学复习资料'),
('9787121001710','计算机网络（第7版）','谢希仁','电子工业出版社','2017-01-01','TP393',49.00,'计算机网络经典教材'),
('9787040018103','操作系统概念','Abraham Silberschatz 等','高等教育出版社','2010-01-01','TP316',79.00,'操作系统原理'),
('9787506001915','活着','余华','作家出版社','2012-08-01','I247.5',35.00,'中国当代长篇小说'),
('9787020020102','红楼梦','曹雪芹','人民文学出版社','2008-07-01','I24',59.70,'中国古典小说四大名著'),
('9787544002110','傲慢与偏见','简·奥斯汀','译林出版社','2010-06-01','I561',32.00,'英国文学经典'),
('9787530002216','平凡的世界','路遥','北京十月文艺出版社','2017-06-01','I247.5',108.00,'中国当代长篇小说'),
('9787020023103','朝花夕拾','鲁迅','人民文学出版社','2005-05-01','I26',18.00,'鲁迅散文集'),
('9787530002414','边城','沈从文','北京十月文艺出版社','2017-03-01','I24',32.00,'中国现代小说'),
('9787020025107','围城','钱锺书','人民文学出版社','1991-02-01','I24',39.00,'中国现代长篇小说'),
('9787544002615','百年孤独','加西亚·马尔克斯','南海出版公司','2017-08-01','I775',55.00,'拉丁美洲魔幻现实主义小说'),
('9787560002712','新概念英语（第四册）','L.G. Alexander','外语教学与研究出版社','1997-10-01','H31',38.90,'英语学习经典教材'),
('9787040028102','英语国家社会与文化入门','朱永涛','高等教育出版社','2011-08-01','H31',42.00,'英语国家社会文化读物'),
('9787544002912','圣经故事（英汉对照）','洪佩奇','译林出版社','2010-01-01','H31',39.80,'英汉对照读物'),
('9787560003016','剑桥商务英语','张红','外语教学与研究出版社','2015-09-01','H31',45.00,'商务英语教材'),
('9787040031102','数学分析（上册）','华东师范大学数学系','高等教育出版社','2010-06-01','O17',49.00,'数学分析教材'),
('9787040032109','高等代数','北京大学数学系','高等教育出版社','2013-08-01','O15',36.00,'高等代数教材'),
('9787040033106','概率论与数理统计','盛骤','高等教育出版社','2008-06-01','O21',38.00,'概率统计教材');

-- 7.5 演示馆藏单册（覆盖待入库/待上架/在架/待修复/丢失/注销等状态）
INSERT IGNORE INTO book_copy (barcode, isbn, status, shelf_id, entry_date, remark) VALUES
('CP-2026-000001','9787040001105','ON_SHELF',(SELECT shelf_id FROM shelf WHERE shelf_code = 'D-01-2'),'2026-11-20','演示：在架可借'),
('CP-2026-000002','9787111000310','ON_SHELF',(SELECT shelf_id FROM shelf WHERE shelf_code = 'D-01-2'),'2026-11-20','演示：在架可借'),
('CP-2026-000003','9787506001915','ON_SHELF',(SELECT shelf_id FROM shelf WHERE shelf_code = 'C-01-2'),'2026-11-21','演示：在架可借（可分配给预约）'),
('CP-2026-000004','9787302000716','ON_SHELF',(SELECT shelf_id FROM shelf WHERE shelf_code = 'D-02-1'),'2026-11-21','演示：在架可借'),
('CP-2026-000005','9787121001710','PENDING_SHELF',NULL,'2026-12-15','演示：已验收待上架'),
('CP-2026-000006','9787040032109','ON_SHELF',(SELECT shelf_id FROM shelf WHERE shelf_code = 'B-01-2'),'2026-11-22','演示：在架可借'),
('CP-2026-000007','9787544002615','ON_SHELF',(SELECT shelf_id FROM shelf WHERE shelf_code = 'C-02-1'),'2026-11-22','演示：在架可借'),
('CP-2026-000008','9787560002712','PENDING_STORAGE',NULL,'2026-12-18','演示：新到馆待验收入库'),
('CP-2026-000009','9787111000518','PENDING_REPAIR',NULL,'2026-12-10','演示：还书检查发现污损，待修复'),
('CP-2026-000010','9787020020102','LOST',NULL,'2026-10-01','演示：读者遗失，已停借待赔'),
('CP-2026-000011','9787020023103','REMOVED',NULL,'2026-09-20','演示：破损严重，已注销');

-- 7.6 与借阅接口示例数据对齐的 36 册馆藏（barcode 与 borrow_record.barcode 一一对应）
INSERT IGNORE INTO book_copy (barcode, isbn, status, shelf_id, entry_date, remark)
SELECT br.barcode, t.isbn,
       CASE WHEN MAX(br.status) IN ('借出', '逾期') THEN 'BORROWED' ELSE 'ON_SHELF' END,
       CASE WHEN MAX(br.status) IN ('借出', '逾期') THEN NULL
            WHEN LEFT(t.category_code, 1) = 'T' THEN (SELECT shelf_id FROM shelf WHERE shelf_code = IF(CRC32(br.barcode) % 2 = 0, 'D-01-1', 'D-02-2'))
            WHEN LEFT(t.category_code, 1) = 'I' THEN (SELECT shelf_id FROM shelf WHERE shelf_code = IF(CRC32(br.barcode) % 2 = 0, 'C-01-1', 'C-01-2'))
            WHEN LEFT(t.category_code, 1) = 'H' THEN (SELECT shelf_id FROM shelf WHERE shelf_code = IF(CRC32(br.barcode) % 2 = 0, 'A-01-1', 'A-01-2'))
            ELSE (SELECT shelf_id FROM shelf WHERE shelf_code = IF(CRC32(br.barcode) % 2 = 0, 'B-01-1', 'B-02-1'))
       END,
       DATE_SUB(MIN(br.borrow_date), INTERVAL 30 DAY),
       '由借阅接口示例数据回填（与 borrow_record.barcode 对应）'
  FROM borrow_record br
  JOIN book_title t ON t.title = br.book_title
 GROUP BY br.barcode, t.isbn, t.category_code;

-- 7.7 演示单册的初始上架档案（仅 CP-2026-* 演示单册，且尚未有档案时写入）
INSERT INTO shelf_movement (copy_id, move_type, from_shelf_id, to_shelf_id, move_date, operator, remark)
SELECT cp.copy_id, 'PUT_ON', NULL, cp.shelf_id, TIMESTAMP(cp.entry_date, '09:00:00'), 4, '初始建账上架（演示数据）'
  FROM book_copy cp
 WHERE cp.barcode LIKE 'CP-2026-%'
   AND cp.status = 'ON_SHELF'
   AND NOT EXISTS (SELECT 1 FROM shelf_movement m WHERE m.copy_id = cp.copy_id);

-- 7.8 演示预约（《活着》2 人排队，其中 1 册在架可分配；《深入理解计算机系统》暂无在架可分配）
INSERT IGNORE INTO reservation (reader_id, isbn, apply_date, status, priority, remark)
SELECT 'R20260002', b.isbn, '2026-12-18', 'WAITING', 1, '演示：期望借阅《活着》'
  FROM book_title b WHERE b.title = '活着'
UNION ALL
SELECT 'R20260004', b.isbn, '2026-12-19', 'WAITING', 2, '演示：排队第二位'
  FROM book_title b WHERE b.title = '活着'
UNION ALL
SELECT 'R20260008', b.isbn, '2026-12-20', 'WAITING', 1, '演示：该书目暂无在架可分配单册'
  FROM book_title b WHERE b.title = '深入理解计算机系统';

-- 7.9 演示库存快照（2026-09 ~ 2026-11：以当前实际馆藏生成 2026-11 基线，前两月模拟小幅增长）
--     说明：属于演示基线数据；真实运行时由报表页“生成当月快照”调用 sp_take_inventory_snapshot 覆盖当月。
INSERT INTO inventory_snapshot (snap_month, scope, total_copies, available_copies, borrowed_copies, other_copies)
SELECT '2026-11', 'ALL', COUNT(*), IFNULL(SUM(status = 'ON_SHELF'), 0),
       IFNULL(SUM(status = 'BORROWED'), 0), IFNULL(SUM(status NOT IN ('ON_SHELF', 'BORROWED')), 0)
  FROM book_copy
ON DUPLICATE KEY UPDATE total_copies = VALUES(total_copies), available_copies = VALUES(available_copies),
                        borrowed_copies = VALUES(borrowed_copies), other_copies = VALUES(other_copies),
                        taken_at = CURRENT_TIMESTAMP;

INSERT INTO inventory_snapshot (snap_month, scope, total_copies, available_copies, borrowed_copies, other_copies)
SELECT '2026-11', LEFT(t.category_code, 1), COUNT(*), IFNULL(SUM(cp.status = 'ON_SHELF'), 0),
       IFNULL(SUM(cp.status = 'BORROWED'), 0), IFNULL(SUM(cp.status NOT IN ('ON_SHELF', 'BORROWED')), 0)
  FROM book_copy cp JOIN book_title t ON t.isbn = cp.isbn
 GROUP BY LEFT(t.category_code, 1)
ON DUPLICATE KEY UPDATE total_copies = VALUES(total_copies), available_copies = VALUES(available_copies),
                        borrowed_copies = VALUES(borrowed_copies), other_copies = VALUES(other_copies),
                        taken_at = CURRENT_TIMESTAMP;

INSERT INTO inventory_snapshot (snap_month, scope, total_copies, available_copies, borrowed_copies, other_copies)
SELECT '2026-10', scope, GREATEST(total_copies - 2, 0), GREATEST(available_copies - 1, 0),
       borrowed_copies, other_copies
  FROM inventory_snapshot WHERE snap_month = '2026-11'
ON DUPLICATE KEY UPDATE total_copies = VALUES(total_copies), available_copies = VALUES(available_copies),
                        borrowed_copies = VALUES(borrowed_copies), other_copies = VALUES(other_copies),
                        taken_at = CURRENT_TIMESTAMP;

INSERT INTO inventory_snapshot (snap_month, scope, total_copies, available_copies, borrowed_copies, other_copies)
SELECT '2026-09', scope, GREATEST(total_copies - 2, 0), GREATEST(available_copies - 1, 0),
       borrowed_copies, other_copies
  FROM inventory_snapshot WHERE snap_month = '2026-10'
ON DUPLICATE KEY UPDATE total_copies = VALUES(total_copies), available_copies = VALUES(available_copies),
                        borrowed_copies = VALUES(borrowed_copies), other_copies = VALUES(other_copies),
                        taken_at = CURRENT_TIMESTAMP;

-- =============================================================
-- 八、权限补充（分级账号：编目管理员数据库角色与账号；新视图授权）
-- =============================================================

-- 8.1 新增权限项：操作日志查看（仅系统管理员默认拥有，可在角色权限中再分配）
INSERT IGNORE INTO sys_permission (perm_code, perm_name, module, description)
VALUES ('log:view', '操作日志查看', '系统审计', '按时间、操作人、动作查询公共操作日志');
INSERT IGNORE INTO sys_role_permission (role_id, perm_id, granted_by)
SELECT 1, perm_id, 'system' FROM sys_permission WHERE perm_code = 'log:view';

-- 8.2 编目管理员数据库角色与账号（对应课程要求的“分级账号”，最小授权）
DROP USER IF EXISTS 'catalog_admin'@'localhost';
DROP ROLE IF EXISTS 'r_catalog_admin';
CREATE ROLE 'r_catalog_admin';

GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.book_category  TO 'r_catalog_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.book_title     TO 'r_catalog_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.library_area   TO 'r_catalog_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.shelf          TO 'r_catalog_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.book_copy      TO 'r_catalog_admin';
GRANT SELECT, INSERT                  ON libdb.shelf_movement TO 'r_catalog_admin';
GRANT SELECT, INSERT, UPDATE          ON libdb.reservation   TO 'r_catalog_admin';
GRANT SELECT, INSERT, UPDATE          ON libdb.hold_no_seq   TO 'r_catalog_admin';
GRANT SELECT, INSERT, UPDATE, DELETE ON libdb.inventory_snapshot TO 'r_catalog_admin';
GRANT SELECT, INSERT                  ON libdb.sys_operation_log TO 'r_catalog_admin';
GRANT SELECT ON libdb.borrow_record TO 'r_catalog_admin';
GRANT SELECT ON libdb.book_category TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_book_catalog      TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_book_copy_detail  TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_shelf_usage       TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_category_stock    TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_top_category_stock TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_copy_movement_log TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_reservation_detail TO 'r_catalog_admin';
GRANT EXECUTE ON libdb.* TO 'r_catalog_admin';

CREATE USER 'catalog_admin'@'localhost' IDENTIFIED BY 'Catalog@2026';
GRANT 'r_catalog_admin' TO 'catalog_admin'@'localhost';
SET DEFAULT ROLE ALL TO 'catalog_admin'@'localhost';

-- 8.3 已有数据库角色的只读视图授权（馆藏检索、统计报表）
GRANT SELECT ON libdb.v_book_catalog      TO 'r_reader_admin';
GRANT SELECT ON libdb.v_book_copy_detail  TO 'r_reader_admin';
GRANT SELECT ON libdb.v_shelf_usage       TO 'r_reader_admin';
GRANT SELECT ON libdb.v_category_stock    TO 'r_reader_admin';
GRANT SELECT ON libdb.v_top_category_stock TO 'r_reader_admin';
GRANT SELECT ON libdb.v_copy_movement_log TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reservation_detail TO 'r_reader_admin';

GRANT SELECT ON libdb.v_book_catalog      TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_book_copy_detail  TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_shelf_usage       TO 'r_reader_clerk';

GRANT SELECT ON libdb.v_book_catalog      TO 'r_reader_self';
GRANT SELECT ON libdb.v_book_copy_detail  TO 'r_reader_self';

GRANT SELECT ON libdb.v_book_catalog      TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_book_copy_detail  TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_shelf_usage       TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_category_stock    TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_top_category_stock TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_copy_movement_log TO 'auditor'@'localhost';

FLUSH PRIVILEGES;

-- 完成提示
SELECT '08_cataloging.sql 执行完成' AS 说明,
       (SELECT COUNT(*) FROM book_category)     AS 分类数,
       (SELECT COUNT(*) FROM book_title)        AS 书目数,
       (SELECT COUNT(*) FROM book_copy)         AS 馆藏册数,
       (SELECT COUNT(*) FROM shelf)             AS 架位数,
       (SELECT COUNT(*) FROM reservation)       AS 预约数,
       (SELECT COUNT(*) FROM sys_operation_log) AS 操作日志数;


-- =============================================================
-- >>>>> 文件：09_recommend.sql —— 借阅排行与读者聚类推荐（视图）
-- =============================================================

-- =============================================================
-- 09 借阅排行与读者聚类推荐（基于流通借阅数据）
-- 任务表对应：8. 基于流通数据的时间分析，结合数据库特性完成读者聚类推荐，
--             生成推荐进度、聚类标签，生成推荐结果；
--             12. 记录师生读者借阅历史，基于图书分类特征或借阅频次，借阅图书畅销排行，
--                 提供读者借阅图书推荐。
-- 依赖：08_cataloging.sql（book_title / book_category 已扩展为中图法多级分类）
-- 口径：
--   - 借阅排行：borrow_record 全部记录（含已还与在借），按书目统计借出册次；
--   - 读者聚类：按读者借阅册次最多的一级大类（分类偏好）+ 总借阅频次（高/中/低频）打聚类标签；
--   - 推荐结果：取读者偏好一级大类内借阅热度最高、且该读者尚未借过的书目 Top 3（热度=全书目借出册次）。
-- 可重复执行：CREATE OR REPLACE VIEW 会覆盖旧定义。
-- =============================================================
USE libdb;

-- -------------------------------------------------------------
-- 1. 图书借阅畅销排行（按书目）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_book_borrow_rank AS
SELECT b.isbn, b.title, b.author, b.category_code, c.category_name,
       COUNT(br.borrow_id) AS borrow_cnt,
       COUNT(DISTINCT br.reader_id) AS reader_cnt,
       RANK() OVER (ORDER BY COUNT(br.borrow_id) DESC) AS rank_no
  FROM book_title b
  JOIN book_category c ON c.category_code = b.category_code
  LEFT JOIN book_copy cp ON cp.isbn = b.isbn
  LEFT JOIN borrow_record br ON br.barcode = cp.barcode
 GROUP BY b.isbn, b.title, b.author, b.category_code, c.category_name;

-- -------------------------------------------------------------
-- 2. 读者分类偏好（各一级大类借阅册次与占比）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_category_pref AS
SELECT br.reader_id, rd.reader_name, LEFT(br.category_code, 1) AS top_code, tc.category_name AS top_name,
       COUNT(*) AS borrow_cnt,
       ROUND(COUNT(*) * 100.0 / SUM(COUNT(*)) OVER (PARTITION BY br.reader_id), 2) AS pref_share
  FROM borrow_record br
  JOIN reader rd ON rd.reader_id = br.reader_id
  JOIN book_category tc ON tc.category_code = LEFT(br.category_code, 1)
 WHERE br.category_code IS NOT NULL
 GROUP BY br.reader_id, rd.reader_name, LEFT(br.category_code, 1), tc.category_name;

-- -------------------------------------------------------------
-- 3. 读者聚类标签（主导大类偏好型 + 高频/中频/低频）
--    高频：累计借阅 ≥6 册次；中频：3~5 册次；低频：1~2 册次
--    偏好占比并列时取借阅册次多者，再按分类号排序，保证每人唯一一个聚类标签
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_cluster AS
SELECT c.reader_id, c.reader_name, c.top_code, c.top_name, c.borrow_cnt AS top_borrow_cnt, c.pref_share,
       t.total_cnt,
       CASE WHEN t.total_cnt >= 6 THEN '高频' WHEN t.total_cnt >= 3 THEN '中频' ELSE '低频' END AS freq_level,
       CONCAT(c.top_code, ' ', c.top_name, '偏好型') AS cluster_label,
       CONCAT(c.top_code, ' ', c.top_name, '偏好型·',
              CASE WHEN t.total_cnt >= 6 THEN '高频' WHEN t.total_cnt >= 3 THEN '中频' ELSE '低频' END) AS cluster_tag
  FROM (
    SELECT p.*, ROW_NUMBER() OVER (PARTITION BY p.reader_id
                                   ORDER BY p.pref_share DESC, p.borrow_cnt DESC, p.top_code) AS rn
      FROM v_reader_category_pref p
  ) c
  JOIN (
    SELECT reader_id, SUM(borrow_cnt) AS total_cnt
      FROM v_reader_category_pref
     GROUP BY reader_id
  ) t ON t.reader_id = c.reader_id
 WHERE c.rn = 1;

-- -------------------------------------------------------------
-- 4. 读者推荐结果（每位读者按偏好大类推荐未借过的热门书目 Top 3）
-- -------------------------------------------------------------
CREATE OR REPLACE VIEW v_reader_recommend AS
SELECT x.reader_id, x.reader_name, x.cluster_tag, x.isbn, x.title, x.author, x.category_code,
       x.category_name, x.borrow_cnt AS hot_score, x.rec_no
  FROM (
    SELECT cl.reader_id, cl.reader_name, cl.cluster_tag, r.isbn, r.title, r.author, r.category_code,
           r.category_name, r.borrow_cnt,
           ROW_NUMBER() OVER (PARTITION BY cl.reader_id ORDER BY r.borrow_cnt DESC, r.isbn) AS rec_no
      FROM v_reader_cluster cl
      JOIN v_book_borrow_rank r ON LEFT(r.category_code, 1) = cl.top_code
     WHERE r.borrow_cnt > 0
       AND NOT EXISTS (SELECT 1 FROM borrow_record br
                        JOIN book_copy cp ON cp.barcode = br.barcode
                        WHERE br.reader_id = cl.reader_id AND cp.isbn = r.isbn)
  ) x
 WHERE x.rec_no <= 3;

-- -------------------------------------------------------------
-- 5. 新视图授权（最小授权：只读）
-- -------------------------------------------------------------
GRANT SELECT ON libdb.v_book_borrow_rank   TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_reader_category_pref TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_reader_cluster       TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_reader_recommend     TO 'r_catalog_admin';

GRANT SELECT ON libdb.v_book_borrow_rank   TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_category_pref TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_cluster       TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_recommend     TO 'r_reader_admin';

GRANT SELECT ON libdb.v_book_borrow_rank   TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_reader_cluster       TO 'auditor'@'localhost';

FLUSH PRIVILEGES;

-- 完成提示
SELECT '09_recommend.sql 执行完成' AS 说明,
       (SELECT COUNT(*) FROM v_book_borrow_rank WHERE borrow_cnt > 0) AS 有借阅书目数,
       (SELECT COUNT(*) FROM v_reader_cluster)                        AS 聚类读者数,
       (SELECT COUNT(*) FROM v_reader_recommend)                      AS 推荐结果条数;


-- =============================================================
-- >>>>> 文件：10_repair_completion.sql —— 馆藏修复完成与待上架交接
-- =============================================================

-- 确认维修完成：单册状态与操作日志在同一事务中提交。
-- 本脚本适用于团队 libdb；不存在的条码、非待修复状态均拒绝。
USE libdb;
DROP PROCEDURE IF EXISTS sp_copy_repair_complete;
DELIMITER $$
CREATE PROCEDURE sp_copy_repair_complete(
  IN p_barcode VARCHAR(30), IN p_operator INT, OUT p_msg VARCHAR(200)
)
BEGIN
  DECLARE v_copy_id BIGINT DEFAULT NULL;
  DECLARE v_status VARCHAR(20) DEFAULT NULL;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  START TRANSACTION;
  SELECT copy_id, status INTO v_copy_id, v_status
    FROM book_copy WHERE barcode = TRIM(p_barcode) FOR UPDATE;
  IF v_copy_id IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '馆藏条码不存在';
  END IF;
  IF v_status <> 'PENDING_REPAIR' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '仅待修复的馆藏可以确认修复完成';
  END IF;
  UPDATE book_copy SET status = 'PENDING_SHELF' WHERE copy_id = v_copy_id;
  CALL sp_log_operation(p_operator, '编目.确认修复', 'book_copy', TRIM(p_barcode),
                        'SUCCESS', '维修完成并确认，状态变为待上架');
  COMMIT;
  SET p_msg = '已确认修复完成，请选择架位重新上架';
END$$
DELIMITER ;


-- =============================================================
-- >>>>> 文件：10_borrow.sql —— 流通管理：预约与借阅（借阅办理/续借/预约核销与超时释放/借阅查询统计）
-- =============================================================

-- =============================================================
-- 图书管理系统 · 流通管理：预约与借阅（王圣川分工：阶段 2~5 实现）
-- 10 借阅办理、续借、预约核销与超时释放、借阅查询统计
-- DBMS: MySQL 8.0   引擎: InnoDB   字符集: utf8mb4
-- 前置：已按顺序执行 01_schema.sql ~ 06_privileges.sql、08_cataloging.sql、09_recommend.sql
-- 依赖：book_title / book_copy / reservation（编目模块）、reader / reader_type /
--       reader_type_category / library_card / fine（读者模块）
-- 说明：本脚本可重复执行（CREATE OR REPLACE VIEW 覆盖旧视图；过程/事件先 DROP 再 CREATE）。
--       重新初始化请按 01 → 02 → 03 → 04 → 05 → 06 → 08 → 09 → 10 顺序执行。
-- =============================================================
USE libdb;
SET NAMES utf8mb4;

-- =============================================================
-- 一、子模式视图（借阅身份验证、借阅明细、被借史、借阅次数统计）
-- =============================================================

-- 1.1 读者借阅身份验证聚合视图
--     一次返回：读者基本信息 + 借阅参数 + 借书证有效性 + 当前在借明细 + 超期未还数 + 未缴罚款
CREATE OR REPLACE VIEW v_reader_borrow_check AS
SELECT r.reader_id, r.reader_name, r.campus_no, r.dept, r.class_name,
       r.status                              AS reader_status,
       rt.type_id, rt.type_name,
       rt.max_borrow, rt.max_days, rt.max_renew, rt.renew_days,
       rt.max_reserve, rt.reserve_keep_days,
       c.card_no, c.status                   AS card_status, c.expire_date,
       CASE WHEN r.status = '正常'
             AND c.status = '正常'
             AND (c.expire_date IS NULL OR c.expire_date >= CURDATE())
            THEN 1 ELSE 0 END                AS card_valid,
       (SELECT COUNT(*) FROM borrow_record br
         WHERE br.reader_id = r.reader_id AND br.status = '借出' AND br.due_date>=CURDATE()) AS borrowing_cnt,
       (SELECT COUNT(*) FROM borrow_record br
         WHERE br.reader_id = r.reader_id AND (br.status='逾期' OR (br.status='借出' AND br.due_date<CURDATE()))) AS overdue_cnt,
       (SELECT COUNT(*) FROM borrow_record br
         WHERE br.reader_id = r.reader_id AND br.status IN ('借出','逾期')) AS holding_cnt,
       (SELECT COUNT(*) FROM fine f
         WHERE f.reader_id = r.reader_id AND f.status = '未缴')     AS unpaid_cnt,
       (SELECT IFNULL(SUM(f.amount - f.paid_amount), 0) FROM fine f
         WHERE f.reader_id = r.reader_id AND f.status = '未缴')     AS unpaid_amount
  FROM reader r
  JOIN reader_type rt ON rt.type_id = r.type_id
  LEFT JOIN library_card c ON c.reader_id = r.reader_id AND c.status <> '注销';

-- 1.2 借阅明细综合视图（读者 + 书目 + 馆藏 + 超期状态；供综合查询与借阅史）
CREATE OR REPLACE VIEW v_borrow_detail AS
SELECT br.borrow_id,
       br.reader_id, r.reader_name, r.campus_no, r.dept, r.class_name, rt.type_name,
       br.barcode, cp.isbn, COALESCE(bt.title, br.book_title) AS book_title, bt.author,
       br.category_code, c.category_name,
       br.borrow_date, br.due_date, br.return_date, br.renew_count,
       IF(br.status='借出' AND br.due_date<CURDATE(), '逾期', br.status) AS status,
       GREATEST(0, DATEDIFF(COALESCE(br.return_date, CURDATE()), br.due_date)) AS overdue_days
  FROM borrow_record br
  JOIN reader r          ON r.reader_id = br.reader_id
  JOIN reader_type rt    ON rt.type_id = r.type_id
  LEFT JOIN book_copy cp ON cp.barcode = br.barcode
  LEFT JOIN book_title bt ON bt.isbn = cp.isbn
  LEFT JOIN book_category c ON c.category_code = COALESCE(br.category_code, bt.category_code);

-- 1.3 图书被借阅史视图（按书目/单册查询历次借阅）
CREATE OR REPLACE VIEW v_book_borrow_history AS
SELECT br.borrow_id, cp.isbn, bt.title, bt.author, br.barcode,
       br.reader_id, r.reader_name, r.campus_no,
       br.borrow_date, br.due_date, br.return_date, br.renew_count,
       IF(br.status='借出' AND br.due_date<CURDATE(), '逾期', br.status) AS status
  FROM borrow_record br
  LEFT JOIN book_copy cp ON cp.barcode = br.barcode
  LEFT JOIN book_title bt ON bt.isbn = cp.isbn
  JOIN reader r ON r.reader_id = br.reader_id;

-- 1.4 读者借阅次数统计视图（按读者：累计/在借/超期/已还）
CREATE OR REPLACE VIEW v_reader_borrow_stat AS
SELECT r.reader_id, r.reader_name, r.campus_no, r.dept, r.class_name, rt.type_name,
       COUNT(br.borrow_id) AS borrow_total,
       IFNULL(SUM(br.status IN ('借出','逾期')), 0) AS holding_cnt,
       IFNULL(SUM(br.status='逾期' OR (br.status='借出' AND br.due_date<CURDATE())), 0) AS overdue_cnt,
       IFNULL(SUM(br.status = '已还'), 0) AS returned_cnt,
       IFNULL(SUM(br.renew_count), 0) AS renew_total
  FROM reader r
  JOIN reader_type rt ON rt.type_id = r.type_id
  LEFT JOIN borrow_record br ON br.reader_id = r.reader_id
 GROUP BY r.reader_id, r.reader_name, r.campus_no, r.dept, r.class_name, rt.type_name;

-- 1.5 图书借阅次数统计视图（按书目：被借册次/人数）
CREATE OR REPLACE VIEW v_book_borrow_stat AS
SELECT bt.isbn, bt.title, bt.author, bt.category_code, c.category_name,
       COUNT(br.borrow_id) AS borrow_cnt,
       COUNT(DISTINCT br.reader_id) AS reader_cnt
  FROM book_title bt
  JOIN book_category c ON c.category_code = bt.category_code
  LEFT JOIN book_copy cp ON cp.isbn = bt.isbn
  LEFT JOIN borrow_record br ON br.barcode = cp.barcode
 GROUP BY bt.isbn, bt.title, bt.author, bt.category_code, c.category_name;

-- =============================================================
-- 二、存储过程
-- =============================================================
DROP PROCEDURE IF EXISTS sp_borrow_book;
DROP PROCEDURE IF EXISTS sp_renew_book;
DROP PROCEDURE IF EXISTS sp_cancel_reservation;
DROP PROCEDURE IF EXISTS sp_release_expired_reservations;
DELIMITER $$

-- 2.1 借书核心事务（读者身份验证 + 规则校验 + 并发防重借 + 预留核销 + 自动算应还日）
--     并发控制：整个校验与写入包裹在同一事务内，并用 SELECT ... FOR UPDATE
--     锁定目标 book_copy 行，保证同一册书不会被多人同时借走（InnoDB 行锁）。
CREATE PROCEDURE sp_borrow_book(
  IN  p_reader_id VARCHAR(20),
  IN  p_barcode   VARCHAR(30),
  IN  p_operator  INT,
  OUT p_borrow_id BIGINT,
  OUT p_msg       VARCHAR(200)
)
BEGIN
  DECLARE v_copy_id    BIGINT       DEFAULT NULL;
  DECLARE v_status     VARCHAR(20)  DEFAULT NULL;
  DECLARE v_isbn       VARCHAR(20)  DEFAULT NULL;
  DECLARE v_title      VARCHAR(200) DEFAULT NULL;
  DECLARE v_cat        VARCHAR(20)  DEFAULT NULL;
  DECLARE v_rt_id      INT          DEFAULT NULL;
  DECLARE v_max_borrow INT          DEFAULT 0;
  DECLARE v_max_days   INT          DEFAULT 0;
  DECLARE v_holding    INT          DEFAULT 0;
  DECLARE v_res_due    DATE         DEFAULT NULL;
  DECLARE v_reserve_id INT          DEFAULT NULL;
  DECLARE v_res_reader VARCHAR(20)  DEFAULT NULL;
  DECLARE v_due        DATE         DEFAULT NULL;
  DECLARE v_err        VARCHAR(200) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  SET p_borrow_id = NULL;
  SET p_msg = NULL;
  START TRANSACTION;

  -- 1) 读者存在且状态正常
  SELECT r.type_id, rt.max_borrow, rt.max_days
    INTO v_rt_id, v_max_borrow, v_max_days
    FROM reader r
    JOIN reader_type rt ON rt.type_id = r.type_id
   WHERE r.reader_id = p_reader_id AND r.status = '正常' FOR UPDATE OF r;
  IF v_rt_id IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：读者不存在或已注销';
  END IF;

  -- 2~4) 有效证、未缴罚款与逾期。先锁读者，防止并发借不同册突破上限。
  SELECT block_reason INTO v_err FROM v_circulation_eligibility WHERE reader_id=p_reader_id;
  IF v_err IS NOT NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  -- 5) 锁定目标馆藏单册（并发防重借：FOR UPDATE 行锁）
  SELECT cp.copy_id, cp.status, cp.isbn
    INTO v_copy_id, v_status, v_isbn
    FROM book_copy cp
   WHERE cp.barcode = p_barcode
   FOR UPDATE;
  IF v_copy_id IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：馆藏条码不存在';
  END IF;

  -- 6) 状态校验 + 预约预留校验
  IF v_status = 'BORROWED' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：该书已被借出';
  ELSEIF v_status = 'RESERVED' THEN
    -- 被预约保留的书：仅对应预约读者可借，借出后核销预约
    SELECT rv.reserve_id, rv.reader_id, rv.due_date INTO v_reserve_id, v_res_reader, v_res_due
      FROM reservation rv
     WHERE rv.copy_id = v_copy_id AND rv.status = 'NOTIFIED'
     ORDER BY rv.reserve_id LIMIT 1 FOR UPDATE;
    IF v_reserve_id IS NULL OR v_res_reader <> p_reader_id THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：该书已被他人预约保留，仅预约读者本人可借';
    END IF;
    IF v_res_due IS NULL OR v_res_due < CURDATE() THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '预约保留已过期，请先释放过期预约';
    END IF;
  ELSEIF v_status <> 'ON_SHELF' THEN
    SET v_err = CONCAT('借书失败：该书当前状态为 ', v_status, '，不可外借');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  -- 7) 书目信息与分类
  SELECT bt.title, bt.category_code INTO v_title, v_cat
    FROM book_title bt WHERE bt.isbn = v_isbn;
  IF v_title IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：书目信息缺失';
  END IF;

  -- 8) 读者类型可借分类（按大类授权，对子类自动生效）
  IF fn_reader_can_borrow_category(p_reader_id, v_cat) = 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '借书失败：该读者类型不可借阅此类图书（借阅范围限制）';
  END IF;

  -- 9) 总册数上限（在借 = 借出 + 逾期）
  SELECT COUNT(*) INTO v_holding FROM borrow_record br
   WHERE br.reader_id = p_reader_id AND br.status IN ('借出','逾期');
  IF v_holding >= v_max_borrow THEN
    SET v_err = CONCAT('借书失败：已达最大可借册数（', v_max_borrow, ' 册），当前在借 ', v_holding, ' 册');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  -- 10) 自动计算应还日期
  SET v_due = DATE_ADD(CURDATE(), INTERVAL v_max_days DAY);

  -- 11) 写借阅记录 + 联动馆藏状态（在架/预约保留 → 借出，清空架位）
  INSERT INTO borrow_record (reader_id, barcode, book_title, category_code, borrow_date, due_date, renew_count, status)
  VALUES (p_reader_id, p_barcode, v_title, v_cat, CURDATE(), v_due, 0, '借出');
  SET p_borrow_id = LAST_INSERT_ID();

  UPDATE book_copy SET status = 'BORROWED', shelf_id = NULL WHERE copy_id = v_copy_id;

  -- 12) 核销预约（预约读者本人取书）
  IF v_reserve_id IS NOT NULL THEN
    UPDATE reservation
       SET status = 'PICKED', remark = CONCAT(LEFT(IFNULL(remark, ''), 190), ' [已借出]')
     WHERE reserve_id = v_reserve_id;
  END IF;

  CALL sp_log_operation(p_operator, '流通.借书', 'borrow_record', p_barcode, 'SUCCESS',
       CONCAT('读者 ', p_reader_id, ' 借阅《', v_title, '》', p_barcode,
              IF(v_reserve_id IS NOT NULL, CONCAT('（核销预约单 ', v_reserve_id, '）'), ''),
              '，应还 ', v_due));

  COMMIT;
  SET p_msg = CONCAT('借书成功：应还日期 ', v_due, '（该读者类型可借 ', v_max_days, ' 天）');
END$$

-- 2.2 续借（在借未超期 + 未达续借次数上限 + 无他人排队预约）
CREATE PROCEDURE sp_renew_book(
  IN  p_borrow_id BIGINT,
  IN  p_operator  INT,
  OUT p_msg       VARCHAR(200)
)
BEGIN
  DECLARE v_reader     VARCHAR(20)  DEFAULT NULL;
  DECLARE v_status     VARCHAR(10)  DEFAULT NULL;
  DECLARE v_due        DATE         DEFAULT NULL;
  DECLARE v_renew      TINYINT      DEFAULT 0;
  DECLARE v_barcode    VARCHAR(30)  DEFAULT NULL;
  DECLARE v_title      VARCHAR(200) DEFAULT NULL;
  DECLARE v_isbn       VARCHAR(20)  DEFAULT NULL;
  DECLARE v_max_renew  INT          DEFAULT 0;
  DECLARE v_renew_days INT          DEFAULT 0;
  DECLARE v_waiting    INT          DEFAULT 0;
  DECLARE v_new_due    DATE         DEFAULT NULL;
  DECLARE v_err        VARCHAR(200) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  START TRANSACTION;

  -- 锁定借阅记录
  SELECT br.reader_id, br.status, br.due_date, br.renew_count, br.barcode, br.book_title
    INTO v_reader, v_status, v_due, v_renew, v_barcode, v_title
    FROM borrow_record br
   WHERE br.borrow_id = p_borrow_id
   FOR UPDATE;
  IF v_reader IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '续借失败：借阅记录不存在';
  END IF;
  IF v_status <> '借出' THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '续借失败：仅“借出”状态的图书可续借';
  END IF;
  IF v_due < CURDATE() THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '续借失败：该书已超期，请先归还并处理逾期';
  END IF;

  SELECT block_reason INTO v_err FROM v_circulation_eligibility WHERE reader_id=v_reader;
  IF v_err IS NOT NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  -- 读者类型的续借参数
  SELECT rt.max_renew, rt.renew_days INTO v_max_renew, v_renew_days
    FROM reader r JOIN reader_type rt ON rt.type_id = r.type_id
   WHERE r.reader_id = v_reader;
  IF IFNULL(v_max_renew, 0) <= 0 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '续借失败：该读者类型不允许续借';
  END IF;
  IF v_renew >= v_max_renew THEN
    SET v_err = CONCAT('续借失败：已达最大续借次数（', v_max_renew, ' 次）');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  -- 无他人排队预约该书目（有人排队则须按时归还让位）
  SELECT cp.isbn INTO v_isbn FROM book_copy cp WHERE cp.barcode = v_barcode;
  IF v_isbn IS NOT NULL THEN
    SELECT COUNT(*) INTO v_waiting FROM reservation rv
     WHERE rv.isbn = v_isbn AND rv.status = 'WAITING' AND rv.reader_id <> v_reader;
    IF v_waiting > 0 THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '续借失败：该书目已有他人排队预约，请按时归还';
    END IF;
  END IF;

  SET v_new_due = DATE_ADD(v_due, INTERVAL v_renew_days DAY);
  UPDATE borrow_record
     SET due_date = v_new_due, renew_count = renew_count + 1
   WHERE borrow_id = p_borrow_id;

  CALL sp_log_operation(p_operator, '流通.续借', 'borrow_record', v_barcode, 'SUCCESS',
       CONCAT('读者 ', v_reader, ' 续借《', v_title, '》', v_barcode,
              '，应还 ', v_due, ' → ', v_new_due, '（第 ', v_renew + 1, ' 次）'));

  COMMIT;
  SET p_msg = CONCAT('续借成功：新应还日期 ', v_new_due);
END$$

-- 2.3 取消预约（读者或管理员取消；若已到书保留，则释放被锁定的单册回架）
CREATE PROCEDURE sp_cancel_reservation(
  IN  p_reserve_id INT,
  IN  p_operator   INT,
  OUT p_msg        VARCHAR(200)
)
BEGIN
  DECLARE v_status VARCHAR(10) DEFAULT NULL;
  DECLARE v_copy   BIGINT      DEFAULT NULL;
  DECLARE v_isbn   VARCHAR(20);
  DECLARE v_count  INT DEFAULT 0;
  DECLARE v_bc     VARCHAR(30) DEFAULT NULL;
  DECLARE v_err    VARCHAR(200) DEFAULT '';
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  START TRANSACTION;

  SELECT rv.status, rv.copy_id, rv.isbn INTO v_status, v_copy, v_isbn
    FROM reservation rv
   WHERE rv.reserve_id = p_reserve_id
   FOR UPDATE;
  IF v_status IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = '取消失败：预约单不存在';
  END IF;
  IF v_status NOT IN ('WAITING', 'NOTIFIED') THEN
    SET v_err = CONCAT('取消失败：预约已办结（', v_status, '），不能取消');
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT = v_err;
  END IF;

  -- 已到书保留：释放被锁定的单册（预约保留 → 在架，架位保持原值）
  IF v_copy IS NOT NULL THEN
    UPDATE book_copy SET status = 'ON_SHELF'
     WHERE copy_id = v_copy AND status = 'RESERVED';
    SELECT barcode INTO v_bc FROM book_copy WHERE copy_id = v_copy;
  END IF;

  UPDATE reservation
     SET status = 'CANCELLED', remark = CONCAT(LEFT(IFNULL(remark, ''), 190), ' [已取消]')
   WHERE reserve_id = p_reserve_id;

  IF v_copy IS NOT NULL THEN
    CALL sp_assign_reservations(v_isbn, v_copy, p_operator, v_count);
  END IF;
  CALL sp_log_operation(p_operator, '流通.取消预约', 'reservation', p_reserve_id, 'SUCCESS',
       CONCAT('取消预约单 ', p_reserve_id, IF(v_bc IS NOT NULL, CONCAT('，释放单册 ', v_bc), '')));

  COMMIT;
  SET p_msg = IF(v_bc IS NOT NULL,
                 CONCAT('预约已取消，保留单册 ', v_bc, IF(v_count>0, ' 已顺延分配', ' 已释放回架')),
                 '预约已取消');
END$$

-- 2.4 预约超期自动释放（每日执行）：NOTIFIED 超保留期未取 → EXPIRED，释放单册回架，
--     并顺延通知下一位排队读者（重新锁定在架单册并置 NOTIFIED）。
--     仅释放仍然超期的预约，按本次释放的实际单册顺延，复用编目分配逻辑。
CREATE PROCEDURE sp_release_expired_reservations(
  IN p_operator INT, OUT p_cnt INT, OUT p_msg VARCHAR(200)
)
BEGIN
  DECLARE v_total INT DEFAULT 0;
  DECLARE v_done INT DEFAULT 0;
  DECLARE v_rv INT;
  DECLARE v_copy BIGINT;
  DECLARE v_isbn VARCHAR(20);
  DECLARE v_count INT;
  DECLARE expired CURSOR FOR
    SELECT reserve_id, copy_id, isbn FROM reservation
     WHERE status='NOTIFIED' AND due_date<CURDATE() ORDER BY reserve_id FOR UPDATE;
  DECLARE CONTINUE HANDLER FOR NOT FOUND SET v_done = 1;
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  START TRANSACTION;
  OPEN expired;
  release_loop: LOOP
    FETCH expired INTO v_rv, v_copy, v_isbn;
    IF v_done THEN LEAVE release_loop; END IF;
    UPDATE reservation SET status='EXPIRED' WHERE reserve_id=v_rv;
    UPDATE book_copy SET status='ON_SHELF' WHERE copy_id=v_copy AND status='RESERVED';
    IF ROW_COUNT()=1 THEN
      CALL sp_assign_reservations(v_isbn, v_copy, p_operator, v_count);
    END IF;
    SET v_total = v_total + 1;
  END LOOP;
  CLOSE expired;
  IF v_total = 0 THEN
    SET p_msg = '当前没有超期未取的预约，无需释放';
  ELSE
    CALL sp_log_operation(p_operator, '流通.预约超期释放', 'reservation', NULL, 'SUCCESS',
         CONCAT('释放 ', v_total, ' 条超期预约并顺延通知'));
    SET p_msg = CONCAT('已释放 ', v_total, ' 条超期预约，并顺延通知下一位排队读者');
  END IF;

  COMMIT;
  SET p_cnt = v_total;
END$$
DELIMITER ;

-- =============================================================
-- 三、定时事件（每日自动释放超期预约）
--     注意：需 MySQL 全局开启 event_scheduler（SET GLOBAL event_scheduler = ON），
--           否则事件不会自动触发；也可在应用层手动调用该过程。
-- =============================================================
DROP EVENT IF EXISTS ev_release_expired_reservations;
DELIMITER $$
CREATE EVENT ev_release_expired_reservations
ON SCHEDULE EVERY 1 DAY
STARTS (CURRENT_DATE + INTERVAL 1 DAY + INTERVAL 2 HOUR)
ON COMPLETION PRESERVE
ENABLE
COMMENT '每日自动释放超期未取的预约并顺延通知'
DO
BEGIN
  CALL sp_release_expired_reservations(NULL, @ev_cnt, @ev_msg);
END$$
DELIMITER ;

-- =============================================================
-- 四、最小授权（把新增视图/过程授给对应数据库角色；应用层统一走 libapp）
-- =============================================================

-- 4.1 流通馆员（窗口借还书）：读借阅/预约视图 + 执行借还书过程
GRANT SELECT ON libdb.v_reader_borrow_check TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_borrow_detail       TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_book_borrow_history TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_reader_borrow_stat  TO 'r_reader_clerk';
GRANT SELECT ON libdb.v_book_borrow_stat    TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_borrow_book                 TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_renew_book                  TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_cancel_reservation          TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_release_expired_reservations TO 'r_reader_clerk';

-- 4.2 读者管理员 / 编目管理员 / 审计：只读借阅统计视图
GRANT SELECT ON libdb.v_borrow_detail       TO 'r_reader_admin';
GRANT SELECT ON libdb.v_reader_borrow_stat  TO 'r_reader_admin';
GRANT SELECT ON libdb.v_book_borrow_stat    TO 'r_reader_admin';
GRANT SELECT ON libdb.v_book_borrow_history TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_borrow_detail       TO 'r_catalog_admin';
GRANT SELECT ON libdb.v_borrow_detail       TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_book_borrow_history TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_reader_borrow_stat  TO 'auditor'@'localhost';
GRANT SELECT ON libdb.v_book_borrow_stat    TO 'auditor'@'localhost';

FLUSH PRIVILEGES;

-- =============================================================
-- 五、完成提示
-- =============================================================
SELECT '10_borrow.sql 执行完成' AS 说明,
       (SELECT COUNT(*) FROM v_borrow_detail) AS 借阅明细数,
       (SELECT COUNT(*) FROM reservation WHERE status IN ('WAITING','NOTIFIED')) AS 有效预约数,
       (SELECT COUNT(*) FROM book_copy WHERE status = 'RESERVED') AS 预约保留单册数;


-- =============================================================
-- >>>>> 文件：11_return.sql —— 流通管理：归还与原单缴费
-- =============================================================

-- 归还与缴费登记。沿用 libdb 的借阅、馆藏、处罚规则及罚款单，旧演示罚款均为逾期。
USE libdb;
SET NAMES utf8mb4;

DROP PROCEDURE IF EXISTS tmp_return_columns;
DELIMITER $$
CREATE PROCEDURE tmp_return_columns()
BEGIN
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema=DATABASE()
                 AND table_name='fine' AND column_name='violation') THEN
    IF EXISTS (SELECT 1 FROM fine WHERE borrow_id IS NOT NULL GROUP BY borrow_id HAVING COUNT(*)>1) THEN
      SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='同一借阅已有多张旧罚款单，请先核对账目后再升级';
    END IF;
    ALTER TABLE fine
      ADD violation ENUM('逾期','损坏','丢失') NOT NULL DEFAULT '逾期',
      ADD pay_method ENUM('现金','扫码','校园卡') NULL,
      ADD paid_at DATETIME NULL,
      ADD operator_id INT NULL,
      ADD CONSTRAINT fk_fine_operator FOREIGN KEY (operator_id) REFERENCES sys_user(user_id),
      ADD UNIQUE KEY uk_fine_borrow_type (borrow_id, violation);
  END IF;
  IF NOT EXISTS (SELECT 1 FROM information_schema.columns WHERE table_schema=DATABASE()
                 AND table_name='borrow_record' AND column_name='return_condition') THEN
    ALTER TABLE borrow_record
      MODIFY book_title VARCHAR(200) NOT NULL COMMENT '借出时题名',
      ADD return_condition ENUM('完好','损坏','丢失') NULL;
  END IF;
END$$
DELIMITER ;
CALL tmp_return_columns();
DROP PROCEDURE tmp_return_columns;

DROP PROCEDURE IF EXISTS sp_return_book;
DROP PROCEDURE IF EXISTS sp_pay_fine;
DELIMITER $$
CREATE PROCEDURE sp_return_book(
  IN p_borrow_id BIGINT, IN p_barcode VARCHAR(30), IN p_condition VARCHAR(10),
  IN p_operator INT, OUT p_msg VARCHAR(200)
)
BEGIN
  DECLARE v_reader VARCHAR(20);
  DECLARE v_type INT;
  DECLARE v_due DATE;
  DECLARE v_price DECIMAL(10,2);
  DECLARE v_amount DECIMAL(10,2) DEFAULT 0;
  DECLARE v_paid VARCHAR(10);
  DECLARE v_status VARCHAR(20);
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;

  START TRANSACTION;
  IF p_condition IS NULL OR p_condition NOT IN ('完好','损坏','丢失') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='请选择图书完整性检查结果';
  END IF;
  -- 流水和条码同时匹配，防止旧表单误还同一册的下一笔借阅。
  SELECT b.reader_id, r.type_id, b.due_date, t.price INTO v_reader, v_type, v_due, v_price
    FROM borrow_record b JOIN reader r ON r.reader_id=b.reader_id
    JOIN book_copy c ON c.barcode=b.barcode JOIN book_title t ON t.isbn=c.isbn
   WHERE b.borrow_id=p_borrow_id AND b.barcode=p_barcode AND b.status IN ('借出','逾期')
     AND b.return_date IS NULL AND c.status='BORROWED' FOR UPDATE;
  IF v_reader IS NULL THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='未找到匹配的在借记录，请重新扫描条码';
  END IF;

  -- 已开单按原单结清。跨天办理时已缴单不再计费，赔偿单不抵扣逾期款。
  SELECT status INTO v_paid FROM fine
   WHERE borrow_id=p_borrow_id AND violation='逾期' FOR UPDATE;
  IF v_paid IS NULL AND v_due<CURDATE() THEN
    SET v_amount=fn_calc_penalty(v_type, '逾期', DATEDIFF(CURDATE(),v_due), v_price);
    IF v_amount>0 THEN
      INSERT INTO fine(reader_id,borrow_id,amount,violation) VALUES(v_reader,p_borrow_id,v_amount,'逾期');
      CALL sp_log_operation(p_operator,'流通.逾期开单','fine',LAST_INSERT_ID(),'SUCCESS',
                            CONCAT('借阅 ',p_borrow_id,'，应缴 ',v_amount,' 元'));
      SET v_paid='未缴';
    END IF;
  END IF;
  IF v_paid='未缴' THEN
    -- 只保留待缴单，不改变借阅和单册状态。
    COMMIT;
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='该笔借阅有未缴逾期罚款，请登记缴费后再确认归还';
  END IF;

  SET v_status=CASE p_condition WHEN '完好' THEN 'PENDING_STORAGE'
                              WHEN '损坏' THEN 'PENDING_REPAIR' ELSE 'LOST' END;
  IF p_condition<>'完好' THEN
    SET v_amount=fn_calc_penalty(v_type,p_condition,1,v_price);
    IF v_amount>0 THEN
      INSERT INTO fine(reader_id,borrow_id,amount,violation)
      VALUES(v_reader,p_borrow_id,v_amount,p_condition);
    END IF;
  END IF;
  UPDATE borrow_record SET status='已还', return_date=CURDATE(), return_condition=p_condition
   WHERE borrow_id=p_borrow_id;
  UPDATE book_copy SET status=v_status, shelf_id=NULL WHERE barcode=p_barcode;
  SET p_msg=CONCAT('还书成功，', CASE p_condition WHEN '完好' THEN '待入库'
                     WHEN '损坏' THEN '待修复' ELSE '已登记丢失' END,
                     IF(v_amount>0, CONCAT('，待缴赔偿 ',v_amount,' 元'),''));
  CALL sp_log_operation(p_operator,'流通.还书','borrow_record',p_borrow_id,'SUCCESS',CONCAT(p_barcode,' ',p_msg));
  COMMIT;
END$$

CREATE PROCEDURE sp_pay_fine(
  IN p_fine_id BIGINT, IN p_method VARCHAR(10), IN p_operator INT, OUT p_msg VARCHAR(200)
)
BEGIN
  DECLARE EXIT HANDLER FOR SQLEXCEPTION
  BEGIN
    ROLLBACK;
    RESIGNAL;
  END;
  START TRANSACTION;
  IF p_method IS NULL OR p_method NOT IN ('现金','扫码','校园卡') THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='缴费方式无效';
  END IF;
  UPDATE fine SET paid_amount=amount, status='已缴', pay_method=p_method,
                  paid_at=NOW(), operator_id=p_operator
   WHERE fine_id=p_fine_id AND status='未缴';
  IF ROW_COUNT()<>1 THEN
    SIGNAL SQLSTATE '45000' SET MESSAGE_TEXT='罚款单不存在或已缴清，不能重复登记';
  END IF;
  CALL sp_log_operation(p_operator,'流通.缴费','fine',p_fine_id,'SUCCESS',CONCAT('结清方式 ',p_method));
  COMMIT;
  SET p_msg='登记缴费成功，原罚款单已结清';
END$$
DELIMITER ;

GRANT EXECUTE ON PROCEDURE libdb.sp_return_book TO 'r_reader_clerk';
GRANT EXECUTE ON PROCEDURE libdb.sp_pay_fine TO 'r_reader_clerk';
