import test from 'node:test';import assert from 'node:assert/strict';import {PGlite} from '@electric-sql/pglite';
import {buildLessonDatabase} from './helpers/lessonDatabase.mjs';import {as,id,setPlan} from './helpers/learningDatabase.mjs';
test('Lesson funding uses actual rates, verified funds and exact reversals independently of software membership',async t=>{
 const db=new PGlite(),value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const request=async(mode='online',duration=60,day=1)=>value("select public.request_tutoring_booking($1,$2,1,(date_trunc('day',now())+($3||' days')::interval+interval '10 hours'),$4,$5,'individual','') value",[id(3),id(1),day,duration,mode]);
 const quote=async(booking,source='checkout')=>(await value('select public.quote_my_lesson_checkout($1,$2) value',[booking,source])).quote;
 const confirm=(q,key=crypto.randomUUID())=>value('select public.confirm_lesson_checkout($1,$2,$3) value',[q.bookingId,q.id,key]);
 try{
  await buildLessonDatabase(db);await as(db,id(1));
  await value('select public.start_my_feature_trial($1) value',[crypto.randomUUID()]);
  assert.equal((await value('select public.my_account_billing() value')).lesson_credits.purchased,0);
  let booking,paid,quoted;
  await t.test('Pending requests spend nothing, and both formats use the actual rate and duration',async()=>{
   booking=await request();const physical=await request('in-person',90,2);
   await db.exec('reset role');assert.equal(Number(await value('select total_amount value from public.bookings where id=$1',[booking])),400);assert.equal(Number(await value('select total_amount value from public.bookings where id=$1',[physical])),750);
   assert.equal(await value('select count(*)::int value from public.payments'),0);await as(db,id(3));await value("select public.respond_to_tutoring_booking($1,'accept') value",[booking]);
   await as(db,id(1));quoted=await quote(booking);assert.equal(quoted.priceCents,40000);assert.equal(quoted.cashDueCents,40000);assert.equal(quoted.creditCents,0);
  });
  await t.test('A declined payment grants no funding; one verified retry freezes original fees',async()=>{
   await db.exec("reset role;update private.financial_runtime set sandbox_charge_result='failed'");await as(db,id(1));assert.equal((await confirm(quoted)).status,'failed');
   await db.exec('reset role');assert.equal(await value('select count(*)::int value from public.payments'),0);
   await db.exec("update private.financial_runtime set sandbox_charge_result='succeeded'");await as(db,id(1));quoted=await quote(booking);paid=await confirm(quoted);assert.equal(paid.status,'succeeded');assert.equal((await confirm(quoted)).id,paid.id);
   await setPlan(db,id(3),'premium');await db.query('update public.tutor_profiles set online_hourly_rate=900 where user_id=$1',[id(3)]);assert.equal(Number(await value('select platform_fee value from public.payments where booking_id=$1',[booking])),60);
  });
  await t.test('Cancellation returns the original cash once and late payment replay cannot revive it',async()=>{
   await as(db,id(3));await value("select public.respond_to_tutoring_booking($1,'cancel') value",[booking]);await value("select public.respond_to_tutoring_booking($1,'cancel') value",[booking]);
   await as(db,id(1));await confirm(quoted);await db.exec('reset role');assert.equal(await value("select count(*)::int value from private.billing_events where kind='refund' and target=$1",[booking]),1);assert.equal(await value("select amount_cents value from private.billing_events where kind='refund' and target=$1",[booking]),40000);
   assert.equal(await value('select status value from public.payments where booking_id=$1',[booking]),'refunded');
  });
 }finally{await db.close()}
});
