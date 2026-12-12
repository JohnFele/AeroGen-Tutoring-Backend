import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {buildLessonDatabase} from './lessonDatabase.mjs';
import {id,as,setPlan} from './learningDatabase.mjs';
export async function assertTutorEconomics(db,t){
 await buildLessonDatabase(db);
 await db.exec("alter table private.tutor_library_items add column if not exists minimum_tier text default 'free',add column if not exists audience text default 'tutors'");
 await db.exec(await readFile(new URL('../../supabase/migrations/20261212141716_catalogue_delivery_and_tutor_economics.sql',import.meta.url),'utf8'));
 await setPlan(db,id(3),'free');
 const value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const own=()=>value('select public.my_tutor_commission_economics() value');
 async function seed(index,amount,fee,state,status='paid',environment='sandbox',payee=id(3)){
  const booking=id(100+index),payment=id(200+index);
  await db.query("insert into public.bookings(id,student_id,tutor_id,subject_id,starts_at,ends_at,status,duration_minutes,hourly_rate,total_amount,teaching_mode) values($1,$2,$3,1,now()-interval '1 day',now(),'completed',60,$4,$4,'online')",[booking,id(1),payee,amount]);
  await db.query("insert into public.payments(id,booking_id,payer_id,payee_id,status,amount,platform_fee,currency,paid_at,financial_environment) values($1,$2,$3,$4,$5,$6,$7,'ZAR',now()-interval '1 day',$8)",[payment,booking,id(1),payee,status,amount,fee,environment]);
  await db.query("insert into private.lesson_funds(booking_id,payment_id,source,state,funded_at,funded_commission_bps) values($1,$2,'checkout',$3,now()-interval '1 day',$4)",[booking,payment,state,Math.round(fee/amount*10000)]);
 }
 await seed(1,4000,800,'released');await seed(2,6000,600,'released');await seed(3,1000,150,'held');await seed(4,500,75,'disputed');await seed(5,2000,300,'refunded','refunded');await seed(6,9000,1350,'released','paid','sandbox',id(4));
 await db.query("insert into private.billing_events(owner,request_id,kind,target,amount_cents,status,financial_environment) values($1,$2,'subscription','previous-tutor-contract',14900,'succeeded','sandbox')",[id(3),crypto.randomUUID()]);
 await t.test('Released, held and disputed income are disjoint, scope to the owner and exclude refunded funds',async()=>{
  await as(db,id(3));const result=await own();assert.equal(result.ownerId,id(3));assert.equal(result.totals.releasedCents,860000);assert.equal(result.totals.heldCents,85000);assert.equal(result.totals.disputedCents,42500);
  assert.equal(result.period.grossCents,1000000);assert.equal(result.period.historicalCommissionCents,140000);assert.equal(result.period.subscriptionFeesPaidCents,14900);assert.equal(result.period.netAfterPaidFeesCents,845100);assert.equal(result.historyCount,5);
  assert.deepEqual(result.history.filter(row=>row.state==='released').map(row=>row.funded_commission_bps).sort((a,b)=>a-b),[1000,2000]);
 });
 await t.test('R10,000 comparisons use current catalogue rates and subtract the full subscription fee',async()=>{
  const result=await own(),byTier=Object.fromEntries(result.comparisons.map(row=>[row.tier,row]));
  assert.equal(byTier.free.netAfterFeeCents,850000);assert.equal(byTier.pro.netAfterFeeCents,865100);assert.equal(byTier.premium.netAfterFeeCents,870100);
  assert.equal(byTier.pro.differenceVsFreeCents,15100);assert.equal(byTier.premium.differenceVsFreeCents,20100);
 });
 await t.test('Trial software never discounts the financial tier or rewrites historical commissions',async()=>{
  await db.exec('reset role');await db.query("insert into private.membership_feature_trials(owner,plan_id,starts_at,expires_at) select $1,id,now(),now()+interval '720 hours' from private.billing_plans where audience='tutor' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)",[id(3)]);
  await as(db,id(3));const result=await own();assert.equal(result.software.tier,'premium');assert.equal(result.financial.tier,'free');assert.equal(result.financial.commissionBps,1500);assert.equal(result.period.historicalCommissionCents,140000);
  await setPlan(db,id(3),'premium');await as(db,id(3));const paid=await own();assert.equal(paid.financial.commissionBps,1000);assert.equal(paid.period.historicalCommissionCents,140000);
 });
 await t.test('Anonymous, students and substituted account arguments cannot read tutor economics',async()=>{
  await as(db,id(1));await assert.rejects(own(),/own tutor account/);await as(db,null,'anon');await assert.rejects(own(),/permission denied/);await as(db,id(4));assert.equal((await own()).historyCount,1);
  await assert.rejects(value('select public.my_tutor_commission_economics($1) value',[id(3)]),/does not exist/);
 });
 await t.test('Delivery metadata exposes only shipped switches and published library tiers',async()=>{
  await db.exec('reset role');
  await as(db,null,'anon');const catalogue=await value('select public.public_membership_catalogue() value');assert.equal(catalogue.delivery.library.pro,true);assert.equal('ownerId' in catalogue.delivery,false);assert.ok(catalogue.plans.every(plan=>!('owner' in plan)));
  await db.exec('reset role');await db.exec("update private.tutor_library_items set status='archived' where minimum_tier='pro'");await as(db,null,'anon');assert.equal((await value('select public.public_membership_catalogue() value')).delivery.library.pro,false);
 });
 await t.test('Held transitions count once; refunds before final settlement remove only their own value',async()=>{
  await db.exec('reset role;begin');try{
   await db.query("update private.lesson_funds set state='released' where booking_id=$1",[id(103)]);await as(db,id(3));let result=await own();
   assert.equal(result.totals.heldCents,0);assert.equal(result.totals.releasedCents,945000);assert.equal(result.period.grossCents,1100000);
   await db.exec('reset role');await seed(8,100,15,'held');await db.query("update public.payments set status='refunded' where id=$1",[id(208)]);await db.query("update private.lesson_funds set state='refunded' where booking_id=$1",[id(108)]);await as(db,id(3));result=await own();assert.equal(result.period.grossCents,1100000);assert.equal(result.totals.releasedCents,945000);assert.equal(result.totals.heldCents,0);
  }finally{await db.exec('rollback')}
 });
 await t.test('Even privileged historical rows from another environment cannot contaminate income records',async()=>{
  await db.exec('reset role');
  // Disposable database only: model an old imported row without changing the production binding.
  try{await db.exec("set session_replication_role='replica'");await seed(7,10000,1500,'released','paid','live')}finally{await db.exec("set session_replication_role='origin'")}
  await as(db,id(3));const result=await own();assert.equal(result.environment,'sandbox');assert.equal(result.historyCount,5);assert.equal(result.period.grossCents,1000000);
 });
}
