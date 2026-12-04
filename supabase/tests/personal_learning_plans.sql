-- Hosted-schema verification. All fixture identities, learning records and notices roll back.
begin;
do $test$
declare student uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid(); subject bigint; receipt jsonb; progress jsonb; plan uuid; version_no integer; goal uuid;
begin
 if has_function_privilege('anon','public.my_personal_learning_options()','EXECUTE')
  or has_function_privilege('authenticated','public.apply_learning_action_before_personal(text,uuid,integer,uuid,jsonb)','EXECUTE') then
  raise exception 'Personal learning privilege regression';end if;
 select s.id into subject from public.subjects s join public.teaching_subject_options_by_level v on v.subject_id=s.id
  where s.name='Mathematics' and v.curriculum_code='caps-dbe' and v.level_code='fet' limit 1;
 if subject is null then raise exception 'Required curriculum subject is missing';end if;
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values(student,'personal-check-'||student||'@example.invalid',now(),'{"first_name":"Personal","last_name":"Fixture"}'),
  (outsider,'personal-check-'||outsider||'@example.invalid',now(),'{"first_name":"Other","last_name":"Fixture"}');
 update public.profiles set first_name='Personal',last_name='Fixture',phone='+27829999999',location='Johannesburg, Gauteng',is_verified=true,
  curriculum_codes='{caps-dbe}',study_level_code='fet',study_grade=12,study_subject_ids=array[subject],profile_setup_pending=false where id in (student,outsider);
 insert into private.learner_age_profiles(student_id,birth_date) values(student,'2000-01-01'),(outsider,'2000-01-01');
 perform set_config('request.jwt.claim.sub',student::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);
 perform public.apply_learning_action('enable',null,null,gen_random_uuid(),'{}');
 receipt:=public.apply_learning_action('startPersonalPlan',null,null,gen_random_uuid(),jsonb_build_object('subjectId',subject,'curriculumCode','caps-dbe',
  'academicYear',2026,'title','Private Mathematics','skills',jsonb_build_array('Algebra'),'reviewDate','2027-01-01'));
 plan:=(receipt->>'planId')::uuid;
 if receipt#>>'{plan,personal}'<>'true' or receipt#>'{plan,tutorId}'<>'null'::jsonb then raise exception 'Personal plan acquired a tutor';end if;
 version_no:=(receipt#>>'{plan,version}')::integer;
 receipt:=public.apply_learning_action('saveGoal',plan,version_no,gen_random_uuid(),'{"type":"score","title":"Improve algebra","criteria":"Complete comparable independent algebra assessments.","target":75,"assessmentType":"school_test","requiredChecks":1,"minGapDays":1,"minQuestions":0,"dueDate":"2027-01-01"}');
 goal:=(receipt#>>'{plan,goals,0,id}')::uuid;version_no:=(receipt#>>'{plan,version}')::integer;
 receipt:=public.apply_learning_action('assessment',plan,version_no,gen_random_uuid(),jsonb_build_object('goalId',goal,'title','Baseline','score',55,'maxScore',100,
  'date','2026-11-01','category','school_test','questions',10,'conditions','Independent','comparable',true,'notes','Comparable independent algebra assessment.','verified',true));
 if receipt#>>'{plan,assessments,0,verified}'<>'false' or receipt#>>'{plan,goals,0,result,baseline}'<>'55.0' then raise exception 'Self-recorded baseline or verification failed';end if;
 if exists(select 1 from public.bookings where student_id=student) or exists(select 1 from private.billing_events where owner=student)
  or exists(select 1 from private.learning_access where plan_id=plan) then raise exception 'Personal creation invented a lesson, payment or sharing grant';end if;
 perform set_config('request.jwt.claim.sub',outsider::text,true);
 begin perform public.my_learning_progress(plan);raise exception 'A non-owner read the private plan';exception when sqlstate 'PT404' then null;end;
 perform set_config('request.jwt.claim.sub',student::text,true);
 update public.profiles set study_grade=11 where id=student;
 progress:=public.my_learning_progress(plan);
 if progress#>>'{plan,educationSnapshot,grade}'<>'12' then raise exception 'A profile edit rewrote historical learning context';end if;
end;
$test$;
rollback;
