# 新用户注册转化诊断｜SQL 行为分析作品集

**业务问题：新用户点击注册入口后，为什么没有完成注册和首次价值行为，应该优先优化哪里？**

本项目用一条主线串联“发现转化下降 → 拆解设备结构 → 定位版本与验证码步骤 → 检查后续回访 → 注册流程 A/B 验证”。交付仅为本地 DuckDB、行为 CSV、中文注释 SQL 与 Markdown 报告，唯一第三方依赖是 DuckDB。

先阅读 [完整分析报告](analysis_report.md)。报告数字由 SQL 结果自动生成，更换输入后重跑即可同步更新；分析解释需要人工复核。

首次学习请从 [中文学习指南](学习指南.md) 开始：包含终端操作、逐模块SQL练习、验收问题和面试复盘顺序。

## 快速运行

Python 3.10+；本项目发布副本已在 Windows / Python 3.14 / DuckDB 1.4.3 验证（完整分析及 11 项测试通过）。进入解压后的项目根目录：

```powershell
python -m venv .venv
.\.venv\Scripts\python.exe -m pip install -r requirements.txt
.\.venv\Scripts\python.exe scripts/run_analysis.py
.\.venv\Scripts\python.exe -m unittest discover -s tests -v
```

运行结果：`output/behavior.duckdb`、18个指标/审计 CSV、`significance.csv`、Schema、版本哈希和自动更新的 `analysis_report.md`。执行器会覆盖同名结果；SQL 计算在事务中执行，失败回滚，不改原始 CSV。

随附完整数据以 gzip 分片保存在 `data/events.csv.gz.parts/`；首次运行会自动重组、解压为 `data/events.csv` 并核对数据哈希，再执行分析。重建演示数据会覆盖解压后的 CSV：

```powershell
.\.venv\Scripts\python.exe scripts/generate_demo_data.py --force
.\.venv\Scripts\python.exe scripts/run_analysis.py
```

macOS/Linux 将解释器路径替换为 `.venv/bin/python`。

## SQL 和证据导航

| 顺序 | SQL | 分析问题与产物 |
|---|---|---|
| 00 | [配置](sql/00_config.sql) | 明确采集截止、比较期及实验期 |
| 01 | [导入与审计](sql/01_import.sql) | ID/时间/事件契约、去重、路径窗口、首次注册 |
| 02 | [顺序漏斗](sql/02_funnel.sql) | 曝光→点击→首次注册→激活；设备/渠道切片 |
| 03 | [Cohort 留存](sql/03_retention.sql) | 日期函数、自连接、W1、M0—M5及渠道对比 |
| 04 | [注册原因定位](sql/04_registration_diagnosis.sql) | 表单→请求→验证→注册；版本、渠道、错误、重试、P50/P90 |
| 05 | [结构与组内拆解](sql/05_mix_decomposition.sql) | Kitagawa精确分解与固定结构标准化 |
| 06 | [注册流程实验](sql/06_experiment.sql) | 同一问题的ITT评估、基线平衡、效果差与CI |
| 07 | [增长质量](sql/07_quality_bridge.sql) | 同分母的注册、首次发布及W1回访 |
| 08 | [业务不变量](sql/08_assertions.sql) | 漏斗单调性、留存成熟性、拆解对账、实验分子分母 |

完整SQL可直接在DuckDB CLI中按00—08顺序用 `.read sql/文件名.sql` 执行。Python仅负责执行、CSV导出、分布尾概率和报告排版，不承担核心指标计算。

## V2 补足的分析深度

1. **从设备异常到步骤证据。** 不停留在Android注册差；进一步对比版本、同渠道验证成功率、超时上报和成功耗时。请求与结果按 user_id+session_id+attempt_id 配对，避免重试错配。
2. **把合并指标拆开。** 使用对称 Kitagawa 分解，量化设备占比变化与设备内转化变化；同时展示固定基线权重的标准化结果，不能将它们解读为因果归因。
3. **让实验回答同一个问题。** A/B场景改为Android v2注册验证流程优化，直接检验前面形成的产品假设。注册、首次发布和回访均用全部分组用户作分母。
4. **让上线判断有条件。** 报告同时检查效果量、CI、样本计划、SRM与回访护栏。本样本即使注册显著，也不会跳过计划样本的验收条件。
5. **报告可追溯。** 所有核心数字由数据库自动填入；输入、SQL、Python脚本均记录SHA256。11项人工可核对测试覆盖时间边界、重试关联、拆解、留存与实验分母。

## 字段、口径和产品方案

- [事件与指标字典](docs/metric_dictionary.md)：12列Schema、事件定义、分子分母和窗口。
- [产品策略与实验方案](docs/product_decision.md)：证据强度、待核验原因、组合改动、样本与停止规则。
- [SQL复盘和面试讲解](docs/interview_guide.md)：主故事、关键公式、常见追问和可用的简历表述。
- [分析报告模板](docs/analysis_report_template.md)：真实接入后复核解释与建议。
- [来源与改造记录](docs/source_notes.md)：上游主题、V1→V2变化及合成机制。

## 数据说明

随附的是固定种子生成的24,000名访客的模拟行为日志。它明确预设了设备/版本结构变化、Android v2验证摩擦及实验机制，用于验证方法，不能包装为企业实绩。没有交易、订单或金额字段。

使用自己的CSV时，按字段字典准备12列，完成匿名与注册身份映射，核实首次注册历史，将时间统一到北京时间，修改 `00_config.sql`，先审阅质量与请求终态审计，再运行并复核报告。没有随机分组日志时，不可将版本观察对比当作A/B实验。

## 官方参考

- [DuckDB CSV](https://duckdb.org/docs/stable/data/csv/overview)、[窗口函数](https://duckdb.org/docs/stable/sql/functions/window_functions)、[日期函数](https://duckdb.org/docs/stable/sql/functions/date)。
- [两比例Z检验参考](https://www.statsmodels.org/stable/generated/statsmodels.stats.proportion.proportions_ztest.html)、[小样本Fisher精确检验](https://docs.scipy.org/doc/scipy/reference/generated/scipy.stats.fisher_exact.html)。
