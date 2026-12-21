-- =====================================================================
-- 图书管理系统 数据库设计  —— 01 表结构（DDL）
-- 题目：数据库课程设计 题目一 · 图书管理系统
-- 环境：MySQL 8.4.9 / utf8mb4
-- 模块：1读者管理 2采编管理 3流通管理 4查询统计与数据分析 5用户管理
-- =====================================================================
SET NAMES utf8mb4;
SET FOREIGN_KEY_CHECKS = 0;

DROP DATABASE IF EXISTS library_db;
CREATE DATABASE library_db
  DEFAULT CHARACTER SET utf8mb4
  DEFAULT COLLATE utf8mb4_0900_ai_ci;
USE library_db;

-- ---------------------------------------------------------------------
-- 5. 用户管理：系统用户账号（四类角色：系统管理员/读者/图书管理员/图书采编员）
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS sys_user;
CREATE TABLE sys_user (
  user_id      INT AUTO_INCREMENT COMMENT '用户ID' PRIMARY KEY,
  username     VARCHAR(50)  NOT NULL COMMENT '登录账号（全英文，唯一）',
  pwd          VARCHAR(64)  NOT NULL DEFAULT '123' COMMENT '登录密码（教学演示用明文，初始123）',
  role         ENUM('SYS_ADMIN','READER','LIBRARIAN','EDITOR') NOT NULL COMMENT '角色：系统管理员/读者/图书管理员/图书采编员',
  real_name    VARCHAR(50)  DEFAULT NULL COMMENT '真实姓名',
  status       TINYINT      NOT NULL DEFAULT 1 COMMENT '账号状态：1启用 0停用',
  reader_id    INT          DEFAULT NULL COMMENT '关联读者（读者角色才有）',
  last_login   DATETIME     DEFAULT NULL COMMENT '最近登录时间',
  created_at   DATETIME     NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '创建时间',
  UNIQUE KEY uk_username (username),
  CONSTRAINT ck_user_name CHECK (username REGEXP '^[A-Za-z][A-Za-z0-9_]{2,49}$')
) ENGINE=InnoDB COMMENT='系统用户账号表';

-- ---------------------------------------------------------------------
-- 1. 读者管理：读者类别（本校学生/本校教师/校外人员）
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS reader_category;
CREATE TABLE reader_category (
  cat_id         INT AUTO_INCREMENT COMMENT '类别ID' PRIMARY KEY,
  cat_code       CHAR(1)     NOT NULL COMMENT '类别码（借书证号中使用：1学生 2教师 3校外）',
  cat_name       VARCHAR(30) NOT NULL COMMENT '类别名称',
  valid_months   INT         NOT NULL DEFAULT 12 COMMENT '借书证有效期（月）',
  deposit        DECIMAL(8,2) NOT NULL DEFAULT 0 COMMENT '押金',
  UNIQUE KEY uk_cat_code (cat_code),
  UNIQUE KEY uk_cat_name (cat_name)
) ENGINE=InnoDB COMMENT='读者类别表';

-- ---------------------------------------------------------------------
-- 1. 读者管理：读者 / 借书证
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS reader;
CREATE TABLE reader (
  reader_id    INT AUTO_INCREMENT COMMENT '读者ID' PRIMARY KEY,
  card_no      VARCHAR(32) NOT NULL COMMENT '借书证号 BRW-<年份>-<类别>-<六位顺序号>',
  name         VARCHAR(50) NOT NULL COMMENT '姓名',
  gender       ENUM('男','女') DEFAULT '男' COMMENT '性别',
  id_card      VARCHAR(20)  DEFAULT NULL COMMENT '身份证号',
  phone        VARCHAR(20)  DEFAULT NULL COMMENT '联系电话',
  school_class VARCHAR(50)  DEFAULT NULL COMMENT '所在班级/院系（学生按班级统计用）',
  photo_path   VARCHAR(200) DEFAULT NULL COMMENT '借书证照片路径',
  cat_id       INT         NOT NULL COMMENT '读者类别',
  status       ENUM('NORMAL','LOST','STOPPED','EXPIRED') NOT NULL DEFAULT 'NORMAL'
               COMMENT '证状态：正常/已挂失/停止借阅/已到期停用',
  issue_date   DATE        NOT NULL COMMENT '发证日期',
  expire_date  DATE        NOT NULL COMMENT '有效期至（到期自动停用，管理员审核启用）',
  created_at   DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '建档时间',
  UNIQUE KEY uk_card_no (card_no),
  KEY idx_reader_cat (cat_id),
  KEY idx_reader_status (status),
  CONSTRAINT fk_reader_cat FOREIGN KEY (cat_id) REFERENCES reader_category (cat_id)
) ENGINE=InnoDB COMMENT='读者（借书证）表';

