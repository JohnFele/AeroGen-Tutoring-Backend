import test from 'node:test';
import assert from 'node:assert/strict';
import {readFile} from 'node:fs/promises';
import {PGlite} from '@electric-sql/pglite';
import {buildLearningDatabase,seedLearner,id,as,setPlan} from './helpers/learningDatabase.mjs';
const guardians=['20261204104923_guardian_authorisation.sql','20261204111933_guardian_rpc_boundaries.sql','20261204113121_guardian_transition_locks.sql','20261204113545_guardian_renewal_sharing.sql'];
test('Personal subject plans work without lessons and keep self-recorded evidence private',async t=>{
 const db=new PGlite();const value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const read=async plan=>value('select public.my_learning_progress($1) value',[plan]);
 const act=(action,plan,version,data,request=crypto.randomUUID())=>value('select public.apply_learning_action($1,$2,$3,$4,$5) value',[action,plan,version,request,data]);
 const start={subjectId:1,curriculumCode:'caps-dbe',academicYear:2026,title:'My mathematics plan',reviewDate:'2027-01-01',skills:['Algebra']};
 const config={type:'score',title:'Improve algebra results',criteria:'Complete comparable independent algebra assessments.',target:75,assessmentType:'school_test',requiredChecks:1,minGapDays:1,minQuestions:0,dueDate:'2027-01-01'};
 const assessment=(goal,score,date='2026-11-01')=>({goalId:goal,title:'Algebra assessment',score,maxScore:100,date,category:'school_test',questions:10,conditions:'Independent',comparable:true,notes:'Same algebra topics and difficulty, completed independently.',verified:true,source:'Tutor assessed'});
 let plan,goal;
 try{
  await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql',...guardians]);await seedLearner(db);
  await db.exec(await readFile(new URL('./fixtures/personal-learning-base.sql',import.meta.url),'utf8'));
  await db.exec(await readFile(new URL('../supabase/migrations/20261204143634_personal_learning_plans.sql',import.meta.url),'utf8'));
  await db.exec('delete from public.bookings');
  await db.query("update public.profiles set curriculum_codes='{caps-dbe}',study_subject_ids='{1,2,3}',study_grade=12,study_level_code='fet' where id in ($1,$2)",[id(1),id(2)]);
  await as(db,id(1));
  await t.test('An eligible Free learner creates one private plan, with no bookings or money',async()=>{
   const options=await value('select public.my_personal_learning_options() value');assert.equal(options.subjects.length,3);
   const request=crypto.randomUUID(),created=await act('startPersonalPlan',null,null,start,request);plan=created.planId;
   assert.equal((await act('startPersonalPlan',null,null,start,request)).planId,plan);
   assert.equal((await act('startPersonalPlan',null,null,{...start,title:'Do not overwrite history'})).planId,plan);
   const detail=(await read(plan)).plan;assert.equal(detail.personal,true);assert.equal(detail.tutorId,null);assert.equal(detail.title,start.title);
   assert.equal(detail.educationSnapshot.grade,12);assert.equal(detail.educationSnapshot.curriculumCode,'caps-dbe');
   assert.equal((await read(null)).plans[0].id,plan);
   await assert.rejects(act('startPersonalPlan',null,null,{...start,subjectId:2}),e=>JSON.parse(e.detail).code==='FEATURE_LIMIT_REACHED');
   await db.exec('reset role');for(const table of ['public.bookings','private.billing_events','private.learning_access'])assert.equal(Number(await value(`select count(*) value from ${table}`)),0);
  });
  await t.test('Self-managed goals enforce Free capacity and cannot invent a tutor review',async()=>{
   await as(db,id(1));let p=(await read(plan)).plan;
   await act('saveGoal',plan,p.version,config);p=(await read(plan)).plan;goal=p.goals[0].id;
   assert.equal(p.goals[0].status,'active');assert.equal(p.goals[0].pendingRevision,null);assert.equal(p.goals[0].source,'self_recorded');
   await act('saveGoal',plan,p.version,{...config,type:'habit',title:'Regular practice',target:3});p=(await read(plan)).plan;
   await act('saveGoal',plan,p.version,{...config,type:'skill',title:'Explain algebra',skillId:p.skills[0].id,requiredDemonstrations:1,minGapDays:1});p=(await read(plan)).plan;
   await assert.rejects(act('saveGoal',plan,p.version,config),e=>JSON.parse(e.detail).code==='FEATURE_LIMIT_REACHED');
   await assert.rejects(act('confirmGoal',plan,p.version,{id:goal}));
  });
  await t.test('Self-recorded comparable scores produce a baseline and chart without verified claims',async()=>{
   let p=(await read(plan)).plan;await act('assessment',plan,p.version,assessment(goal,55));p=(await read(plan)).plan;
   await act('assessment',plan,p.version,assessment(goal,70,'2026-11-10'));p=(await read(plan)).plan;
   const result=p.goals.find(item=>item.id===goal);assert.equal(result.result.baseline,55);assert.equal(result.result.current,70);assert.equal(result.result.progress,75);assert.equal(result.chart.length,2);
   assert.equal(p.assessments.every(item=>item.verified===false&&item.source==='Self-recorded'),true);assert.equal(p.pendingCount,0);
   await assert.rejects(act('verifyAssessment',plan,p.version,{id:p.assessments[0].id,accepted:true}));
   await act('correctAssessment',plan,p.version,{id:p.assessments.find(item=>item.score===70).id,score:65,maxScore:100,reason:'Corrected the originally entered score.'});p=(await read(plan)).plan;
   assert.equal(p.goals.find(item=>item.id===goal).result.current,65);
   assert.ok((await value('select public.my_learning_history($1,1) value',[plan])).events.some(e=>e.details?.before?.score===70));
  });
  await t.test('Personal skill and practice records work, without tutor-verified success',async()=>{
   let p=(await read(plan)).plan;const skill=p.goals.find(g=>g.type==='skill');const habit=p.goals.find(g=>g.type==='habit');
   await act('submitEvidence',plan,p.version,{goalId:skill.id,title:'Algebra worked solution',date:'2026-11-10',conditions:'Independent',selfLevel:'Independent',notes:'I solved and explained an independent algebra example.',confidence:'Somewhat confident'});p=(await read(plan)).plan;
   assert.equal(p.goals.find(g=>g.id===skill.id).result.targetMet,true);assert.equal(p.evidence[0].status,'self_recorded');assert.equal(p.skills[0].level,'Not assessed');
   await act('addActivity',plan,p.version,{goalId:habit.id,title:'Complete independent exercises',dueDate:'2026-12-10'});p=(await read(plan)).plan;
   await act('toggleActivity',plan,p.version,{id:p.activities[0].id,completed:true});p=(await read(plan)).plan;
   assert.equal(p.goals.find(g=>g.id===habit.id).result.progress,33);
   await act('goalStatus',plan,p.version,{id:skill.id,status:'completed'});p=(await read(plan)).plan;
   assert.equal(p.goals.find(g=>g.id===skill.id).status,'completed');
   await act('saveGoal',plan,p.version,{...config,title:'A new available goal'});
  });
  await t.test('Owner boundaries, guardian readiness and historical profile context stay enforced',async()=>{
   await as(db,id(2));await assert.rejects(read(plan));await assert.rejects(value('select public.my_learning_history($1,1) value',[plan]));
   await as(db,id(3));assert.equal((await read(null)).plans.length,0);await assert.rejects(read(plan));
   await db.exec('reset role');await db.query("update public.profiles set study_grade=11,curriculum_codes='{caps-ieb}' where id=$1",[id(1)]);
   await as(db,id(1));const p=(await read(plan)).plan;assert.equal(p.educationSnapshot.grade,12);assert.equal(p.educationSnapshot.curriculumCode,'caps-dbe');
   await db.exec('reset role');await db.query("update private.learner_age_profiles set birth_date='2012-01-01' where student_id=$1",[id(1)]);
   await as(db,id(1));await assert.rejects(read(plan));await assert.rejects(act('reflection',plan,p.version,{notes:'This must be blocked.'}));
   await db.exec('reset role');await db.query("update private.learner_age_profiles set birth_date='2000-01-01' where student_id=$1",[id(1)]);
  });
  await t.test('A no-booking trial learner can create a tertiary module, with stable identity and context',async()=>{
   await as(db,id(2));await value('select public.start_my_feature_trial($1) value',[crypto.randomUUID()]);
   await db.exec('reset role');await db.query("update public.profiles set curriculum_codes='{higher-private}',study_level_code='undergraduate',study_grade=null,study_institution='Example Private College',study_programme='BSc Computing' where id=$1",[id(2)]);
   await as(db,id(2));const body={kind:'module',moduleCode:'CMP 101',moduleTitle:'Introduction to Computing',curriculumCode:'higher-private',academicYear:2026,studyYear:'First year',title:'My computing module',skills:['Algorithms'],reviewDate:'2027-01-01'};
   const created=await act('startPersonalPlan',null,null,body);const duplicate=await act('startPersonalPlan',null,null,{...body,moduleCode:' cmp   101 ',moduleTitle:'Do not rewrite original module'});
   assert.equal(created.planId,duplicate.planId);const p=(await read(created.planId)).plan;assert.equal(p.subject,'Introduction to Computing');assert.equal(p.educationSnapshot.institution,'Example Private College');
   assert.equal(p.educationSnapshot.moduleCode,'CMP 101');assert.equal(p.educationSnapshot.studyYear,'First year');
  });
  await t.test('Existing shared learning retains tutor agreement and genuine verification',async()=>{
   await db.exec('reset role');await db.query("insert into public.bookings(id,student_id,tutor_id,subject_id,starts_at,status) values($1,$2,$3,3,now(),'confirmed'),($4,$5,$3,1,now(),'confirmed')",[id(97),id(2),id(3),id(98),id(1)]);
   await as(db,id(1));await assert.rejects(act('startPlan',null,null,{bookingId:id(98),title:'Cannot silently share private work',skills:['Algebra'],reviewDate:'2027-01-01'}),e=>e.code==='PT409');
   await as(db,id(2));const shared=(await act('startPlan',null,null,{bookingId:id(97),title:'Shared Accounting',skills:['Accounting'],context:'Shared study',reviewDate:'2027-01-01'})).planId;
   let p=(await read(shared)).plan;assert.notEqual(p.personal,true);
   await act('saveGoal',shared,p.version,config);p=(await read(shared)).plan;const proposed=p.goals[0];assert.equal(proposed.status,'proposed');
   await as(db,id(3));p=(await read(shared)).plan;await act('approveGoal',shared,p.version,{id:proposed.id,version:1,decision:'accept'});p=(await read(shared)).plan;
   await act('assessment',shared,p.version,assessment(proposed.id,60));p=(await read(shared)).plan;assert.equal(p.assessments[0].verified,true);assert.equal(p.goals[0].result.baseline,60);
  });
 }finally{await db.close();}
});
