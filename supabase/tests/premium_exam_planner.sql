-- Hosted rollback smoke. No real identities or messages survive this transaction.
begin;
do $test$
declare actor uuid:=gen_random_uuid();other uuid:=gen_random_uuid();subject bigint;plan uuid;goal uuid;receipt jsonb;preview jsonb;payload jsonb;exam jsonb;
 request uuid:=gen_random_uuid();today date:=(clock_timestamp() at time zone 'Africa/Johannesburg')::date;before_learning jsonb;worker jsonb;
begin
 select s.id into subject from public.subjects s join public.teaching_subject_options_by_level v on v.subject_id=s.id
  where s.name='Mathematics' and v.curriculum_code='caps-dbe' and v.level_code='fet' limit 1;
 if subject is null then raise exception 'Curriculum subject missing';end if;
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values(actor,'exam-check-'||actor||'@example.invalid',now(),'{"first_name":"Exam","last_name":"Fixture"}'),(other,'exam-check-'||other||'@example.invalid',now(),'{"first_name":"Other","last_name":"Fixture"}');
 update public.profiles set first_name='Exam',last_name='Fixture',phone='+27829999999',location='Johannesburg, Gauteng',is_verified=true,
  curriculum_codes='{caps-dbe}',study_level_code='fet',study_grade=12,study_subject_ids=array[subject],profile_setup_pending=false where id in(actor,other);
 insert into private.learner_age_profiles(student_id,birth_date) values(actor,'2000-01-01'),(other,'2000-01-01');
 perform set_config('request.jwt.claim.sub',actor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);
 perform public.apply_learning_action('enable',null,null,gen_random_uuid(),'{}');
 insert into private.memberships(owner,plan_id,period_start,period_end) select actor,id,now(),now()+interval '30 days' from private.billing_plans where audience='student' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton);
 receipt:=public.apply_learning_action('startPersonalPlan',null,null,gen_random_uuid(),jsonb_build_object('subjectId',subject,'curriculumCode','caps-dbe','academicYear',2026,'title','Exam fixture Mathematics','skills',jsonb_build_array('Algebra'),'reviewDate',today+14));plan:=(receipt->>'planId')::uuid;
 receipt:=public.apply_learning_action('saveGoal',plan,(receipt#>>'{plan,version}')::integer,gen_random_uuid(),jsonb_build_object('type','score','title','Improve algebra','criteria','Comparable independent results.','target',75,'assessmentType','school_test','requiredChecks',1,'minGapDays',1,'minQuestions',0,'dueDate',today+14));goal:=(receipt#>>'{plan,goals,0,id}')::uuid;
 payload:=jsonb_build_object('planId',plan,'title','School assessment preparation','kind','exam','examDate',today+10,'examTime','10:00','studyStart',today,'dailyMinutes',60,'reminders',false,'reminderDays',1,
  'topics',jsonb_build_array(jsonb_build_object('goalId',goal,'title','Factorisation','nextAction','Complete five independent exercises.','minutes',30)));
 preview:=public.preview_my_exam_schedule(null,payload,true);if preview->>'timeZone'<>'Africa/Johannesburg' then raise exception 'Timezone missing';end if;
 payload:=(preview->'payload')||'{"reviewedSchedule":true}';before_learning:=public.my_learning_progress(plan);
 receipt:=public.change_my_exam_planner('create',null,null,request,payload);exam:=receipt->'exam';
 if before_learning is distinct from public.my_learning_progress(plan) then raise exception 'Preparation changed academic data';end if;
 if public.change_my_exam_planner('create',null,null,request,payload)#>>'{exam,id}'<>exam->>'id' or (select count(*) from private.study_checklist_items where owner=actor)<>1 then raise exception 'Retry created duplicates';end if;
 if (public.my_exam_planner('all',1,null)->>'total')::integer<>1 then raise exception 'Saved plan not readable';end if;
 update private.memberships set plan_id=(select id from private.billing_plans where audience='student' and tier='pro' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)) where owner=actor;
 if (public.my_exam_planner('all',1,null)#>>'{access,allowed}')::boolean then raise exception 'Pro kept Premium write access';end if;
 begin perform public.change_my_exam_planner('archive',(exam->>'id')::uuid,(exam->>'version')::integer,gen_random_uuid(),'{}');raise exception 'Pro write accepted';exception when insufficient_privilege then null;end;
 update private.memberships set plan_id=(select id from private.billing_plans where audience='student' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)) where owner=actor;
 update private.exam_plans set reminders=true,exam_date=((clock_timestamp()+interval '30 minutes') at time zone 'Africa/Johannesburg')::date,exam_time=((clock_timestamp()+interval '30 minutes') at time zone 'Africa/Johannesburg')::time,reminder_days=0 where id=(exam->>'id')::uuid;
 insert into public.user_notification_preferences(user_id,push_booking_updates) values(actor,true) on conflict(user_id) do update set push_booking_updates=true;
 perform set_config('request.jwt.claim.sub','',true);worker:=private.process_exam_reminders(100);
 if not exists(select 1 from private.exam_reminder_days where owner=actor) then raise exception 'Authorised reminder not delivered';end if;
 perform private.process_exam_reminders(100);
 if (select count(*) from public.notifications where user_id=actor and data->>'event'='exam_reminder')<>1 then raise exception 'Reminder duplicated';end if;
 perform set_config('request.jwt.claim.sub',other::text,true);perform public.apply_learning_action('enable',null,null,gen_random_uuid(),'{}');
 if (public.my_exam_planner('all',1,null)->>'total')::integer<>0 then raise exception 'Private plan exposed to another owner';end if;
 if has_table_privilege('authenticated','private.exam_plans','select') or has_function_privilege('anon','public.my_exam_planner(text,integer,uuid)','execute')
  or has_function_privilege('authenticated','public.process_exam_reminders(integer)','execute') then raise exception 'Unsafe exam privileges';end if;
end;
$test$;
rollback;
