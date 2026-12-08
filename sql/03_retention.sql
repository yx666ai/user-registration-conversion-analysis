-- 模块 3：新增=首次注册；次周=D7-D13（不是 D1-D7）。
-- 以本地自然日计算，注册日为 D0。分母只含完整观察了 D13 的用户。
CREATE OR REPLACE TABLE weekly_retention_users AS
SELECT s.*,
       CAST(s.signup_date AS TIMESTAMP)+INTERVAL 14 DAY <= c.observation_end AS is_mature,
       MAX(CASE WHEN DATEDIFF('day',s.signup_date,a.active_date) BETWEEN 7 AND 13
                THEN 1 ELSE 0 END) AS retained_w1
FROM user_signups s CROSS JOIN analysis_config c
LEFT JOIN user_active_days a ON a.user_id=s.user_id
 AND a.active_date>=s.signup_date+INTERVAL 7 DAY
 AND a.active_date<s.signup_date+INTERVAL 14 DAY
WHERE s.signup_time>=c.cohort_start
GROUP BY ALL;

CREATE OR REPLACE TABLE weekly_retention AS
SELECT cohort_month,CASE WHEN GROUPING(channel)=1 THEN 'ALL' ELSE channel END AS channel,
       COUNT(*) AS signup_users,COUNT(*) FILTER(WHERE is_mature) AS eligible_users,
       SUM(retained_w1) FILTER(WHERE is_mature) AS retained_users,
       AVG(retained_w1) FILTER(WHERE is_mature) AS retention_rate
FROM weekly_retention_users GROUP BY GROUPING SETS((cohort_month),(cohort_month,channel))
ORDER BY cohort_month,channel;

-- 自连接注册事件与活跃事件。先压成一人一个活跃月，避免 PV 放大 UV。
CREATE OR REPLACE TABLE user_month_activity AS
SELECT DISTINCT s.user_id,s.cohort_month,s.channel,
       DATEDIFF('month',s.cohort_month,DATE_TRUNC('month',a.event_time)) AS month_number
FROM events s_event
JOIN user_signups s ON s.user_id=s_event.user_id AND s_event.event_name='register'
                  AND s_event.event_time=s.signup_time
JOIN events a ON a.user_id=s_event.user_id AND a.event_time>=s.signup_time
WHERE a.event_name IN ('login','view','publish','share','activate')
  AND s.signup_time >= (SELECT cohort_start FROM analysis_config);

CREATE OR REPLACE TABLE monthly_retention AS
WITH cohorts AS (
    SELECT cohort_month,channel,COUNT(*) AS cohort_users FROM user_signups
    WHERE signup_time >= (SELECT cohort_start FROM analysis_config)
    GROUP BY cohort_month,channel
), grid AS (
    SELECT c.*,r.month_number,
           c.cohort_month+(r.month_number+1)*INTERVAL 1 MONTH
             <= p.observation_end AS is_mature
    FROM cohorts c CROSS JOIN range(0,6) r(month_number) CROSS JOIN analysis_config p
), counts AS (
    SELECT g.*,COUNT(a.user_id) AS active_users
    FROM grid g LEFT JOIN user_month_activity a
      ON a.cohort_month=g.cohort_month AND a.channel=g.channel AND a.month_number=g.month_number
    GROUP BY ALL
), totals AS (
    SELECT cohort_month,CASE WHEN GROUPING(channel)=1 THEN 'ALL' ELSE channel END AS channel,
           month_number,is_mature,SUM(cohort_users) AS cohort_users,SUM(active_users) AS active_users
    FROM counts GROUP BY GROUPING SETS
      ((cohort_month,channel,month_number,is_mature),(cohort_month,month_number,is_mature))
)
SELECT cohort_month,channel,month_number,is_mature,cohort_users,
       CASE WHEN NOT is_mature THEN NULL WHEN month_number=0 THEN cohort_users ELSE active_users END AS retained_users,
       -- M0 约定为基准 100%，并非“注册月活跃率”。后续月份才是回访留存。
       CASE WHEN NOT is_mature THEN NULL WHEN month_number=0 THEN 1.0
            ELSE active_users*1.0/NULLIF(cohort_users,0) END AS retention_rate
FROM totals;

CREATE OR REPLACE TABLE retention_triangle AS
SELECT cohort_month,channel,MAX(cohort_users) AS cohort_users,
       MAX(retention_rate) FILTER(WHERE month_number=0) AS m0,
       MAX(retention_rate) FILTER(WHERE month_number=1) AS m1,
       MAX(retention_rate) FILTER(WHERE month_number=2) AS m2,
       MAX(retention_rate) FILTER(WHERE month_number=3) AS m3,
       MAX(retention_rate) FILTER(WHERE month_number=4) AS m4,
       MAX(retention_rate) FILTER(WHERE month_number=5) AS m5
FROM monthly_retention GROUP BY cohort_month,channel ORDER BY cohort_month,channel;

-- 汇总渠道仅比较同一组完整月份（M1 成熟）；逐月结果仍需一起解释，防止结构混杂。
CREATE OR REPLACE TABLE channel_retention_comparison AS
SELECT channel,SUM(cohort_users) AS eligible_users,SUM(retained_users) AS retained_users,
       SUM(retained_users)*1.0/NULLIF(SUM(cohort_users),0) AS m1_retention
FROM monthly_retention WHERE month_number=1 AND is_mature AND channel<>'ALL'
GROUP BY channel ORDER BY m1_retention DESC;

SELECT * FROM retention_triangle;
