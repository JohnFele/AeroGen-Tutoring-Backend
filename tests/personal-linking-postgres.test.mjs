import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import {buildLearningDatabase,seedLearner,setPlan,id,as} from './helpers/learningDatabase.mjs';

test('Personal plan tutor consent, evidence provenance and independent memberships',async t=>{
 const db=new PGlite();
 const value=async(sql,args=[])=> (await db.query(sql,args)).rows[0].value;
 const read=async plan=>value('select public.my_learning_progress($1) value',[plan]);
 const act=(action,plan,version,data,request=crypto.randomUUID())=>value('select public.apply_learning_action($1,$2,$3,$4,$5) value',[action,plan,version,request,JSON.stringify(data)]);
 let plan,personalGoal,baseline,request;
 try{
  await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql','20261204104923_guardian_authorisation.sql','20261204111933_guardian_rpc_boundaries.sql','20261204113121_guardian_transition_locks.sql','20261204113545_guardian_renewal_sharing.sql']);
  await seedLearner(db);await db.exec(await readFile(new URL('./fixtures/personal-learning-base.sql',import.meta.url),'utf8'));
  await db.exec(await readFile(new URL('../supabase/migrations/20261204143634_personal_learning_plans.sql',import.meta.url),'utf8'));
  await db.exec(await readFile(new URL('../supabase/migrations/20261204154227_personal_plan_tutor_linking.sql',import.meta.url),'utf8'));
  await db.query("update public.profiles set study_grade=12,study_level_code='fet',curriculum_codes='{caps-dbe}',study_subject_ids='{1,2,3}' where id in ($1,$2)",[id(1),id(2)]);
  await setPlan(db,id(3),'premium');await as(db,id(1));
  assert.equal((await read(null)).plans.length,0);
  plan=(await act('startPersonalPlan',null,null,{kind:'subject',subjectId:1,curriculumCode:'caps-dbe',academicYear:2026,title:'Personal Mathematics',skills:['Algebra'],reviewDate:'2027-01-01'})).planId;
  let p=(await read(plan)).plan;
  await act('saveGoal',plan,p.version,{type:'score',title:'Improve algebra',target:75,criteria:'Complete comparable independent algebra assessments.',assessmentType:'school_test',requiredChecks:1,minGapDays:1,minQuestions:0,dueDate:'2027-01-01'});
  p=(await read(plan)).plan;personalGoal=p.goals[0].id;
  await act('assessment',plan,p.version,{goalId:personalGoal,title:'Self-recorded baseline',category:'school_test',questions:10,score:45,maxScore:100,date:'2026-11-01',conditions:'Independent',comparable:true,notes:'Independent comparable algebra baseline.'});
  baseline=(await read(plan)).plan.assessments[0];
  await t.test('A request exposes no private detail and does not count as learner consent',async()=>{
   await as(db,id(3));await assert.rejects(read(plan));
   request=await act('requestPersonalPlanAccess',null,null,{bookingId:id(10)});assert.equal(request.planId,plan);
   const pending=(await read(plan)).plan;assert.equal(pending.canRead,false);assert.equal(pending.goals,undefined);assert.equal(pending.educationSnapshot,undefined);
   await assert.rejects(value('select public.my_learning_history($1,1) value',[plan]));
   await assert.rejects(act('linkPersonalPlan',plan,1,{bookingId:id(10),consent:true}));
   await as(db,id(1));const p=(await read(plan)).plan;assert.equal(p.requests.length,1);
   await assert.rejects(act('approveAccess',plan,p.version,{tutorId:id(3)}));
   await act('approveAccess',plan,p.version,{tutorId:id(3),consent:true});
  });
  await t.test('Sharing preserves personal results, context and learner quota without inherited Premium',async()=>{
   let p=(await read(plan)).plan;assert.equal(p.linked,true);assert.equal(p.goals[0].personal,true);
   assert.deepEqual(p.assessments[0],baseline);assert.equal(p.goals[0].result.baseline,45);
   await as(db,id(3));p=(await read(plan)).plan;assert.equal(p.canRead,true);assert.equal(p.capacity.limits.activePlans,1);
   assert.equal(p.pendingCount,0);assert.equal(p.educationSnapshot.grade,12);
   await assert.rejects(act('verifyAssessment',plan,p.version,{id:baseline.id,accepted:true,feedback:'Cannot blanket-verify personal history.'}));
   await assert.rejects(act('confirmGoal',plan,p.version,{id:personalGoal}));
   await act('saveGoal',plan,p.version,{type:'habit',title:'Shared practice',criteria:'Complete the agreed independent practice activities.',target:3,dueDate:'2027-01-01'});
   await as(db,id(1));p=(await read(plan)).plan;const shared=p.goals.find(g=>g.title==='Shared practice');assert.equal(shared.personal,false);assert.ok(shared.pendingRevision.canApprove);
   await act('approveGoal',plan,p.version,{id:shared.id,version:shared.pendingRevision.version,decision:'accept'});
   p=(await read(plan)).plan;assert.equal(p.goals.find(g=>g.id===shared.id).status,'active');assert.equal(p.goals.find(g=>g.id===personalGoal).source,'self_recorded');
   await assert.rejects(act('startPersonalPlan',null,null,{kind:'subject',subjectId:2,curriculumCode:'caps-dbe',academicYear:2026,title:'Cannot inherit Premium',skills:['Mechanics'],reviewDate:'2027-01-01'}));
  });
  await t.test('Withdrawal works with an incomplete profile; revoked tutor loses direct read/write/history access',async()=>{
   await db.exec('reset role');await db.query('update public.profiles set profile_setup_pending=true where id=$1',[id(1)]);
   await db.exec('reset role');const version=await value('select version value from private.learning_plans where id=$1',[plan]);await as(db,id(1));
   await act('revokeAccess',plan,version,{tutorId:id(3)});
   await as(db,id(3));await assert.rejects(read(plan));await assert.rejects(value('select public.my_learning_history($1,1) value',[plan]));
   await assert.rejects(act('feedback',plan,version,{title:'Denied',notes:'Access has been revoked.',nextStep:'No writes.'}));
   await db.exec('reset role');await db.query('update public.profiles set profile_setup_pending=false where id=$1',[id(1)]);
  });
  await t.test('Switching is atomic, requires a matching eligible booking and denies unrelated tutors',async()=>{
   await db.exec('reset role');await db.query('update public.tutor_profiles set is_approved=true where user_id=$1',[id(4)]);
   await db.query("insert into public.bookings(id,student_id,tutor_id,subject_id,starts_at,status) values($1,$2,$3,1,now(),'confirmed')",[id(99),id(1),id(4)]);
   await as(db,id(1));let p=(await read(plan)).plan;
   await assert.rejects(act('linkPersonalPlan',plan,p.version,{bookingId:id(11),consent:true}));
   await act('linkPersonalPlan',plan,p.version,{bookingId:id(10),consent:true});p=(await read(plan)).plan;
   await act('linkPersonalPlan',plan,p.version,{bookingId:id(99),consent:true});
   await as(db,id(3));await assert.rejects(read(plan));
   await as(db,id(4));assert.equal((await read(plan)).plan.canRead,true);
   await as(db,id(2));await assert.rejects(read(plan));
   await as(db,id(1));await db.exec('reset role');await db.query("update private.learning_access set expires_at=now()-interval '1 second' where plan_id=$1 and tutor_id=$2",[plan,id(4)]);
   await as(db,id(4));await assert.rejects(read(plan));
  });
  await t.test('Premium learner plus Free tutor still uses the learner entitlement and does not grant tutor Premium',async()=>{
   await setPlan(db,id(2),'premium');await as(db,id(2));
   const created=(await act('startPersonalPlan',null,null,{kind:'subject',subjectId:3,curriculumCode:'caps-dbe',academicYear:2026,title:'Accounting',skills:['Accounting'],reviewDate:'2027-01-01'})).planId;
   await db.exec('reset role');await db.query("insert into public.bookings(id,student_id,tutor_id,subject_id,starts_at,status) values($1,$2,$3,3,now(),'confirmed')",[id(96),id(2),id(4)]);
   await as(db,id(2));await act('linkPersonalPlan',created,(await read(created)).plan.version,{bookingId:id(96),consent:true});
   await as(db,id(4));assert.equal((await read(created)).plan.capacity.limits.activePlans,15);
   assert.equal((await value('select public.my_feature_entitlements() value')).features.tier,'free');
  });
  await t.test('Tertiary modules require an explicit lesson mapping; withdrawn guardian scope blocks tutor access',async()=>{
   await db.exec('reset role');await db.query("update public.profiles set study_grade=null,study_level_code='undergraduate',curriculum_codes='{higher-private}',study_institution='Example College',study_programme='BSc Computing' where id=$1",[id(2)]);
   await as(db,id(2));const created=(await act('startPersonalPlan',null,null,{kind:'module',moduleCode:'CMP101',moduleTitle:'Computing',curriculumCode:'higher-private',academicYear:2026,studyYear:'First year',title:'Computing module',skills:['Algorithms'],reviewDate:'2027-01-01'})).planId;
   const p=(await read(created)).plan;
   await assert.rejects(act('linkPersonalPlan',created,p.version,{bookingId:id(96),consent:true}));
   const nonce=crypto.randomUUID();await act('linkPersonalPlan',created,p.version,{bookingId:id(96),consent:true,moduleConfirmed:true},nonce);
   const linked=(await read(created)).plan;await act('linkPersonalPlan',created,p.version,{bookingId:id(96),consent:true,moduleConfirmed:true},nonce);assert.equal((await read(created)).plan.version,linked.version);
   await as(db,id(4));assert.equal((await read(created)).plan.educationSnapshot.moduleCode,'CMP101');
   await db.exec('reset role');await db.query("update private.learner_age_profiles set birth_date='2012-01-01' where student_id=$1",[id(2)]);
   await as(db,id(4));await assert.rejects(read(created));await assert.rejects(value('select public.my_learning_history($1,1) value',[created]));
   await db.exec('reset role');await db.query("update private.learner_age_profiles set birth_date='2000-01-01' where student_id=$1",[id(2)]);
  });
  await t.test('SQL helper grants stay closed and legacy start cannot bypass explicit sharing',async()=>{
   await as(db,id(1));await assert.rejects(act('startPlan',null,null,{bookingId:id(10),title:'Bypass',skills:['Algebra'],reviewDate:'2027-01-01'}));
   await db.exec('reset role');assert.equal(await value("select has_function_privilege('anon','public.my_personal_plan_link_options(uuid)','EXECUTE') value"),false);
   assert.equal(await value("select has_function_privilege('authenticated','private.change_personal_plan_access(text,uuid,integer,uuid,jsonb)','EXECUTE') value"),false);
   assert.equal(await value("select has_function_privilege('authenticated','public.apply_learning_action_before_personal(text,uuid,integer,uuid,jsonb)','EXECUTE') value"),false);
  });
 }finally{await db.close()}
});
