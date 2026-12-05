-- Hosted smoke uses disposable identities and rolls back every row; sends no email.
begin;
do $test$
declare actor uuid:=gen_random_uuid();other uuid:=gen_random_uuid();subject bigint;plan uuid;goal uuid;receipt jsonb;recorded jsonb;task jsonb;
 request uuid:=gen_random_uuid();payload jsonb;before_learning jsonb;after_learning jsonb;
begin
 select s.id into subject from public.subjects s join public.teaching_subject_options_by_level v on v.subject_id=s.id
  where s.name='Mathematics' and v.curriculum_code='caps-dbe' and v.level_code='fet' limit 1;
 if subject is null then raise exception 'Curriculum subject missing';end if;
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values(actor,'checklist-check-'||actor||'@example.invalid',now(),'{"first_name":"Study","last_name":"Fixture"}'),(other,'checklist-check-'||other||'@example.invalid',now(),'{"first_name":"Other","last_name":"Fixture"}');
 update public.profiles set first_name='Study',last_name='Fixture',phone='+27829999999',location='Johannesburg, Gauteng',is_verified=true,
  curriculum_codes='{caps-dbe}',study_level_code='fet',study_grade=12,study_subject_ids=array[subject],profile_setup_pending=false where id in(actor,other);
 insert into private.learner_age_profiles(student_id,birth_date) values(actor,'2000-01-01'),(other,'2000-01-01');
 perform set_config('request.jwt.claim.sub',actor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);
 perform public.apply_learning_action('enable',null,null,gen_random_uuid(),'{}');
 insert into private.memberships(owner,plan_id,period_start,period_end) select actor,id,now(),now()+interval '30 days' from private.billing_plans where audience='student' and tier='pro' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton);
 receipt:=public.apply_learning_action('startPersonalPlan',null,null,gen_random_uuid(),jsonb_build_object('subjectId',subject,'curriculumCode','caps-dbe','academicYear',2026,'title','Checklist fixture Mathematics','skills',jsonb_build_array('Algebra'),'reviewDate','2027-01-01'));
 plan:=(receipt->>'planId')::uuid;
 receipt:=public.apply_learning_action('saveGoal',plan,(receipt#>>'{plan,version}')::integer,gen_random_uuid(),'{"type":"score","title":"Improve algebra","criteria":"Comparable independent results.","target":75,"assessmentType":"school_test","requiredChecks":1,"minGapDays":1,"minQuestions":0,"dueDate":"2027-01-01"}');goal:=(receipt#>>'{plan,goals,0,id}')::uuid;
 payload:=jsonb_build_object('planId',plan,'goalId',goal,'title','Practise factorisation','nextAction','Complete five algebra exercises independently.','dueDate','2027-01-01');
 receipt:=public.change_my_study_checklist('create',null,null,request,payload);task:=receipt->'item';
 if (public.my_study_checklist('open',1)->>'total')::integer<>1 then raise exception 'Created task not visible';end if;
 recorded:=public.change_my_study_checklist('create',null,null,request,payload);if recorded#>>'{item,id}'<>task->>'id' then raise exception 'Retry duplicated task';end if;
 before_learning:=public.my_learning_progress(plan);
 receipt:=public.change_my_study_checklist('complete',(task->>'id')::uuid,(task->>'version')::integer,gen_random_uuid(),'{}');task:=receipt->'item';
 after_learning:=public.my_learning_progress(plan);if before_learning is distinct from after_learning then raise exception 'Practice completion changed academic records';end if;
 begin perform public.change_my_study_checklist('reopen',(task->>'id')::uuid,1,gen_random_uuid(),'{}');raise exception 'Stale task version accepted';exception when sqlstate 'PT409' then null;end;
 update private.memberships set plan_id=(select id from private.billing_plans where audience='student' and tier='free' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)) where owner=actor;
 if (public.my_study_checklist('completed',1)->>'total')::integer<>1 or (public.my_study_checklist('completed',1)#>>'{access,allowed}')::boolean then raise exception 'Downgrade lost history or kept write access';end if;
 begin perform public.change_my_study_checklist('reopen',(task->>'id')::uuid,(task->>'version')::integer,gen_random_uuid(),'{}');raise exception 'Free write accepted';exception when insufficient_privilege then null;end;
 if not (private.feature_decision(actor,'learning.core')->>'allowed')::boolean then raise exception 'Free core learning was removed';end if;
 perform set_config('request.jwt.claim.sub',other::text,true);perform public.apply_learning_action('enable',null,null,gen_random_uuid(),'{}');
 if (public.my_study_checklist('all',1)->>'total')::integer<>0 then raise exception 'Another owner saw private tasks';end if;
 if has_table_privilege('authenticated','private.study_checklist_items','select') or has_function_privilege('anon','public.my_study_checklist(text,integer)','execute') or has_function_privilege('anon','public.change_my_study_checklist(text,uuid,integer,uuid,jsonb)','execute') then raise exception 'Browser or anonymous privileges widened';end if;
end;
$test$;
rollback;