ALTER TABLE sys_user
  ADD CONSTRAINT fk_user_reader FOREIGN KEY (reader_id) REFERENCES reader (reader_id);

-- ---------------------------------------------------------------------
-- 1. 读者管理：借书证日常事务档案（办理/挂失/补办/停止借阅/启用/续期）
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS card_transaction;
CREATE TABLE card_transaction (
  trans_id     INT AUTO_INCREMENT COMMENT '事务ID' PRIMARY KEY,
  reader_id    INT         NOT NULL COMMENT '读者',
  trans_type   ENUM('ISSUE','LOSS','REISSUE','STOP','RESUME','RENEW') NOT NULL
               COMMENT '事务类型：发证/挂失/补办/停止借阅/启用/续期',
  old_card_no  VARCHAR(32) DEFAULT NULL COMMENT '原借书证号（补办时用）',
  new_card_no  VARCHAR(32) DEFAULT NULL COMMENT '新借书证号（补办时用）',
  trans_date   DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '办理时间',
  operator     INT         DEFAULT NULL COMMENT '经办系统管理员',
  remark       VARCHAR(200) DEFAULT NULL COMMENT '备注',
  KEY idx_ct_reader (reader_id),
  KEY idx_ct_date (trans_date),
  CONSTRAINT fk_ct_reader FOREIGN KEY (reader_id) REFERENCES reader (reader_id),
  CONSTRAINT fk_ct_operator FOREIGN KEY (operator) REFERENCES sys_user (user_id)
) ENGINE=InnoDB COMMENT='借书证事务档案表';

-- ---------------------------------------------------------------------
-- 2. 采编管理：图书分类（《中国图书分类号一览表》/ 中图法）
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS book_category;
CREATE TABLE book_category (
  cls_code   VARCHAR(20) NOT NULL COMMENT '分类号（中图法，如 TP311.13）' PRIMARY KEY,
  cls_name   VARCHAR(60) NOT NULL COMMENT '分类名称',
  parent_code VARCHAR(20) DEFAULT NULL COMMENT '上级分类号',
  cls_level  TINYINT     NOT NULL DEFAULT 2 COMMENT '分类层级',
  KEY idx_bc_parent (parent_code)
) ENGINE=InnoDB COMMENT='图书分类表（中图法）';

-- ---------------------------------------------------------------------
-- 2. 采编管理：书目（新书索引）
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS book_title;
CREATE TABLE book_title (
  isbn        VARCHAR(20) NOT NULL COMMENT 'ISBN号（书目标识）' PRIMARY KEY,
  title       VARCHAR(200) NOT NULL COMMENT '书名',
  author      VARCHAR(200) DEFAULT NULL COMMENT '作者',
  publisher   VARCHAR(100) DEFAULT NULL COMMENT '出版社',
  pub_date    DATE         DEFAULT NULL COMMENT '出版日期',
  cls_code    VARCHAR(20) NOT NULL COMMENT '分类号',
  price       DECIMAL(10,2) NOT NULL DEFAULT 0 COMMENT '图书单价（罚款/赔偿计算基准）',
  cover_path  VARCHAR(200) DEFAULT NULL COMMENT '封面照片路径',
  summary     VARCHAR(500) DEFAULT NULL COMMENT '内容简介',
  KEY idx_bt_cls (cls_code),
  KEY idx_bt_title (title),
  CONSTRAINT fk_bt_cls FOREIGN KEY (cls_code) REFERENCES book_category (cls_code)
) ENGINE=InnoDB COMMENT='书目表';

-- ---------------------------------------------------------------------
-- 2. 采编管理：馆分区（阅览室）
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS library_area;
CREATE TABLE library_area (
  area_id   INT AUTO_INCREMENT COMMENT '分区ID' PRIMARY KEY,
  area_code CHAR(2)     NOT NULL COMMENT '区编码',
  area_name VARCHAR(50) NOT NULL COMMENT '分区/阅览室名称',
  location  VARCHAR(100) DEFAULT NULL COMMENT '位置说明',
  UNIQUE KEY uk_area_code (area_code)
) ENGINE=InnoDB COMMENT='馆藏分区（阅览室）表';

