import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import {buildTutorTemplateDatabase} from './helpers/tutorTemplateDatabase.mjs';
import {as,id,setPlan} from './helpers/learningDatabase.mjs';
test('Period reports preserve original results, canonical progress and current scoped permissions',async t=>{
 const db=new PGlite(),value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;let plan,goal;
 const report=(from='2026-11-01',to='2026-11-30',mode='monthly')=>value('select public.my_learning_report($1,$2,$3,$4) value',[plan,from,to,mode]);
 try{
  await buildTutorTemplateDatabase(db);await db.exec(await readFile(new URL('../supabase/migrations/20261211091110_period_learning_report_snapshots.sql',import.meta.url),'utf8'));
  await setPlan(db,id(1),'pro');await as(db,id(1));plan=(await value("select public.apply_learning_action('startPlan',null,null,$1,$2) value",[crypto.randomUUID(),JSON.stringify({bookingId:id(10),title:'Mathematics report',skills:['Equations'],context:'Grade 12',reviewDate:'2027-01-01'})])).planId;
  await db.exec('reset role');goal=crypto.randomUUID();await db.query("insert into private.learning_goals(id,plan_id,status) values($1,$2,'proposed')",[goal,plan]);
  await db.query("insert into private.learning_goal_versions(goal_id,version,proposer,reviewer,state,config,reviewed_at) values($1,1,$2,$3,'accepted',$4,now())",[goal,id(1),id(3),JSON.stringify({type:'score',title:'Independent algebra',criteria:'Comparable independent checks of equations.',target:75,assessmentType:'school_test',requiredChecks:1,minGapDays:7,minQuestions:5,dueDate:'2027-01-01'})]);await db.query("update private.learning_goals set active_revision=1,status='active' where id=$1",[goal]);
  for(const [date,score,maxScore,verified]of [['2026-10-31',5,100,true],['2026-11-01',45,100,true],['2026-11-10',30,50,true],['2026-11-15',99,100,false],['2026-12-01',100,100,true]])await db.query("insert into private.learning_entries(plan_id,goal_id,kind,author_id,recorded_on,data) values($1,$2,'assessment',$3,$4,$5)",[plan,goal,id(3),date,JSON.stringify({title:'Equation check',score,maxScore,percentage:99,source:'Tutor assessed',verified,reviewed:true,comparable:true,category:'school_test',questions:10,conditions:'Independent'})]);
  await t.test('Monthly Pro snapshot uses only the selected period, original marks and canonical +15 pp / 50% gap',async()=>{
   await as(db,id(1));const r=await report();assert.equal(r.recipientId,id(1));assert.equal(r.plan.id,plan);assert.equal(r.period.timeZone,'Africa/Johannesburg');assert.equal(r.observations.assessments.length,3);
   const result=r.goals.find(g=>g.id===goal).result;assert.equal(result.baseline,45);assert.equal(result.current,60);assert.equal(result.change,15);assert.equal(result.progress,50);assert.equal(result.sampleCount,2);assert.equal(r.observations.assessments.find(a=>a.score===30).percentage,60);assert.ok(r.generatedAt&&r.dataAsOf&&r.reportId);
  });
  await t.test('Pro cannot choose arbitrary periods; Premium can, without inventing missing improvement',async()=>{
   await assert.rejects(report('2026-11-02','2026-11-12','custom'));await assert.rejects(report('2026-11-02','2026-11-30'));
   await setPlan(db,id(1),'premium');await as(db,id(1));const r=await report('2026-11-10','2026-11-12','custom');assert.equal(r.goals[0].result.sampleCount,1);assert.equal(r.goals[0].result.change,null);assert.equal(r.goals[0].result.progress,null);assert.equal(r.observations.assessments.length,1);
   await assert.rejects(report('2026-11-12','2026-11-01','custom'));await assert.rejects(report('2020-01-01','2026-11-01','custom'));
  });
  await t.test('Existing all-time consumers still use the same canonical calculation',async()=>{
   await db.exec('reset role');const result=await value('select private.canonical_learning_progress(g,v.config) value from private.learning_goals g join private.learning_goal_versions v on v.goal_id=g.id and v.version=g.active_revision where g.id=$1',[goal]);assert.equal(result.baseline,5);assert.equal(result.current,100);assert.equal(result.change,95);assert.equal(result.sampleCount,4);
   await as(db,id(1));
  });
  await t.test('Free, wrong owner, anonymous, revoked sharing and missing learning authorisation are denied',async()=>{
   await setPlan(db,id(1),'free');await as(db,id(1));await assert.rejects(report());await setPlan(db,id(2),'premium');await as(db,id(2));await assert.rejects(report());await as(db,null,'anon');await assert.rejects(report());
   await setPlan(db,id(3),'pro');await as(db,id(3));assert.equal((await report()).requestedBy.role,'tutor');await assert.rejects(report('2026-11-02','2026-11-12','custom'));
   await db.exec('reset role');await db.query("update private.learning_access set status='revoked' where plan_id=$1",[plan]);await as(db,id(3));await assert.rejects(report());
   await setPlan(db,id(1),'premium');await db.query('update private.learning_clearances set revoked_at=now() where student_id=$1',[id(1)]);await as(db,id(1));await assert.rejects(report());
  });
  await t.test('A feature-only trial permits reports, then exact expiry blocks fresh delivery',async()=>{
   await setPlan(db,id(1),'free');await db.query('update private.learning_clearances set revoked_at=null where student_id=$1',[id(1)]);
   await db.query("insert into private.membership_feature_trials(owner,plan_id,starts_at,expires_at) select $1,id,now()-interval '1 day',now()+interval '29 days' from private.billing_plans where audience='student' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)",[id(1)]);
   await as(db,id(1));assert.equal((await report('2026-11-01','2026-11-10','custom')).goals[0].result.current,60);
   await db.exec('reset role');await db.query("update private.membership_feature_trials set starts_at=now()-interval '31 days',expires_at=now()-interval '1 day' where owner=$1",[id(1)]);await as(db,id(1));await assert.rejects(value('select public.check_learning_report_access($1,$2,$3,$4) value',[plan,'2026-11-01','2026-11-10','custom']));
  });
  await t.test('Self-recorded observations stay labelled and never become tutor-verified achievement',async()=>{
   await setPlan(db,id(1),'premium');const self=crypto.randomUUID();
   await db.query("insert into private.learning_goals(id,plan_id,status) values($1,$2,'proposed')",[self,plan]);
   await db.query("insert into private.learning_goal_versions(goal_id,version,proposer,reviewer,state,config,reviewed_at) values($1,1,$2,$2,'accepted',$3,now())",[self,id(1),JSON.stringify({type:'score',source:'self_recorded',title:'Personal practice check',criteria:'Comparable independent work recorded by the learner.',target:75,assessmentType:'school_test',requiredChecks:1,minGapDays:7,minQuestions:5,dueDate:'2027-01-01'})]);await db.query("update private.learning_goals set active_revision=1,status='active' where id=$1",[self]);
   for(const [day,score]of [['2026-11-01',40],['2026-11-10',80]])await db.query("insert into private.learning_entries(plan_id,goal_id,kind,author_id,recorded_on,data) values($1,$2,'assessment',$3,$4,$5)",[plan,self,id(1),day,JSON.stringify({title:'Personal check',score,maxScore:100,source:'Self-recorded',conditions:'Independent',comparable:true,category:'school_test',questions:10})]);
   await as(db,id(1));const result=(await report()).goals.find(g=>g.id===self).result;assert.equal(result.source,'self_recorded');assert.equal(result.change,40);assert.equal(result.academicAchievement,false);assert.equal(result.eligible,false);
  });
 }finally{await db.close()}
});
