-- ID 一律字符串；非法行隔离；只去 event_id 完全重复的重试。
CREATE OR REPLACE TABLE raw_events AS
SELECT * FROM read_csv('data/events.csv',header=true,all_varchar=true);
CREATE OR REPLACE TABLE staged_events AS
WITH cleaned AS (
 SELECT NULLIF(TRIM(event_id),'') AS event_id,NULLIF(TRIM(user_id),'') AS user_id,
        NULLIF(TRIM(event_name),'') AS event_name,TRY_CAST(event_time AS TIMESTAMP) AS event_time,
        COALESCE(NULLIF(TRIM(device),''),'unknown') AS device,
        COALESCE(NULLIF(TRIM(channel),''),'unknown') AS channel,
        COALESCE(NULLIF(TRIM(app_version),''),'unknown') AS app_version,
        NULLIF(TRIM(session_id),'') AS session_id,NULLIF(TRIM(attempt_id),'') AS attempt_id,
        NULLIF(TRIM(error_code),'') AS error_code,NULLIF(TRIM(experiment_id),'') AS experiment_id,
        NULLIF(TRIM(variant),'') AS variant FROM raw_events
)
SELECT e.*,CASE
 WHEN event_id IS NULL OR user_id IS NULL OR session_id IS NULL THEN 'missing_id'
 WHEN event_time IS NULL THEN 'invalid_time'
 WHEN event_name IS NULL OR event_name NOT IN
  ('exposure','click','register_form_view','sms_request','sms_verified','sms_error',
   'register','activate','login','view','publish','share','experiment_assign') THEN 'unknown_event'
 WHEN event_name IN ('sms_request','sms_verified','sms_error') AND attempt_id IS NULL THEN 'missing_attempt'
 WHEN event_name='sms_error' AND error_code IS NULL THEN 'missing_error_code'
 WHEN event_name='experiment_assign' AND
  (e.experiment_id IS NULL OR variant IS NULL OR variant NOT IN ('control','treatment')) THEN 'invalid_assignment'
 WHEN event_time<data_start OR event_time>=observation_end THEN 'outside_coverage'
 ELSE 'valid' END AS row_status
FROM cleaned e CROSS JOIN analysis_config;
CREATE OR REPLACE TABLE rejected_events AS SELECT * FROM staged_events WHERE row_status<>'valid';
CREATE OR REPLACE TABLE conflicting_event_ids AS
SELECT event_id,COUNT(*) AS versions FROM
 (SELECT DISTINCT * EXCLUDE(row_status) FROM staged_events WHERE row_status='valid')
GROUP BY event_id HAVING COUNT(*)>1;
SELECT CASE WHEN COUNT(*)>0 THEN error('event_id 内容冲突') ELSE 'ok' END FROM conflicting_event_ids;
CREATE OR REPLACE TABLE events AS
SELECT * EXCLUDE(row_status,rn) FROM (
 SELECT *,ROW_NUMBER() OVER(PARTITION BY event_id ORDER BY event_time) AS rn
 FROM staged_events WHERE row_status='valid'
) WHERE rn=1;
CREATE OR REPLACE TABLE data_quality_summary AS
SELECT 'raw_rows' AS check_name,COUNT(*) AS row_count FROM raw_events
UNION ALL SELECT 'clean_rows',COUNT(*) FROM events
UNION ALL SELECT 'duplicate_rows_removed',
 (SELECT COUNT(*) FROM staged_events WHERE row_status='valid')-COUNT(*) FROM events
UNION ALL SELECT 'rejected_'||row_status,COUNT(*) FROM rejected_events GROUP BY row_status;
CREATE OR REPLACE TABLE event_paths AS
SELECT *,ROW_NUMBER() OVER(PARTITION BY user_id ORDER BY event_time,event_id) AS path_step,
 LAG(event_name) OVER(PARTITION BY user_id ORDER BY event_time,event_id) AS previous_event,
 LAG(event_time) OVER(PARTITION BY user_id ORDER BY event_time,event_id) AS previous_time FROM events;
CREATE OR REPLACE TABLE user_signups AS
SELECT user_id,event_time AS signup_time,CAST(event_time AS DATE) AS signup_date,
 CAST(DATE_TRUNC('month',event_time) AS DATE) AS cohort_month,device,channel
FROM events WHERE event_name='register'
QUALIFY ROW_NUMBER() OVER(PARTITION BY user_id ORDER BY event_time,event_id)=1;
CREATE OR REPLACE TABLE user_active_days AS
SELECT DISTINCT user_id,CAST(event_time AS DATE) AS active_date FROM events
WHERE event_name IN ('activate','login','view','publish','share');
