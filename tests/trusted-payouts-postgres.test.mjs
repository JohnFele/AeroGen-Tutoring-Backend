import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {buildLearningDatabase,seedLearner,as,id} from './helpers/learningDatabase.mjs';
test('Payouts use reserved server balances and confirmed sandbox provider receipts',async t=>{
 const db=new PGlite();const value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 try{
  await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql']);await seedLearner(db);
  // Existing sandbox income and an older successful withdrawal are preserved.
  await db.query("insert into public.payments(id,payee_id,amount,platform_fee,status,provider) values($1,$2,1000,150,'paid','demo')",[id(30),id(3)]);
  await db.query("insert into private.lesson_funds(booking_id,payment_id,state,source) values($1,$2,'released','checkout')",[id(10),id(30)]);
  await db.query("insert into public.payments(id,payee_id,amount,platform_fee,status,provider) values($1,$2,10000,0,'paid','unknown_legacy_provider'),($3,$2,10000,0,'paid','demo')",[id(40),id(3),id(41)]);
  await db.query("insert into private.lesson_funds(booking_id,payment_id,state,source) values($1,$2,'released','checkout'),($3,$4,'disputed','checkout')",[id(12),id(40),id(13),id(41)]);
  await db.query("insert into private.billing_events(id,owner,request_id,kind,target,amount_cents,status) values($1,$2,$3,'payout','10000',10000,'succeeded')",[id(31),id(3),id(32)]);
  const{readFile}=await import('node:fs/promises');await db.exec(await readFile(new URL('../supabase/migrations/20261202172433_trusted_sandbox_payouts.sql',import.meta.url),'utf8'));
  await as(db,id(3));
  let payoutId;
  await t.test('A request reserves released earnings and retries return the same request',async()=>{
   const key=crypto.randomUUID();const first=await value('select public.request_payout($1,$2) value',[40000,key]);
   payoutId=first.payout.id;assert.equal(first.payout.status,'queued');assert.equal(first.summary.availableCents,35000);assert.equal(first.summary.pendingCents,40000);
   assert.equal((await value('select public.request_payout($1,$2) value',[40000,key])).payout.id,first.payout.id);
   await assert.rejects(value('select public.request_payout($1,$2) value',[30000,key]),/different/);
   await assert.rejects(value('select public.request_payout($1,$2) value',[40000,crypto.randomUUID()]),/released balance/);
  });
  await t.test('Confirmed transfers debit once, replay is safe and recipients cannot see another account',async()=>{
   const result=await value('select public.refresh_payout($1) value',[payoutId]);
   assert.equal(result.payout.status,'paid');assert.equal(result.summary.availableCents,35000);assert.equal(result.summary.pendingCents,0);assert.equal(result.summary.paidCents,50000);
   assert.equal((await value('select public.refresh_payout($1) value',[payoutId])).summary.paidCents,50000);
   await as(db,id(1));await assert.rejects(value('select public.my_payouts() value'),/approved tutor/);
   await as(db,id(4));await assert.rejects(value('select public.refresh_payout($1) value',[payoutId]),/approved tutor/);
   await as(db,id(3));await assert.rejects(db.query('select * from private.payout_requests'),/permission denied/);
   await db.exec('reset role');await db.query("insert into public.profiles(id,role) values($1,'tutor');",[id(6)]);await db.query('insert into public.tutor_profiles(user_id,is_approved) values($1,true)',[id(6)]);
   await db.query("insert into auth.users(id,email,email_confirmed_at) values($1,'other-tutor@example.test',now())",[id(6)]);
   await as(db,id(6));await assert.rejects(value('select public.refresh_payout($1) value',[payoutId]),/not found/);
   await as(db,id(5));await assert.rejects(value('select public.my_payouts() value'),error=>error.code==='42501'&&/own student or tutor/.test(error.message));await as(db,id(3));
  });
  await t.test('Workers finish delayed requests without a browser and reconciliation cannot debit twice',async()=>{
   await db.exec("reset role;update private.financial_runtime set sandbox_payout_result='processing'");await as(db,id(3));
   const queued=await value('select public.request_payout($1,$2) value',[10000,crypto.randomUUID()]);
   assert.equal((await value('select public.refresh_payout($1) value',[queued.payout.id])).payout.status,'processing');
   await db.exec('reset role');await db.query("update private.sandbox_payout_receipts set settle_after=now()-interval '1 second' where payout_id=$1",[queued.payout.id]);
   await value('select private.process_payout_queue() value');await value('select private.process_payout_queue() value');
   await as(db,id(3));const result=await value('select public.my_payouts() value');assert.equal(result.summary.availableCents,25000);assert.equal(result.summary.pendingCents,0);
   assert.equal(result.payouts.find(p=>p.id===queued.payout.id).status,'paid');
  });
  await t.test('Direct subscription RPCs ignore caller outcomes; only the private adapter can decline or approve',async()=>{
   await db.exec("reset role;update private.financial_runtime set sandbox_charge_result='failed'");await as(db,id(2));
   let billing=await value('select public.my_account_billing() value');const plan=billing.plans.find(p=>p.tier==='pro');
   assert.equal((await value('select public.change_membership($1,true,$2) value',[plan.id,crypto.randomUUID()])).status,'failed');
   assert.equal((await value('select public.my_account_billing() value')).membership.plan_id,billing.membership.plan_id);
   await db.exec("reset role;update private.financial_runtime set sandbox_charge_result='succeeded'");await as(db,id(2));
   assert.equal((await value('select public.change_membership($1,false,$2) value',[plan.id,crypto.randomUUID()])).status,'succeeded');
   billing=await value('select public.my_account_billing() value');assert.equal(billing.membership.plan_id,plan.id);assert.equal(billing.financial_mode,'sandbox');assert.equal(billing.live_payments_ready,false);assert.equal(Object.hasOwn(billing.membership,'renewal_succeeds'),false);
  });
  await t.test('A confirmed failure releases its reservation and a timeout keeps it until reconciliation',async()=>{
   await db.exec("reset role;update private.financial_runtime set sandbox_payout_result='failed'");await as(db,id(3));
   const failed=await value('select public.request_payout($1,$2) value',[10000,crypto.randomUUID()]);
   assert.equal(failed.summary.availableCents,15000);
   const declined=await value('select public.refresh_payout($1) value',[failed.payout.id]);
   assert.equal(declined.payout.status,'failed');assert.equal(declined.summary.availableCents,25000);
   await db.exec("reset role;update private.financial_runtime set sandbox_payout_result='unknown_once'");await as(db,id(3));
   const queued=await value('select public.request_payout($1,$2) value',[10000,crypto.randomUUID()]);
   const uncertain=await value('select public.refresh_payout($1) value',[queued.payout.id]);
   assert.equal(uncertain.payout.status,'awaiting_confirmation');assert.equal(uncertain.summary.pendingCents,10000);
   const settled=await value('select public.refresh_payout($1) value',[queued.payout.id]);assert.equal(settled.payout.status,'paid');assert.equal(settled.summary.pendingCents,0);assert.equal(settled.summary.availableCents,15000);
   await db.exec('reset role');assert.equal((await db.query('select count(*)::int n from private.sandbox_payout_receipts where payout_id=$1',[queued.payout.id])).rows[0].n,1);
  });
  await t.test('A mismatched provider receipt remains reserved and worker errors are recorded for reconciliation',async()=>{
   await db.exec("reset role;update private.financial_runtime set sandbox_payout_result='processing'");await as(db,id(3));
   const queued=await value('select public.request_payout($1,$2) value',[10000,crypto.randomUUID()]);await value('select public.refresh_payout($1) value',[queued.payout.id]);
   await db.exec('reset role');await db.query('update private.sandbox_payout_receipts set amount_cents=10001 where payout_id=$1',[queued.payout.id]);
   assert.equal((await value('select private.process_payout_queue() value')).errors,1);
   const record=(await db.query('select * from private.payout_requests where id=$1',[queued.payout.id])).rows[0];assert.equal(record.status,'processing');assert.equal(record.last_error_code,'PT409');assert.ok(record.next_attempt_at);
   await as(db,id(3));assert.equal((await value('select public.my_payouts() value')).summary.pendingCents,10000);
  });
  await t.test('Audit and financial environments are immutable and live mode fails closed',async()=>{
   await db.exec('reset role');
   await assert.rejects(db.query("update private.payout_requests set amount_cents=1 where id=$1",[payoutId]),/immutable/);
   await assert.rejects(db.query("update private.payout_events set reason='edited' where payout_id=$1",[payoutId]),/append-only/);
   await assert.rejects(db.query("update public.payments set financial_environment='live' where id=$1",[id(30)]),/cannot be moved/);
   await assert.rejects(db.exec("update private.financial_runtime set mode='live'"),/check constraint/);
   await db.exec("update private.financial_runtime set mode='disabled'");await as(db,id(3));
   await assert.rejects(value('select public.request_payout($1,$2) value',[10000,crypto.randomUUID()]),/unavailable/);
   await assert.rejects(db.query('select private.process_one_payout($1)',[payoutId]),/permission denied/);
   await assert.rejects(db.query('select public.set_mock_renewal_result(true)'),/permission denied/);
  });
 }finally{await db.close()}
});
