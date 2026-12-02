import test from'node:test';import assert from'node:assert/strict';import{PGlite}from'@electric-sql/pglite';import{readFile}from'node:fs/promises';
import{buildLessonDatabase,lessonMigration}from'./helpers/lessonDatabase.mjs';import{as,id,setPlan}from'./helpers/learningDatabase.mjs';
test('Purchased credit contracts survive membership changes, top-ups and exact-once refund reconciliation',async t=>{
 const db=new PGlite(),value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const request=async(day,duration=60)=>value("select public.request_tutoring_booking($1,$2,1,date_trunc('day',now())+$3*interval '1 day'+interval '10 hours',$4,'online','individual','') value",[id(3),id(1),day,duration]);
 const quote=async booking=>(await value("select public.quote_my_lesson_checkout($1,'package') value",[booking])).quote;
 const pay=q=>value('select public.confirm_lesson_checkout($1,$2,$3) value',[q.bookingId,q.id,crypto.randomUUID()]);
 try{
  await buildLessonDatabase(db,{migrate:false});
  await db.query("insert into private.billing_events(owner,request_id,kind,target,amount_cents,status,lesson_credits_awarded) values($1,$2,'subscription','learning',179900,'succeeded',8)",[id(1),crypto.randomUUID()]);
  await db.query("insert into public.bookings(id,student_id,tutor_id,subject_id,starts_at,ends_at,status,hourly_rate,total_amount,duration_minutes,teaching_mode) values($1,$2,$3,1,now()-interval '2 days',now()-interval '2 days'+interval '1 hour','completed',600,600,60,'online')",[id(90),id(1),id(3)]);
  await db.query("insert into public.payments(id,booking_id,payer_id,payee_id,provider,status,amount,platform_fee,paid_at) values($1,$2,$3,$4,'demo','paid',600,60,now()-interval '2 days')",[id(91),id(90),id(1),id(3)]);
  await db.query("insert into private.lesson_funds(booking_id,payment_id,source,state,top_up_cents) values($1,$2,'package','released',37000)",[id(90),id(91)]);
  const original=await value('select to_jsonb(p) value from public.payments p where id=$1',[id(91)]);
  await db.exec(await readFile(new URL('../supabase/migrations/'+lessonMigration,import.meta.url),'utf8'));
  let booking,q;
  await t.test('Backfill preserves purchased units, original funded fees and the Free account credit balance',async()=>{
   await as(db,id(1));const billing=await value('select public.my_account_billing() value');assert.equal(billing.lesson_credits.purchased,8);assert.equal(billing.lesson_credits.available,7);assert.equal(billing.lesson_credit_terms[0].allowance_cents,23000);assert.equal(billing.lesson_credit_terms[0].max_duration,60);
   await db.exec('reset role');assert.deepEqual(await value('select to_jsonb(p) value from public.payments p where id=$1',[id(91)]),original);
  });
  await t.test('A 90-minute lesson can be accepted and paid in full despite an older 60-minute package',async()=>{
   await as(db,id(1));const long=await request(1,90);await as(db,id(3));assert.equal(await value("select public.respond_to_tutoring_booking($1,'accept') value",[long]),'confirmed');
   await as(db,id(1));await assert.rejects(quote(long),/No purchased credit covers/);const cash=(await value("select public.quote_my_lesson_checkout($1,'checkout') value",[long])).quote;assert.equal(cash.cashDueCents,60000);assert.equal((await pay(cash)).status,'succeeded');
  });
  await t.test('Acceptance reserves one genuine credit without charging the unpaid top-up or freezing commission early',async()=>{
   await as(db,id(1));booking=await request(2);await as(db,id(3));await value("select public.respond_to_tutoring_booking($1,'accept') value",[booking]);
   await as(db,id(1));const billing=await value('select public.my_account_billing() value');assert.equal(billing.lesson_credits.available,6);assert.equal(billing.lesson_credits.reserved,1);
   await db.exec('reset role');assert.equal(await value('select paid_at value from public.payments where booking_id=$1',[booking]),null);assert.equal(await value('select funded_commission_bps value from private.lesson_funds where booking_id=$1',[booking]),null);
   await setPlan(db,id(3),'premium');await db.query('update public.tutor_profiles set online_hourly_rate=900 where user_id=$1',[id(3)]);
   await as(db,id(1));q=await quote(booking);assert.equal(q.priceCents,40000);assert.equal(q.creditCents,23000);assert.equal(q.cashDueCents,17000);assert.equal(q.commissionBps,1000);
   await db.exec("reset role;update private.financial_runtime set sandbox_charge_result='failed'");await as(db,id(1));assert.equal((await pay(q)).status,'failed');
   await db.exec("reset role;update private.financial_runtime set sandbox_charge_result='succeeded'");await as(db,id(1));q=await quote(booking);assert.equal((await pay(q)).status,'succeeded');
   await db.exec('reset role');assert.equal(Number(await value('select platform_fee value from public.payments where booking_id=$1',[booking])),40);
  });
  await t.test('A failed refund retains the credit and cash until the worker confirms exactly one original reversal',async()=>{
   await db.exec("update private.financial_runtime set sandbox_refund_result='failed'");await as(db,id(1));
   const cancelled=await value("select public.respond_to_lesson_booking($1,'cancel') value",[booking]);assert.equal(cancelled.status,'cancelled');assert.equal(cancelled.booking.refund_status,'pending');assert.equal(cancelled.billing.lesson_credits.available,6);
   await db.exec('reset role');await db.exec("update private.financial_runtime set sandbox_refund_result='succeeded';update private.lesson_refunds set next_attempt_at=clock_timestamp()-interval '1 second' where state='pending'");
   await value('select private.process_lesson_refunds(100) value');await value('select private.process_lesson_refunds(100) value');
   assert.equal(await value("select count(*)::int value from private.billing_events where kind='refund' and target=$1",[booking]),1);assert.equal(await value("select amount_cents value from private.billing_events where kind='refund' and target=$1",[booking]),17000);
   await as(db,id(1));assert.equal((await value('select public.my_account_billing() value')).lesson_credits.available,7);await pay(q);
   await db.exec('reset role');assert.equal(await value("select state value from private.lesson_funds where booking_id=$1",[booking]),'refunded');assert.deepEqual(await value('select to_jsonb(p) value from public.payments p where id=$1',[id(91)]),original);
  });
  await t.test('Cancelling an unpaid top-up returns the same credit and refunds zero cash',async()=>{
   await as(db,id(1));const pending=await request(3);await as(db,id(3));await value("select public.respond_to_tutoring_booking($1,'accept') value",[pending]);
   await as(db,id(1));const cancelled=await value("select public.respond_to_lesson_booking($1,'cancel') value",[pending]);assert.equal(cancelled.billing.lesson_credits.available,7);
   await db.exec('reset role');assert.equal(await value("select amount_cents value from private.billing_events where kind='refund' and target=$1",[pending]),0);
   assert.equal(await value("select count(*)::int value from private.lesson_provider_receipts where booking_id=$1 and kind='charge'",[pending]),0);
  });
  await t.test('Direct clients cannot mint credits, forge receipts, modify funded fees or run the worker',async()=>{
   await as(db,id(1));await assert.rejects(db.query('select * from private.lesson_credit_lots'),/permission denied/);await assert.rejects(db.query('select public.process_lesson_refunds(100)'),/permission denied/);
   await assert.rejects(db.query('update public.payments set platform_fee=0'),/permission denied/);await assert.rejects(db.query("insert into private.lesson_provider_receipts default values"),/permission denied/);
   await db.exec('reset role');await assert.rejects(db.query('update public.payments set platform_fee=1 where id=$1',[id(91)]),/immutable/);await assert.rejects(db.query('update private.lesson_credit_lots set allowance_cents=99999'),/immutable/);
  });
 }finally{await db.close()}
});
