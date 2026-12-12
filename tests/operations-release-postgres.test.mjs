import test from 'node:test';import assert from 'node:assert/strict';import {readFile} from 'node:fs/promises';import {PGlite} from '@electric-sql/pglite';
import {buildLessonDatabase} from './helpers/lessonDatabase.mjs';import {id,as,setPlan} from './helpers/learningDatabase.mjs';
const migrations=['20261212213830_privacy_safe_operations.sql','20261212213832_staged_release_controls.sql'];
test('Monitoring aggregates safely; stopped workers, owner pilot gates and rollback preserve basic access',async()=>{
 const db=new PGlite();const value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 try{
  await buildLessonDatabase(db);
  await db.exec(`create table private.learning_report_schedules(id uuid,next_due timestamptz,enabled boolean);create table private.learning_report_runs(status text,attempts integer);create table private.featured_selections(state text,ends_at timestamptz);
   create schema cron;create table cron.job(jobid bigint,jobname text,active boolean);create table cron.job_run_details(jobid bigint,start_time timestamptz,end_time timestamptz,status text);
   insert into cron.job values(1,'aerogen-learning-reports',false);insert into cron.job_run_details values(1,now()-interval '1 hour',now()-interval '1 hour','failed');
   insert into private.learning_report_schedules values(gen_random_uuid(),now()-interval '1 hour',true);insert into private.learning_report_runs values('failed',2),('blocked',1);
   insert into private.featured_selections values('active',now()-interval '1 day');`);
  for(const file of migrations)await db.exec(await readFile(new URL('../supabase/migrations/'+file,import.meta.url),'utf8'));
  await as(db,id(1));await assert.rejects(value('select public.admin_operational_snapshot() value'),/Administrator/);
  await as(db,id(5));const initial=await value('select public.admin_operational_snapshot() value');assert.equal(initial.environment,'sandbox');assert.equal(initial.reports.overdue,1);assert.equal(initial.reports.retrying,1);assert.equal(initial.featured.expiredAwaitingWorker,1);assert.equal(initial.jobs[0].stale,true);assert.equal(initial.jobs[0].active,false);assert.equal(initial.trialConversion.cohort,0);
  assert.ok(!JSON.stringify(initial).includes('a9300000'));assert.ok(!JSON.stringify(initial).includes('snapshot'));
  await assert.rejects(value("select public.change_release_control('advanced_tools','paused',1,'Pause during the release rehearsal.','{}') value"),/superuser/);
  await db.exec('reset role');await db.query("update public.profiles set role='superUser' where id=$1",[id(5)]);
  await setPlan(db,id(1),'premium');await as(db,id(1));const before=await value('select public.my_feature_entitlements() value');assert.equal((await value("select public.check_my_feature_access('booking.recurring.daily',null) value")).allowed,true);
  await as(db,id(5));await value("select public.change_release_control('advanced_tools','paused',1,'Pause during the release rehearsal.','{}') value");
  await as(db,id(1));assert.equal((await value("select public.check_my_feature_access('booking.recurring.daily',null) value")).allowed,false);assert.equal((await value("select public.check_my_feature_access('account.receipts',null) value")).allowed,true);assert.equal((await value("select public.check_my_feature_access('learning.core',null) value")).allowed,true);assert.notEqual((await value('select public.my_feature_entitlements() value')).version,before.version);
  await as(db,id(5));await assert.rejects(value("select public.change_release_control('advanced_tools','public',1,'Stale version must not overwrite.','{}') value"),/changed/);
  await value("select public.change_release_control('advanced_tools','pilot',2,'Pilot only the authorised account.',array[$1]::uuid[]) value",[id(1)]);
  await as(db,id(1));assert.equal((await value("select public.check_my_feature_access('booking.recurring.daily',null) value")).allowed,true);
  await setPlan(db,id(2),'premium');await as(db,id(2));assert.equal((await value("select public.check_my_feature_access('booking.recurring.daily',null) value")).allowed,false);
  await as(db,id(5));await value("select public.change_release_control('advanced_tools','public',3,'Restore after successful rehearsal.','{}') value");await as(db,id(2));assert.equal((await value("select public.check_my_feature_access('booking.recurring.daily',null) value")).allowed,true);
  await db.exec('reset role');assert.equal(Number(await value('select count(*) value from private.release_control_history')),3);assert.equal(Number(await value('select count(*) value from private.billing_events')),0);assert.equal(Number(await value('select count(*) value from private.lesson_credit_lots')),0);
  await as(db,id(5));assert.equal((await value('select public.admin_release_pilots(null) value')).total,0);
  await assert.rejects(value('select public.admin_release_pilots($1) value',[{participant_ref:'P-TEST',scenario:'learning',audience:'student',tier:'free',device:'mobile',theme:'dark',outcome:'passed',teachback:'not_tested',build_ref:'fixture-build'}]),/teach-back/);
  await db.exec('reset role');
  for(const n of [1,2])await db.query("insert into private.membership_feature_trials(owner,plan_id,starts_at,expires_at) select $1,id,now()-interval '40 days',now()-interval '10 days' from private.billing_plans where audience='student' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)",[id(n)]);
  await db.query("insert into private.billing_events(owner,request_id,kind,amount_cents,status,financial_environment,created_at) values($1,gen_random_uuid(),'subscription',100,'succeeded','sandbox',now()-interval '35 days'),($2,gen_random_uuid(),'subscription',100,'failed','sandbox',now()-interval '35 days')",[id(1),id(2)]);
  await as(db,id(5));const cohort=await value('select public.admin_operational_snapshot() value');assert.equal(cohort.trialConversion.cohort,2);assert.equal(cohort.trialConversion.converted,1);
  await as(db,id(1));await assert.rejects(value('select * from private.release_controls'),/permission denied/);await db.exec('reset role');await db.exec('drop schema cron cascade');await as(db,id(5));assert.equal((await value('select public.admin_operational_snapshot() value')).schedulerObservable,false);
 }finally{await db.close()}
});
