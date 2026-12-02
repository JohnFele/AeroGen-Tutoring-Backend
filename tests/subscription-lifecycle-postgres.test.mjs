import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {buildLearningDatabase,seedLearner,as,id,setPlan} from './helpers/learningDatabase.mjs';
import {readFile} from 'node:fs/promises';
const migrations=['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql','20261202172433_trusted_sandbox_payouts.sql','20261202175522_deployment_environment_isolation.sql'];
test('Subscription renewal grace is unpaid, fixed to the original due time and enforced without workers',async t=>{
 const db=new PGlite(),value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 try{
  await buildLearningDatabase(db,migrations);await seedLearner(db);
  await db.exec(await readFile(new URL('../supabase/migrations/20261202205118_subscription_lifecycle.sql',import.meta.url),'utf8'));
  await setPlan(db,id(1),'premium');
  await db.query("update private.memberships set period_start=now()-interval '31 days',period_end=now()-interval '1 day' where owner=$1",[id(1)]);
  await db.exec("update private.financial_runtime set sandbox_charge_result='failed'");await as(db,id(1));
  await t.test('A declined renewal retains paid software capacity without granting paid financial value',async()=>{
   const before=await value('select public.my_feature_entitlements() value');assert.equal(before.features.source,'grace');assert.equal(before.limits.activeGoals,60);
   const billing=await value('select public.my_account_billing() value');assert.equal(billing.renewal.status,'past_due');assert.equal(billing.renewal.graceActive,true);
   assert.equal(Date.parse(billing.renewal.graceEndsAt)-Date.parse(billing.renewal.dueAt),168*3600000);
   const access=await value('select public.my_feature_entitlements() value');assert.equal(access.financial.tier,'free');assert.equal(access.features.tier,'premium');
   assert.equal(billing.events.filter(e=>e.kind==='renewal'&&e.status==='succeeded').length,0);
  });
  await t.test('Reads and retries never reset the due time or the grace deadline',async()=>{
   const first=await value('select public.my_account_billing() value');await value('select public.my_account_billing() value');
   const next=await value('select public.my_account_billing() value');assert.equal(next.renewal.graceEndsAt,first.renewal.graceEndsAt);assert.equal(next.events.length,first.events.length);
   await db.exec('reset role');await db.query("update private.subscription_renewals set next_attempt_at=clock_timestamp()-interval '1 second' where id=$1",[next.renewal.cycleId]);
   const retry=await value('select private.process_subscription_renewals(100) value');assert.equal(retry.processed,1);assert.equal((await value('select private.process_subscription_renewals(100) value')).processed,0);
   await as(db,id(1));const repeated=await value('select public.my_account_billing() value');assert.equal(repeated.renewal.graceEndsAt,first.renewal.graceEndsAt);assert.equal(repeated.events.length,first.events.length+1);
  });
  await t.test('A successful recovery preserves the original cycle anchor and is applied once',async()=>{
   await db.exec("reset role;update private.financial_runtime set sandbox_charge_result='succeeded'");
   const cycle=(await db.query('select * from private.subscription_renewals where owner=$1',[id(1)])).rows[0];
   await db.query('select private.attempt_subscription_renewal($1,false)',[cycle.id]);await db.query('select private.attempt_subscription_renewal($1,false)',[cycle.id]);
   await as(db,id(1));const billing=await value('select public.my_account_billing() value');assert.equal(billing.renewal.status,'active');assert.equal(Date.parse(billing.membership.period_start),new Date(cycle.due_at).getTime());
   assert.equal(Date.parse(billing.membership.period_end)-new Date(cycle.due_at).getTime(),720*3600000);assert.equal(billing.events.filter(e=>e.kind==='renewal'&&e.status==='succeeded').length,1);
  });
 }finally{await db.close()}
});
