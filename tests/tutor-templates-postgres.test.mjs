import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import {buildLearningDatabase,seedLearner,setPlan,id,as} from './helpers/learningDatabase.mjs';
test('Tutor templates enforce storage, generic content and learner-reviewed proposals',async t=>{
 const db=new PGlite(),value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const read=(status='all',page=1)=>value('select public.my_tutor_templates($1,$2) value',[status,page]);
 const change=(action='create',item=null,data=body,request=crypto.randomUUID())=>value('select public.change_my_tutor_template($1,$2,$3,$4,$5) value',[action,item?.id||null,item?.version||null,request,JSON.stringify(data)]);
 let body,item,plan;
 try{
  await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql','20261204104923_guardian_authorisation.sql','20261204111933_guardian_rpc_boundaries.sql','20261204113121_guardian_transition_locks.sql','20261204113545_guardian_renewal_sharing.sql']);await seedLearner(db);
  await db.exec(await readFile(new URL('./fixtures/personal-learning-base.sql',import.meta.url),'utf8'));
  for(const file of ['20261204143634_personal_learning_plans.sql','20261204154227_personal_plan_tutor_linking.sql','20261204195831_canonical_learning_progress.sql','20261205075502_tutor_template_library.sql','20261205082336_tutor_template_plan_scope.sql','20261205082623_tutor_template_retry_receipts.sql'])await db.exec(await readFile(new URL('../supabase/migrations/'+file,import.meta.url),'utf8'));
  body={name:'Independent algebra checkpoint',kind:'goal',focus:'Algebra',intendedContext:'Adapt to the learner’s curriculum and phase.',privacyReviewed:true,
   goal:{type:'score',title:'Solve unfamiliar equations independently',criteria:'Use comparable independent algebra assessments with agreed scope and difficulty.',target:75,assessmentType:'tutor_checkpoint',requiredChecks:1,minGapDays:7,minQuestions:5,reviewAfterDays:28},lessonOutline:{}};
  await setPlan(db,id(3),'pro');await as(db,id(3));
  await t.test('Pro storage is capped at ten and retry/clone cannot duplicate or bypass capacity',async()=>{
   const request=crypto.randomUUID();item=(await change('create',null,body,request)).item;assert.equal((await change('create',null,body,request)).item.id,item.id);
   for(let n=0;n<9;n++)await change('create',null,{...body,name:'Checkpoint '+n});assert.equal((await read()).usage.stored,10);await assert.rejects(change(),/capacity/i);await assert.rejects(change('duplicate',item,{name:'Clone',privacyReviewed:true}),/capacity/i);
  });
  await t.test('Unknown learner data, identifiers, bad criteria and unauthorised owners are rejected',async()=>{
   await assert.rejects(change('edit',item,{...body,studentId:id(1)}));await assert.rejects(change('edit',item,{...body,name:'learner@example.com'}));await assert.rejects(change('edit',item,{...body,goal:{...body.goal,criteria:'Good'}}));await assert.rejects(change('edit',item,{...body,privacyReviewed:false}));
   await setPlan(db,id(4),'premium');await as(db,id(4));await assert.rejects(read());await as(db,id(3));
  });
  await t.test('Premium fifty become ten usable Pro templates with read-only excess, and preferred slots can change',async()=>{
   await setPlan(db,id(3),'premium');await as(db,id(3));for(let n=0;n<40;n++)await change('create',null,{...body,name:'Reusable '+n});assert.equal((await read()).usage.stored,50);await assert.rejects(change(),/capacity/i);
   await setPlan(db,id(3),'pro');await as(db,id(3));const page=await read('excess');assert.equal(page.usage.active,10);assert.equal(page.usage.excess,40);const excess=page.items[0];await assert.rejects(change('edit',excess,body),/active/i);
   await change('prioritize',excess,{});const now=(await read('active')).items.find(row=>row.id===excess.id);assert.ok(now);assert.equal((await read()).usage.active,10);item=now;
  });
  await t.test('Free direct API and expired trials fail closed while saved templates survive',async()=>{
   await setPlan(db,id(3),'free');await as(db,id(3));await assert.rejects(read());for(const action of ['create','edit','duplicate','prioritize','delete'])await assert.rejects(change(action,action==='create'?null:item,action==='prioritize'||action==='delete'?{}:body));
   await db.exec('reset role');assert.equal((await db.query('select count(*)::int n from private.tutor_templates where owner=$1',[id(3)])).rows[0].n,50);
   await db.query("insert into private.membership_feature_trials(owner,plan_id,starts_at,expires_at) select $1,id,now()-interval '1 day',now()+interval '29 days' from private.billing_plans where audience='tutor' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)",[id(3)]);await as(db,id(3));assert.equal((await read()).usage.active,50);
   await db.exec('reset role');await db.query("update private.membership_feature_trials set starts_at=now()-interval '31 days',expires_at=now()-interval '1 day' where owner=$1",[id(3)]);await as(db,id(3));await assert.rejects(read());await setPlan(db,id(3),'premium');await as(db,id(3));
  });
  await t.test('Duplicates keep only generic structure and consume storage; deletion releases a slot',async()=>{
   item=(await read()).items[0];await change('delete',item,{});const source=(await read()).items[0];
   const duplicate=(await change('duplicate',source,{name:'Safe reusable copy',privacyReviewed:true})).item;
   assert.deepEqual(duplicate.goal,source.goal);assert.notEqual(duplicate.id,source.id);assert.equal(duplicate.ownerId,id(3));assert.equal((await read()).usage.stored,50);
   await change('delete',duplicate,{});const request=crypto.randomUUID(),copy=(await change('duplicate',source,{name:'Retry-safe copy',privacyReviewed:true},request)).item;
   await change('delete',copy,{});const retry=await change('duplicate',source,{name:'Retry-safe copy',privacyReviewed:true},request);
   assert.equal(retry.item,null);assert.equal(retry.deletedId,null);assert.ok((await read()).items.some(row=>row.id===source.id));
  });
  await t.test('Lesson outlines become learner-specific proposals, with normal approval and no copied achievement',async()=>{
   const act=(action,p,version,data)=>value('select public.apply_learning_action($1,$2,$3,$4,$5) value',[action,p,version,crypto.randomUUID(),JSON.stringify(data)]);
   const detail=()=>value('select public.my_learning_progress($1) value',[plan]);
   await as(db,id(1));plan=(await act('startPlan',null,null,{bookingId:id(10),title:'Algebra study',skills:['Equations'],context:'Grade 12 CAPS',reviewDate:'2027-01-01'})).planId;
   await as(db,id(3));item=(await read('active')).items[0];
   const lesson={...body,kind:'lesson',lessonOutline:{minutes:60,objective:'Solve unfamiliar equations independently',retrieval:'Recall inverse operations',explanation:'Model a worked example',guidedPractice:'Try a different equation with prompts',independentCheck:'Complete five equivalent problems independently',nextPractice:'Review errors before the next check'}};
   item=(await change('edit',item,lesson)).item;
   const preview=()=>value('select public.preview_my_tutor_template($1,$2) value',[item.id,plan]);
   let context=await preview();assert.equal(context.target.context,'Grade 12 CAPS');assert.equal(context.suggestedGoal.id,undefined);
   const request=crypto.randomUUID(),data={goal:context.suggestedGoal,lessonOutline:context.lessonOutline,contextReviewed:true,adaptationNote:'Check CAPS algebra scope and independence with this learner.'};
   const apply=(payload=data,key=request)=>value('select public.apply_my_tutor_template($1,$2,$3,$4,$5,$6) value',[item.id,item.version,plan,context.target.version,key,JSON.stringify(payload)]);
   await assert.rejects(apply({...data,contextReviewed:false}));await assert.rejects(apply({...data,goal:{...data.goal,status:'achieved'}}));
   const receipt=await apply();assert.equal((await apply()).goalId,receipt.goalId);assert.equal(receipt.plan.goals.length,1);assert.equal(receipt.plan.goals[0].status,'proposed');assert.equal(receipt.plan.assessments.length,0);assert.equal(receipt.plan.goals[0].preparation.lessonOutline.minutes,60);
   await assert.rejects(change('edit',item,{...lesson,name:'Test Account private name'}),/names/i);
   item=(await change('edit',item,{...lesson,lessonOutline:{...lesson.lessonOutline,minutes:30}})).item;
   assert.equal((await detail()).plan.goals[0].preparation.lessonOutline.minutes,60);
   await as(db,id(1));let p=(await detail()).plan;await act('approveGoal',plan,p.version,{id:receipt.goalId,version:1,decision:'accept'});p=(await detail()).plan;assert.equal(p.goals[0].status,'active');
   await as(db,id(3));context=await preview();await apply(data,crypto.randomUUID());context=await preview();await apply(data,crypto.randomUUID());context=await preview();await apply(data,crypto.randomUUID());context=await preview();await assert.rejects(apply(data,crypto.randomUUID()),/capacity|limit|slots/i);
   await change('delete',item,{});assert.equal((await detail()).plan.goals[0].preparation.lessonOutline.minutes,60);
   await as(db,id(4));await assert.rejects(detail());
   await as(db,id(1));p=(await detail()).plan;await act('revokeAccess',plan,p.version,{tutorId:id(3)});
   await as(db,id(3));const other=(await read()).items[0];await assert.rejects(value('select public.preview_my_tutor_template($1,$2) value',[other.id,plan]));
   await assert.rejects(detail(),error=>error.code==='42501');
  });
 }finally{await db.close()}
});
