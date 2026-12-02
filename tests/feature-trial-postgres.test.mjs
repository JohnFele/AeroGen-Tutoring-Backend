import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {buildLearningDatabase,id,as,seedLearner,setPlan} from './helpers/learningDatabase.mjs';
test('Explicit feature trials are once-only, financially neutral and expire without workers',async t=>{
 const db=new PGlite();const value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const start=(request=crypto.randomUUID())=>value('select public.start_my_feature_trial($1) value',[request]);
 try{
  await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql']);await seedLearner(db);
  await db.query("insert into private.tutor_identity_claims values('verified-tutor-3',$1)",[id(3)]);
  await t.test('Verified eligible learner explicitly starts once, across retries and browser/device changes',async()=>{
   await as(db,id(1));let before=await value('select public.my_feature_entitlements() value');assert.equal(before.trial.canStart,true);
   const request=crypto.randomUUID();const active=await start(request);
   assert.equal(active.features.tier,'premium');assert.equal(active.features.source,'trial');assert.equal(active.financial.tier,'free');
   assert.equal(active.trial.status,'active');assert.equal(Date.parse(active.trial.expiresAt)-Date.parse(active.trial.startsAt),30*24*3600*1000);
   assert.equal((await start(request)).trial.startsAt,active.trial.startsAt);
   await as(db,id(2));assert.equal((await value('select public.my_feature_entitlements() value')).trial.status,'not_started');
   await as(db,id(1));assert.equal((await start()).trial.expiresAt,active.trial.expiresAt);
   await db.exec('reset role');assert.equal(await value('select count(*) value from private.memberships'),0);
   assert.equal(await value('select count(*) value from private.billing_events'),0);assert.equal(await value('select count(*) value from public.notifications'),0);
  });
  await t.test('Unapproved tutors and missing guardian authorisation cannot start the clock',async()=>{
   await as(db,id(4));await assert.rejects(start(),e=>JSON.parse(e.detail).code==='TUTOR_APPROVAL_REQUIRED');
   await db.exec('reset role');await db.query('delete from private.learning_clearances where student_id=$1',[id(2)]);
   await db.query("update private.learner_age_profiles set birth_date=current_date-interval '15 years' where student_id=$1",[id(2)]);
   await as(db,id(2));await assert.rejects(start(),e=>JSON.parse(e.detail).code==='LEARNING_READINESS_REQUIRED');
   await db.exec('reset role');assert.equal(await value('select count(*) value from private.membership_feature_trials'),1);
  });
  await t.test('Tutor trial changes software access but retains Free 15% commission and no ledger value',async()=>{
   await as(db,id(3));const active=await start();
   assert.equal(active.financial.commissionBps,1500);assert.equal(active.features.tier,'premium');
   assert.equal(active.limits.templates,50);assert.equal((await value("select public.check_my_feature_access('booking.recurring.daily',null) value")).allowed,true);
   await db.exec('reset role');assert.equal(await value('select count(*) value from private.billing_events'),0);
   assert.equal(await value('select count(*) value from private.memberships'),0);
  });
  await t.test('Role changes preserve the same end date and select role-appropriate software without restarting',async()=>{
   await as(db,id(1));const before=await value('select public.my_feature_entitlements() value');
   await db.exec('reset role');await db.query("update public.profiles set role='tutor' where id=$1",[id(1)]);
   await db.query('insert into public.tutor_profiles(user_id,is_approved) values($1,true)',[id(1)]);
   await as(db,id(1));const changed=await start();
   assert.equal(changed.trial.expiresAt,before.trial.expiresAt);assert.equal(changed.features.tier,'premium');assert.equal(changed.financial.commissionBps,1500);
   await db.exec('reset role');await db.query("update public.profiles set role='student' where id=$1",[id(1)]);
  });
  await t.test('A reused verified contact cannot claim a second trial through another account',async()=>{
   await db.exec('reset role');await db.query("insert into public.profiles(id,role) values($1,'tutor')",[id(6)]);
   await db.query("insert into auth.users(id,email,email_confirmed_at) values($1,'test-3@example.test',now())",[id(6)]);
   await db.query('insert into public.tutor_profiles(user_id,is_approved) values($1,true)',[id(6)]);
   await db.query("insert into private.tutor_identity_claims values('another-verified-identity',$1)",[id(6)]);
   await as(db,id(6));await assert.rejects(start(),e=>JSON.parse(e.detail).code==='TRIAL_ALREADY_USED');
   await db.exec('reset role');assert.equal(await value('select count(*) value from private.membership_feature_trials where owner=$1',[id(6)]),0);
  });
  await t.test('Expiry denies new Premium actions with the reminder worker stopped',async()=>{
   await db.exec('reset role');await db.query("update private.membership_feature_trials set starts_at=now()-interval '720 hours',expires_at=now() where owner=$1",[id(1)]);
   await as(db,id(1));const expired=await value('select public.my_feature_entitlements() value');
   assert.equal(expired.trial.status,'expired');assert.equal(expired.features.tier,'free');
   assert.equal((await value("select public.check_my_feature_access('booking.recurring.monthly',null) value")).code,'FEATURE_TIER_REQUIRED');
   await db.exec('reset role');assert.equal(await value('select count(*) value from private.feature_trial_reminders'),0);
  });
  await t.test('A failed payment preserves the trial; a verified paid activation ends it without reusing remaining days',async()=>{
   await as(db,id(3));const before=await value('select public.my_feature_entitlements() value');
   await db.exec('reset role');await db.query("insert into private.billing_events(owner,request_id,kind,target,amount_cents,status) values($1,$2,'subscription','pro',14900,'failed')",[id(3),crypto.randomUUID()]);
   await as(db,id(3));assert.equal((await value('select public.my_feature_entitlements() value')).features.source,'trial');
   await setPlan(db,id(3),'pro');await db.query("insert into private.billing_events(owner,request_id,kind,target,amount_cents,status) values($1,$2,'subscription','pro',14900,'succeeded')",[id(3),crypto.randomUUID()]);
   await as(db,id(3));const paid=await value('select public.my_feature_entitlements() value');
   assert.equal(paid.features.tier,'pro');assert.equal(paid.trial.status,'converted');assert.equal(paid.trial.expiresAt,before.trial.expiresAt);
   await setPlan(db,id(3),'free');await as(db,id(3));assert.equal((await value('select public.my_feature_entitlements() value')).features.tier,'free');
  });
  await t.test('Seven-day, one-day and expiry reminders deduplicate and no activation notification is stored',async()=>{
   // One timestamp expression is essential to the exact-duration constraint.
   const exactShift=async days=>{await db.exec('reset role');await db.query("update private.membership_feature_trials set starts_at=now()-$2*interval '24 hours',expires_at=now()+(30-$2)*interval '24 hours' where owner=$1",[id(1),days])};
   for(const days of [23,29,30]){
    await exactShift(days);await value('select private.process_membership_lifecycle() value');await value('select private.process_membership_lifecycle() value');
   }
   assert.equal(await value('select count(*) value from private.feature_trial_reminders where owner=$1',[id(1)]),3);
   assert.equal(await value('select count(*) value from public.notifications where user_id=$1',[id(1)]),3);
   await as(db,id(1));const expired=await value('select public.my_feature_entitlements() value');
   assert.equal(expired.features.tier,'free');assert.equal(expired.trial.status,'expired');
   assert.equal((await start()).trial.expiresAt,expired.trial.expiresAt);
  });
  await t.test('Direct RPC, forged owner and service worker impersonation cannot grant a trial',async()=>{
   await as(db,id(2));await assert.rejects(db.query('insert into private.membership_feature_trials(owner,plan_id,starts_at,expires_at) values($1,\'premium\',now(),now()+interval \'30 days\')',[id(2)]),/permission denied/);
   await assert.rejects(db.query('select public.process_membership_lifecycle(100)'),/permission denied/);
   await as(db,null,'anon');await assert.rejects(db.query('select public.start_my_feature_trial($1)',[crypto.randomUUID()]),/permission denied/);
  });
 }finally{await db.close()}
});
