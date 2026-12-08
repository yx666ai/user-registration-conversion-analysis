"""SQL产出效果量，标准库计算双侧Z检验、SRM和多指标Holm校正。"""
import math
from statistics import NormalDist


def plan_sample_size(p0=.48,mde=.08,alpha=.05,power=.80):
    """等组两比例优效试验的正态近似；样本量计划不是实际事后power。"""
    p1=p0+mde
    if not 0<p0<1 or not 0<p1<1 or not 0<alpha<1 or not .5<power<1:
        raise ValueError('无效样本量参数')
    z=NormalDist()
    average=(p0+p1)/2
    return math.ceil((z.inv_cdf(1-alpha/2)*math.sqrt(2*average*(1-average))
        +z.inv_cdf(power)*math.sqrt(p0*(1-p0)+p1*(1-p1)))**2/mde**2)


def evaluate(con):
    cursor=con.execute('SELECT * FROM experiment_effects ORDER BY metric')
    columns=[d[0] for d in cursor.description]
    rows=[dict(zip(columns,row)) for row in cursor.fetchall()]
    groups=dict(con.execute('SELECT variant,assigned_users FROM experiment_summary').fetchall())
    if set(groups)!={'control','treatment'} or len(rows)!=3:
        raise ValueError('实验必须有两组和三个预定指标')
    total=sum(groups.values())
    chi2=sum((n-total/2)**2/(total/2) for n in groups.values())
    srm_p=math.erfc(math.sqrt(chi2/2))
    for row in rows:
        n0,n1,x0,x1=[row[k] for k in ['n_control','n_treatment','x_control','x_treatment']]
        if not n0 or not n1:
            raise ValueError('一组缺少完整观察样本')
        pool=row['pooled_p']
        ok=min(x0,n0-x0,x1,n1-x1,n0*pool,n0*(1-pool),n1*pool,n1*(1-pool))>=5
        row['p_value']=math.erfc(abs(row['z_score'])/math.sqrt(2)) if ok and row['z_score'] is not None else None
        row['normal_approximation_ok']=ok
        if not ok:
            row['ci95_low']=row['ci95_high']=None
        row['srm_p_value']=srm_p
        row['srm_pass']=srm_p>=.001
        # 单指标95%双侧下界是比单侧95%更保守的非劣证据；不显著不是护栏通过。
        row['guardrail_lower_bound_pass']=(row['ci95_low']>-.02) if ok and row['metric']=='w1_retention' else None
        row['p_holm']=None
    running=0.
    valid=sorted([r for r in rows if r['p_value'] is not None],key=lambda r:r['p_value'])
    # 家族大小始终为预定3项；不可用检验也不缩小校正家族。
    for i,row in enumerate(valid):
        running=max(running,min(1.,row['p_value']*(3-i)))
        row['p_holm']=running
    return rows
