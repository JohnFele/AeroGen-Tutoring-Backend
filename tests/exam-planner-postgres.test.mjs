import test from 'node:test';
import assert from 'node:assert/strict';
import {PGlite} from '@electric-sql/pglite';
import {readFile} from 'node:fs/promises';
import {buildLearningDatabase,seedLearner,setPlan,id,as} from './helpers/learningDatabase.mjs';
test('Premium exam planning validates schedules and gates both saved work and reminders',async t=>{
 const db=new PGlite(),value=async(sql,args=[])=>(await db.query(sql,args)).rows[0].value;
 let plan,goal,exam,payload;
 const preview=(data=payload,suggest=true,key=null)=>value('select public.preview_my_exam_schedule($1,$2,$3) value',[key,JSON.stringify(data),suggest]);
 const change=(action='create',data=payload,request=crypto.randomUUID(),saved=exam)=>value('select public.change_my_exam_planner($1,$2,$3,$4,$5) value',[action,action==='create'?null:saved.id,action==='create'?null:saved.version,request,JSON.stringify(data)]);
 const read=(status='active',page=1,key=null)=>value('select public.my_exam_planner($1,$2,$3) value',[status,page,key]);
 try{
  await buildLearningDatabase(db,['20261202124248_atomic_learning_quotas.sql','20261202124313_premium_feature_trial.sql','20261204104923_guardian_authorisation.sql','20261204111933_guardian_rpc_boundaries.sql','20261204113121_guardian_transition_locks.sql','20261204113545_guardian_renewal_sharing.sql']);await seedLearner(db);
  await db.exec(await readFile(new URL('./fixtures/personal-learning-base.sql',import.meta.url),'utf8'));
  await db.exec('create table public.user_notification_preferences(user_id uuid primary key,push_booking_updates boolean not null default true)');
  for(const file of ['20261204143634_personal_learning_plans.sql','20261204154227_personal_plan_tutor_linking.sql','20261204195831_canonical_learning_progress.sql','20261205064827_personal_study_checklist.sql','20261205071247_premium_exam_planner.sql','20261205073725_atomic_exam_reminder_claims.sql'])await db.exec(await readFile(new URL('../supabase/migrations/'+file,import.meta.url),'utf8'));
  await db.query("update public.profiles set curriculum_codes='{caps-dbe}',study_level_code='fet',study_grade=12,study_subject_ids='{1,2,3}' where id=$1",[id(2)]);await setPlan(db,id(2),'premium');await as(db,id(2));
  const p=await value("select public.apply_learning_action('startPersonalPlan',null,null,$1,$2) value",[crypto.randomUUID(),JSON.stringify({subjectId:1,curriculumCode:'caps-dbe',academicYear:2026,title:'School Maths',skills:['Algebra'],reviewDate:'2027-01-01'})]);plan=p.planId;
  const g=await value("select public.apply_learning_action('saveGoal',$1,$2,$3,$4) value",[plan,p.plan.version,crypto.randomUUID(),JSON.stringify({type:'score',title:'Improve algebra',criteria:'Comparable independent results.',target:75,assessmentType:'school_test',requiredChecks:1,minGapDays:1,minQuestions:0,dueDate:'2027-01-01'})]);goal=g.plan.goals[0].id;
  const dates=(await db.query("select (clock_timestamp() at time zone 'Africa/Johannesburg')::date::text today,((clock_timestamp() at time zone 'Africa/Johannesburg')::date+10)::text exam")).rows[0];
  payload={planId:plan,title:'Mathematics review',kind:'exam',examDate:dates.exam,examTime:'10:00',studyStart:dates.today,dailyMinutes:60,reminders:false,reminderDays:1,topics:[{goalId:goal,title:'Factorisation',nextAction:'Complete five algebra exercises independently.',minutes:30}]};
  await t.test('Suggestions are editable, date-only and based on existing tasks/confirmed lessons',async()=>{
   await db.exec('reset role');await db.query("insert into public.bookings(id,student_id,tutor_id,subject_id,starts_at,duration_minutes,status) values($1,$2,$3,1,($4::date+time '12:00') at time zone 'Africa/Johannesburg',60,'confirmed')",[id(90),id(2),id(3),dates.today]);await as(db,id(2));
   await value("select public.change_my_study_checklist('create',null,null,$1,$2) value",[crypto.randomUUID(),JSON.stringify({planId:plan,goalId:goal,title:'Existing daily practice',nextAction:'Review existing independent practice tasks.',dueDate:dates.today})]);
   const result=await preview();assert.equal(result.timeZone,'Africa/Johannesburg');assert.notEqual(result.payload.topics[0].dueDate,dates.today);assert.equal((await read()).total,0);
   const conflict=await preview({...payload,topics:[{...payload.topics[0],dueDate:dates.today}]},false);assert.ok(conflict.warnings.length);assert.equal(conflict.days[0].minutes,120);
   await assert.rejects(change('create',{...conflict.payload,reviewedSchedule:true}),/workload/i);
   payload={...result.payload,reviewedSchedule:true};
  });
  await t.test('Reviewed save/retry creates linked checklist practice only',async()=>{
   const before=(await value('select public.my_learning_progress($1) value',[plan])).plan,request=crypto.randomUUID();const result=await change('create',payload,request);exam=result.exam;
   assert.equal((await change('create',payload,request)).exam.id,exam.id);assert.equal(exam.topics.length,1);assert.ok(exam.topics[0].taskId);assert.equal((await read()).total,1);assert.deepEqual((await value('select public.my_learning_progress($1) value',[plan])).plan,before);
   await assert.rejects(value('select public.change_my_study_checklist($1,$2,$3,$4,$5) value',['edit',exam.topics[0].taskId,1,crypto.randomUUID(),JSON.stringify({planId:plan,goalId:goal,title:'Other',nextAction:'Another set of exercises.',dueDate:dates.exam})]),/exam planner/i);
  });
  await t.test('Bad dates, wrong owners, unknown fields and unreviewed direct requests fail',async()=>{
   for(const bad of [{...payload,examDate:'2027-02-30'},{...payload,examDate:'2000-01-01'},{...payload,examTime:'25:00'},{...payload,topics:[{...payload.topics[0],dueDate:'2030-01-01'}]},{...payload,owner:id(1)}])await assert.rejects(preview(bad,false));
   await assert.rejects(change('create',{...payload,reviewedSchedule:false}));await as(db,id(1));assert.equal((await read()).total,0);await assert.rejects(read('all',1,exam.id));await assert.rejects(preview(payload));await setPlan(db,id(3),'premium');await as(db,id(3));await assert.rejects(read());await as(db,id(2));
  });
  await t.test('Edits reconcile tasks, preserve completed practice, and archive/restore are versioned',async()=>{
   const edits={...payload,title:'Updated exam review',topics:exam.topics.map(task=>({taskId:task.taskId,goalId:task.goalId,title:task.title,nextAction:'Practise six equations and review the mistakes.',minutes:task.minutes,dueDate:task.dueDate}))};
   const stale={...exam};exam=(await change('edit',edits)).exam;assert.equal(exam.title,edits.title);assert.equal(exam.topics[0].nextAction,edits.topics[0].nextAction);await assert.rejects(change('edit',edits,crypto.randomUUID(),stale),/changed/);
   const current=exam.topics[0];await value('select public.change_my_study_checklist($1,$2,$3,$4,$5) value',['complete',current.taskId,current.version,crypto.randomUUID(),'{}']);
   await assert.rejects(change('edit',{...edits,topics:[{...edits.topics[0],title:'Changed completed work'}]}),/completed or archived/);
   exam=(await change('archive',{})).exam;assert.equal(exam.status,'archived');assert.equal(exam.topics[0].status,'completed');exam=(await change('restore',{})).exam;assert.equal(exam.status,'active');
  });
  await t.test('Pro/Free cannot write or preview; expired trial retains readable plans',async()=>{
   for(const tier of ['pro','free']){await setPlan(db,id(2),tier);await as(db,id(2));assert.equal((await read()).items.length,1);assert.equal((await read()).access.allowed,false);await assert.rejects(preview(payload));for(const action of ['edit','archive','restore'])await assert.rejects(change(action,{}));}
   await db.exec('reset role');await db.query("insert into private.membership_feature_trials(owner,plan_id,starts_at,expires_at) select $1,id,now()-interval '1 day',now()+interval '29 days' from private.billing_plans where audience='student' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)",[id(2)]);await as(db,id(2));assert.equal((await read()).access.allowed,true);
   await db.exec('reset role');await db.query("update private.membership_feature_trials set starts_at=now()-interval '31 days',expires_at=now()-interval '1 day' where owner=$1",[id(2)]);await as(db,id(2));assert.equal((await read()).items.length,1);await assert.rejects(change('archive',{}));await setPlan(db,id(2),'premium');await as(db,id(2));
  });
  await t.test('Worker checks permissions/preferences at delivery, deduplicates days and ignores stale/past schedules',async()=>{
   await db.exec('reset role');await db.query("select set_config('request.jwt.claim.sub','',false)");
   assert.equal((await value('select private.process_exam_reminders(100) value')).notifications,0);
   await db.query("update private.exam_plans set reminders=true,exam_date=((clock_timestamp()+interval '30 minutes') at time zone 'Africa/Johannesburg')::date,exam_time=((clock_timestamp()+interval '30 minutes') at time zone 'Africa/Johannesburg')::time,reminder_days=0 where id=$1",[exam.id]);
   await db.query("update private.study_checklist_items set status='open',completed_at=null where exam_id=$1",[exam.id]);
   await db.query('insert into public.user_notification_preferences values($1,false)',[id(2)]);assert.equal((await value('select private.process_exam_reminders(100) value')).notifications,0);
   await db.query('update public.user_notification_preferences set push_booking_updates=true where user_id=$1',[id(2)]);
   await setPlan(db,id(2),'free');assert.equal((await value('select private.process_exam_reminders(100) value')).notifications,0);await setPlan(db,id(2),'premium');
   await db.query('update private.learning_clearances set revoked_at=now() where student_id=$1',[id(2)]);assert.equal((await value('select private.process_exam_reminders(100) value')).notifications,0);await db.query('update private.learning_clearances set revoked_at=null where student_id=$1',[id(2)]);
   const delivered=await value('select private.process_exam_reminders(100) value');assert.equal(delivered.notifications,1);assert.equal((await value('select private.process_exam_reminders(100) value')).notifications,0);
   const notice=(await db.query("select * from public.notifications where data->>'event'='exam_reminder'")).rows;assert.equal(notice.length,1);assert.equal(notice[0].user_id,id(2));assert.equal(notice[0].data.learningView,'exams');
   await db.query('delete from private.exam_reminder_days');await db.query("update private.exam_plans set exam_date=(clock_timestamp() at time zone 'Africa/Johannesburg')::date+7,exam_time=null,reminder_days=7 where id=$1",[exam.id]);
   // Any existing history must never authorise browser execution of the privileged worker.
   await as(db,id(2));await assert.rejects(value('select public.process_exam_reminders(100) value'));await as(db,null,'anon');await assert.rejects(read());await db.exec('reset role');
   assert.equal((await db.query("select has_table_privilege('authenticated','private.exam_plans','select') ok")).rows[0].ok,false);
   await db.query("update private.exam_plans set exam_date=(clock_timestamp() at time zone 'Africa/Johannesburg')::date-1,study_start=(clock_timestamp() at time zone 'Africa/Johannesburg')::date-2 where id=$1",[exam.id]);assert.equal((await value('select private.process_exam_reminders(100) value')).notifications,0);
   await as(db,null,'service_role');assert.equal((await value('select public.process_exam_reminders(100) value')).notifications,0);
  });
  await t.test('Tertiary module context stays distinct from school records and bounded pages work',async()=>{
   await db.exec('reset role');await db.query("update public.profiles set curriculum_codes='{higher-private}',study_level_code='undergraduate',study_grade=null,study_institution='Private College',study_programme='Engineering' where id=$1",[id(2)]);await as(db,id(2));
   const p=await value("select public.apply_learning_action('startPersonalPlan',null,null,$1,$2) value",[crypto.randomUUID(),JSON.stringify({kind:'module',moduleCode:'ENG101',moduleTitle:'Engineering Mathematics',studyYear:'First year',curriculumCode:'higher-private',academicYear:2026,title:'ENG101 review',skills:['Calculus'],reviewDate:'2027-01-01'})]);
   const g=await value("select public.apply_learning_action('saveGoal',$1,$2,$3,$4) value",[p.planId,p.plan.version,crypto.randomUUID(),JSON.stringify({type:'habit',title:'Review calculus',criteria:'Complete genuine independent practice.',target:3,dueDate:'2027-01-01'})]);
   const schedule=await preview({...payload,planId:p.planId,title:'Module review',kind:'review',topics:[{...payload.topics[0],taskId:null,goalId:g.plan.goals[0].id,dueDate:dates.today}]});const created=(await change('create',{...schedule.payload,reviewedSchedule:true})).exam;
   assert.equal(created.education.moduleCode,'ENG101');assert.equal(created.education.institution,'Private College');assert.equal((await read('all')).total,2);await assert.rejects(read('active',0));await assert.rejects(read('active',10001));
  });
  await t.test('Event pages stay bounded and maintenance pauses the privileged worker',async()=>{
   await db.exec('reset role');await db.query("insert into private.exam_plans(owner,plan_id,title,kind,exam_date,study_start,daily_minutes) select $1,$2,'Upcoming exam '||n,'review',$3::date,$4::date,60 from generate_series(1,14)n",[id(2),plan,dates.exam,dates.today]);await as(db,id(2));
   const first=await read('all'),second=await read('all',2);assert.equal(first.items.length,10);assert.equal(second.items.length,6);assert.equal(new Set([...first.items,...second.items].map(item=>item.id)).size,16);
   await db.exec("reset role;create or replace function private.assert_platform_available() returns void language plpgsql as $$begin raise exception 'Maintenance' using errcode='PT503';end$$;");assert.equal((await value('select private.process_exam_reminders(100) value')).paused,true);await assert.rejects(value('select private.process_exam_reminders(1000) value'));
  });
  await t.test('Calendar dates and early reminders keep explicit Johannesburg wall-clock semantics',async()=>{
   await db.exec('reset role');
   const early=await value("select to_char(private.exam_reminder_at(jsonb_populate_record(null::private.exam_plans,'{\"exam_date\":\"2027-01-01\",\"exam_time\":\"07:00\",\"reminder_days\":0}')) at time zone 'Africa/Johannesburg','YYYY-MM-DD HH24:MI') value");assert.equal(early,'2027-01-01 06:00');
   const day=await value("select to_char(private.exam_deadline(jsonb_populate_record(null::private.exam_plans,'{\"exam_date\":\"2027-01-01\"}')) at time zone 'Africa/Johannesburg','YYYY-MM-DD HH24:MI:SS') value");assert.equal(day,'2027-01-01 23:59:59');
  });
 }finally{await db.close()}
});