-- ---------------------------------------------------------------------
-- 2. 采编管理：书架（按 区-架-层 编码）
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS shelf;
CREATE TABLE shelf (
  shelf_id  INT AUTO_INCREMENT COMMENT '书架ID' PRIMARY KEY,
  shelf_code VARCHAR(20) NOT NULL COMMENT '架位编码 区-架-层，如 A-01-2',
  area_id   INT         NOT NULL COMMENT '所属分区',
  rack_no   VARCHAR(10) NOT NULL COMMENT '架号',
  layer_no  VARCHAR(10) NOT NULL COMMENT '层号',
  capacity  INT         NOT NULL DEFAULT 100 COMMENT '容量（册）',
  UNIQUE KEY uk_shelf_code (shelf_code),
  CONSTRAINT fk_shelf_area FOREIGN KEY (area_id) REFERENCES library_area (area_id)
) ENGINE=InnoDB COMMENT='书架表';

-- ---------------------------------------------------------------------
-- 2. 采编管理：馆藏图书（每一本书一个馆藏号，流通标识）
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS book_copy;
CREATE TABLE book_copy (
  copy_id    INT AUTO_INCREMENT COMMENT '馆藏记录ID' PRIMARY KEY,
  hold_no    VARCHAR(32) NOT NULL COMMENT '馆藏号 CP-<年份>-<六位顺序号>',
  isbn       VARCHAR(20) NOT NULL COMMENT '所属书目ISBN',
  status     ENUM('ON_SHELF','BORROWED','RESERVED','PENDING_STORAGE','PENDING_SHELF','PENDING_REPAIR','REMOVED','LOST')
             NOT NULL DEFAULT 'ON_SHELF'
             COMMENT '状态：在架/借出/预约保留/下架注销/丢失/损坏待处理',
  shelf_id   INT         DEFAULT NULL COMMENT '所在书架（下架/借出可为NULL或保留原架）',
  entry_date DATE        NOT NULL COMMENT '入库日期',
  remark     VARCHAR(200) DEFAULT NULL COMMENT '备注',
  UNIQUE KEY uk_hold_no (hold_no),
  KEY idx_copy_isbn (isbn),
  KEY idx_copy_shelf (shelf_id),
  KEY idx_copy_status (status),
  CONSTRAINT fk_copy_title FOREIGN KEY (isbn) REFERENCES book_title (isbn),
  CONSTRAINT fk_copy_shelf FOREIGN KEY (shelf_id) REFERENCES shelf (shelf_id)
) ENGINE=InnoDB COMMENT='馆藏图书（单册）表';

-- ---------------------------------------------------------------------
-- 1. 读者管理：借阅/预约/罚款规则（读者类别 × 图书分类 组合）
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS borrow_rule;
CREATE TABLE borrow_rule (
  rule_id           INT AUTO_INCREMENT COMMENT '规则ID' PRIMARY KEY,
  cat_id            INT         NOT NULL COMMENT '读者类别',
  cls_code          VARCHAR(20) NOT NULL COMMENT '图书分类',
  can_borrow        TINYINT     NOT NULL DEFAULT 1 COMMENT '是否可借该类图书（借阅范围）',
  max_books         INT         NOT NULL DEFAULT 5 COMMENT '该类最多可借册数',
  borrow_days       INT         NOT NULL DEFAULT 30 COMMENT '该类最多可借天数',
  renew_times       INT         NOT NULL DEFAULT 1 COMMENT '可续借次数',
  max_reserve       INT         NOT NULL DEFAULT 2 COMMENT '该类最多可预约册数',
  reserve_keep_days INT         NOT NULL DEFAULT 7 COMMENT '预约到书保留天数（逾期重新回架）',
  fine_per_day      DECIMAL(8,2) NOT NULL DEFAULT 0.20 COMMENT '超期罚金：每天固定金额（元）',
  fine_price_ratio  DECIMAL(6,4) NOT NULL DEFAULT 0.0050 COMMENT '超期罚金：按图书单价比例×超期天数',
  fine_max_ratio    DECIMAL(6,2) NOT NULL DEFAULT 3.00 COMMENT '超期罚款上限（单价倍数）',
  damage_ratio      DECIMAL(6,4) NOT NULL DEFAULT 0.3000 COMMENT '损坏赔偿比例（占单价）',
  loss_ratio        DECIMAL(6,4) NOT NULL DEFAULT 2.0000 COMMENT '丢失赔偿比例（占单价）',
  stop_days_on_loss INT         NOT NULL DEFAULT 30 COMMENT '丢失后停止借阅天数（违规惩罚）',
  UNIQUE KEY uk_rule (cat_id, cls_code),
  CONSTRAINT fk_rule_cat FOREIGN KEY (cat_id) REFERENCES reader_category (cat_id),
  CONSTRAINT fk_rule_cls FOREIGN KEY (cls_code) REFERENCES book_category (cls_code)
) ENGINE=InnoDB COMMENT='借阅/预约/罚款规则表（读者类别×图书分类）';

