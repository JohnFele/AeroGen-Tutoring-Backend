import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import {buildLearningDatabase,seedLearner,as,id,setPlan} from './helpers/learningDatabase.mjs';

test('Subscription transitions enforce exact boundaries and preserve existing learning and financial records',async t=>{
 const db=new PGlite(),value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const quote=async plan=>(await value('select public.quote_my_subscription_change($1) value',[plan])).quote;
 const confirm=q=>value('select public.confirm_subscription_quote($1,$2) value',[q.id,crypto.randomUUID()]);
 try{
  await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql','20261202172433_trusted_sandbox_payouts.sql','20261202175522_deployment_environment_isolation.sql']);await seedLearner(db);
  await db.exec(await readFile(new URL('../supabase/migrations/20261202205118_subscription_lifecycle.sql',import.meta.url),'utf8'));
  // Use the production credit-award trigger, rather than a permissive fixture stub.
  const credits=await readFile(new URL('../supabase/migrations/20261105141314_lesson_credits_and_ticket_resolution.sql',import.meta.url),'utf8');
  await db.exec(credits.slice(credits.indexOf('create function private.award_lesson_credits()'),credits.indexOf('create function private.lesson_credit_balance')));
  await setPlan(db,id(1),'premium');
  for(const n of [1,2])await db.query("insert into private.learning_plans(id,student_id,subject_id,title,review_date,skills) values($1,$2,$3,$4,current_date+30,'[]')",[id(40+n),id(1),n,'Preserved plan '+n]);
  await db.query("insert into private.learning_entries(plan_id,kind,author_id,recorded_on,data) values($1,'note',$2,current_date,'{\"notes\":\"Preserved evidence\"}')",[id(41),id(1)]);
  await db.query("insert into public.payments(id,booking_id,payer_id,payee_id,amount,platform_fee,status,provider,paid_at) values($1,$2,$3,$4,400,60,'paid','demo',now())",[id(60),id(10),id(1),id(3)]);
  await db.query("insert into private.lesson_funds(booking_id,payment_id,state,source) values($1,$2,'held','checkout')",[id(10),id(60)]);
  const financialBefore=await value('select to_jsonb(p) value from public.payments p where id=$1',[id(60)]);
  await t.test('Grace keeps records active; exact expiry denies Premium even before any worker runs',async()=>{
   await db.exec("update private.financial_runtime set sandbox_charge_result='failed'");
   await db.query("update private.memberships set period_start=now()-interval '31 days',period_end=now()-interval '1 day' where owner=$1",[id(1)]);
   await as(db,id(1));const billing=await value('select public.my_account_billing() value');
   const access=await value('select public.my_feature_entitlements() value');assert.equal(access.usage.activePlans,2);assert.equal(access.features.source,'grace');
   await db.exec('reset role');
   const boundary=await value("select jsonb_build_object('before',private.subscription_renewal_state($1,$2::timestamptz-interval '1 microsecond')->'graceActive','at',private.subscription_renewal_state($1,$2::timestamptz)->'graceActive') value",[id(1),billing.renewal.graceEndsAt]);
   assert.deepEqual(boundary,{before:true,at:false});
   const cycle=billing.renewal.cycleId;await db.query('select private.attempt_subscription_renewal($1,false)',[cycle]);
   await db.exec("update private.financial_runtime set sandbox_charge_result='succeeded'");await db.query('select private.attempt_subscription_renewal($1,false)',[cycle]);
   await db.query("update private.memberships set period_start=now()-interval '40 days',period_end=now()-interval '168 hours' where owner=$1",[id(1)]);
   await as(db,id(1));const expired=await value('select public.my_feature_entitlements() value');assert.equal(expired.features.tier,'free');assert.equal(expired.usage.activePlans,1);
   assert.equal((await value("select public.check_my_feature_access('booking.recurring.monthly',null) value")).allowed,false);
   await db.exec('reset role');assert.equal(await value('select count(*)::int value from private.learning_plans'),2);assert.equal(await value('select count(*)::int value from private.learning_entries'),1);
   const count=await value("select count(*)::int value from private.learning_events where kind='capacityArchive'");await as(db,id(1));await value('select public.my_feature_entitlements() value');await db.exec('reset role');assert.equal(await value("select count(*)::int value from private.learning_events where kind='capacityArchive'"),count);
  });
  await t.test('Successful legacy renewal recovery grants purchased credits once; failure grants none',async()=>{
   await db.query("insert into private.memberships(owner,plan_id,period_start,period_end) values($1,'learning',now()-interval '31 days',now()-interval '1 day')",[id(2)]);
   await db.exec("update private.financial_runtime set sandbox_charge_result='failed'");await as(db,id(2));
   const pastDue=await value('select public.my_account_billing() value');assert.equal(pastDue.renewal.graceActive,true);
   await db.exec('reset role');assert.equal(await value('select coalesce(sum(lesson_credits_awarded),0)::int value from private.billing_events where owner=$1',[id(2)]),0);
   await db.exec("update private.financial_runtime set sandbox_charge_result='succeeded'");await as(db,id(2));const q=await quote(null),recovered=await confirm(q);assert.equal(recovered.status,'succeeded');await confirm(q);
   await db.exec('reset role');assert.equal(await value('select sum(lesson_credits_awarded)::int value from private.billing_events where owner=$1',[id(2)]),8);
   assert.deepEqual(await value('select to_jsonb(p) value from public.payments p where id=$1',[id(60)]),financialBefore);
  });
  await t.test('Voluntary cancellation has no grace, and a paid downgrade is charged only at the original renewal',async()=>{
   await setPlan(db,id(1),'premium');await as(db,id(1));const billing=await value('select public.my_account_billing() value');const free=billing.plans.find(p=>p.tier==='free'),pro=billing.plans.find(p=>p.tier==='pro');
   const lower=await confirm(await quote(pro.id));assert.equal(lower.status,'scheduled');assert.equal(lower.amount_cents,0);assert.equal(lower.entitlements.features.tier,'premium');
   const cancelled=await confirm(await quote(free.id));assert.equal(cancelled.entitlements.features.tier,'premium');
   await db.exec('reset role');await db.query("update private.memberships set period_start=now()-interval '30 days',period_end=now()-interval '1 second' where owner=$1",[id(1)]);
   await as(db,id(1));const ended=await value('select public.my_account_billing() value');assert.equal(ended.renewal.graceActive,false);assert.equal(ended.membership.period_end,null);
   assert.equal((await value('select public.my_feature_entitlements() value')).features.tier,'free');
  });
  await t.test('Expired and stale reviewed quotes never charge; another account or admin cannot confirm',async()=>{
   await setPlan(db,id(3),'pro');await db.query("update private.memberships set period_end=clock_timestamp()+interval '500 milliseconds' where owner=$1",[id(3)]);await as(db,id(3));
   const plans=(await value('select public.my_account_billing() value')).plans,premium=plans.find(p=>p.tier==='premium'),free=plans.find(p=>p.tier==='free');
   const expired=await quote(premium.id);await new Promise(resolve=>setTimeout(resolve,550));await assert.rejects(confirm(expired),/expired/);
   await setPlan(db,id(3),'pro');await as(db,id(3));const stale=await quote(premium.id);await confirm(await quote(free.id));await assert.rejects(confirm(stale),/changed/);
   await as(db,id(2));await assert.rejects(confirm(stale),/unavailable/);await as(db,id(5));await assert.rejects(quote(premium.id),/own student or tutor/);
   await db.exec('reset role');assert.equal(await value('select count(*)::int value from private.subscription_charge_receipts where subject_id in ($1,$2)',[expired.id,stale.id]),0);
  });
  await t.test('A tutor whose approval was withdrawn can cancel but cannot buy or recover paid access',async()=>{
   await setPlan(db,id(4),'pro');await as(db,id(4));const billing=await value('select public.my_account_billing() value');
   await assert.rejects(quote(billing.plans.find(p=>p.tier==='premium').id),error=>error.code==='42501');
   const result=await confirm(await quote(billing.plans.find(p=>p.tier==='free').id));assert.equal(result.status,'scheduled');assert.equal(result.amount_cents,0);
  });
  await t.test('Trial expiry does not acquire a paid-renewal buffer',async()=>{
   await db.exec('reset role');await db.query("insert into public.profiles(id,role,is_verified) values($1,'student',true)",[id(6)]);
   await db.query("insert into auth.users(id,email,email_confirmed_at) values($1,'trial-only@example.test',now())",[id(6)]);
   await db.query("insert into private.learner_age_profiles(student_id,birth_date) values($1,'2000-01-01')",[id(6)]);
   await db.query("insert into private.learning_clearances(student_id,basis,recorded_by) values($1,'adult_declaration',$1)",[id(6)]);
   await as(db,id(6));await value('select public.start_my_feature_trial($1) value',[crypto.randomUUID()]);
   await db.exec('reset role');await db.query("update private.membership_feature_trials set starts_at=now()-interval '720 hours',expires_at=now() where owner=$1",[id(6)]);
   await as(db,id(6));const ended=await value('select public.my_feature_entitlements() value');assert.equal(ended.trial.status,'expired');assert.equal(ended.features.tier,'free');assert.equal(ended.renewal.graceActive,false);
  });
  await t.test('Only the service worker can reconcile renewals; clients cannot forge receipts or deadlines',async()=>{
   await as(db,id(1));await assert.rejects(db.query('select public.process_subscription_renewals(100)'),/permission denied/);
   await assert.rejects(db.query("update private.subscription_renewals set grace_ends_at=now()+interval '30 days'"),/permission denied/);
   await assert.rejects(db.query("insert into private.subscription_charge_receipts default values"),/permission denied/);
   await assert.rejects(db.query('select private.mock_subscription_charge($1,$2,$3,1,1)',[id(1),crypto.randomUUID(),'quote']),/permission denied/);
   await as(db,null,'anon');await assert.rejects(db.query('select public.quote_my_subscription_change(null)'),/permission denied/);
   await as(db,null,'service_role');const result=await value('select public.process_subscription_renewals(100) value');assert.equal(result.errors,0);
  });
 }finally{await db.close()}
});
