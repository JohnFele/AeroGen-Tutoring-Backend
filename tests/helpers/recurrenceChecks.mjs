import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {buildLessonDatabase} from './lessonDatabase.mjs';
import {id,as,setPlan} from './learningDatabase.mjs';
export async function assertRecurrence(db,t){
 await buildLessonDatabase(db);
 await db.exec('alter table public.bookings add column series_id uuid,add column recurrence_frequency text,add column series_occurrence integer;create unique index fixture_series_occurrence on public.bookings(series_id,series_occurrence)');
 const source=await readFile(new URL('../../supabase/migrations/20261118070303_recurring_calendar_lessons.sql',import.meta.url),'utf8');
 await db.exec(source.slice(source.indexOf('create function private.recurring_lesson_dates'),source.indexOf('create or replace function private.notification_preference')));
 await db.exec(await readFile(new URL('../../supabase/migrations/20261212135524_initiator_scoped_booking_recurrence.sql',import.meta.url),'utf8'));
 const value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const starts=async(days=2)=>value("select date_trunc('day',now())+make_interval(days=>$1)+interval '10 hours' value",[days]);
 const preview=(start,frequency='weekly',count=2)=>value('select public.recurring_booking_options($1,$2,$3,60,$4,$5) value',[id(3),id(1),start,frequency,count]);
 const create=(start,frequency='weekly',count=2,key=crypto.randomUUID())=>value("select public.request_recurring_tutoring_booking($1,$2,1,$3,60,'online','individual','',null,$4,$5,$6) value",[id(3),id(1),start,frequency,count,key]);
 await t.test('Student/tutor initiators obey their own tier across all recipient tiers, including Free acceptance',async()=>{
  for(const actor of [id(1),id(3)])for(const tier of ['free','pro','premium'])for(const recipientTier of ['free','pro','premium'])for(const frequency of ['daily','weekly','monthly']){
   await db.exec('begin');try{
    const recipient=actor===id(1)?id(3):id(1);await setPlan(db,actor,tier);await setPlan(db,recipient,recipientTier);await as(db,actor);const start=await starts();
    const permitted=tier==='premium'||tier==='pro'&&frequency==='weekly';
    if(!permitted){await db.exec('savepoint denied_preview');await assert.rejects(preview(start,frequency),/feature|package|tier/i);await db.exec('rollback to savepoint denied_preview;release savepoint denied_preview');await db.exec('savepoint denied_write');await assert.rejects(create(start,frequency),/feature|package|tier/i);await db.exec('rollback to savepoint denied_write;release savepoint denied_write')}
    else{
     assert.equal((await preview(start,frequency)).every(row=>row.available),true);const result=await create(start,frequency);assert.equal(result.count,2);
     await as(db,recipient);assert.equal(await value("select public.respond_to_tutoring_booking($1,'accept') value",[result.id]),'confirmed');
     await db.exec('reset role');assert.equal(await value('select count(*)::int value from public.payments'),0);
    }
   }finally{await db.exec('rollback')}
  }
 });
 let result,start,key=crypto.randomUUID();
 await t.test('Downgrade blocks new creation/extensions/previews but an exact receipt replay preserves existing invitations',async()=>{
  await setPlan(db,id(1),'premium');await setPlan(db,id(3),'free');await as(db,id(1));start=await starts();result=await create(start,'daily',2,key);
  await setPlan(db,id(1),'free');await as(db,id(1));assert.deepEqual(await create(start,'daily',2,key),result);
  await assert.rejects(create(start,'daily',3,key),/different lesson series/);await assert.rejects(create(await starts(7),'daily'),/feature|package|tier/i);await assert.rejects(preview(start,'daily'),/feature|package|tier/i);
 });
 await t.test('Each occurrence accepts/funds independently; failed funding creates no payment and per-occurrence cancellation reverses once',async()=>{
  await as(db,id(3));assert.equal(await value("select public.respond_to_tutoring_booking($1,'accept') value",[result.id]),'confirmed');
  await db.exec('reset role');const second=await value('select id value from public.bookings where series_id=$1 and series_occurrence=2',[result.seriesId]);
  await as(db,id(1));await assert.rejects(value("select public.quote_my_lesson_checkout($1,'package') value",[result.id]),/No purchased credit/);const quote=async()=>(await value("select public.quote_my_lesson_checkout($1,'checkout') value",[result.id])).quote;
  await db.exec("reset role;update private.financial_runtime set sandbox_charge_result='failed'");await as(db,id(1));let q=await quote();
  assert.equal((await value('select public.confirm_lesson_checkout($1,$2,$3) value',[result.id,q.id,crypto.randomUUID()])).status,'failed');
  await db.exec('reset role');assert.equal(await value('select count(*)::int value from public.payments'),0);assert.equal(await value('select status value from public.bookings where id=$1',[second]),'pending');
  await db.exec("update private.financial_runtime set sandbox_charge_result='succeeded'");await as(db,id(1));q=await quote();assert.equal((await value('select public.confirm_lesson_checkout($1,$2,$3) value',[result.id,q.id,crypto.randomUUID()])).status,'succeeded');
  await as(db,id(3));assert.equal(await value("select public.respond_to_tutoring_booking($1,'decline') value",[second]),'declined');
  await db.exec('reset role');assert.equal(await value('select status value from public.bookings where id=$1',[result.id]),'confirmed');assert.equal(await value('select state value from private.lesson_funds where booking_id=$1',[result.id]),'held');
  await as(db,id(1));await value("select public.respond_to_tutoring_booking($1,'cancel') value",[result.id]);await value("select public.respond_to_tutoring_booking($1,'cancel') value",[result.id]);
  await db.exec('reset role');assert.equal(await value('select state value from private.lesson_funds where booking_id=$1',[result.id]),'refunded');assert.equal(await value("select count(*)::int value from private.lesson_provider_receipts where booking_id=$1 and kind='refund' and outcome='succeeded'",[result.id]),1);
 });
 await t.test('An overlap in a later occurrence rolls back the entire proposal; previews expose no reservation',async()=>{
  await setPlan(db,id(1),'pro');await db.exec('reset role');const start=await starts(10),later=await value("select $1::timestamptz+interval '7 days' value",[start]);
  await db.query("insert into public.bookings(student_id,tutor_id,subject_id,starts_at,ends_at,status,duration_minutes,hourly_rate,total_amount) values($1,$2,1,$3,$3::timestamptz+interval '1 hour','confirmed',60,400,400)",[id(2),id(3),later]);
  const before=await value('select count(*)::int value from private.recurring_booking_requests');await as(db,id(1));const options=await preview(start);assert.equal(options[0].available,true);assert.equal(options[1].available,false);await assert.rejects(create(start),/available|booking request/i);
  await db.exec('reset role');assert.equal(await value('select count(*)::int value from private.recurring_booking_requests'),before);assert.equal(await value('select count(*)::int value from public.bookings where student_id=$1 and starts_at=$2',[id(1),start]),0);
 });
 await t.test('Exact software-trial expiry stops new repetition while a Free recipient can still accept the existing occurrence',async()=>{
  await setPlan(db,id(1),'free');await as(db,id(1));await value('select public.start_my_feature_trial($1) value',[crypto.randomUUID()]);const start=await starts(25),existing=await create(start,'daily');
  await db.exec('reset role');await db.query("update private.membership_feature_trials set starts_at=now()-interval '720 hours',expires_at=now() where owner=$1",[id(1)]);
  await as(db,id(1));await assert.rejects(preview(await starts(28),'daily'),/feature|package|tier/i);await assert.rejects(create(await starts(28),'daily'),/feature|package|tier/i);
  await as(db,id(3));assert.equal(await value("select public.respond_to_tutoring_booking($1,'accept') value",[existing.id]),'confirmed');
 });
 await t.test('Finite counts, horizon and caller isolation apply through direct RPC; monthly dates retain the local anchor',async()=>{
  await setPlan(db,id(1),'premium');await as(db,id(1));const start=await starts(70);assert.equal((await preview(start,'monthly',12)).some(row=>!row.available),true);await assert.rejects(create(start,'monthly',12),/available|booking request/i);
  await assert.rejects(preview(start,'weekly',13),/2 to 12/);await assert.rejects(preview(start,'yearly'),/2 to 12/);
  await as(db,id(2));await assert.rejects(preview(start),/valid tutor and student/);await as(db,null,'anon');await assert.rejects(preview(start),/permission denied/);
  await db.exec('reset role');const dates=(await db.query("select (starts_at at time zone 'Africa/Johannesburg')::date::text as local_date from private.recurring_lesson_dates('2030-01-31T10:00:00+02','monthly',3)")).rows.map(row=>row.local_date);assert.deepEqual(dates,['2030-01-31','2030-02-28','2030-03-31']);
 });
}