-- ---------------------------------------------------------------------
-- 3. 流通管理：借阅记录（借书/还书/超期）
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS borrow_record;
CREATE TABLE borrow_record (
  borrow_id   INT AUTO_INCREMENT COMMENT '借阅记录ID' PRIMARY KEY,
  reader_id   INT         NOT NULL COMMENT '读者',
  copy_id     INT         NOT NULL COMMENT '馆藏单册',
  borrow_date DATE        NOT NULL COMMENT '借书日期',
  due_date    DATE        NOT NULL COMMENT '应还日期（系统自动生成）',
  return_date DATE        DEFAULT NULL COMMENT '实还日期',
  status      ENUM('BORROWING','RETURNED','OVERDUE','LOST') NOT NULL DEFAULT 'BORROWING'
              COMMENT '状态：在借/已还/超期未还/丢失',
  renew_times TINYINT     NOT NULL DEFAULT 0 COMMENT '已续借次数',
  fine_amount DECIMAL(10,2) NOT NULL DEFAULT 0.00 COMMENT '本次应缴罚款',
  operator    INT         DEFAULT NULL COMMENT '经办图书管理员',
  KEY idx_br_reader (reader_id),
  KEY idx_br_copy (copy_id),
  KEY idx_br_date (borrow_date),
  KEY idx_br_status (status),
  CONSTRAINT fk_br_reader FOREIGN KEY (reader_id) REFERENCES reader (reader_id),
  CONSTRAINT fk_br_copy   FOREIGN KEY (copy_id)   REFERENCES book_copy (copy_id),
  CONSTRAINT fk_br_operator FOREIGN KEY (operator) REFERENCES sys_user (user_id),
  CONSTRAINT ck_br_date CHECK (return_date IS NULL OR return_date >= borrow_date)
) ENGINE=InnoDB COMMENT='借阅记录表';

-- ---------------------------------------------------------------------
-- 3. 流通管理：罚款记录（超期/损坏/丢失）
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS fine_record;
CREATE TABLE fine_record (
  fine_id    INT AUTO_INCREMENT COMMENT '罚款ID' PRIMARY KEY,
  borrow_id  INT         DEFAULT NULL COMMENT '关联借阅记录',
  reader_id  INT         NOT NULL COMMENT '读者',
  fine_type  ENUM('OVERDUE','DAMAGE','LOSS') NOT NULL COMMENT '罚款类型：超期/损坏/丢失',
  amount     DECIMAL(10,2) NOT NULL DEFAULT 0.00 COMMENT '罚款金额',
  occur_date DATE        NOT NULL COMMENT '发生日期',
  paid       TINYINT     NOT NULL DEFAULT 0 COMMENT '是否已缴：0未缴 1已缴',
  pay_date   DATE        DEFAULT NULL COMMENT '缴纳日期',
  operator   INT         DEFAULT NULL COMMENT '经办图书管理员',
  remark     VARCHAR(200) DEFAULT NULL COMMENT '备注',
  KEY idx_fr_reader (reader_id),
  KEY idx_fr_date (occur_date),
  KEY idx_fr_operator (operator),
  CONSTRAINT fk_fr_borrow FOREIGN KEY (borrow_id) REFERENCES borrow_record (borrow_id),
  CONSTRAINT fk_fr_reader FOREIGN KEY (reader_id) REFERENCES reader (reader_id),
  CONSTRAINT fk_fr_operator FOREIGN KEY (operator) REFERENCES sys_user (user_id)
) ENGINE=InnoDB COMMENT='罚款记录表';

