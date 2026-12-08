"""报告数字由数据库生成，避免换数据后README继续引用旧结论。"""
from significance import plan_sample_size


def records(con,sql):
    cursor=con.execute(sql)
    return [dict(zip([d[0] for d in cursor.description],row)) for row in cursor.fetchall()]


def pct(value):
    return '—' if value is None else f'{value*100:.2f}%'


def pp(value):
    return '—' if value is None else f'{value*100:+.2f}pp'


def num(value):
    return '—' if value is None else f'{value:,.0f}'


def table(headers,rows):
    return '\n'.join(['|'+'|'.join(headers)+'|','|'+'|'.join(['---']*len(headers))+'|']
        +['|'+'|'.join(str(c) for c in row)+'|' for row in rows])


def build_report(con,effects):
    cfg=records(con,'SELECT * FROM analysis_config')[0]
    dq={r['check_name']:r['row_count'] for r in records(con,'SELECT * FROM data_quality_summary')}
    mix=records(con,'SELECT * FROM mix_decomposition_summary')[0]
    detail=records(con,'SELECT * FROM registration_diagnostics ORDER BY device,app_version')
    target=next((r for r in detail if r['device']=='Android' and r['app_version']=='v2'),None)
    exp={r['metric']:r for r in effects}
    primary=exp['registration_24h']
    guard=exp['w1_retention']
    primary_ok=primary['p_value'] is not None and primary['p_value']<.05 and primary['ci95_low']>=.08
    # 业务门槛为保守CI下界>=8pp；与“点估计>=8pp”明确不同。
    sample_ok=min(primary['n_control'],primary['n_treatment'])>=plan_sample_size()
    decision='满足示例的统计、样本与业务门槛，可提出分阶段放量候选方案' if primary_ok and guard['guardrail_lower_bound_pass'] and primary['srm_pass'] and sample_ok else '尚未同时满足示例的全部门槛，本轮作为探索结果；重新规划确认性验证'
    error_share=pct(target['timeout_share_of_errors']) if target else '无目标样本'
    rate=pct(target['request_to_verify']) if target else '无目标样本'
    sections=[f'''# 新用户增长质量诊断：从注册摩擦到实验验证

> 自动生成；全部数字直接取自 DuckDB。随附 CSV 为固定种子的模拟行为日志，不代表企业实绩。生成机制公开于 `scripts/generate_demo_data.py`，不通过更换种子追求显著性。

## 项目背景

分析新用户点击注册入口后，为何未能完成注册和首次价值行为；区分用户结构与流程问题，再评估 Android 注册验证流程优化是否改善增长质量。

## 数据与观察口径

数据覆盖 [{cfg['data_start']}, {cfg['observation_end']})，北京时间。原始事件 {num(dq['raw_rows'])} 行，清洗后 {num(dq['clean_rows'])} 行，完全重复上报移除 {num(dq['duplicate_rows_removed'])} 行，拒绝 {num(sum(v for k,v in dq.items() if k.startswith('rejected_')))} 行。
诊断比较期为 [{cfg['baseline_start']}, {cfg['current_start']}) 与 [{cfg['current_start']}, {cfg['comparison_end']})；实验入组期为 [{cfg['experiment_start']}, {cfg['enrollment_end']})。诊断和实验按时间隔离。首次注册历史完整、匿名身份打通及采集覆盖完整为数据契约前提。

## 三个核心发现与具体建议

|发现|证据|行动与验收|
|---|---|---|
|整体变化不能只看设备占比|点击→24h注册率 {pct(mix['baseline_rate'])}→{pct(mix['current_rate'])}，变化 {pp(mix['total_change'])}；结构贡献 {pp(mix['structure_change'])}，设备内贡献 {pp(mix['within_change'])}|先处理组内流程差异；同时监控设备与版本结构，不凭合并转化率归责渠道|
|Android v2 验证步骤是需优先核验的候选瓶颈|请求→验证成功率 {rate}；有错误用户中的超时占比 {error_share}；具体版本、渠道与耗时见下表|核查短信回执及客户端超时阈值；将到达状态提示、正确保留输入和重试路径作为一个流程方案验证，不能断言短信供应商就是原因|
|直接用同一注册问题做实验闭环|注册差值 {pp(primary['absolute_lift'])}；W1回访差值 {pp(guard['absolute_lift'])}；置信区间与门槛见实验表|{decision}；不能用注册提升替代回访质量判断|

## 1. 先确认流失发生在哪一步

总漏斗采用首次曝光起7×24小时，严格顺序“曝光→点击→首次注册→首次激活”；不要求相邻事件，已注册访客不算新增。设备/渠道固定为首次曝光，末期不足完整窗口的人不进分母。
''']
    funnel=records(con,"SELECT * FROM funnel_summary WHERE segment_type='all' ORDER BY step")
    sections.append(table(['步骤','用户','环节转化','流失人数','累计转化'],[
      [r['step_name'],num(r['users']),pct(r['step_conversion']),num(r['lost_users']),pct(r['cumulative_conversion'])] for r in funnel]))
    sections.append('''
进一步的注册诊断使用“首次点击→同一会话24h注册”，设备/版本/渠道固定在点击时；为与总漏斗保持同一基础样本，仍只取曝光7日成熟人群。它与总漏斗注册率的窗口及分母不同，不能直接混用。

## 2. 排除“只有设备占比变了”的解释

两期以点击用户为分母；采用对称 Kitagawa 拆解，设备内变化包括版本结构、渠道结构、用户构成及流程变化，不称为因果贡献。
''')
    sections.append(table(['设备','基线点击','当前点击','基线权重','当前权重','基线转化','当前转化','结构贡献','组内贡献'],[
       [r['device'],num(r['baseline_users']),num(r['current_users']),pct(r['w0']),pct(r['w1']),pct(r['r0']),pct(r['r1']),pp(r['structure_contribution']),pp(r['within_contribution'])]
       for r in records(con,'SELECT * FROM mix_decomposition ORDER BY device')]))
    sections.append(f"\n固定基线设备权重后，当前标准化转化率为 {pct(mix['current_rate_at_baseline_weights'])}；精确拆解残差 {mix['residual']:.3g}。两者是不同描述，不能将标准化差异与对称贡献混加。\n")
    sections.append('''## 3. 继续定位版本、验证步骤与重试

仅分析 current 期；每个请求用 user_id+session_id+attempt_id 连接自己的终态，避免第一次请求匹配第二次成功。
''')
    sections.append(table(['设备/版本','请求用户','验证用户','验证成功率','错误用户','超时用户','超时/错误','重试用户','重试后成功','验证P50秒','验证P90秒'],[
      [r['device']+'/'+r['app_version'],num(r['request_users']),num(r['verified_users']),pct(r['request_to_verify']),num(r['error_users']),num(r['timeout_users']),pct(r['timeout_share_of_errors']),num(r['retry_users']),num(r['retry_recovered_users']),num(r['verify_p50_seconds']),num(r['verify_p90_seconds'])] for r in detail]))
    sections.append('\n同渠道下的版本比较（只展示 Android，完整分步数据见 `output/registration_steps.csv`）：\n')
    sections.append(table(['渠道','版本','请求用户','验证成功用户','成功率'],[
      [r['channel'],r['app_version'],num(r['request_users']),num(r['verified_users']),pct(r['verification_rate'])]
      for r in records(con,"SELECT * FROM version_channel_comparison WHERE device='Android' ORDER BY channel,app_version")]))
    sections.append('''
耗时仅描述成功用户，并非全体等待时间分布；失败/退出者不能被当作0秒。重试恢复是描述性统计，主动重试人群有选择性，不能据此计算“强制重试”的增量效果。“客户端超时”也不能证明短信未到达；短信供应商回执、设备网络与日志上报延迟需另行核验。

建议将“验证状态可见、保留已填内容、允许安全重试”的流程作为一套组合方案；本实验只能识别整套方案效果，不能拆出其中每个改动的独立效果。

## 4. 注册之后，是否获得首次价值并回来

下表在同一批14日成熟点击用户上计算三个结果，避免注册分母、激活分母与回访分母漂移。首次价值定义为首次成功发布对应的 activate；它是价值代理指标，不代表内容质量。
''')
    bridge=records(con,"""SELECT period,SUM(click_users) AS n,SUM(registered_users)*1.0/SUM(click_users) AS reg,
      SUM(activated_users)*1.0/SUM(click_users) AS act,SUM(retained_users)*1.0/SUM(click_users) AS ret
      FROM growth_quality_summary GROUP BY period ORDER BY period""")
    sections.append(table(['时期','点击分母','24h注册','24h激活','点击后W1回访'],[
      [r['period'],num(r['n']),pct(r['reg']),pct(r['act']),pct(r['ret'])] for r in bridge]))
    sections.append('\n注册月 cohort 的自然月留存如下。M0=基准100%，M1=下个自然月回访，空白为未成熟；不是D30单日留存。\n')
    sections.append(table(['注册月','新增','M0','M1','M2','M3','M4','M5'],[
      [str(r['cohort_month'])[:7],num(r['cohort_users'])]+[pct(r[f'm{i}']) for i in range(6)]
      for r in records(con,"SELECT * FROM retention_triangle WHERE channel='ALL' ORDER BY cohort_month")]))
    sections.append('''
分渠道次周与逐月留存分别保留在 `weekly_retention.csv`、`monthly_retention.csv`。渠道曲线的比较应使用相同成熟cohort，不能把后期仅剩早期人群的合并曲线解释成生命周期衰减。
`activation_retention_association.csv` 使用点击后24h确定早期状态、再观察W1，仅用于生成候选假设，不能证明首次发布引导一定提升留存。

## 5. 用注册流程实验验证产品方案

人群：6月1—14日点击注册入口的未注册 Android v2 用户；用户随机1:1分组，分组先于表单展示。未展示表单、未请求验证码者仍留在原组，避免按处理后的行为筛选。
主指标是24h注册率，辅助指标为24h激活率，W1回访（分组后[7天,14天)）为护栏，三者均以全部14日成熟分组用户为分母。该W1与注册日D7—D13的cohort指标口径不同。
''')
    sections.append(table(['指标','对照x/n','实验x/n','绝对差','95%CI','原始P值','Holm P值'],[
      [r['metric'],f"{num(r['x_control'])}/{num(r['n_control'])} ({pct(r['p_control'])})",
       f"{num(r['x_treatment'])}/{num(r['n_treatment'])} ({pct(r['p_treatment'])})",pp(r['absolute_lift']),
       f"[{pp(r['ci95_low'])}, {pp(r['ci95_high'])}]",'不可用' if r['p_value'] is None else f"{r['p_value']:.4g}",
       '不可用' if r['p_holm'] is None else f"{r['p_holm']:.4g}"] for r in effects]))
    sections.append(f'''
SRM（预期1:1，阈值0.001）p={primary['srm_p_value']:.4f}；分组前渠道比例与曝光到点击耗时在 `experiment_balance.csv`。SRM通过不是可信度的充分条件，还应审阅埋点缺失与网络干扰。

**示例决策：{decision}。** 判断规则是主指标双侧p<0.05且95%CI下界达到+8pp、W1回访95%CI下界高于-2pp、SRM通过、每组人数达到计划。当前主指标门槛判定={primary_ok}，护栏判定={guard['guardrail_lower_bound_pass']}，样本计划达标={sample_ok}。这些是公开的演示规则，不声称已经真实预注册；单指标CI不是同时置信区间。

样本量计划示例：基线0.48、检测+8pp、双侧α=0.05、power=80%，近似每组需 {plan_sample_size()} 人。这是优效检验计划，不保证CI下界达到+8pp，也不保证-2pp留存非劣检验有足够power；正式方案需分别规划并取较大样本。基线0.48是独立计划假设，不从本次对照结果回填。固定入组期不足计划样本时，本轮作为探索，不以继续看p值的方式延长；样本不足不自动使固定时间检验的p值失效，但不满足本项目的确认性验收规则。

## 行动清单与结论边界

1. 产品运营与客户端先核验 Android v2 的分步日志和超时回执，确认是否存在真实流程异常；已有差异仅支持排查优先级。
2. 若问题成立，验证状态提示、保留输入与安全重试的组合方案；主指标、护栏和观察周期事先固定，效果仅外推至相同入组人群。
3. 上线评审同时检查24h注册、首次发布与W1回访；分阶段放量后监控版本/渠道结构和投诉，不把统计显著直接等同全量上线。

本模拟预设了Android v2摩擦，发现它并非独立真实证据。描述性拆解不做因果归因；版本观察比较不能完全排除混杂；实验只支持组合方案的平均效果。数据身份、采集覆盖和随机分配机制在真实接入时必须重新审计。

## 复现与证据入口

- 漏斗：`sql/02_funnel.sql` → `output/funnel_summary.csv`。
- 原因定位：`sql/04_registration_diagnosis.sql` → `output/registration_steps.csv`、`registration_diagnostics.csv`、`version_channel_comparison.csv`。
- 结构拆解：`sql/05_mix_decomposition.sql` → `output/mix_decomposition*.csv`。
- 因果验证：`sql/06_experiment.sql` + `scripts/significance.py` → `output/significance.csv`。
- 增长质量：`sql/07_quality_bridge.sql` → `output/growth_quality_summary.csv`。
- 数据版本：`output/run_manifest.json`；所有主数字自动生成，更换CSV后运行执行器会同步更新本报告。
''')
    return '\n\n'.join(sections)
