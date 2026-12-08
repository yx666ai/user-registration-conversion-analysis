-- 数据层能运行不等于业务口径正确：以下不变量失败即回滚。
SELECT CASE WHEN COUNT(*)>0 THEN error('漏斗不单调') ELSE 'ok' END
FROM funnel_summary WHERE users>previous_users;
SELECT CASE WHEN COUNT(*)>0 THEN error('留存分子或成熟标志异常') ELSE 'ok' END
FROM monthly_retention WHERE retained_users>cohort_users OR (NOT is_mature AND retention_rate IS NOT NULL);
SELECT CASE WHEN COUNT(*)<>1 OR MAX(residual) IS NULL OR MAX(ABS(residual))>1e-10 THEN error('结构拆解不能对账') ELSE 'ok' END
FROM mix_decomposition_summary;
SELECT CASE WHEN COUNT(*)>0 THEN error('实验成功人数大于分母') ELSE 'ok' END
FROM experiment_summary WHERE registered_users>eligible_users OR activated_users>registered_users OR retained_users>eligible_users;
SELECT CASE WHEN COUNT(*)>0 THEN error('验证码埋点存在孤儿或逆序终态，先核对数据') ELSE 'ok' END
FROM registration_instrumentation_audit WHERE check_name='orphan_or_out_of_order_outcomes' AND row_count>0;
