-- 统一主线：入口点击 -> 24h注册 -> 24h首次价值 -> W1回访，分母始终是点击用户。
-- 留存窗口固定在点击后[7天,14天)；不要用注册成功后的用户筛选实验主指标。
CREATE OR REPLACE TABLE growth_quality_users AS
SELECT r.user_id,r.device,r.channel,r.app_version,r.period,r.click_time,r.register_time,
 r.click_time+INTERVAL 14 DAY<=c.observation_end AS is_mature,
 MIN(e.event_time) FILTER(WHERE e.event_name='activate' AND e.event_time>r.register_time
           AND e.event_time<r.click_time+INTERVAL 24 HOUR) AS activation_time,
 MAX(CASE WHEN e.event_name IN ('login','view','publish','share','activate')
           AND e.event_time>=r.click_time+INTERVAL 7 DAY THEN 1 ELSE 0 END) AS retained_w1
FROM registration_users r CROSS JOIN analysis_config c LEFT JOIN events e ON e.user_id=r.user_id
 AND e.event_time>=r.click_time AND e.event_time<r.click_time+INTERVAL 14 DAY GROUP BY ALL;
CREATE OR REPLACE TABLE growth_quality_summary AS
SELECT period,device,channel,COUNT(*) AS click_users,COUNT(register_time) AS registered_users,
 COUNT(activation_time) AS activated_users,SUM(retained_w1) AS retained_users,
 COUNT(register_time)*1.0/COUNT(*) AS registration_rate,
 COUNT(activation_time)*1.0/COUNT(*) AS activation_rate,AVG(retained_w1) AS w1_return_rate
FROM growth_quality_users WHERE is_mature AND period IN ('baseline','current')
GROUP BY period,device,channel;

-- 固定24h landmark后再观察W1；减少“看得越久越可能激活”的时间机会偏差。
-- 仅注册者中的相关性，不证明激活引导的因果效果。
CREATE OR REPLACE TABLE activation_retention_association AS
SELECT channel,CASE WHEN activation_time IS NULL THEN 'not_activated_24h' ELSE 'activated_24h' END AS early_state,
 COUNT(*) AS registered_users,SUM(retained_w1) AS retained_users,AVG(retained_w1) AS w1_retention
FROM growth_quality_users WHERE is_mature AND register_time IS NOT NULL AND period='current'
GROUP BY channel,early_state;
