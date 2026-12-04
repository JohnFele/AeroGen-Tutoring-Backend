import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import {buildLearningDatabase,seedLearner,setPlan,id,as} from './helpers/learningDatabase.mjs';

test('Canonical learning progress has one evidence model across sources and consumers',async t=>{
 const db=new PGlite();
 const value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const read=()=>value('select public.my_learning_progress($1) value',[plan]);
 let plan,skillId;
 const config=(changes={})=>({type:'score',title:'Improve algebra',criteria:'Complete comparable independent algebra assessments.',target:75,assessmentType:'school_test',requiredChecks:1,minGapDays:7,minQuestions:5,dueDate:'2027-01-01',...changes});
 const newGoal=async changes=>{
  await db.exec('reset role');await db.query("select set_config('request.jwt.claim.sub','',false)");
  const goal=crypto.randomUUID(),c=config(changes);
  await db.query("insert into private.learning_goals(id,plan_id,status) values($1,$2,'proposed')",[goal,plan]);
  await db.query("insert into private.learning_goal_versions(goal_id,version,proposer,reviewer,state,config,reviewed_at) values($1,1,$2,$3,'accepted',$4,now())",[goal,id(2),c.source==='self_recorded'?id(2):id(3),JSON.stringify(c)]);
  await db.query("update private.learning_goals set active_revision=1,status='active' where id=$1",[goal]);
  return{goal,config:c};
 };
 const entry=async(g,{kind='assessment',date='2026-11-01',...changes}={})=>{
  const key=crypto.randomUUID(),data=kind==='assessment'?{title:'Comparable assessment',score:45,maxScore:100,percentage:45,category:'school_test',questions:10,conditions:'Independent',comparable:true,source:g.config.source==='self_recorded'?'Self-recorded':'Tutor assessed',verified:g.config.source!=='self_recorded',reviewed:g.config.source!=='self_recorded',...changes}:{...(kind==='work'?{skillId:g.config.skillId}:{}),...(g.config.source==='self_recorded'?{source:'Self-recorded'}:{}),...changes};
  await db.query('insert into private.learning_entries(id,plan_id,goal_id,kind,author_id,recorded_on,data) values($1,$2,$3,$4,$5,$6,$7)',[key,plan,g.goal,kind,id(2),date,JSON.stringify(data)]);
  if(kind==='assessment'&&!changes.skipBaseline)await db.query('update private.learning_goals set baseline_id=$2 where id=$1 and baseline_id is null',[g.goal,key]);
  return key;
 };
 const result=async g=>value('select private.learning_goal_result(g,v.config) value from private.learning_goals g join private.learning_goal_versions v on v.goal_id=g.id and v.version=g.active_revision where g.id=$1',[g.goal]);
 try{
  await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql','20261204104923_guardian_authorisation.sql','20261204111933_guardian_rpc_boundaries.sql','20261204113121_guardian_transition_locks.sql','20261204113545_guardian_renewal_sharing.sql']);
  await seedLearner(db);await db.exec(await readFile(new URL('./fixtures/personal-learning-base.sql',import.meta.url),'utf8'));
  for(const file of ['20261204143634_personal_learning_plans.sql','20261204154227_personal_plan_tutor_linking.sql','20261204195831_canonical_learning_progress.sql'])await db.exec(await readFile(new URL('../supabase/migrations/'+file,import.meta.url),'utf8'));
  await db.query("update public.profiles set study_grade=12,study_level_code='fet',curriculum_codes='{caps-dbe}',study_subject_ids='{1,2,3}' where id=$1",[id(2)]);
  await setPlan(db,id(2),'premium');await as(db,id(2));
  const created=await value("select public.apply_learning_action('startPersonalPlan',null,null,$1,$2) value",[crypto.randomUUID(),JSON.stringify({subjectId:1,curriculumCode:'caps-dbe',academicYear:2026,title:'Canonical Mathematics',skills:['Algebra'],reviewDate:'2027-01-01'})]);plan=created.planId;skillId=created.plan.skills[0].id;
  await t.test('Zero and one observation show honest missing-follow-up states',async()=>{
   const g=await newGoal({source:'self_recorded'});let r=await result(g);assert.equal(r.modelVersion,1);assert.equal(r.progress,null);assert.equal(r.change,null);assert.equal(r.sampleCount,0);assert.equal(r.eligible,false);
   await entry(g);r=await result(g);assert.equal(r.baseline,45);assert.equal(r.current,45);assert.equal(r.progress,null);assert.equal(r.change,null);assert.equal(r.sampleCount,1);assert.equal(r.chart.length,1);
  });
  for(const source of ['self_recorded','tutor_reviewed'])await t.test(`${source}: 45 to 60 against 75 is +15 pp and half the gap`,async()=>{
   const g=await newGoal(source==='self_recorded'?{source}:{});await entry(g);await entry(g,{date:'2026-11-10',score:30,maxScore:50,percentage:99});const r=await result(g);
   assert.equal(r.baseline,45);assert.equal(r.current,60);assert.equal(r.change,15);assert.equal(r.progress,50);assert.equal(r.chart[1].percentage,60);assert.equal(r.source,source);assert.equal(r.eligible,false);assert.equal(r.chart.length,2);
   await as(db,id(2));const p=(await read()).plan,given=p.goals.find(row=>row.id===g.goal);assert.deepEqual(given.result,r);assert.deepEqual(given.chart,r.chart);assert.equal(given.result.scope.education.grade,12);assert.equal(p.progressSummary.modelVersion,1);
  });
  await t.test('Negative change and baseline already at target do not invent improvement',async()=>{
   const falling=await newGoal();await entry(falling);await entry(falling,{date:'2026-11-10',score:35});let r=await result(falling);assert.equal(r.change,-10);assert.equal(r.progress,0);assert.equal(r.eligible,false);
   const already=await newGoal();await entry(already,{score:80});await entry(already,{date:'2026-11-10',score:85});r=await result(already);assert.equal(r.targetAlreadyMet,true);assert.equal(r.progress,null);assert.equal(r.eligible,false);assert.equal(r.status,'active');
   assert.equal(r.targetMet,false);
  });
  await t.test('Zero baselines and legacy anchors use real marks; pending revisions do not change agreed targets',async()=>{
   const g=await newGoal({source:'self_recorded'});await entry(g,{score:0});await entry(g,{date:'2026-11-10',score:30});let r=await result(g);assert.equal(r.baseline,0);assert.equal(r.change,30);assert.equal(r.progress,40);
   await db.query('update private.learning_goals set baseline_id=null where id=$1',[g.goal]);r=await result(g);assert.equal(r.baselineState,'derived_from_evidence');assert.equal(r.progress,40);
   await db.query("insert into private.learning_goal_versions(goal_id,version,proposer,state,config) values($1,2,$2,'proposed',$3)",[g.goal,id(2),JSON.stringify({...g.config,target:90})]);
   r=await result(g);assert.equal(r.scope.goalRevision,1);assert.equal(r.progress,40);
  });
  await t.test('Shared series excludes unverified, guided, different-scope and personal evidence',async()=>{
   const g=await newGoal();await entry(g);
   for(const changes of [{verified:false},{conditions:'Guided'},{comparable:false},{category:'school_exam'},{questions:1},{source:'Self-recorded',verified:true}])await entry(g,{date:'2026-11-10',score:95,...changes});
   const r=await result(g);assert.equal(r.sampleCount,1);assert.equal(r.eligible,false);assert.equal(r.change,null);
  });
  await t.test('Repeated checks require spacing, the latest score and separate tutor confirmation',async()=>{
   const g=await newGoal({requiredChecks:2});await entry(g);await entry(g,{date:'2026-11-10',score:80});await entry(g,{date:'2026-11-11',score:85});let r=await result(g);assert.equal(r.progress,100);assert.equal(r.qualifyingCount,1);assert.equal(r.eligible,false);assert.equal(r.status,'active');
   await entry(g,{date:'2026-11-17',score:80});r=await result(g);assert.equal(r.qualifyingCount,2);assert.equal(r.eligible,true);assert.equal(r.status,'active');
   await db.query('update private.learning_goals set achieved_at=now() where id=$1',[g.goal]);assert.equal((await result(g)).status,'achieved');
   await entry(g,{date:'2026-11-20',score:50});assert.equal((await result(g)).status,'active');
   const own=await newGoal({source:'self_recorded'});await entry(own);await entry(own,{date:'2026-11-10',score:80});r=await result(own);assert.equal(r.targetMet,true);assert.equal(r.eligible,false);assert.equal(r.status,'active');
  });
  await t.test('Corrections, target versions and chart truncation preserve context and one source of values',async()=>{
   const g=await newGoal({source:'self_recorded'});const baseline=await entry(g);const latest=await entry(g,{date:'2026-11-10',score:60});
   await db.query("update private.learning_entries set data=data||'{\"score\":50,\"percentage\":88}'::jsonb where id=$1",[latest]);let r=await result(g);assert.equal(r.current,50);assert.equal(r.chart.at(-1).percentage,50);
   await db.query("insert into private.learning_goal_versions(goal_id,version,proposer,reviewer,state,config,reviewed_at) values($1,2,$2,$2,'accepted',$3,now())",[g.goal,id(2),JSON.stringify({...g.config,target:85})]);await db.query('update private.learning_goals set active_revision=2 where id=$1',[g.goal]);r=await result(g);assert.equal(r.progress,13);assert.equal(r.scope.goalRevision,2);
   await db.query("update public.profiles set study_grade=11 where id=$1",[id(2)]);assert.equal((await result(g)).scope.education.grade,12);
   await db.query("update private.learning_entries set data=data||'{\"comparable\":false}'::jsonb where id=$1",[baseline]);r=await result(g);assert.equal(r.progress,null);assert.equal(r.baseline,null);assert.equal(r.eligible,false);
   const many=await newGoal({source:'self_recorded'});await entry(many);
   for(let n=0;n<105;n++)await entry(many,{date:'2026-11-10',score:60});r=await result(many);assert.equal(r.sampleCount,106);assert.equal(r.chart.length,100);assert.equal(r.chartTruncated,true);assert.equal(r.chart[0].percentage,45);
  });
  await t.test('Skill evidence, practice and confidence have separate measures and source requirements',async()=>{
   const skill=await newGoal({type:'skill',skillId,requiredDemonstrations:2});let r=await result(skill);assert.equal(r.progress,null);
   await entry(skill,{kind:'work',status:'pending',confidence:'Very confident'});assert.equal((await result(skill)).progress,null);
   await entry(skill,{kind:'work',status:'reviewed',conditions:'Guided',level:'Secure',skillLevel:'Developing'});r=await result(skill);assert.equal(r.qualifyingCount,0);assert.equal(r.progress,0);
   for(const date of ['2026-11-10','2026-11-11','2026-11-17'])await entry(skill,{kind:'work',date,status:'reviewed',conditions:'Independent',level:'Independent',skillLevel:'Independent'});
   r=await result(skill);assert.equal(r.qualifyingCount,2);assert.equal(r.progress,100);assert.equal(r.status,'active');assert.equal(r.eligible,true);assert.equal(r.change,null);
   const habit=await newGoal({type:'habit',target:2});await entry(habit,{kind:'practice',completed:true});await entry(habit,{kind:'practice',completed:true});r=await result(habit);assert.equal(r.metric,'habit');assert.equal(r.status,'achieved');assert.equal(r.academicAchievement,false);assert.equal(r.change,null);assert.equal(r.chart.length,0);
   const ownHabit=await newGoal({type:'habit',target:2,source:'self_recorded'});await entry(ownHabit,{kind:'practice',completed:true});await entry(ownHabit,{kind:'practice',completed:true});
   await as(db,id(2));const p=(await read()).plan;assert.ok(p.progressSummary.practiceTargetsCompleted>0);assert.equal(p.progressSummary.achieved,0);
  });
  await t.test('Personal skill checks stay self-recorded and summary totals are not capped to visible activity pages',async()=>{
   const g=await newGoal({type:'skill',skillId,source:'self_recorded',requiredDemonstrations:2});
   await entry(g,{kind:'work',selfLevel:'Secure',conditions:'Guided',confidence:'Very confident'});let r=await result(g);assert.equal(r.progress,0);assert.equal(r.targetMet,false);
   await entry(g,{kind:'work',date:'2026-11-10',selfLevel:'Independent',conditions:'Independent'});await entry(g,{kind:'work',date:'2026-11-17',selfLevel:'Secure',conditions:'Independent'});
   r=await result(g);assert.equal(r.progress,100);assert.equal(r.targetMet,true);assert.equal(r.eligible,false);assert.equal(r.academicAchievement,false);assert.equal(r.status,'active');
   const habit=await newGoal({type:'habit',source:'self_recorded',target:100});
   await db.query("insert into private.learning_entries(plan_id,goal_id,kind,author_id,recorded_on,data) select $1,$2,'practice',$3,'2026-11-01','{\"title\":\"Recorded practice\",\"completed\":true,\"source\":\"Self-recorded\"}'::jsonb from generate_series(1,105)",[plan,habit.goal,id(2)]);
   assert.equal((await result(habit)).qualifyingCount,105);
   await as(db,id(2));const p=(await read()).plan;assert.equal(p.activities.length,100);assert.ok(p.progressSummary.completed>=105);assert.ok(p.progressSummary.selfSkillObservations>=3);
  });
  await t.test('Real writes reject invalid marks and scope edits; accepted target revisions preserve history',async()=>{
   const g=await newGoal({source:'self_recorded'});await entry(g);await entry(g,{date:'2026-11-10',score:60});await as(db,id(2));
   let p=(await read()).plan;
   const action=(type,data)=>value('select public.apply_learning_action($1,$2,$3,$4,$5) value',[type,plan,p.version,crypto.randomUUID(),JSON.stringify(data)]);
   const invalid={goalId:g.goal,title:'Invalid mark',score:101,maxScore:100,date:'2026-11-20',category:'school_test',questions:10,conditions:'Independent',comparable:true,notes:'Invalid mark must not save.'};
   for(const score of [101,''])await assert.rejects(action('assessment',{...invalid,score}));
   await assert.rejects(action('saveGoal',{...g.config,id:g.goal,criteria:'A different subject and scope.',reason:'Changing the goal scope.'}),/new goal/i);
   const saved=await action('saveGoal',{...g.config,id:g.goal,target:85,reason:'Agree a more ambitious target.'});p=saved.plan;
   const updated=p.goals.find(item=>item.id===g.goal);assert.equal(updated.result.scope.goalRevision,2);assert.equal(updated.result.progress,38);assert.equal(updated.result.change,15);
   const history=await value('select public.my_learning_history($1,1) value',[plan]);assert.ok(JSON.stringify(history).includes('85'));
   await db.exec('reset role');const versions=(await db.query('select version,config from private.learning_goal_versions where goal_id=$1 order by version',[g.goal])).rows;
   assert.equal(versions[0].config.target,75);assert.equal(versions[1].config.target,85);
  });
 }finally{await db.close()}
});
