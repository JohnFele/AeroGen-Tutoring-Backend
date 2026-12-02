import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {buildLearningDatabase,seedLearner,as,id,setPlan} from './helpers/learningDatabase.mjs';
import {readFile} from 'node:fs/promises';
test('Server quotes implement purchases, prorated upgrades, cancellation and replay protection',async t=>{
 const db=new PGlite(),value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 try{
  await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql','20261202172433_trusted_sandbox_payouts.sql','20261202175522_deployment_environment_isolation.sql']);await seedLearner(db);
  await db.exec(await readFile(new URL('../supabase/migrations/20261202205118_subscription_lifecycle.sql',import.meta.url),'utf8'));
  await as(db,id(1));const initial=await value('select public.my_account_billing() value');
  const pro=initial.plans.find(p=>p.tier==='pro'),premium=initial.plans.find(p=>p.tier==='premium'),free=initial.plans.find(p=>p.tier==='free');
  const quote=plan=>value('select public.quote_my_subscription_change($1) value',[plan]);
  const confirm=(q,key=crypto.randomUUID())=>value('select public.confirm_subscription_quote($1,$2) value',[q.id,key]);
  await t.test('Declined purchases grant nothing; a confirmed receipt alone activates the selected package',async()=>{
   const q=(await quote(pro.id)).quote;assert.equal(q.action,'purchase');assert.equal(q.amountDueCents,7900);
   await db.exec("reset role;update private.financial_runtime set sandbox_charge_result='failed'");await as(db,id(1));
   assert.equal((await confirm(q)).status,'failed');assert.equal((await value('select public.my_feature_entitlements() value')).financial.tier,'free');
   await db.exec("reset role;update private.financial_runtime set sandbox_charge_result='succeeded'");await as(db,id(1));
   const paid=await confirm((await quote(pro.id)).quote);assert.equal(paid.status,'succeeded');assert.equal(paid.entitlements.features.tier,'pro');
  });
  let upgrade,upgradeKey,upgradeResult;
  await t.test('A half-cycle R79 to R149 upgrade quotes R35 and preserves renewal time',async()=>{
   await db.exec('reset role');await db.query("update private.memberships set period_start=now()-interval '360 hours',period_end=now()+interval '360 hours' where owner=$1",[id(1)]);await as(db,id(1));
   const before=await value('select public.my_account_billing() value');upgrade=(await quote(premium.id)).quote;upgradeKey=crypto.randomUUID();
   assert.equal(upgrade.action,'upgrade');assert.equal(upgrade.amountDueCents,3500);upgradeResult=await confirm(upgrade,upgradeKey);
   assert.equal(upgradeResult.status,'succeeded');assert.equal(upgradeResult.billing.membership.period_end,before.membership.period_end);assert.equal(upgradeResult.entitlements.features.tier,'premium');
  });
  await t.test('Retrying and replaying older receipts cannot duplicate a charge or downgrade later access',async()=>{
   assert.equal((await confirm(upgrade,upgradeKey)).id,upgradeResult.id);assert.equal((await confirm(upgrade)).id,upgradeResult.id);
   await db.exec('reset role');assert.equal((await db.query('select count(*)::int n from private.subscription_charge_receipts where subject_id=$1',[upgrade.id])).rows[0].n,1);
   await as(db,id(2));await assert.rejects(confirm(upgrade),/unavailable|not found/);await as(db,id(1));
  });
  await t.test('Cancellation remains possible during a gateway outage and does not end paid access early',async()=>{
   const q=(await quote(free.id)).quote;assert.equal(q.action,'cancel');assert.equal(q.amountDueCents,0);
   await db.exec("reset role;update private.financial_runtime set mode='disabled'");await as(db,id(1));
   const cancelled=await confirm(q);assert.equal(cancelled.status,'scheduled');assert.equal(cancelled.entitlements.features.tier,'premium');assert.equal(cancelled.billing.membership.next_plan_id,free.id);
   const delayed=await confirm(upgrade,upgradeKey);assert.equal(delayed.id,upgradeResult.id);assert.equal(delayed.billing.membership.next_plan_id,free.id);
  });
 }finally{await db.close()}
});
