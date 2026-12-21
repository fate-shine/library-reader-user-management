-- =============================================================
-- 图书管理系统 · 第一部分：读者管理与用户管理
-- 07 事务与业务规则测试脚本（每条 CALL 后 SELECT OUT 参数观察结果）
-- =============================================================
USE libdb;
SET NAMES utf8mb4;

-- ---------- 测试1：画像生成（借阅历史 → 画像 + 自动标签） ----------
CALL sp_refresh_profile('R20260001', @m); SELECT 'T1-画像-陈思远' AS 用例, @m AS 结果;
CALL sp_refresh_profile('R20260002', @m); SELECT 'T1-画像-林晓雨' AS 用例, @m AS 结果;
CALL sp_refresh_profile('R20260006', @m); SELECT 'T1-画像-吴雅琴' AS 用例, @m AS 结果;
CALL sp_refresh_profile('R20260010', @m); SELECT 'T1-画像-高梦琪' AS 用例, @m AS 结果;

-- ---------- 测试2：读者注册（事务：账号+读者+借书证） ----------
SET @h = 'pbkdf2:sha256:1000000$7OgEmT1iV078zZOP$eddcfe749e64bb4c6029c1dd5a69483b23f5279939c57478d55bc3d6d5c66d7b';
CALL sp_register_reader('王小明','男','计算机科学与技术学院','物联网工程','物联网251','2025010199','13912345678',1,@h,'王慧敏',@rid,@cno,@m);
SELECT 'T2-正常注册' AS 用例, @rid AS 读者编号, @cno AS 借书证号, @m AS 结果;
CALL sp_register_reader('王小明','男','计算机科学与技术学院','物联网工程','物联网251','2025010199','13912345678',1,@h,'王慧敏',@rid2,@cno2,@m2);
SELECT 'T2-重复注册(应拒绝)' AS 用例, @m2 AS 结果;

-- ---------- 测试3：借书证挂失 / 解挂 ----------
CALL sp_report_card_lost('C20260001','王慧敏','读者到馆报失',@m);
SELECT 'T3-挂失' AS 用例, @m AS 结果;
CALL sp_unreport_card('C20260001','王慧敏',@m);
SELECT 'T3-解挂' AS 用例, @m AS 结果;

-- ---------- 测试4：借书证补办（前置校验 + 旧证注销 + 新证启用） ----------
CALL sp_reissue_card('R20260003','王慧敏',@nc,@m);
SELECT 'T4-补办-有未还图书(应拒绝)' AS 用例, @nc AS 新证号, @m AS 结果;
CALL sp_reissue_card('R20260008','王慧敏',@nc,@m);
SELECT 'T4-补办-已还清(应成功)' AS 用例, @nc AS 新证号, @m AS 结果;
SELECT card_no AS 证号, status AS 状态, prev_card_no AS 旧证号 FROM library_card WHERE reader_id = 'R20260008';

-- ---------- 测试5：读者注销（有未还图书应拒绝；否则级联失效） ----------
CALL sp_deregister_reader('R20260002','王慧敏',@m);
SELECT 'T5-注销-有未还(应拒绝)' AS 用例, @m AS 结果;
CALL sp_deregister_reader(@rid,'王慧敏',@m);
SELECT 'T5-注销-无未还(应成功)' AS 用例, @m AS 结果;
SELECT r.reader_id AS 读者, r.status AS 读者状态, u.status AS 账号状态, c.status AS 借书证状态
  FROM reader r JOIN sys_user u ON u.user_id = r.user_id
  JOIN library_card c ON c.reader_id = r.reader_id
 WHERE r.reader_id = @rid;

-- ---------- 测试6：调整读者类型（借阅规则即时生效） ----------
CALL sp_change_reader_type('R20260001', 2, '王慧敏', @m);
SELECT 'T6-调整类型' AS 用例, @m AS 结果;
SELECT reader_id, type_name, max_borrow, max_days FROM v_reader_borrow_right WHERE reader_id = 'R20260001';

-- ---------- 测试7：角色分配（单个 + 批量） ----------
CALL sp_grant_role(5, 5, 'admin', @m);
SELECT 'T7-单用户分配已有角色' AS 用例, @m AS 结果;
CALL sp_batch_grant_role(3, '5,6,7', 'admin', @cnt, @m);
SELECT 'T7-批量分配流通管理员' AS 用例, @cnt AS 新增授权数, @m AS 结果;
SELECT user_id, COUNT(*) AS 角色数 FROM sys_user_role WHERE user_id IN (5,6,7) GROUP BY user_id;

-- ---------- 测试8：处罚规则函数 ----------
SELECT 'T8-罚款计算' AS 用例,
       fn_calc_penalty(1,'逾期',10,59.00)  AS 本科生逾期10天,
       fn_calc_penalty(1,'损坏',1,59.00)   AS 本科生损坏定价59元图书,
       fn_calc_penalty(4,'丢失',1,59.00)   AS 校外访客丢书,
       fn_calc_penalty(1,'逾期',1000,59.00) AS 本科生逾期1000天_封顶50;

-- ---------- 测试9：触发器保护（预期报错：内置角色不允许删除） ----------
-- DELETE FROM sys_role WHERE role_id = 1;
