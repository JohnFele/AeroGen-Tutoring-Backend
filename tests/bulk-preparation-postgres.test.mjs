import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import {buildTutorTemplateDatabase,reusableGoal} from './helpers/tutorTemplateDatabase.mjs';
import {id,as,setPlan} from './helpers/learningDatabase.mjs';
test('Premium bulk proposals preserve learner approval, quotas, privacy and independent retry outcomes',async t=>{
 const db=new PGlite(),value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const act=(action,p,version,data)=>value('select public.apply_learning_action($1,$2,$3,$4,$5) value',[action,p,version,crypto.randomUUID(),JSON.stringify(data)]);
 const detail=p=>value('select public.my_learning_progress($1) value',[p]);
 let template,plans=[],items;
 const preview=(targets=plans)=>value('select public.preview_my_bulk_templates($1,$2) value',[template.id,JSON.stringify(targets)]);
 const apply=(rows=items)=>value('select public.apply_my_bulk_templates($1,$2,$3) value',[template.id,template.version,JSON.stringify(rows)]);
 try{
  await buildTutorTemplateDatabase(db);
  await db.exec(await readFile(new URL('../supabase/migrations/20261205084116_premium_bulk_learning_preparation.sql',import.meta.url),'utf8'));
  await setPlan(db,id(2),'premium');await db.query("insert into public.bookings(id,student_id,tutor_id,subject_id,starts_at,status) values($1,$2,$3,1,now(),'confirmed')",[id(97),id(2),id(3)]);
  for(const [student,booking]of [[id(1),id(10)],[id(2),id(97)]]){await as(db,student);plans.push((await act('startPlan',null,null,{bookingId:booking,title:'Algebra learning',context:'Grade 12 CAPS',skills:['Equations'],reviewDate:'2027-02-01'})).planId);}
  await setPlan(db,id(3),'premium');await as(db,id(3));template=(await value('select public.change_my_tutor_template($1,null,null,$2,$3) value',['create',crypto.randomUUID(),JSON.stringify(reusableGoal)])).item;
  await t.test('Preview names only authorised learners and shows their own criteria and limits',async()=>{
   const result=await preview([...plans,id(99)]);assert.equal(result.items.filter(row=>row.status==='ready').length,2);assert.equal(result.items[0].preview.target.capacity.limits.activeGoals,3);assert.equal(result.items[1].preview.target.capacity.limits.activeGoals,60);assert.equal(result.items[2].preview,undefined);assert.equal(result.items[2].status,'failed');
   items=result.items.filter(row=>row.status==='ready').map(row=>({planId:row.planId,planVersion:row.preview.target.version,requestId:crypto.randomUUID(),data:{goal:row.preview.suggestedGoal,lessonOutline:{},adaptationNote:'Use the learner’s current curriculum scope and independent checks.',contextReviewed:true}}));
   await assert.rejects(preview([plans[0],plans[0]]));await assert.rejects(preview([]));await assert.rejects(preview(Array.from({length:21},()=>crypto.randomUUID())));
  });
  await t.test('One learner filling capacity does not undo another learner’s proposal',async()=>{
   let p=(await detail(plans[0])).plan;for(let n=0;n<3;n++){await act('saveGoal',p.id,p.version,{...items[0].data.goal,title:'Existing proposal '+n});p=(await detail(p.id)).plan;}
   items[0].planVersion=p.version;const result=await apply();assert.equal(result.items[0].status,'failed');assert.match(result.items[0].message,/slots|capacity/i);assert.equal(result.items[0].receipt,undefined);assert.equal(result.items[1].status,'proposed');assert.equal(result.items[1].receipt.plan.goals[0].status,'proposed');assert.equal(result.items[1].receipt.plan.assessments.length,0);
   const replay=await apply();assert.equal(replay.items[1].status,'already_sent');assert.equal(replay.items[1].receipt.goalId,result.items[1].receipt.goalId);assert.equal((await detail(plans[1])).plan.goals.length,1);
  });
  await t.test('Failures can be reviewed and retried with the same key without resending successful proposals',async()=>{
   await setPlan(db,id(1),'pro');await as(db,id(3));const result=await preview([plans[0]]);items[0].planVersion=result.items[0].preview.target.version;items[0].data.goal.title='Adapted after reviewing available capacity';
   const retried=await apply([items[0]]);assert.equal(retried.items[0].status,'proposed');assert.equal((await detail(plans[0])).plan.goals.length,4);assert.equal((await detail(plans[1])).plan.goals.length,1);
   const invalid=await apply([{...items[0],data:{...items[0].data,goal:{...items[0].data.goal,status:'achieved'}}}]);assert.equal(invalid.items[0].status,'failed');
   await as(db,id(2));let p=(await detail(plans[1])).plan;await act('approveGoal',p.id,p.version,{id:p.goals[0].id,version:1,decision:'accept'});p=(await detail(p.id)).plan;assert.equal(p.goals[0].status,'active');
   await act('revokeAccess',p.id,p.version,{tutorId:id(3)});await as(db,id(3));const revoked=await apply([items[1]]);assert.equal(revoked.items[0].status,'failed');assert.equal(revoked.items[0].code,'ACCESS_REVOKED');assert.equal(revoked.items[0].receipt,undefined);
  });
  await t.test('Multiple subject plans share one learner proposal allowance within the same batch',async()=>{
   await as(db,id(1));const other=(await act('startPlan',null,null,{bookingId:id(11),title:'Physical Sciences learning',context:'Grade 12 CAPS',skills:['Equations'],reviewDate:'2027-02-01'})).planId;
   await as(db,id(3));let p=(await detail(plans[0])).plan;
   for(let n=0;n<15;n++){await act('saveGoal',p.id,p.version,{...items[0].data.goal,title:'Existing subject proposal '+n});p=(await detail(p.id)).plan;}
   const contexts=(await preview([plans[0],other])).items;const rows=contexts.map(row=>({planId:row.planId,planVersion:row.preview.target.version,requestId:crypto.randomUUID(),data:{...items[0].data,goal:row.preview.suggestedGoal}}));
   const result=await apply(rows);assert.equal(result.items[0].status,'proposed');assert.equal(result.items[1].status,'failed');assert.match(result.items[1].message,/slots|capacity/i);
   await db.exec('reset role');assert.equal((await db.query("select count(*)::int n from private.learning_goal_versions v join private.learning_goals g on g.id=v.goal_id join private.learning_plans p on p.id=g.plan_id where p.student_id=$1 and v.state='proposed'",[id(1)])).rows[0].n,20);await as(db,id(3));
  });
  await t.test('Pro/Free and expired Premium trial cannot call bulk endpoints; unreviewed forms create nothing',async()=>{
   for(const tier of ['pro','free']){await setPlan(db,id(3),tier);await as(db,id(3));await assert.rejects(preview());await assert.rejects(apply());}
   await db.exec('reset role');await db.query("insert into private.membership_feature_trials(owner,plan_id,starts_at,expires_at) select $1,id,now()-interval '31 days',now()-interval '1 day' from private.billing_plans where audience='tutor' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)",[id(3)]);await as(db,id(3));await assert.rejects(preview());
   await db.exec('reset role');await db.query("update private.membership_feature_trials set starts_at=now()-interval '1 day',expires_at=now()+interval '29 days' where owner=$1",[id(3)]);await as(db,id(3));assert.equal((await preview([plans[0]])).items[0].status,'ready');
   await db.exec('reset role');await db.query("update private.membership_feature_trials set starts_at=now()-interval '31 days',expires_at=now()-interval '1 day' where owner=$1",[id(3)]);await as(db,id(3));await assert.rejects(apply());
   await setPlan(db,id(3),'premium');await as(db,id(3));const result=await apply([{...items[0],requestId:crypto.randomUUID(),data:{...items[0].data,contextReviewed:false}}]);assert.equal(result.items[0].status,'failed');
   await db.exec('reset role');assert.equal((await db.query('select count(*)::int n from private.learning_entries')).rows[0].n,0);assert.equal((await db.query('select count(*)::int n from public.bookings')).rows[0].n,3);
  });
 }finally{await db.close()}
});
