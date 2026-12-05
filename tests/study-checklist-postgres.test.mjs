import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import {buildLearningDatabase,seedLearner,setPlan,id,as} from './helpers/learningDatabase.mjs';

test('Study checklist is learner-owned, entitlement-gated practice with preserved history',async t=>{
 const db=new PGlite(),value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const read=(status='open',page=1)=>value('select public.my_study_checklist($1,$2) value',[status,page]);
 const change=(action,item=null,version=null,data={},request=crypto.randomUUID())=>value('select public.change_my_study_checklist($1,$2,$3,$4,$5) value',[action,item,version,request,JSON.stringify(data)]);
 let plan,goal,item;
 try{
  await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql','20261204104923_guardian_authorisation.sql','20261204111933_guardian_rpc_boundaries.sql','20261204113121_guardian_transition_locks.sql','20261204113545_guardian_renewal_sharing.sql']);await seedLearner(db);
  await db.exec(await readFile(new URL('./fixtures/personal-learning-base.sql',import.meta.url),'utf8'));
  for(const file of ['20261204143634_personal_learning_plans.sql','20261204154227_personal_plan_tutor_linking.sql','20261204195831_canonical_learning_progress.sql','20261205064827_personal_study_checklist.sql'])await db.exec(await readFile(new URL('../supabase/migrations/'+file,import.meta.url),'utf8'));
  await db.query("update public.profiles set curriculum_codes='{caps-dbe}',study_level_code='fet',study_grade=12,study_subject_ids='{1,2,3}' where id=$1",[id(2)]);await setPlan(db,id(2),'pro');await as(db,id(2));
  const created=await value("select public.apply_learning_action('startPersonalPlan',null,null,$1,$2) value",[crypto.randomUUID(),JSON.stringify({subjectId:1,curriculumCode:'caps-dbe',academicYear:2026,title:'Checklist Maths',skills:['Algebra'],reviewDate:'2027-01-01'})]);plan=created.planId;
  const saved=await value("select public.apply_learning_action('saveGoal',$1,$2,$3,$4) value",[plan,created.plan.version,crypto.randomUUID(),JSON.stringify({type:'score',title:'Improve algebra',criteria:'Comparable independent assessments.',target:75,assessmentType:'school_test',requiredChecks:1,minGapDays:1,minQuestions:0,dueDate:'2027-01-01'})]);goal=saved.plan.goals[0].id;
  const payload={planId:plan,goalId:goal,title:'Practise algebra',nextAction:'Complete five factorisation exercises.',dueDate:'2027-01-01'};
  await t.test('Pro can create; same intent retries do not duplicate',async()=>{
   const request=crypto.randomUUID();const first=await change('create',null,null,payload,request);item=first.item;assert.equal(item.status,'open');assert.equal(item.source,'self_recorded');assert.equal((await read()).total,1);
   assert.equal((await change('create',null,null,payload,request)).item.id,item.id);await assert.rejects(change('create',null,null,{...payload,title:'Other task'},request),/request/i);
   assert.equal((await read()).access.allowed,true);assert.equal((await read()).options[0].goals[0].id,goal);
  });
  await t.test('Completion and undo never change academic progress or evidence',async()=>{
   const before=(await value('select public.my_learning_progress($1) value',[plan])).plan;
   item=(await change('complete',item.id,item.version)).item;assert.equal(item.status,'completed');assert.ok(item.completedAt);assert.equal((await read('completed')).total,1);
   assert.deepEqual((await value('select public.my_learning_progress($1) value',[plan])).plan,before);
   await assert.rejects(change('reopen',item.id,item.version-1),/changed/i);item=(await change('reopen',item.id,item.version)).item;assert.equal(item.status,'open');
  });
  await t.test('Owner tampering, unknown fields, past/impossible dates and tutor borrowing fail',async()=>{
   for(const bad of [{...payload,owner:id(1)},{...payload,dueDate:'2027-02-30'},{...payload,dueDate:'2000-01-01'},{...payload,title:' '},{...payload,goalId:id(99)},{...payload,planId:id(10)}])await assert.rejects(change('create',null,null,bad));
   await as(db,id(1));assert.equal((await read()).total,0);await assert.rejects(change('complete',item.id,item.version));await setPlan(db,id(3),'premium');await as(db,id(3));await assert.rejects(read());await assert.rejects(change('create',null,null,payload));await as(db,id(2));
  });
  await t.test('Downgrade preserves rows read-only and gates edits, completion and restore',async()=>{
   item=(await change('archive',item.id,item.version)).item;await setPlan(db,id(2),'free');await as(db,id(2));assert.equal((await read('archived')).total,1);assert.equal((await read()).access.allowed,false);
   for(const action of ['restore','complete','reopen','archive','edit'])await assert.rejects(change(action,item.id,item.version,action==='edit'?payload:{}),/Pro is required/);
   await assert.rejects(change('create',null,null,payload),/Pro is required/);await setPlan(db,id(2),'pro');await as(db,id(2));item=(await change('restore',item.id,item.version)).item;assert.equal(item.status,'open');
  });
  await t.test('Expired trial writes fail; eligible trial writes work without lessons',async()=>{
   await setPlan(db,id(2),'free');await db.query("insert into private.membership_feature_trials(owner,plan_id,starts_at,expires_at) select $1,id,now()-interval '1 day',now()+interval '29 days' from private.billing_plans where audience='student' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)",[id(2)]);await as(db,id(2));
   assert.equal((await read()).access.allowed,true);item=(await change('complete',item.id,item.version)).item;
   await db.exec('reset role');await db.query("update private.membership_feature_trials set starts_at=now()-interval '31 days',expires_at=now()-interval '1 day' where owner=$1",[id(2)]);await as(db,id(2));assert.equal((await read('completed')).total,1);await assert.rejects(change('reopen',item.id,item.version));
  });
  await t.test('Archived plans/goals block writes; archived checklist rows remain readable',async()=>{
   await setPlan(db,id(2),'pro');await db.query("update private.learning_goals set status='archived' where id=$1",[goal]);await as(db,id(2));assert.equal((await read('completed')).items[0].editable,false);await assert.rejects(change('reopen',item.id,item.version));
   await db.exec('reset role');assert.equal((await db.query("select has_table_privilege('authenticated','private.study_checklist_items','select') allowed")).rows[0].allowed,false);await as(db,null,'anon');await assert.rejects(read());
  });
  await t.test('Pages are bounded and retain a deterministic order across many tasks',async()=>{
   await db.exec('reset role');await db.query("insert into private.study_checklist_items(owner,plan_id,goal_id,title,next_action,due_date) select $1,$2,$3,'Task '||n,'Complete a genuine practice task.','2027-01-02' from generate_series(1,25)n",[id(2),plan,goal]);await as(db,id(2));
   const first=await read('open'),second=await read('open',2);assert.equal(first.items.length,20);assert.equal(second.items.length,5);assert.equal(second.total,25);assert.equal(new Set([...first.items,...second.items].map(row=>row.id)).size,25);await assert.rejects(read('open',0));await assert.rejects(read('open',10001));
  });
 }finally{await db.close()}
});
