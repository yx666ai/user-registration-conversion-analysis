-- 所有时间均为北京时间；观察截止不包含。先固定比较周期，再看结果。
CREATE OR REPLACE TABLE analysis_config AS
SELECT TIMESTAMP '2025-01-01' AS data_start,
       TIMESTAMP '2025-01-01' AS cohort_start,
       TIMESTAMP '2025-07-01' AS observation_end,
       TIMESTAMP '2025-01-01' AS baseline_start,
       TIMESTAMP '2025-03-01' AS current_start,
       TIMESTAMP '2025-05-01' AS comparison_end,
       'android_registration_v2' AS experiment_id,
       TIMESTAMP '2025-06-01' AS experiment_start,
       TIMESTAMP '2025-06-15' AS enrollment_end;
