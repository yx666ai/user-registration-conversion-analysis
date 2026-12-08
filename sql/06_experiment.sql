-- 实验直接验证前面的注册诊断：Android v2 点击注册入口时，按用户 1:1 分流。
-- 主指标=24h注册用户/全部分组用户；不排除没看到表单、没请求验证码的用户。
CREATE OR REPLACE TABLE experiment_assignment_audit AS
SELECT e.user_id,COUNT(DISTINCT variant) AS variants FROM events e CROSS JOIN analysis_config c
WHERE event_name='experiment_assign' AND e.experiment_id=c.experiment_id GROUP BY e.user_id;
SELECT CASE WHEN COUNT(*)>0 THEN error('用户跨组，停止实验') ELSE 'ok' END
FROM experiment_assignment_audit WHERE variants<>1;
SELECT CASE WHEN COUNT(*)>0 THEN error('实验分组行被拒绝，停止实验') ELSE 'ok' END
FROM rejected_events WHERE event_name='experiment_assign';
CREATE OR REPLACE TABLE experiment_assignments AS
SELECT e.user_id,e.variant,e.event_time AS assigned_at,e.device,e.channel,e.app_version,e.session_id
FROM events e CROSS JOIN analysis_config c
WHERE e.event_name='experiment_assign' AND e.experiment_id=c.experiment_id
QUALIFY ROW_NUMBER() OVER(PARTITION BY e.user_id ORDER BY e.event_time,e.event_id)=1;
CREATE OR REPLACE TABLE experiment_population AS
SELECT a.*,a.assigned_at+INTERVAL 14 DAY<=c.observation_end AS is_mature,
       s.signup_time,c.experiment_id,
       (SELECT MIN(event_time) FROM events e WHERE e.user_id=a.user_id
        AND e.session_id=a.session_id AND e.event_name='click' AND e.event_time<=a.assigned_at) AS preceding_click
FROM experiment_assignments a CROSS JOIN analysis_config c LEFT JOIN user_signups s USING(user_id)
WHERE a.assigned_at>=c.experiment_start AND a.assigned_at<c.enrollment_end;
SELECT CASE WHEN COUNT(*)>0 THEN error('入组条件或分组时序不符合预设，请检查原始日志') ELSE 'ok' END
FROM experiment_population a WHERE device<>'Android' OR app_version<>'v2' OR preceding_click IS NULL
 OR assigned_at>=preceding_click+INTERVAL 5 MINUTE
 OR signup_time<=assigned_at OR EXISTS(
 SELECT 1 FROM events e WHERE e.user_id=a.user_id AND e.session_id=a.session_id
 AND e.event_name='register_form_view' AND e.event_time<=a.assigned_at);
SELECT CASE WHEN COUNT(*)>0 THEN error('实验标签不一致，需检查污染') ELSE 'ok' END
FROM events e JOIN experiment_population a USING(user_id)
WHERE e.experiment_id=a.experiment_id AND e.variant IS DISTINCT FROM a.variant;

CREATE OR REPLACE TABLE experiment_users AS
SELECT a.*,
 CASE WHEN signup_time>assigned_at AND signup_time<assigned_at+INTERVAL 24 HOUR THEN 1 ELSE 0 END AS registered_24h,
 MAX(CASE WHEN e.event_name='activate' AND e.event_time>signup_time
           AND signup_time>assigned_at AND e.event_time<assigned_at+INTERVAL 24 HOUR THEN 1 ELSE 0 END) AS activated_24h,
 MAX(CASE WHEN e.event_name IN ('login','view','publish','share','activate')
           AND e.event_time>=assigned_at+INTERVAL 7 DAY THEN 1 ELSE 0 END) AS retained_w1
FROM experiment_population a LEFT JOIN events e ON e.user_id=a.user_id
 AND e.event_time>=a.assigned_at AND e.event_time<a.assigned_at+INTERVAL 14 DAY GROUP BY ALL;
CREATE OR REPLACE TABLE experiment_summary AS
SELECT variant,COUNT(*) AS assigned_users,COUNT(*) FILTER(WHERE is_mature) AS eligible_users,
 SUM(registered_24h) FILTER(WHERE is_mature) AS registered_users,
 SUM(activated_24h) FILTER(WHERE is_mature) AS activated_users,
 SUM(retained_w1) FILTER(WHERE is_mature) AS retained_users,
 AVG(registered_24h) FILTER(WHERE is_mature) AS registration_rate,
 AVG(activated_24h) FILTER(WHERE is_mature) AS activation_rate,
 AVG(retained_w1) FILTER(WHERE is_mature) AS w1_retention FROM experiment_users GROUP BY variant;
CREATE OR REPLACE TABLE experiment_effects AS
WITH metrics AS (
 SELECT variant,'registration_24h' AS metric,eligible_users AS n,registered_users AS successes FROM experiment_summary
 UNION ALL SELECT variant,'activation_24h',eligible_users,activated_users FROM experiment_summary
 UNION ALL SELECT variant,'w1_retention',eligible_users,retained_users FROM experiment_summary
), paired AS (
 SELECT c.metric,c.n AS n_control,t.n AS n_treatment,c.successes AS x_control,t.successes AS x_treatment,
 c.successes*1.0/NULLIF(c.n,0) AS p_control,t.successes*1.0/NULLIF(t.n,0) AS p_treatment,
 (c.successes+t.successes)*1.0/NULLIF(c.n+t.n,0) AS pooled_p
 FROM metrics c JOIN metrics t ON c.metric=t.metric AND c.variant='control' AND t.variant='treatment'
), effects AS (
 SELECT *,p_treatment-p_control AS absolute_lift,(p_treatment-p_control)/NULLIF(p_control,0) AS relative_lift,
 SQRT(pooled_p*(1-pooled_p)*(1.0/NULLIF(n_control,0)+1.0/NULLIF(n_treatment,0))) AS se_null,
 SQRT(p_control*(1-p_control)/NULLIF(n_control,0)+p_treatment*(1-p_treatment)/NULLIF(n_treatment,0)) AS se_diff
 FROM paired
)
SELECT *,absolute_lift/NULLIF(se_null,0) AS z_score,
 absolute_lift-1.95996398454*se_diff AS ci95_low,
 absolute_lift+1.95996398454*se_diff AS ci95_high FROM effects;

-- 分组前渠道/曝光到点击耗时用于检查基线平衡；它们不是处理后的结果。
CREATE OR REPLACE TABLE experiment_balance AS
SELECT a.variant,a.channel,COUNT(*) AS users,
 COUNT(*)*1.0/SUM(COUNT(*)) OVER(PARTITION BY a.variant) AS channel_share,
 AVG(DATE_DIFF('second',f.exposure_time,a.preceding_click)) AS pre_click_seconds
FROM experiment_population a LEFT JOIN funnel_candidates f USING(user_id) GROUP BY a.variant,a.channel;
