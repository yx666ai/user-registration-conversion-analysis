-- 模块 2：首次曝光后 7*24 小时内的严格顺序漏斗。
-- 一人一个首触漏斗；设备/渠道固定为首次曝光的归因维度。
-- 不要求四个行为相邻：允许中间浏览；要求时间严格递增。
CREATE OR REPLACE TABLE funnel_candidates AS
WITH first_exposure AS (
    SELECT user_id,event_time AS exposure_time,device,channel,path_step AS exposure_step
    FROM event_paths WHERE event_name='exposure'
    QUALIFY ROW_NUMBER() OVER(PARTITION BY user_id ORDER BY event_time,event_id)=1
)
SELECT f.*, f.exposure_time + INTERVAL 7 DAY <= c.observation_end AS is_mature
FROM first_exposure f CROSS JOIN analysis_config c
LEFT JOIN user_signups s USING(user_id)
WHERE f.exposure_time >= c.cohort_start
  AND (s.signup_time IS NULL OR s.signup_time > f.exposure_time);

CREATE OR REPLACE TABLE funnel_users AS
WITH clicked AS (
    SELECT f.*, MIN(e.event_time) AS click_time
    FROM funnel_candidates f LEFT JOIN event_paths e
      ON e.user_id=f.user_id AND e.event_name='click'
     AND e.path_step>f.exposure_step AND e.event_time>f.exposure_time
     AND e.event_time<f.exposure_time+INTERVAL 7 DAY
    WHERE f.is_mature
    GROUP BY ALL
), registered AS (
    -- 只认真正的首次注册，不用重复 register 事件修补逆序路径。
    SELECT f.*, CASE WHEN s.signup_time>f.click_time
          AND s.signup_time<f.exposure_time+INTERVAL 7 DAY THEN s.signup_time END AS register_time
    FROM clicked f LEFT JOIN user_signups s USING(user_id)
)
SELECT f.*, MIN(e.event_time) AS activation_time
FROM registered f LEFT JOIN events e
  ON e.user_id=f.user_id AND e.event_name='activate'
 AND e.event_time>f.register_time AND e.event_time<f.exposure_time+INTERVAL 7 DAY
GROUP BY ALL;

CREATE OR REPLACE TABLE funnel_summary AS
WITH counts AS (
    SELECT CASE WHEN GROUPING(device)=0 THEN 'device'
                WHEN GROUPING(channel)=0 THEN 'channel' ELSE 'all' END AS segment_type,
           CASE WHEN GROUPING(device)=0 THEN device
                WHEN GROUPING(channel)=0 THEN channel ELSE 'ALL' END AS segment,
           COUNT(*) AS exposure_uv,COUNT(click_time) AS click_uv,
           COUNT(register_time) AS register_uv,COUNT(activation_time) AS activate_uv
    FROM funnel_users GROUP BY GROUPING SETS((),(device),(channel))
), steps AS (
    SELECT segment_type,segment,1 AS step,'曝光' AS step_name,exposure_uv AS users FROM counts
    UNION ALL SELECT segment_type,segment,2,'点击',click_uv FROM counts
    UNION ALL SELECT segment_type,segment,3,'注册',register_uv FROM counts
    UNION ALL SELECT segment_type,segment,4,'首次激活',activate_uv FROM counts
), denominators AS (
    SELECT *, LAG(users) OVER(PARTITION BY segment_type,segment ORDER BY step) AS previous_users,
           FIRST_VALUE(users) OVER(PARTITION BY segment_type,segment ORDER BY step) AS entry_users
    FROM steps
)
SELECT *, users*1.0/NULLIF(previous_users,0) AS step_conversion,
       1-users*1.0/NULLIF(previous_users,0) AS step_loss_rate,
       previous_users-users AS lost_users,
       users*1.0/NULLIF(entry_users,0) AS cumulative_conversion
FROM denominators ORDER BY segment_type,segment,step;

-- 同时看流失率与流失人数；不能只优化小样本高流失切片。
SELECT * FROM funnel_summary ORDER BY segment_type,segment,step;
