"""只依赖DuckDB的本地执行器；指标计算集中在SQL，报告数字自动读取结果。"""
import csv
import gzip
import hashlib
import json
import os
from pathlib import Path
import duckdb
from significance import evaluate
from build_report import build_report

ROOT=Path(__file__).resolve().parents[1]
TABLES=['data_quality_summary','funnel_summary','weekly_retention','monthly_retention','retention_triangle',
 'channel_retention_comparison','registration_steps','registration_diagnostics','version_channel_comparison',
 'registration_instrumentation_audit','period_device_rates','mix_decomposition','mix_decomposition_summary',
 'experiment_summary','experiment_effects','experiment_balance','growth_quality_summary','activation_retention_association']


def main():
    os.chdir(ROOT)
    Path('output').mkdir(exist_ok=True)
    archive = Path('data/events.csv.gz')
    parts = sorted(Path('data/events.csv.gz.parts').glob('part-*'))
    if not Path('data/events.csv').exists() and (archive.exists() or parts):
        compressed = archive.read_bytes() if archive.exists() else b''.join(p.read_bytes() for p in parts)
        raw = gzip.decompress(compressed)
        manifest = json.loads(Path('data/events.manifest.json').read_text(encoding='utf-8'))
        expected = manifest['input_sha256']
        if hashlib.sha256(raw).hexdigest() != expected:
            raise ValueError('随附数据解压后哈希不匹配，请重新下载仓库。')
        Path('data/events.csv').write_bytes(raw)
        print('Unpacked bundled compressed data -> data/events.csv')
    if not Path('data/events.csv').exists():
        raise SystemExit('请先准备CSV或运行 scripts/generate_demo_data.py')
    con=duckdb.connect('output/behavior.duckdb')
    try:
        con.execute('BEGIN')
        for path in sorted(Path('sql').glob('[0-9][0-9]_*.sql')):
            con.execute(path.read_text(encoding='utf-8'))
            print(f'OK {path.name}')
        effects=evaluate(con)
        report=build_report(con,effects)
        con.execute('COMMIT')
        for table in TABLES:
            con.execute(f"COPY (SELECT * FROM {table} ORDER BY ALL) TO 'output/{table}.csv' (HEADER)")
        with Path('output/significance.csv').open('w',newline='',encoding='utf-8') as f:
            w=csv.DictWriter(f,fieldnames=list(effects[0]))
            w.writeheader()
            w.writerows(effects)
        schema=con.execute('DESCRIBE events').fetchall()
        Path('output/schema.md').write_text('|字段|类型|\n|---|---|\n'+'\n'.join(f'|{r[0]}|{r[1]}|' for r in schema),encoding='utf-8')
        manifest={'duckdb_version':duckdb.__version__,
          'input_sha256':hashlib.sha256(Path('data/events.csv').read_bytes()).hexdigest(),
          'sql_sha256':{p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(Path('sql').glob('*.sql'))},
          'script_sha256':{p.name:hashlib.sha256(p.read_bytes()).hexdigest() for p in sorted(Path('scripts').glob('*.py'))},
          'config':str(con.execute('SELECT * FROM analysis_config').fetchone())}
        Path('output/run_manifest.json').write_text(json.dumps(manifest,indent=2),encoding='utf-8')
        Path('analysis_report.md').write_text(report,encoding='utf-8')
        print('Finished: DuckDB + 结果CSV + 自动更新的 analysis_report.md')
    except Exception:
        try:
            con.execute('ROLLBACK')
        except duckdb.Error:
            pass
        raise
    finally:
        con.close()


if __name__=='__main__':
    main()
