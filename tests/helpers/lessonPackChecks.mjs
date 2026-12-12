import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {buildLessonDatabase} from './lessonDatabase.mjs';
import {as,id,setPlan} from './learningDatabase.mjs';
export async function assertLessonPacks(db,t){
 await buildLessonDatabase(db);
 // Match production constraints absent from the small existing fixture.
 await db.exec("alter table private.lesson_funds add constraint lesson_funds_source_check check(source in('checkout','package'));alter table private.billing_events add constraint billing_events_kind_check check(kind in('subscription','renewal','lesson','payout','refund'))");
 await db.exec(await readFile(new URL('../../supabase/migrations/20261212153509_tutor_specific_funded_lesson_packs.sql',import.meta.url),'utf8'));
 await db.exec(await readFile(new URL('../../supabase/migrations/20261212155936_tutor_pack_role_eligibility.sql',import.meta.url),'utf8'));
 await db.query('update public.tutor_profiles set in_person_hourly_rate=400,public_name=$1 where user_id=$2',['Pack Tutor',id(3)]);
 await setPlan(db,id(1),'free');await setPlan(db,id(3),'free');
 const value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const mine=()=>value('select public.my_lesson_packs() value');
 const quote=async()=>{await as(db,id(1));return (await value("select public.quote_tutor_lesson_pack($1,'in-person',60,4) value",[id(3)])).quote};
 const confirm=(q,key=crypto.randomUUID())=>value('select public.confirm_tutor_lesson_pack($1,$2) value',[q.id,key]);
 const request=async(day=1,mode='in-person',duration=60)=>{await as(db,id(1));return value("select public.request_tutoring_booking($1,$2,1,date_trunc('day',now())+($3||' days')::interval+interval '10 hours',$4,$5,'individual','') value",[id(3),id(1),day,duration,mode]);};
 const respond=async(booking,action,actor=id(3))=>{await as(db,actor);return value('select public.respond_to_lesson_booking($1,$2) value',[booking,action]);};
 let q,purchase,pack,booking;
 await t.test('Free and trial software mint no pack value; four R400 hours quote exactly R1,600',async()=>{
  await as(db,id(1));assert.equal((await mine()).packs.length,0);await value('select public.start_my_feature_trial($1) value',[crypto.randomUUID()]);assert.equal((await mine()).packs.length,0);
  q=await quote();assert.equal(q.totalCents,160000);assert.equal(q.unitCents,40000);assert.equal(q.commissionBps,1500);assert.equal(q.discountBps,0);
 });
 await t.test('A failed server charge creates no units; a fresh verified purchase is exactly-once',async()=>{
  await db.exec("reset role;update private.financial_runtime set sandbox_charge_result='failed'");await as(db,id(1));const failed=await confirm(q);assert.equal(failed.receipt.status,'failed');assert.equal(failed.packs.length,0);
  await db.exec("reset role;update private.financial_runtime set sandbox_charge_result='succeeded'");q=await quote();const key=crypto.randomUUID();purchase=await confirm(q,key);pack=purchase.packs[0];assert.equal(Number(pack.available),4);assert.equal(purchase.receipt.amount_cents,160000);
  assert.equal((await confirm(q,key)).receipt.id,purchase.receipt.id);assert.equal((await confirm(q)).packs.length,1);
 });
 await t.test('A pending request spends nothing; acceptance atomically reserves one matching original-value unit',async()=>{
  booking=await request();assert.equal(Number((await mine()).packs[0].available),4);await respond(booking,'accept');await respond(booking,'accept');await as(db,id(1));let result=await mine();assert.equal(Number(result.packs[0].reserved),1);assert.equal(Number(result.packs[0].available),3);
  await db.exec('reset role');const payment=(await db.query('select p.amount,p.platform_fee,f.source from public.payments p join private.lesson_funds f on f.payment_id=p.id where p.booking_id=$1',[booking])).rows[0];assert.equal(Number(payment.amount),400);assert.equal(Number(payment.platform_fee),60);assert.equal(payment.source,'tutor_pack');
 });
 await t.test('Cancellation restores the unit once, never creating a second cash refund or changing legacy balances',async()=>{
  await respond(booking,'cancel',id(1));await respond(booking,'cancel',id(1));await as(db,id(1));assert.equal(Number((await mine()).packs[0].available),4);
  const billing=await value('select public.my_account_billing() value');assert.equal(billing.lesson_credits.purchased,0);assert.equal(billing.lesson_credits.available,0);
  await db.exec('reset role');assert.equal(Number(await value('select amount_cents value from private.lesson_refunds where booking_id=$1',[booking])),0);
 });
 await t.test('Rate and commission changes do not reprice purchased units; wrong format/duration do not consume them',async()=>{
  await db.exec('reset role');await db.query('update public.tutor_profiles set in_person_hourly_rate=650 where user_id=$1',[id(3)]);await setPlan(db,id(3),'premium');
  booking=await request(2);await respond(booking,'accept');await db.exec('reset role');const payment=(await db.query('select amount,platform_fee from public.payments where booking_id=$1',[booking])).rows[0];assert.equal(Number(payment.amount),400);assert.equal(Number(payment.platform_fee),60);
  for(const [day,mode,duration] of [[3,'online',60],[4,'in-person',90]]){const b=await request(day,mode,duration);await respond(b,'accept');await db.exec('reset role');assert.equal(Number(await value('select count(*) value from public.payments where booking_id=$1',[b])),0);}
 });
 await t.test('Partial refund excludes the reserved unit, preserves original value, and is idempotent',async()=>{
  await db.exec("reset role;update private.financial_runtime set sandbox_refund_result='failed'");await as(db,id(1));const failed=await value('select public.refund_tutor_lesson_pack($1,$2,3) value',[pack.id,crypto.randomUUID()]);assert.equal(failed.receipt.status,'failed');assert.equal(Number(failed.packs[0].available),3);
  await db.exec("reset role;update private.financial_runtime set sandbox_refund_result='succeeded'");
  await as(db,id(1));const key=crypto.randomUUID(),result=await value('select public.refund_tutor_lesson_pack($1,$2,3) value',[pack.id,key]);assert.equal(result.receipt.status,'succeeded');assert.equal(result.receipt.amount_cents,120000);assert.equal(Number(result.packs[0].refunded),3);assert.equal(Number(result.packs[0].reserved),1);
  assert.equal((await value('select public.refund_tutor_lesson_pack($1,$2,3) value',[pack.id,key])).receipt.id,result.receipt.id);
  await assert.rejects(value('select public.refund_tutor_lesson_pack($1,$2,1) value',[pack.id,crypto.randomUUID()]),/balance changed/);
 });
 await t.test('A withdrawn tutor prevents new purchases but unused original units remain refundable',async()=>{
  await respond(booking,'cancel',id(1));await db.exec('reset role');await db.query('update public.tutor_profiles set is_approved=false where user_id=$1',[id(3)]);
  await assert.rejects(quote(),/not offering/);await as(db,id(1));const result=await value('select public.refund_tutor_lesson_pack($1,$2,1) value',[pack.id,crypto.randomUUID()]);assert.equal(result.receipt.amount_cents,40000);assert.equal(Number(result.packs[0].refunded),4);
  await db.exec('reset role');await db.query('update public.tutor_profiles set is_approved=true where user_id=$1',[id(3)]);
 });
 await t.test('Only the tutor can approve discounts; stale purchase quotes require fresh review',async()=>{
  q=await quote();await as(db,id(3));await value("select public.save_tutor_pack_rule('in-person',60,4,1000,true) value");
  await as(db,id(1));await assert.rejects(confirm(q),/terms changed/);q=await quote();assert.equal(q.discountBps,1000);assert.equal(q.totalCents,234000);
  await assert.rejects(value("select public.save_tutor_pack_rule('in-person',60,4,3000,true) value"),/own tutor/);
  await as(db,id(3));await assert.rejects(value("select public.save_tutor_pack_rule('in-person',60,4,5000,true) value"),/between 0 and 30 percent/);
 });
 await t.test('Other accounts and anonymous callers cannot read, refund or forge funded pack units',async()=>{
  await as(db,id(2));assert.equal((await mine()).packs.length,0);await assert.rejects(value('select public.refund_tutor_lesson_pack($1,$2,4) value',[pack.id,crypto.randomUUID()]),/unavailable/);
  await as(db,null,'anon');await assert.rejects(mine(),/permission denied/);await as(db,id(1));await assert.rejects(value('select private.pack_gateway($1,$2,\'charge\',1) value',[id(1),crypto.randomUUID()]),/permission denied/);
  await assert.rejects(db.query('insert into private.tutor_pack_units(pack_id,ordinal) values($1,5)',[pack.id]),/permission denied/);
 });
 await t.test('Packs bought after acceptance can fund an unpaid lesson once, and used units are not refundable',async()=>{
  const b=await request(6);await respond(b,'accept');q=await quote();const bought=await confirm(q),p=bought.packs.find(p=>Number(p.available)===4);
  const applied=await value('select public.apply_tutor_lesson_pack($1,$2) value',[b,p.id]);assert.equal(applied.booking.payment_source,'tutor_pack');assert.equal(applied.payment.amount,585);
  assert.equal((await value('select public.apply_tutor_lesson_pack($1,$2) value',[b,p.id])).payment.id,applied.payment.id);
  await db.exec('reset role');await value('select private.settle_lesson($1,true) value',[b]);await as(db,id(1));
  const result=await value('select public.refund_tutor_lesson_pack($1,$2,3) value',[p.id,crypto.randomUUID()]);const saved=result.packs.find(row=>row.id===p.id);assert.equal(Number(saved.used),1);assert.equal(Number(saved.refunded),3);assert.equal(result.receipt.amount_cents,175500);
 });
 await t.test('A tutor profile retained after a role change cannot sell new packs',async()=>{
  await db.exec('reset role');await db.query("update public.profiles set role='admin' where id=$1",[id(3)]);await assert.rejects(quote(),/not offering/);
  await db.exec('reset role');await db.query("update public.profiles set role='tutor' where id=$1",[id(3)]);
 });
}
