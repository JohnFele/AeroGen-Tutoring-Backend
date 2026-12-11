import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import {buildTutorTemplateDatabase} from './helpers/tutorTemplateDatabase.mjs';
import {as,id,setPlan} from './helpers/learningDatabase.mjs';
const migration='20261211130304_scheduled_learning_reports.sql';
test('Scheduled reports use durable, scoped snapshots and atomic private delivery',async t=>{
 const db=new PGlite(),value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 let plan,schedule;
 const save=(action='save',data={frequency:'weekly',weekday:1,monthday:1,time:'08:00',timeZone:'Africa/Johannesburg'},version=schedule?.version)=>value('select public.change_my_report_schedule($1,$2,$3,$4) value',[plan,action,version??null,JSON.stringify(data)]);
 const list=()=>value('select public.my_report_schedules($1,1,null) value',[plan]);
 const work=async()=>{await as(db,null,'service_role');return value('select public.process_learning_reports(25) value')};
 // Each scenario queues a distinct delivery slot; the duplicate-run check itself does not alter it.
 const makeDue=async()=>{await db.exec('reset role');await db.query("update private.learning_report_schedules set local_time=local_time+interval '1 minute',next_due=now()-interval '70 days',retry_at=null where id=$1",[schedule.id])};
 try{
  await buildTutorTemplateDatabase(db);
  await db.exec('create table public.user_notification_preferences(user_id uuid primary key,push_booking_updates boolean default true)');
  await db.exec(await readFile(new URL('../supabase/migrations/20261211091110_period_learning_report_snapshots.sql',import.meta.url),'utf8'));
  await db.exec(await readFile(new URL('../supabase/migrations/'+migration,import.meta.url),'utf8'));
  await setPlan(db,id(1),'premium');await as(db,id(1));plan=(await value("select public.apply_learning_action('startPlan',null,null,$1,$2) value",[crypto.randomUUID(),JSON.stringify({bookingId:id(10),title:'Scheduled Mathematics',skills:['Equations'],context:'Grade 12',reviewDate:'2027-01-01'})])).planId;
  await t.test('Only Premium with current verified permission can schedule; invalid timezone and cross-owner are rejected',async()=>{
   await assert.rejects(save('save',{frequency:'weekly',weekday:1,monthday:1,time:'08:00',timeZone:'Invented/Place'}));
   schedule=(await save()).schedule;assert.equal(schedule.enabled,true);assert.ok(new Date(schedule.nextDue)>new Date());
   await setPlan(db,id(2),'premium');await as(db,id(2));await assert.rejects(save());
   await setPlan(db,id(1),'pro');await as(db,id(1));await assert.rejects(save());assert.equal((await list()).schedules.length,1);
   await setPlan(db,id(1),'premium');await as(db,id(1));
  });
  await t.test('Timezone recurrence respects wall time, completed periods and DST',async()=>{
   await db.exec('reset role');
   assert.equal(await value("select private.report_delivery_at('weekly',1,1,'08:00','Africa/Johannesburg','2026-12-14T07:00Z',true)::text value"),'2026-12-21 06:00:00+00');
   assert.equal(await value("select private.report_delivery_at('monthly',1,28,'08:00','Africa/Johannesburg','2027-02-28T07:00Z',true)::text value"),'2027-03-28 06:00:00+00');
   assert.equal(await value("select private.report_delivery_at('weekly',0,1,'08:00','America/New_York','2027-03-07T14:00Z',true)::text value"),'2027-03-14 12:00:00+00');
  });
  await t.test('A delayed worker creates one current snapshot and notification; duplicate runs do not redeliver',async()=>{
   await makeDue();assert.equal((await work()).ready,1);assert.equal((await work()).ready,0);
   await as(db,id(1));const data=await list();assert.equal(data.items.length,1);assert.equal(data.items[0].status,'ready');assert.equal(data.items[0].ownerId,id(1));
   const report=await value('select public.read_my_scheduled_report($1) value',[data.items[0].id]);assert.equal(report.snapshot.recipientId,id(1));assert.equal(report.snapshot.plan.id,plan);
   await db.exec('reset role');assert.equal(await value("select count(*)::int value from public.notifications where data->>'event'='learning_report_ready'"),1);
   const stored=await value('select snapshot value from private.learning_report_runs where id=$1',[data.items[0].id]);await db.query("update private.learning_plans set title='Changed later',version=version+1 where id=$1",[plan]);
   await as(db,id(1));assert.equal((await value('select public.read_my_scheduled_report($1) value',[data.items[0].id])).snapshot.plan.title,stored.plan.title);
   await as(db,id(2));await assert.rejects(value('select public.read_my_scheduled_report($1) value',[data.items[0].id]));
  });
  await t.test('Expiry or unverified email while queued pauses generation; pause remains available after downgrade',async()=>{
   await makeDue();await setPlan(db,id(1),'free');assert.equal((await work()).paused,1);await as(db,id(1));schedule=(await list()).schedule;assert.equal(schedule.pauseReason,'access_changed');assert.equal((await save('pause',{},schedule.version)).schedule.enabled,false);
   await setPlan(db,id(1),'premium');await as(db,id(1));schedule=(await save('resume',{},(await list()).schedule.version)).schedule;
   await makeDue();await db.query('update auth.users set email_confirmed_at=null where id=$1',[id(1)]);assert.equal((await work()).paused,1);
   await db.exec('reset role');await db.query('update auth.users set email_confirmed_at=now() where id=$1',[id(1)]);
  });
  await t.test('Tutor reports use own Premium and stop after learner revocation',async()=>{
   await setPlan(db,id(3),'premium');await as(db,id(3));schedule=(await save('save',undefined,null)).schedule;await makeDue();assert.equal((await work()).ready,1);
   await as(db,id(3));const ready=await list();assert.equal((await value('select public.read_my_scheduled_report($1) value',[ready.items[0].id])).snapshot.recipientId,id(3));
   await db.exec('reset role');await db.query("update private.learning_access set status='revoked' where plan_id=$1",[plan]);await makeDue();assert.equal((await work()).paused,1);
   await as(db,id(3));const data=await list();await assert.rejects(value('select public.read_my_scheduled_report($1) value',[data.items[0].id]));
  });
  await t.test('Atomic generation failure rolls back delivery, retries are bounded, and manual retry is visible',async()=>{
   await as(db,id(1));schedule=(await save('resume',{},(await list()).schedule.version)).schedule;
   await db.exec('reset role');await db.exec("create function public.fail_report_fixture() returns trigger language plpgsql as $$begin raise exception 'Fixture delivery outage';end$$;create trigger report_fixture_failure before insert on public.notifications for each row execute function public.fail_report_fixture()");
   await makeDue();assert.equal((await work()).failed,1);
   await db.exec('reset role');const count=await value('select count(*)::int value from public.notifications');
   for(let n=0;n<2;n++){await db.query("update private.learning_report_schedules set retry_at=now()-interval '1 minute' where id=$1",[schedule.id]);assert.equal((await work()).failed,1);await db.exec('reset role')}
   assert.equal(await value('select count(*)::int value from public.notifications'),count);assert.equal((await work()).failed,0);
   await as(db,id(1));const data=await list();schedule=data.schedule;assert.equal(schedule.enabled,false);assert.equal(schedule.pauseReason,'generation_failed');assert.equal(data.items[0].attempts,3);assert.equal(data.items[0].status,'failed');
   await assert.rejects(save('retry',{},schedule.version));await db.exec('reset role');await db.query("update private.learning_report_runs set last_attempt_at=now()-interval '2 minutes' where schedule_id=$1",[schedule.id]);await db.exec('drop trigger report_fixture_failure on public.notifications;drop function public.fail_report_fixture()');
   await as(db,id(1));schedule=(await save('retry',{},schedule.version)).schedule;assert.equal((await work()).ready,1);
   await db.exec('reset role');assert.equal(await value("select coalesce(current_setting('request.jwt.claim.sub',true),'') value"),'');
  });
  await t.test('Notification preferences, exact trial expiry, retention and worker/table access are enforced',async()=>{
   await as(db,id(1));schedule=(await list()).schedule;await makeDue();await db.query('insert into public.user_notification_preferences(user_id,push_booking_updates) values($1,false)',[id(1)]);assert.equal((await work()).paused,1);
   await db.exec('reset role');await db.query('update public.user_notification_preferences set push_booking_updates=true where user_id=$1',[id(1)]);
   await setPlan(db,id(1),'free');await db.query("insert into private.membership_feature_trials(owner,plan_id,starts_at,expires_at) select $1,id,now()-interval '1 day',now()+interval '29 days' from private.billing_plans where audience='student' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)",[id(1)]);
   await as(db,id(1));schedule=(await save('resume',{},(await list()).schedule.version)).schedule;await makeDue();await db.query("update private.membership_feature_trials set starts_at=now()-interval '31 days',expires_at=now()-interval '1 day' where owner=$1",[id(1)]);assert.equal((await work()).paused,1);
   await setPlan(db,id(1),'premium');await as(db,id(1));const data=await list(),ready=data.items.find(row=>row.status==='ready');assert.ok(ready);await db.exec('reset role');await db.query("update private.learning_report_runs set expires_at=now()-interval '1 second' where id=$1",[ready.id]);await as(db,id(1));await assert.rejects(value('select public.read_my_scheduled_report($1) value',[ready.id]));
   await assert.rejects(value('select public.process_learning_reports(1) value'));await assert.rejects(db.exec('select * from private.learning_report_runs'));await as(db,null,'anon');await assert.rejects(list());await work();await db.exec('reset role');assert.equal(await value('select count(*)::int value from private.learning_report_runs where id=$1',[ready.id]),0);
  });
 }finally{await db.close()}
});
