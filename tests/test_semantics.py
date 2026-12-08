"""人工可算的业务边界，不用生成器预设比例作为正确性依据。"""
import csv
import os
import sys
import tempfile
import unittest
from pathlib import Path
import duckdb

ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'scripts'))
from significance import evaluate,plan_sample_size

FIELDS=['event_id','user_id','event_name','event_time','device','channel','app_version',
        'session_id','attempt_id','error_code','experiment_id','variant']


class SemanticsTest(unittest.TestCase):
    def setUp(self):
        self.temp=tempfile.TemporaryDirectory()
        self.old=Path.cwd()
        os.chdir(self.temp.name)
        Path('data').mkdir()
        self.con=duckdb.connect()
        self.rows=[]

    def tearDown(self):
        self.con.close()
        os.chdir(self.old)
        self.temp.cleanup()

    def event(self,user,name,at,attempt='',error='',variant='',event_id=None,session=None):
        exp='android_registration_v2' if variant else ''
        self.rows.append([event_id or f'e{len(self.rows):04}',user,name,at,'Android','organic','v2',
            session or user+'_s',attempt,error,exp,variant])

    def sql(self,index):
        path=next((ROOT/'sql').glob(f'{index:02}_*.sql'))
        self.con.execute(path.read_text(encoding='utf-8'))

    def load(self,through=1):
        with Path('data/events.csv').open('w',newline='',encoding='utf-8') as f:
            w=csv.writer(f)
            w.writerow(FIELDS)
            w.writerows(self.rows)
        for index in range(through+1):
            self.sql(index)

    def base_click(self,user,day='2025-03-01'):
        self.event(user,'exposure',day+' 09:00:00')
        self.event(user,'click',day+' 10:00:00')

    def test_strict_order_with_early_click_and_nonadjacent_view(self):
        self.event('ok','click','2025-03-01 08:00:00')
        self.base_click('ok')
        self.event('ok','view','2025-03-01 10:01:00')
        self.event('ok','register','2025-03-01 10:02:00')
        self.event('ok','activate','2025-03-01 10:03:00')
        self.rows.append(self.rows[-1][:])
        self.base_click('reverse')
        self.event('reverse','register','2025-03-01 09:30:00')
        self.event('reverse','register','2025-03-01 11:00:00')
        self.event('new','exposure','2025-06-30 10:00:00')
        self.load(2)
        self.assertEqual(self.con.execute('SELECT COUNT(*) FROM funnel_users').fetchone()[0],2)
        self.assertIsNotNone(self.con.execute("SELECT activation_time FROM funnel_users WHERE user_id='ok'").fetchone()[0])
        self.assertIsNone(self.con.execute("SELECT register_time FROM funnel_users WHERE user_id='reverse'").fetchone()[0])
        self.assertEqual(self.con.execute("SELECT row_count FROM data_quality_summary WHERE check_name='duplicate_rows_removed'").fetchone()[0],1)

    def test_same_timestamp_and_seven_day_upper_boundary_excluded(self):
        self.event('tie','exposure','2025-03-01 10:00:00')
        self.event('tie','click','2025-03-01 10:00:00')
        self.event('late','exposure','2025-03-01 10:00:00')
        self.event('late','click','2025-03-08 10:00:00')
        self.load(2)
        self.assertEqual(self.con.execute('SELECT COUNT(click_time) FROM funnel_users').fetchone()[0],0)

    def test_retention_maturity_natural_day_and_uv(self):
        self.event('a','register','2025-01-31 23:00:00')
        self.event('a','view','2025-02-07 00:00:00')
        self.event('a','view','2025-02-07 00:01:00')
        self.event('b','register','2025-01-01 12:00:00')
        self.event('b','view','2025-01-15 12:00:00')
        self.event('c','register','2025-06-30 12:00:00')
        self.load(3)
        self.assertEqual(dict(self.con.execute('SELECT user_id,retained_w1 FROM weekly_retention_users').fetchall()),{'a':1,'b':0,'c':0})
        result=self.con.execute("SELECT m0,m1,m2 FROM retention_triangle WHERE channel='ALL' ORDER BY cohort_month").fetchall()
        self.assertEqual(result,[(1.,.5,0.),(1.,None,None)])

    def test_attempt_linking_retry_and_same_session(self):
        for user in ['ok','other_session']:
            self.base_click(user)
            self.event(user,'register_form_view','2025-03-01 10:00:05')
            self.event(user,'sms_request','2025-03-01 10:00:10','a1')
            self.event(user,'sms_error','2025-03-01 10:01:40','a1','SMS_TIMEOUT')
            self.event(user,'sms_request','2025-03-01 10:02:00','a2')
            self.event(user,'sms_verified','2025-03-01 10:02:20','a2')
            self.event(user,'register','2025-03-01 10:02:30',session='elsewhere' if user=='other_session' else None)
        self.load(4)
        attempts=self.con.execute("SELECT attempt_id,verified_at IS NOT NULL FROM sms_attempts WHERE user_id='ok' ORDER BY attempt_id").fetchall()
        self.assertEqual(attempts,[('a1',False),('a2',True)])
        self.assertEqual(self.con.execute("SELECT request_attempts,had_timeout,register_time IS NOT NULL FROM registration_users WHERE user_id='ok'").fetchone(),(2,1,True))
        self.assertIsNone(self.con.execute("SELECT register_time FROM registration_users WHERE user_id='other_session'").fetchone()[0])

    def test_missing_outcome_not_classified_as_timeout(self):
        self.base_click('a')
        self.event('a','register_form_view','2025-03-01 10:00:05')
        self.event('a','sms_request','2025-03-01 10:00:10','a1')
        self.load(4)
        self.assertEqual(self.con.execute('SELECT had_timeout FROM registration_users').fetchone()[0],0)
        self.assertEqual(self.con.execute("SELECT row_count FROM registration_instrumentation_audit WHERE check_name='requests_without_terminal'").fetchone()[0],1)

    def test_decomposition_exact_known_structure_and_within(self):
        self.con.execute('CREATE TABLE registration_users(period VARCHAR,device VARCHAR,register_time TIMESTAMP)')
        base=[('baseline','Android',True),('baseline','Android',False)]+[('baseline','iOS',True)]*2
        cases=[([('current','Android',True)]*3+[('current','Android',False)]*3+[('current','iOS',True)]*2,-.125,0.),
               ([('current','Android',False)]*2+[('current','iOS',True)]*2,0.,-.25)]
        for current,structure,within in cases:
            with self.subTest(current=current):
                self.con.execute('DELETE FROM registration_users')
                self.con.executemany('INSERT INTO registration_users VALUES (?,?,?)',[(p,d,'2025-01-01' if ok else None) for p,d,ok in base+current])
                self.sql(5)
                s,w,res=self.con.execute('SELECT structure_change,within_change,residual FROM mix_decomposition_summary').fetchone()
                self.assertAlmostEqual(s,structure)
                self.assertAlmostEqual(w,within)
                self.assertAlmostEqual(res,0.)

    def test_decomposition_missing_common_support_stops(self):
        self.con.execute("CREATE TABLE registration_users AS SELECT 'baseline' AS period,'Android' AS device,TIMESTAMP '2025-01-01' AS register_time")
        with self.assertRaisesRegex(duckdb.Error,'共同支持'):
            self.sql(5)

    def prepare_experiment(self):
        for user,variant in [('c','control'),('t','treatment'),('unexposed','treatment')]:
            self.base_click(user,'2025-06-01')
            self.event(user,'experiment_assign','2025-06-01 10:00:00',variant=variant)
        self.event('c','register_form_view','2025-06-01 10:00:05')
        self.event('c','register','2025-06-01 10:01:00')
        self.event('c','activate','2025-06-01 10:02:00')
        self.event('c','view','2025-06-15 10:00:00')
        self.event('t','register','2025-06-02 10:00:00')
        self.event('t','view','2025-06-08 10:00:00')

    def test_experiment_itt_maturity_and_boundaries(self):
        self.prepare_experiment()
        self.load(2)
        self.sql(6)
        self.assertEqual(self.con.execute("SELECT eligible_users,registered_users,retained_users FROM experiment_summary WHERE variant='treatment'").fetchone(),(2,0,1))
        self.assertEqual(self.con.execute("SELECT registered_users,retained_users FROM experiment_summary WHERE variant='control'").fetchone(),(1,0))
        results=evaluate(self.con)
        self.assertTrue(all(r['p_value'] is None and r['ci95_low'] is None for r in results))

    def test_cross_arm_assignment_stops(self):
        self.prepare_experiment()
        self.event('c','experiment_assign','2025-06-01 10:00:01',variant='treatment')
        self.load(2)
        with self.assertRaisesRegex(duckdb.Error,'跨组'):
            self.sql(6)

    def test_conflicting_event_id_stops(self):
        self.event('a','view','2025-03-01 10:00:00',event_id='same')
        self.event('b','view','2025-03-01 10:00:00',event_id='same')
        with self.assertRaisesRegex(duckdb.Error,'event_id'):
            self.load()

    def test_sample_planning_and_invalid_input(self):
        self.assertEqual(plan_sample_size(),612)
        with self.assertRaises(ValueError):
            plan_sample_size(p0=.99,mde=.08)


if __name__=='__main__':
    unittest.main(verbosity=2)
