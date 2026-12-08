"""V2 合成机制公开：Android v2 验证摩擦、设备结构变化、注册实验。
不会搜索随机种子或反复生成到显著；固定生成一次，分析接受实际结果。
"""
import argparse
import csv
import json
import random
from datetime import datetime, timedelta
from pathlib import Path

ROOT=Path(__file__).resolve().parents[1]
END=datetime(2025,7,1)
FIELDS=['event_id','user_id','event_name','event_time','device','channel','app_version',
        'session_id','attempt_id','error_code','experiment_id','variant']


def generate(destination,seed=20261204,users=24000):
    rng=random.Random(seed)
    rows=[]
    for i in range(users):
        uid=f'u{i:06d}'
        start=datetime(2025,1,1)+timedelta(days=rng.randrange(181),hours=rng.randrange(20))
        baseline=start.month<=2
        device='Android' if rng.random()<(.40 if baseline else .70) else 'iOS'
        channel=rng.choice(['organic','search','social'])
        version='v2' if rng.random()<(.25 if baseline else .75) else 'v1'
        session=f'{uid}_acquire'
        exp=variant=''

        def emit(name,at,attempt='',error='',session_override=None):
            if at<END:
                rows.append([f'e{len(rows):08d}',uid,name,str(at),device,channel,version,
                             session_override or session,attempt,error,exp,variant])

        emit('exposure',start)
        if rng.random()>=.72:
            continue
        click=start+timedelta(minutes=2)
        emit('click',click)
        # 分组发生在点击后的同一时刻、表单展示前；分析按用户，不按曝光后子集。
        if device=='Android' and version=='v2' and datetime(2025,6,1)<=click<datetime(2025,6,15):
            exp='android_registration_v2'
            variant=rng.choice(['control','treatment'])
            emit('experiment_assign',click)
        if rng.random()>=.96:
            continue
        form=click+timedelta(seconds=5)
        emit('register_form_view',form)
        if rng.random()>=.94:
            continue
        requested=form+timedelta(seconds=10)
        bad=device=='Android' and version=='v2'
        verify_p=.88 if variant=='treatment' else (.50 if bad else .90)
        verify_time=None
        for attempt_index in range(2):
            aid=f'{uid}_a{attempt_index}'
            emit('sms_request',requested,aid)
            success=rng.random()<verify_p
            delay=rng.randint(35,100) if bad and variant!='treatment' else rng.randint(5,30)
            if success:
                verify_time=requested+timedelta(seconds=delay)
                emit('sms_verified',verify_time,aid)
                break
            error_at=requested+timedelta(seconds=90 if bad else 35)
            code='SMS_TIMEOUT' if rng.random()<(.80 if bad else .25) else 'CODE_INVALID'
            emit('sms_error',error_at,aid,code)
            if attempt_index==1 or rng.random()>=.30:
                break
            requested=error_at+timedelta(seconds=20)
        if verify_time is None or rng.random()>=.96:
            continue
        signup=verify_time+timedelta(seconds=8)
        emit('register',signup)
        if rng.random()<.76:
            emit('activate',signup+timedelta(minutes=rng.randrange(3,120)))
        # 后续回访只有主动浏览；日级稀疏过程，不生成“已留存”结果标签。
        activity_p={'organic':.085,'search':.055,'social':.030}[channel]
        if variant=='treatment':
            activity_p*=.98  # 不强制保证护栏通过
        # 必须随访至统一截止，不得在D150人为停止而低估成熟M5留存。
        for offset in range(1,(END-signup).days+2):
            when=signup.replace(hour=12,minute=0,second=0)+timedelta(days=offset)
            if when>=END:
                break
            if rng.random()<activity_p*(.985**offset):
                emit('view',when,session_override=f'{uid}_d{offset}')
                emit('view',when+timedelta(minutes=2),session_override=f'{uid}_d{offset}')
    rows.extend([r[:] for r in rows[:20]])
    rng.shuffle(rows)
    destination.parent.mkdir(parents=True,exist_ok=True)
    with destination.open('w',newline='',encoding='utf-8') as f:
        w=csv.writer(f)
        w.writerow(FIELDS)
        w.writerows(rows)
    destination.with_suffix('.manifest.json').write_text(json.dumps({
        'seed':seed,'users':users,'raw_rows':len(rows),'timezone':'Asia/Shanghai',
        'observation_end_exclusive':str(END),'source':'independent_synthetic_events_v2',
        'mechanism':'设备占比和版本占比随月份变化；Android v2 验证成功概率较低；实验改善验证流程',
        'claim_boundary':'演示机制与方法验证，不是真实产品成果；不根据显著性重抽样',
    },ensure_ascii=False,indent=2),encoding='utf-8')
    print(f'Generated {len(rows):,} rows for {users:,} visitors')


if __name__=='__main__':
    p=argparse.ArgumentParser()
    p.add_argument('--force',action='store_true')
    args=p.parse_args()
    target=ROOT/'data/events.csv'
    if target.exists() and not args.force:
        raise SystemExit('文件已存在；重建模拟数据请显式使用 --force')
    generate(target)
