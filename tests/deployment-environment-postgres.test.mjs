import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import {buildLearningDatabase,seedLearner,as,id} from './helpers/learningDatabase.mjs';
test('Database environment bindings prevent mock/live mixing, direct RPC bypasses and demo seeding',async()=>{
 const db=new PGlite();
 try{
  await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql','20261202172433_trusted_sandbox_payouts.sql']);
  await db.exec('alter table public.profiles add column demo_dataset text;alter table public.tutor_profiles add column demo_dataset text');
  await db.exec(await readFile(new URL('../supabase/migrations/20261202175522_deployment_environment_isolation.sql',import.meta.url),'utf8'));
  const value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
  await as(db,null,'anon');const sandbox=await value('select public.deployment_environment() value');assert.equal(sandbox.dataEnvironment,'sandbox');assert.equal(sandbox.paymentsEnabled,true);
  await assert.rejects(db.exec("select private.bind_live_environment()"),/permission denied/);
  await db.exec('reset role');await seedLearner(db);
  await assert.rejects(db.exec('select private.bind_live_environment()'),/empty project/);
  assert.equal((await value('select public.deployment_environment() value')).billingMode,'sandbox');
  // Test the exact bootstrap path in a separate empty database below.
 }finally{await db.close()}
 const live=new PGlite();
 try{
  await buildLearningDatabase(live,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql','20261202172433_trusted_sandbox_payouts.sql']);
  await live.exec('alter table public.profiles add column demo_dataset text;alter table public.tutor_profiles add column demo_dataset text');
  await live.exec(await readFile(new URL('../supabase/migrations/20261202175522_deployment_environment_isolation.sql',import.meta.url),'utf8'));
  await live.exec('select private.bind_live_environment()');
  let metadata=(await live.query('select public.deployment_environment() value')).rows[0].value;assert.equal(metadata.dataEnvironment,'live');assert.equal(metadata.paymentsEnabled,false);
  await assert.rejects(live.exec("update private.financial_runtime set mode='sandbox'"),/sandbox/);
  await assert.rejects(live.exec("select private.assert_demo_environment()"),/sandbox/);
  await assert.rejects(live.query("insert into public.profiles(id,role,demo_dataset) values($1,'student','test-seed')",[id(9)]),/Demo/);
  await live.exec('alter table auth.users add column raw_app_meta_data jsonb');
  await assert.rejects(live.query("insert into auth.users(id,raw_app_meta_data) values($1,'{\"demo_dataset\":\"fixture\"}')",[id(9)]),/Demo/);
  await seedLearner(live);await as(live,id(3));
  await assert.rejects(live.query('select public.request_payout(10000,$1)',[crypto.randomUUID()]),/not enabled/);
  await assert.rejects(live.query('select public.change_membership($1,true,$2)',['student-pro',crypto.randomUUID()]),/not enabled/);
  assert.equal((await live.query('select public.my_payouts() value')).rows[0].value.summary.environment,'live');
  await assert.rejects(live.query("select public.my_tutor_earnings_statement(current_date-1,current_date)"),/Income statements/);
  await live.exec('reset role');
  await assert.rejects(live.query("insert into public.payments(id,status,provider,financial_environment) values($1,'paid','demo','sandbox')",[id(30)]),/not enabled/);
  await assert.rejects(live.exec("update private.deployment_data_binding set data_environment='sandbox'"),/cannot/);
  metadata=(await live.query('select public.deployment_environment() value')).rows[0].value;assert.equal(metadata.paymentsEnabled,false);
 }finally{await live.close()}
});
