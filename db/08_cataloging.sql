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