-- ---------------------------------------------------------------------
-- 3. 流通管理：图书损坏/丢失记录（含上次损坏记录查询）
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS damage_record;
CREATE TABLE damage_record (
  damage_id     INT AUTO_INCREMENT COMMENT '记录ID' PRIMARY KEY,
  copy_id       INT         NOT NULL COMMENT '馆藏单册',
  borrow_id     INT         DEFAULT NULL COMMENT '关联借阅记录',
  damage_type   ENUM('DAMAGE','LOSS') NOT NULL COMMENT '类型：损坏/丢失',
  degree        VARCHAR(30) DEFAULT NULL COMMENT '程度：轻微/中度/严重/遗失',
  handling      VARCHAR(100) DEFAULT NULL COMMENT '处理措施：按规则赔偿/修复后上架/注销下架',
  compensation  DECIMAL(10,2) NOT NULL DEFAULT 0.00 COMMENT '赔偿金额',
  record_date   DATE        NOT NULL COMMENT '记录日期',
  operator      INT         DEFAULT NULL COMMENT '经办人',
  remark        VARCHAR(200) DEFAULT NULL COMMENT '备注',
  KEY idx_dr_copy (copy_id),
  KEY idx_dr_date (record_date),
  CONSTRAINT fk_dr_copy FOREIGN KEY (copy_id) REFERENCES book_copy (copy_id),
  CONSTRAINT fk_dr_borrow FOREIGN KEY (borrow_id) REFERENCES borrow_record (borrow_id),
  CONSTRAINT fk_dr_operator FOREIGN KEY (operator) REFERENCES sys_user (user_id)
) ENGINE=InnoDB COMMENT='图书损坏/丢失记录表';

-- ---------------------------------------------------------------------
-- 2. 采编管理：新书预约（已出版未入库的新书）
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS reservation;
CREATE TABLE reservation (
  reserve_id   INT AUTO_INCREMENT COMMENT '预约ID' PRIMARY KEY,
  reader_id    INT         NOT NULL COMMENT '预约读者',
  isbn         VARCHAR(20) NOT NULL COMMENT '预约书目ISBN',
  apply_date   DATE        NOT NULL COMMENT '申请日期',
  status       ENUM('WAITING','NOTIFIED','PICKED','EXPIRED','CANCELLED') NOT NULL DEFAULT 'WAITING'
               COMMENT '状态：等待/已通知取书/已借走/逾期失效/已取消',
  notify_date  DATE        DEFAULT NULL COMMENT '到书通知日期',
  due_date     DATE        DEFAULT NULL COMMENT '取书截止日期（逾期重新回架）',
  priority     INT         NOT NULL DEFAULT 0 COMMENT '优先级（预约先后）',
  remark       VARCHAR(200) DEFAULT NULL COMMENT '提示信息（成功与否都要提示）',
  KEY idx_rv_reader (reader_id),
  KEY idx_rv_isbn (isbn),
  CONSTRAINT fk_rv_reader FOREIGN KEY (reader_id) REFERENCES reader (reader_id),
  CONSTRAINT fk_rv_isbn   FOREIGN KEY (isbn)      REFERENCES book_title (isbn)
) ENGINE=InnoDB COMMENT='新书预约表';

-- ---------------------------------------------------------------------
-- 2. 采编管理：书架变动备查档案（上架/移架/下架）
-- ---------------------------------------------------------------------
DROP TABLE IF EXISTS shelf_movement;
CREATE TABLE shelf_movement (
  move_id      INT AUTO_INCREMENT COMMENT '变动ID' PRIMARY KEY,
  copy_id      INT         NOT NULL COMMENT '馆藏单册',
  move_type    ENUM('PUT_ON','MOVE','TAKE_OFF') NOT NULL COMMENT '变动类型：上架/移架/下架',
  from_shelf_id INT        DEFAULT NULL COMMENT '原书架（上架时为NULL）',
  to_shelf_id  INT         DEFAULT NULL COMMENT '新书架（下架时为NULL）',
  move_date    DATETIME    NOT NULL DEFAULT CURRENT_TIMESTAMP COMMENT '变动时间',
  operator     INT         DEFAULT NULL COMMENT '经办采编员',
  remark       VARCHAR(200) DEFAULT NULL COMMENT '备注',
  KEY idx_sm_copy (copy_id),
  KEY idx_sm_date (move_date),
  CONSTRAINT fk_sm_copy FOREIGN KEY (copy_id) REFERENCES book_copy (copy_id),
  CONSTRAINT fk_sm_from FOREIGN KEY (from_shelf_id) REFERENCES shelf (shelf_id),
  CONSTRAINT fk_sm_to   FOREIGN KEY (to_shelf_id)   REFERENCES shelf (shelf_id),
  CONSTRAINT fk_sm_operator FOREIGN KEY (operator) REFERENCES sys_user (user_id)
) ENGINE=InnoDB COMMENT='书架变动备查档案表';

SET FOREIGN_KEY_CHECKS = 1;

-- 表清单概览
SELECT TABLE_NAME 表名, TABLE_COMMENT 说明, ENGINE 引擎
FROM information_schema.TABLES
WHERE TABLE_SCHEMA = 'library_db'
ORDER BY TABLE_NAME;
