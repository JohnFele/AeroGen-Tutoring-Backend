import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import {buildLearningDatabase,seedLearner,setPlan,id,as} from './helpers/learningDatabase.mjs';

test('Tutorial progress is owner-scoped, proof-based and resumable across devices',async t=>{
 const db=new PGlite(),value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const read=()=>value('select public.my_learning_tutorial() value');
 let state,plan,goal;
 const change=async(event,extra={},request=crypto.randomUUID(),version=state.version)=>{
  const response=await value('select public.save_my_learning_tutorial($1,$2,$3,$4,$5) value',[event,version,request,extra.planId||null,extra.goalId||null]);state=response.tutorial;return response;
 };
 const act=async(action,data)=>{const p=plan?(await value('select public.my_learning_progress($1) value',[plan])).plan:null;return value('select public.apply_learning_action($1,$2,$3,$4,$5) value',[action,plan||null,p?.version||null,crypto.randomUUID(),JSON.stringify(data)]);};
 try{
  await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql','20261204104923_guardian_authorisation.sql','20261204111933_guardian_rpc_boundaries.sql','20261204113121_guardian_transition_locks.sql','20261204113545_guardian_renewal_sharing.sql']);await seedLearner(db);
  await db.exec(await readFile(new URL('./fixtures/personal-learning-base.sql',import.meta.url),'utf8'));
  for(const file of ['20261204143634_personal_learning_plans.sql','20261204154227_personal_plan_tutor_linking.sql','20261204195831_canonical_learning_progress.sql','20261204210904_learning_tutorial_progress.sql'])await db.exec(await readFile(new URL('../supabase/migrations/'+file,import.meta.url),'utf8'));
  await db.query("update public.profiles set curriculum_codes='{caps-dbe}',study_subject_ids='{1,2,3}',study_grade=12,study_level_code='fet' where id=$1",[id(2)]);await setPlan(db,id(2),'premium');await as(db,id(2));state=(await read()).tutorial;
  await t.test('A fresh learner cannot skip procedures or use the old completion endpoint',async()=>{
   assert.equal(state.status,'new');assert.equal(state.step,0);await assert.rejects(change('next'));await assert.rejects(value('select public.mark_learning_tutorial_seen() value'));
   await change('begin');assert.equal(state.step,0);await change('pause');assert.equal((await read()).tutorial.status,'paused');await change('resume');
  });
  await t.test('A real personal plan and saved goal advance; opening, cancelling and stale calls do not',async()=>{
   plan=(await act('startPersonalPlan',{title:'Tutorial Mathematics',subjectId:1,curriculumCode:'caps-dbe',academicYear:2026,skills:['Algebra'],reviewDate:'2027-01-01'})).planId;
   const request=crypto.randomUUID(),before=state.version;await change('openPlan',{planId:plan},request);assert.equal(state.step,1);
   await change('openPlan',{planId:plan},request,before);assert.equal(state.step,1);await assert.rejects(change('viewGoal'));
   const saved=await act('saveGoal',{type:'score',title:'Improve algebra',criteria:'Comparable independent algebra results.',target:75,assessmentType:'school_test',requiredChecks:1,minGapDays:1,minQuestions:0,dueDate:'2027-01-01'});goal=saved.plan.goals[0].id;
   await change('savedGoal',{planId:plan,goalId:goal});assert.equal(state.step,2);assert.equal(state.goalId,goal);
   await assert.rejects(change('savedGoal',{planId:plan,goalId:goal},crypto.randomUUID(),before));
  });
  await t.test('Tab inspection is separate from saved evidence; a note alone cannot finish the tour',async()=>{
   await change('viewGoal');await change('viewEvidence');assert.equal(state.step,4);await act('reflection',{notes:'A real reflection before the evidence step.'});await assert.rejects(change('savedNote'));await assert.rejects(change('savedEvidence'));
   await act('assessment',{goalId:goal,title:'Actual baseline',score:45,maxScore:100,date:'2026-11-01',category:'school_test',questions:10,conditions:'Independent',comparable:true,notes:'Comparable independent algebra work.'});await change('savedEvidence');assert.equal(state.step,5);
   await act('reflection',{notes:'I will compare another independent result after practice.'});await change('savedNote');assert.equal(state.step,6);assert.equal(state.status,'complete');assert.equal(state.everCompleted,true);
   await db.exec('reset role');const count=(await db.query('select count(*)::int n from private.learning_entries where plan_id=$1',[plan])).rows[0].n;assert.equal(count,3);await as(db,id(2));
  });
  await t.test('Replay changes tutorial metadata only, and role/package changes preserve completion',async()=>{
   const snapshot=JSON.stringify((await value('select public.my_learning_progress($1) value',[plan])).plan.assessments);
   await change('replay');assert.equal(state.step,0);assert.equal(state.everCompleted,true);await change('pause');await as(db,id(2));assert.equal((await read()).tutorial.status,'paused');assert.equal(JSON.stringify((await value('select public.my_learning_progress($1) value',[plan])).plan.assessments),snapshot);
   await setPlan(db,id(2),'free');await as(db,id(2));assert.equal((await read()).tutorial.step,0);await change('resume');await change('openPlan',{planId:plan});await change('chooseGoal',{goalId:goal});assert.equal(state.step,2);
  });
  await t.test('Other users and browser roles cannot edit or read another owner’s tutorial/plan',async()=>{
   await as(db,id(3));const other=(await read()).tutorial;assert.equal(other.step,0);state=other;await assert.rejects(change('openPlan',{planId:plan}));
   await assert.rejects(db.query('select * from private.learning_tutorial_progress'));
   await db.exec('reset role');await db.query("insert into public.bookings(id,student_id,tutor_id,subject_id,starts_at,status) values($1,$2,$3,1,now(),'confirmed')",[id(98),id(2),id(3)]);await as(db,id(2));await act('linkPersonalPlan',{bookingId:id(98),consent:true});
   await as(db,id(3));state=(await read()).tutorial;await change('openPlan',{planId:plan});await assert.rejects(change('chooseGoal',{goalId:goal}));
   const proposal=await act('saveGoal',{type:'score',title:'Shared algebra',criteria:'Independent comparable algebra work.',target:75,assessmentType:'school_test',requiredChecks:1,minGapDays:1,minQuestions:0,dueDate:'2027-01-01',reason:''});
   const shared=proposal.plan.goals.find(item=>item.title==='Shared algebra').id;await change('savedGoal',{goalId:shared});await change('viewGoal');await change('viewEvidence');await assert.rejects(change('savedEvidence'));
   await as(db,id(2));await act('approveGoal',{id:shared,version:1,decision:'accept'});await act('assessment',{goalId:shared,title:'Learner supplied result',score:45,maxScore:100,date:'2026-11-01',category:'school_test',questions:10,conditions:'Independent',comparable:true,notes:'Actual independently completed work.'});
   await as(db,id(3));await assert.rejects(change('savedEvidence'));
   await act('assessment',{goalId:shared,title:'Tutor diagnostic',score:50,maxScore:100,date:'2026-11-02',category:'school_test',questions:10,conditions:'Independent',comparable:true,source:'Tutor assessed',notes:'Actual observed diagnostic work.'});await change('savedEvidence');
   await act('feedback',{title:'Tutor check-in',notes:'Work on the identified algebra gap.',nextStep:'Try an independent equivalent task.'});await change('savedNote');assert.equal(state.status,'complete');
   await as(db,id(2));await act('revokeAccess',{tutorId:id(3)});await as(db,id(3));const revoked=(await read()).tutorial;assert.equal(revoked.status,'complete');assert.equal(revoked.planUnavailable,true);assert.equal(revoked.planId,null);

   await db.exec('reset role');await db.query('insert into private.learning_tutorial_views(user_id) values($1)',[id(1)]);await as(db,id(1));assert.equal((await read()).tutorial.status,'complete');
   await db.exec('reset role');await db.query("update public.profiles set role='tutor' where id=$1",[id(1)]);await db.query('insert into public.tutor_profiles(user_id,is_approved) values($1,true)',[id(1)]);await as(db,id(1));assert.equal((await read()).tutorial.status,'complete');
  });
 }finally{await db.close()}
});


