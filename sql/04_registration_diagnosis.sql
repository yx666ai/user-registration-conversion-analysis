-- 从“Android 流失高”继续定位“版本×验证码步骤×耗时×重试”。
-- 验证结果必须与同用户、同 session、同 attempt 的请求关联，杜绝跨次错配。
CREATE OR REPLACE TABLE sms_requests AS
SELECT user_id,session_id,attempt_id,MIN(event_time) AS requested_at,
       COUNT(*) AS request_events FROM events WHERE event_name='sms_request' GROUP BY ALL;
SELECT CASE WHEN COUNT(*)>0 THEN error('同 attempt_id 重复请求，请先核实请求粒度') ELSE 'ok' END
FROM sms_requests WHERE request_events>1;
CREATE OR REPLACE TABLE sms_attempts AS
WITH outcomes AS (
 SELECT r.*,MIN(e.event_time) FILTER(WHERE e.event_name='sms_verified') AS verified_at,
        MIN(e.event_time) FILTER(WHERE e.event_name='sms_error') AS first_error_at
 FROM sms_requests r LEFT JOIN events e
 ON e.user_id=r.user_id AND e.session_id=r.session_id AND e.attempt_id=r.attempt_id
 AND e.event_name IN ('sms_verified','sms_error') AND e.event_time>r.requested_at
 AND e.event_time<r.requested_at+INTERVAL 24 HOUR GROUP BY ALL
)
SELECT o.*,e.error_code FROM outcomes o LEFT JOIN events e
 ON e.user_id=o.user_id AND e.session_id=o.session_id AND e.attempt_id=o.attempt_id
 AND e.event_name='sms_error' AND e.event_time=o.first_error_at
QUALIFY ROW_NUMBER() OVER(PARTITION BY o.user_id,o.session_id,o.attempt_id ORDER BY e.event_id)=1;

CREATE OR REPLACE TABLE registration_users AS
WITH clicked AS (
 SELECT f.user_id,f.exposure_time,f.click_time,e.device,e.channel,e.app_version,e.session_id,
        CASE WHEN f.click_time<c.current_start THEN 'baseline'
             WHEN f.click_time<c.comparison_end THEN 'current' ELSE 'later' END AS period
 FROM funnel_users f JOIN events e ON e.user_id=f.user_id AND e.event_name='click' AND e.event_time=f.click_time
 CROSS JOIN analysis_config c
 QUALIFY ROW_NUMBER() OVER(PARTITION BY f.user_id ORDER BY e.event_id)=1
), forms AS (
 SELECT c.*,MIN(e.event_time) AS form_time FROM clicked c LEFT JOIN events e
 ON e.user_id=c.user_id AND e.session_id=c.session_id AND e.event_name='register_form_view'
 AND e.event_time>c.click_time AND e.event_time<c.click_time+INTERVAL 24 HOUR GROUP BY ALL
), requests AS (
 SELECT f.*,MIN(a.requested_at) AS request_time,
        MIN(a.verified_at) FILTER(WHERE a.verified_at<f.click_time+INTERVAL 24 HOUR) AS verified_time,
        COUNT(a.attempt_id) AS request_attempts,
        MIN(a.first_error_at) AS first_error_time,
        MAX(CASE WHEN a.error_code='SMS_TIMEOUT' THEN 1 ELSE 0 END) AS had_timeout
 FROM forms f LEFT JOIN sms_attempts a ON a.user_id=f.user_id AND a.session_id=f.session_id
 AND a.requested_at>f.form_time AND a.requested_at<f.click_time+INTERVAL 24 HOUR GROUP BY ALL
)
SELECT r.*,CASE WHEN s.signup_time>r.verified_time AND s.signup_time<r.click_time+INTERVAL 24 HOUR
               AND EXISTS(SELECT 1 FROM events se WHERE se.user_id=r.user_id
                   AND se.session_id=r.session_id AND se.event_name='register' AND se.event_time=s.signup_time)
               THEN s.signup_time END AS register_time
FROM requests r LEFT JOIN user_signups s USING(user_id);

