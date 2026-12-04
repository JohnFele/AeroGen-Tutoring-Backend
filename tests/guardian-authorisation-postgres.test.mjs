import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import { PGlite } from '@electric-sql/pglite';
import { buildLearningDatabase, seedLearner, id, as } from './helpers/learningDatabase.mjs';

test('Guardian permission requires verified contact and independent authority review', async t => {
 const db = new PGlite();
 const value = async (sql,args=[]) => (await db.query(sql,args)).rows[0].value;
 const rpc = (name,args='') => value(`select public.${name}(${args}) value`);
 try {
  await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql']);
  await seedLearner(db);
  await db.exec(await readFile(new URL('../supabase/migrations/20261204104923_guardian_authorisation.sql',import.meta.url),'utf8'));
  await db.exec(await readFile(new URL('../supabase/migrations/20261204111933_guardian_rpc_boundaries.sql',import.meta.url),'utf8'));
  await db.exec(await readFile(new URL('../supabase/migrations/20261204113121_guardian_transition_locks.sql',import.meta.url),'utf8'));
  await db.exec(await readFile(new URL('../supabase/migrations/20261204113545_guardian_renewal_sharing.sql',import.meta.url),'utf8'));
  await db.query("update private.learner_age_profiles set birth_date='2012-05-01' where student_id=$1",[id(2)]);
  await db.query('delete from private.learning_clearances where student_id=$1',[id(2)]);
  await db.query("insert into public.profiles(id,first_name,role) values($1,'Operator','superUser')",[id(6)]);
  await as(db,id(6));
  await value("select public.save_guardian_policy(true,'Telephone or video identity check and independent relationship/authority evidence reference, without copying identity documents.','Keep minimal decision evidence for the approved retention period; restrict access and remove expired contact details.',365,365,0) value");
  let request;
  await t.test('Request is resumable, owner-scoped and cannot start a trial',async()=>{
   await as(db,id(2));
   request=await value('select public.request_my_guardian($1,$2) value',['guardian@example.test',id(90)]);
   assert.equal(request.request.status,'invited');
   assert.equal((await rpc('my_guardian_authorisation')).request.id,request.request.id);
   await assert.rejects(value('select public.start_my_feature_trial($1) value',[id(91)]));
   await as(db,id(1));assert.equal((await rpc('my_guardian_authorisation')).request,null);
   await assert.rejects(value("select public.guardian_link_action('view',$1,'{}') value",['a'.repeat(64)]),/permission denied/i);
   await db.exec('reset role');assert.equal(await value('select count(*) value from private.membership_feature_trials'),0);
  });
  const hash='b'.repeat(64);
  await t.test('Only backend can issue links; view exposes no academic records',async()=>{
   await as(db,null,'service_role');
   await value('select public.issue_guardian_link($1,$2,$3) value',[request.request.id,'guardian@example.test',hash]);
   const view=await value("select public.guardian_link_action('view',$1,'{}') value",[hash]);
   assert.equal(view.learnerFirstName,'Test');assert.equal(view.plans,undefined);assert.equal(view.birthDate,undefined);
   await assert.rejects(value("select public.guardian_link_action('view',$1,'{}') value",['z'.repeat(64)]));
  });
  await t.test('Affirmative permission alone cannot enable learning; reused token fails',async()=>{
   const decision={name:'Test Guardian',birthDate:'1980-01-01',relationship:'parent',authority:'I am the parent responsible for this learner.',consent:true,sharing:true,policyVersion:1};
   await value("select public.guardian_link_action('consent',$1,$2) value",[hash,decision]);
   await assert.rejects(value("select public.guardian_link_action('consent',$1,$2) value",[hash,decision]));
   await as(db,id(2));assert.equal((await rpc('my_learner_age_profile')).ageState,'guardian_required');
   await as(db,id(6));await assert.rejects(value("select public.manage_learning_clearance($1,'approve','manual bypass') value",[id(2)]));
  });
  await t.test('Staff review requires evidence, a fresh version and independent reviewer',async()=>{
   await as(db,id(5));
   await db.query("select set_config('request.jwt.claims','{\"role\":\"authenticated\",\"aal\":\"aal1\"}',false)");
   await assert.rejects(value("select public.review_guardian_request($1,'approve',2,'Independent authority check','CASE-1234',true,true) value",[request.request.id]),e=>e.code==='42501');
   await as(db,id(5));
   await assert.rejects(value("select public.review_guardian_request($1,'approve',2,'','',false,false) value",[request.request.id]));
   const approved=await value("select public.review_guardian_request($1,'approve',2,'Independent identity and authority check','CASE-1234',true,true) value",[request.request.id]);
   assert.equal(approved.status,'approved');
   await assert.rejects(value("select public.review_guardian_request($1,'approve',2,'Independent identity and authority check','CASE-1234',true,true) value",[request.request.id]));
   await as(db,id(2));assert.equal((await rpc('my_learner_age_profile')).ageState,'enabled');
   const snapshot=await rpc('my_feature_entitlements');assert.equal(snapshot.nextChangeAt,approved.expiresAt);
  });
  await t.test('Expiry blocks immediately without a worker and adulthood needs the learner decision',async()=>{
   await db.exec('reset role');
   await db.query("update private.guardian_requests set expires_at=now()-interval '1 second' where id=$1",[request.request.id]);
   await as(db,id(2));assert.equal((await rpc('my_learner_age_profile')).ageState,'guardian_required');
   await assert.rejects(value('select public.start_my_feature_trial($1) value',[id(94)]));
   await db.exec('reset role');await db.query("update private.guardian_requests set expires_at=now()+interval '365 days' where id=$1",[request.request.id]);
   await db.query("update private.learner_age_profiles set birth_date='2000-01-01' where student_id=$1",[id(2)]);
   await as(db,id(2));assert.equal((await rpc('my_learner_age_profile')).ageState,'adult_eligible');
   await db.exec('reset role');await db.query("update private.learner_age_profiles set birth_date='2012-05-01' where student_id=$1",[id(2)]);
  });
  await t.test('Guardian tutor-sharing scope blocks old grants and direct shared-plan writes',async()=>{
   await db.exec('reset role');await db.query('update private.guardian_requests set sharing=false where id=$1',[request.request.id]);
   await db.query("insert into private.learning_plans(id,student_id,subject_id,title,context,review_date,skills) values($1,$2,1,'Private history','','2027-01-01','[]')",[id(40),id(2)]);
   await db.query("insert into private.learning_access(plan_id,tutor_id,status,expires_at) values($1,$2,'active',now()+interval '90 days')",[id(40),id(3)]);
   await as(db,id(3));assert.equal((await rpc('my_learning_progress')).plans.length,0);
   await assert.rejects(value('select public.my_learning_progress($1) value',[id(40)]));
   await as(db,id(2));await assert.rejects(value("select public.apply_learning_action('approveAccess',$1,1,$2,'{}') value",[id(40),id(95)]));
   await db.exec('reset role');await db.query('update private.guardian_requests set sharing=true where id=$1',[request.request.id]);
  });
  await t.test('Renewed permission cannot revive tutor grants depending on worker timing',async()=>{
   await db.exec('reset role');await db.query("update private.guardian_requests set expires_at=now()-interval '1 second' where id=$1",[request.request.id]);
   await as(db,id(2));request=await value('select public.request_my_guardian($1,$2) value',['guardian@example.test',id(96)]);
   await as(db,null,'service_role');await value('select public.issue_guardian_link($1,$2,$3) value',[request.request.id,'guardian@example.test','e'.repeat(64)]);
   await value("select public.guardian_link_action('consent',$1,$2) value",['e'.repeat(64),{name:'Test Guardian',birthDate:'1980-01-01',relationship:'parent',authority:'I am the parent responsible for this learner.',consent:true,sharing:true,policyVersion:1}]);
   await as(db,id(5));await value("select public.review_guardian_request($1,'approve',2,'Independent authority and identity checks','RENEW-1234',true,true) value",[request.request.id]);
   await db.exec('reset role');assert.equal(await value('select status value from private.learning_access where plan_id=$1',[id(40)]),'revoked');
  });
  await t.test('Revocation is immediate and never deletes history or restarts trial',async()=>{
   await as(db,id(2));await value('select public.start_my_feature_trial($1) value',[id(92)]);
   await as(db,null,'service_role');
   await db.exec("reset role; update private.guardian_links set issued_at=now()-interval '3 minutes'");
   await as(db,null,'service_role');
   await value('select public.issue_guardian_link($1,$2,$3) value',[request.request.id,'guardian@example.test','c'.repeat(64)]);
   await value("select public.guardian_link_action('withdraw',$1,'{}') value",['c'.repeat(64)]);
   await as(db,id(2));assert.equal((await rpc('my_learner_age_profile')).ageState,'guardian_required');
   assert.equal((await rpc('my_learning_progress')).enabled,false);
   assert.equal((await value('select public.start_my_feature_trial($1) value',[id(93)])).features.tier,'free');
   await db.exec('reset role');assert.equal(await value('select count(*) value from private.membership_feature_trials'),1);
   assert.ok(await value('select count(*) value from private.guardian_audit')>=4);
   assert.equal(await value('select count(*) value from private.learning_plans'),1);
  });
  await t.test('Expired email links fail; retention job removes contact evidence and keeps decision audit',async()=>{
   await db.exec('reset role');
   await db.query("update private.guardian_requests set status='approved',retain_until=null where id=$1",[request.request.id]);
   await db.exec("update private.guardian_links set issued_at=now()-interval '3 minutes'");
   await as(db,null,'service_role');await value('select public.issue_guardian_link($1,$2,$3) value',[request.request.id,'guardian@example.test','d'.repeat(64)]);
   await db.exec("reset role; update private.guardian_links set expires_at=now()-interval '1 second'");
   await as(db,null,'service_role');await assert.rejects(value("select public.guardian_link_action('view',$1,'{}') value",['d'.repeat(64)]),e=>e.code==='PT410');
   await db.exec('reset role');
   await db.query("update private.guardian_requests set status='revoked',retain_until=now()-interval '1 day' where id=$1",[request.request.id]);
   await db.exec('select private.process_guardian_lifecycle()');
   assert.equal(await value('select email value from private.guardian_requests where id=$1',[request.request.id]),'');
   assert.equal(await value('select guardian_birth_date value from private.guardian_requests where id=$1',[request.request.id]),null);
   assert.equal(await value('select count(*) value from private.learning_plans'),1);
   assert.equal(await value("select count(*) value from private.guardian_audit where action='contact_evidence_removed'"),1);
  });
 } finally { await db.close(); }
});
