-- 比较 Jan-Feb / Mar-Apr 的点击→24h注册率。权重=各设备点击用户占比。
-- 对称 Kitagawa 拆解，无残差：ΔR = ΣΔw*(r0+r1)/2 + ΣΔr*(w0+w1)/2。
-- “组内效应”仍包含版本、渠道、用户构成变化；不是设备的因果效果。
CREATE OR REPLACE TABLE period_device_rates AS
WITH counts AS (
 SELECT period,device,COUNT(*) AS click_users,COUNT(register_time) AS registered_users
 FROM registration_users WHERE period IN ('baseline','current') GROUP BY period,device
)
SELECT *,registered_users*1.0/click_users AS conversion,
 click_users*1.0/SUM(click_users) OVER(PARTITION BY period) AS device_weight FROM counts;

-- 不允许不存在的分层被当 0% 参与拆解；必须两期均有共同支持。
SELECT CASE WHEN COUNT(*)>0 THEN error('设备分层缺少共同支持，不能做精确拆解') ELSE 'ok' END
FROM (SELECT device,COUNT(DISTINCT period) AS periods FROM period_device_rates GROUP BY device HAVING periods<>2);
CREATE OR REPLACE TABLE mix_decomposition AS
SELECT b.device,b.click_users AS baseline_users,c.click_users AS current_users,
 b.device_weight AS w0,c.device_weight AS w1,b.conversion AS r0,c.conversion AS r1,
 (c.device_weight-b.device_weight)*(b.conversion+c.conversion)/2 AS structure_contribution,
 (c.conversion-b.conversion)*(b.device_weight+c.device_weight)/2 AS within_contribution
FROM period_device_rates b JOIN period_device_rates c USING(device)
WHERE b.period='baseline' AND c.period='current';
CREATE OR REPLACE TABLE mix_decomposition_summary AS
SELECT SUM(w0*r0) AS baseline_rate,SUM(w1*r1) AS current_rate,
 SUM(w1*r1)-SUM(w0*r0) AS total_change,
 SUM(structure_contribution) AS structure_change,SUM(within_contribution) AS within_change,
 -- 固定旧设备结构的标准化 current 转化率（另一种反事实描述，不与对称贡献混加）。
 SUM(w0*r1) AS current_rate_at_baseline_weights,
 SUM(w1*r1)-SUM(w0*r0)-SUM(structure_contribution)-SUM(within_contribution) AS residual
FROM mix_decomposition;