-- 只用预先指定的 current 期定位问题，避免实验干预污染诊断。
CREATE OR REPLACE TABLE registration_steps AS
WITH counts AS (
 SELECT device,app_version,channel,COUNT(*) AS clicks,COUNT(form_time) AS forms,
 COUNT(request_time) AS requests,COUNT(verified_time) AS verifies,COUNT(register_time) AS registers
 FROM registration_users WHERE period='current'
 GROUP BY GROUPING SETS((device,app_version,channel),(device,app_version))
), clean AS (
 SELECT device,app_version,COALESCE(channel,'ALL') AS channel,* EXCLUDE(device,app_version,channel) FROM counts
), steps AS (
 SELECT device,app_version,channel,1 AS step,'点击' AS step_name,clicks AS users FROM clean
 UNION ALL SELECT device,app_version,channel,2,'表单展示',forms FROM clean
 UNION ALL SELECT device,app_version,channel,3,'验证码请求',requests FROM clean
 UNION ALL SELECT device,app_version,channel,4,'验证成功',verifies FROM clean
 UNION ALL SELECT device,app_version,channel,5,'注册成功',registers FROM clean
)
SELECT *,LAG(users) OVER w AS previous_users,
 users*1.0/NULLIF(LAG(users) OVER w,0) AS step_conversion,
 LAG(users) OVER w-users AS lost_users
FROM steps WINDOW w AS(PARTITION BY device,app_version,channel ORDER BY step);

CREATE OR REPLACE TABLE registration_diagnostics AS
SELECT device,app_version,COUNT(*) AS click_users,COUNT(request_time) AS request_users,
 COUNT(verified_time) AS verified_users,COUNT(register_time) AS registered_users,
 COUNT(verified_time)*1.0/NULLIF(COUNT(request_time),0) AS request_to_verify,
 COUNT(*) FILTER(WHERE first_error_time IS NOT NULL) AS error_users,
 SUM(had_timeout) AS timeout_users,
 SUM(had_timeout)*1.0/NULLIF(COUNT(*) FILTER(WHERE first_error_time IS NOT NULL),0) AS timeout_share_of_errors,
 COUNT(*) FILTER(WHERE request_attempts>=2) AS retry_users,
 COUNT(*) FILTER(WHERE request_attempts>=2 AND verified_time IS NOT NULL) AS retry_recovered_users,
 QUANTILE_CONT(DATE_DIFF('second',request_time,verified_time),.5) AS verify_p50_seconds,
 QUANTILE_CONT(DATE_DIFF('second',request_time,verified_time),.9) AS verify_p90_seconds,
 QUANTILE_CONT(DATE_DIFF('second',click_time,register_time),.9) AS register_p90_seconds
FROM registration_users WHERE period='current' GROUP BY device,app_version;

-- 同渠道内比较 v2/v1，减少渠道结构解释；仍不是随机版本因果效果。
CREATE OR REPLACE TABLE version_channel_comparison AS
SELECT device,channel,app_version,COUNT(*) AS click_users,COUNT(request_time) AS request_users,
 COUNT(verified_time) AS verified_users,
 COUNT(verified_time)*1.0/NULLIF(COUNT(request_time),0) AS verification_rate
FROM registration_users WHERE period='current' GROUP BY device,channel,app_version;

-- 明确记录“有请求无终态”，不自动命名为短信超时。
CREATE OR REPLACE TABLE registration_instrumentation_audit AS
SELECT 'requests_without_terminal' AS check_name,COUNT(*) AS row_count FROM sms_attempts
WHERE verified_at IS NULL AND first_error_at IS NULL
UNION ALL SELECT 'orphan_or_out_of_order_outcomes',COUNT(*) FROM events e
WHERE e.event_name IN ('sms_verified','sms_error') AND NOT EXISTS (
 SELECT 1 FROM sms_requests r WHERE r.user_id=e.user_id AND r.session_id=e.session_id
 AND r.attempt_id=e.attempt_id AND e.event_time>r.requested_at
 AND e.event_time<r.requested_at+INTERVAL 24 HOUR);
