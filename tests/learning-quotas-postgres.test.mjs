import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {buildLearningDatabase,id,as,seedLearner,setPlan} from './helpers/learningDatabase.mjs';
const migration='20261202124248_atomic_learning_quotas.sql';
test('Learner-wide quotas guard real learning actions and preserve downgraded records',async t=>{
 const db=new PGlite();
 const value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 const action=async(name,plan,version,data,request=crypto.randomUUID())=>value('select public.apply_learning_action($1,$2,$3,$4,$5::jsonb) value',[name,plan,version,request,JSON.stringify(data)]);
 try{
  await buildLearningDatabase(db,[migration]);await seedLearner(db);await as(db,id(1));
  let first; const goals=[];
  const detail=async()=> (await value('select public.my_learning_progress($1) value',[first])).plan;
  const propose=async(title,planId=first)=>{
   await as(db,id(3));const plan=(await value('select public.my_learning_progress($1) value',[planId])).plan;
   await action('saveGoal',planId,plan.version,{title,type:'habit',criteria:'Complete the agreed independent practice activities.',target:4,dueDate:'2027-01-01'});
   await as(db,id(1));const pending=(await value('select public.my_learning_progress($1) value',[planId])).plan.goals.find(goal=>goal.title===title);
   return pending;
  };
  await t.test('Free allows one subject plan; failed and replayed requests reserve no extra slot',async()=>{
   const request=crypto.randomUUID(),data={bookingId:id(10),title:'Mathematics',context:'Grade 12',reviewDate:'2027-01-01',skills:['Algebra']};
   first=(await action('startPlan',null,null,data,request)).planId;
   assert.equal((await action('startPlan',null,null,data,request)).planId,first);
   await assert.rejects(action('startPlan',null,null,{...data,bookingId:id(11),title:'Physical Sciences'}),e=>JSON.parse(e.detail).code==='FEATURE_LIMIT_REACHED');
   const snapshot=await value('select public.my_feature_entitlements() value');
   assert.equal(snapshot.usage.activePlans,1);assert.equal(snapshot.quotaEnforcementReady,true);
  });
  await t.test('Three active goals count learner-wide, while the tutor package cannot supply a fourth slot',async()=>{
   await setPlan(db,id(3),'premium');
   for(let n=0;n<3;n++){
    const goal=await propose('Practice '+n);const plan=await detail();
    await action('approveGoal',first,plan.version,{id:goal.id,version:goal.pendingRevision.version,decision:'accept'});goals.push(goal.id);
   }
   const fourth=await propose('Fourth practice');const plan=await detail();
   await assert.rejects(action('approveGoal',first,plan.version,{id:fourth.id,version:fourth.pendingRevision.version,decision:'accept'}),e=>JSON.parse(e.detail).limit===3);
   assert.equal((await detail()).goals.find(row=>row.id===fourth.id).status,'proposed');
   assert.equal((await value('select public.my_feature_entitlements() value')).usage.activeGoals,3);
  });
  await t.test('Pausing keeps the slot; archiving releases it and restore reacquires capacity',async()=>{
   await as(db,id(3));await action('goalStatus',first,(await detail()).version,{id:goals[0],status:'paused'});
   await as(db,id(1));assert.equal((await value('select public.my_feature_entitlements() value')).usage.activeGoals,3);
   await as(db,id(3));await action('goalStatus',first,(await detail()).version,{id:goals[0],status:'archived'});
   await as(db,id(1));assert.equal((await value('select public.my_feature_entitlements() value')).usage.activeGoals,2);
   const fourth=(await detail()).goals.find(row=>row.title==='Fourth practice');
   await action('approveGoal',first,(await detail()).version,{id:fourth.id,version:fourth.pendingRevision.version,decision:'accept'});
   await as(db,id(3));await assert.rejects(action('goalStatus',first,(await detail()).version,{id:goals[0],status:'active'}),e=>JSON.parse(e.detail).code==='FEATURE_LIMIT_REACHED');
  });
  await t.test('A pending amendment keeps the agreed goal and does not require a second active slot',async()=>{
   await as(db,id(3));await action('saveGoal',first,(await detail()).version,{id:goals[1],title:'Updated practice wording',type:'habit',criteria:'Complete the agreed independent practice activities.',target:4,dueDate:'2027-01-01',reason:'Clarify the next practice steps.'});
   await as(db,id(1));const amended=(await detail()).goals.find(row=>row.id===goals[1]);
   assert.equal(amended.title,'Practice 1');assert.equal((await value('select public.my_feature_entitlements() value')).usage.activeGoals,3);
   await action('approveGoal',first,(await detail()).version,{id:amended.id,version:amended.pendingRevision.version,decision:'accept'});
   assert.equal((await value('select public.my_feature_entitlements() value')).usage.activeGoals,3);
  });
  await t.test('Learner can archive/read/restore a whole plan, but archived work cannot be edited',async()=>{
   await as(db,id(1));await action('planStatus',first,(await detail()).version,{status:'archived'});
   assert.equal((await detail()).readOnly,true);
   await assert.rejects(action('reflection',first,(await detail()).version,{text:'Trying to edit history.'}),/read-only/);
   await action('planStatus',first,(await detail()).version,{status:'active'});
   assert.equal((await detail()).readOnly,false);
  });
  await t.test('Pending queues are separately bounded and rejected proposals consume no extra slot',async()=>{
   for(let n=0;n<3;n++)await propose('Pending '+n);
   await assert.rejects(propose('Overflow proposal'),e=>JSON.parse(e.detail).limitKey==='pendingGoals');
   await as(db,id(1));const usage=(await value('select public.my_feature_entitlements() value')).usage;
   assert.equal(usage.pendingGoals,3);assert.equal(usage.activeGoals,3);
  });
  let second;
  await t.test('Downgrade honours saved owner choices, preserves evidence and archives excess once',async()=>{
   await setPlan(db,id(1),'pro');await as(db,id(1));
   second=(await action('startPlan',null,null,{bookingId:id(11),title:'Physical Sciences',context:'Grade 12',reviewDate:'2027-01-01',skills:['Mechanics']})).planId;
   for(let n=0;n<2;n++){
    const goal=await propose('Extra '+n);await action('approveGoal',first,(await detail()).version,{id:goal.id,version:goal.pendingRevision.version,decision:'accept'});
   }
   await db.exec('reset role');await db.query("insert into private.learning_entries(plan_id,kind,author_id,recorded_on,data) values($1,'note',$2,current_date,'{\"notes\":\"Keep this learning history.\"}')",[second,id(1)]);
   const entries=await value('select count(*) value from private.learning_entries');await as(db,id(1));
   const preview=await value('select public.my_learning_retention(null) value');
   await value('select public.save_my_learning_retention($1,$2::jsonb,$3::jsonb,$4) value',[preview.target.id,JSON.stringify([first]),JSON.stringify([goals[1]]),preview.version]);
   await assert.rejects(value('select public.save_my_learning_retention($1,$2::jsonb,$3::jsonb,$4) value',[preview.target.id,JSON.stringify([first]),'[]',preview.version]),/changed/);
   await setPlan(db,id(1),'free');await as(db,id(1));
   const snapshot=await value('select public.my_feature_entitlements() value');
   assert.equal(snapshot.usage.activePlans,1);assert.equal(snapshot.usage.activeGoals,3);
   assert.equal((await detail()).goals.find(row=>row.id===goals[1]).status,'active');
   assert.equal((await value('select public.my_learning_progress($1) value',[second])).plan.readOnly,true);
   await db.exec('reset role');assert.equal(await value('select count(*) value from private.learning_entries'),entries);
   const events=await value("select count(*) value from private.learning_events where kind='capacityArchive'");
   await as(db,id(1));await value('select public.my_feature_entitlements() value');
   await db.exec('reset role');assert.equal(await value("select count(*) value from private.learning_events where kind='capacityArchive'"),events);
   await as(db,id(1));
  });
  await t.test('An upgrade never silently restores history; restore checks all slots in one transaction',async()=>{
   const historic=(await value('select public.my_learning_progress($1) value',[second])).plan;
   await assert.rejects(action('planStatus',second,historic.version,{status:'active'}),e=>JSON.parse(e.detail).limitKey==='activePlans');
   await setPlan(db,id(1),'pro');await as(db,id(1));
   assert.equal((await value('select public.my_learning_progress($1) value',[second])).plan.readOnly,true);
   const request=crypto.randomUUID();await action('planStatus',second,historic.version,{status:'active'},request);
   await action('planStatus',second,historic.version,{status:'active'},request);
   assert.equal((await value('select public.my_feature_entitlements() value')).usage.activePlans,2);
  });
  await t.test('A bulk restore rolls back every goal when the set exceeds the last available slot',async()=>{
   await setPlan(db,id(1),'free');await as(db,id(1));await value('select public.my_feature_entitlements() value');
   const plan=await detail(),active=plan.goals.find(goal=>['active','paused'].includes(goal.status)&&!goal.achievedAt),archived=plan.goals.filter(goal=>goal.status==='archived'&&goal.type);
   await as(db,id(3));await action('goalStatus',first,(await detail()).version,{id:active.id,status:'archived'});
   const chosen=archived.slice(0,2).map(goal=>goal.id);assert.equal(chosen.length,2);
   await assert.rejects(action('restoreGoals',first,(await detail()).version,{goalIds:chosen}),e=>JSON.parse(e.detail).limitKey==='activeGoals');
   assert.ok((await detail()).goals.filter(goal=>chosen.includes(goal.id)).every(goal=>goal.status==='archived'));
   await action('restoreGoals',first,(await detail()).version,{goalIds:[chosen[0]]});
   await as(db,id(1));assert.equal((await value('select public.my_feature_entitlements() value')).usage.activeGoals,3);
  });
  await t.test('A completed practice habit frees a slot; undoing it cannot exceed capacity',async()=>{
   const goal=(await detail()).goals.find(row=>row.status==='active'&&!row.achievedAt);
   await db.exec('reset role');const records=[];
   for(let n=0;n<4;n++)records.push(await value("insert into private.learning_entries(plan_id,goal_id,kind,author_id,recorded_on,data) values($1,$2,'practice',$3,current_date,$4::jsonb) returning id value",[first,goal.id,id(3),JSON.stringify({completed:n<3,title:'Agreed practice'})]));
   await as(db,id(1));await action('toggleActivity',first,(await detail()).version,{id:records[3],completed:true});
   assert.equal((await value('select public.my_feature_entitlements() value')).usage.activeGoals,2);
   await as(db,id(3));const archived=(await detail()).goals.find(row=>row.status==='archived');
   await action('goalStatus',first,(await detail()).version,{id:archived.id,status:'active'});
   await as(db,id(1));await assert.rejects(action('toggleActivity',first,(await detail()).version,{id:records[3],completed:false}),e=>JSON.parse(e.detail).code==='FEATURE_LIMIT_REACHED');
   await db.exec('reset role');assert.equal(await value("select (data->>'completed')::boolean value from private.learning_entries where id=$1",[records[3]]),true);
  });
  await t.test('Tutor-created plan proposals use the learner queue, and the learner alone activates access',async()=>{
   await db.exec('reset role');await db.query("insert into public.bookings(id,student_id,tutor_id,subject_id,starts_at,status) values($1,$2,$3,1,now(),'confirmed'),($4,$2,$3,2,now(),'confirmed')",[id(21),id(2),id(3),id(22)]);
   await as(db,id(3));const data={bookingId:id(21),title:'Learner two Mathematics',context:'School',skills:['Algebra'],reviewDate:'2027-01-01'};
   const requested=(await action('startPlan',null,null,data)).planId;
   await assert.rejects(action('startPlan',null,null,{...data,bookingId:id(22),title:'Learner two Sciences'}),e=>JSON.parse(e.detail).limitKey==='pendingPlans');
   await as(db,id(2));let state=(await value('select public.my_learning_progress($1) value',[requested])).plan;
   assert.equal(state.status,'proposed');assert.equal((await value('select public.my_feature_entitlements() value')).usage.activePlans,0);
   await action('approveAccess',requested,state.version,{tutorId:id(3)});
   state=(await value('select public.my_learning_progress($1) value',[requested])).plan;assert.equal(state.status,'active');
   await as(db,id(1));const preview=await value('select public.my_learning_retention(null) value');
   await assert.rejects(value('select public.save_my_learning_retention($1,$2::jsonb,$3::jsonb,$4) value',[preview.target.id,JSON.stringify([requested]),'[]',preview.version]),/your active goals/);
  });
 }finally{await db.close()}
});
