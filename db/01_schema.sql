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
