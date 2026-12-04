-- Hosted-schema verification. All fixture identities, learning records and notices roll back.
begin;
do $test$
declare student uuid:=gen_random_uuid(); outsider uuid:=gen_random_uuid(); tutor uuid:=gen_random_uuid();booking uuid:=gen_random_uuid();subject bigint; receipt jsonb; progress jsonb; plan uuid; version_no integer; goal uuid; tour jsonb;teacher_tour jsonb;shared uuid;
begin
 if has_function_privilege('anon','public.my_personal_learning_options()','EXECUTE')
  or has_function_privilege('authenticated','public.apply_learning_action_before_personal(text,uuid,integer,uuid,jsonb)','EXECUTE') then
  raise exception 'Personal learning privilege regression';end if;
 select s.id into subject from public.subjects s join public.teaching_subject_options_by_level v on v.subject_id=s.id
  where s.name='Mathematics' and v.curriculum_code='caps-dbe' and v.level_code='fet' limit 1;
 if subject is null then raise exception 'Required curriculum subject is missing';end if;
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values(student,'learning-tour-check-'||student||'@example.invalid',now(),'{"first_name":"Personal","last_name":"Fixture"}'),
  (outsider,'learning-tour-check-'||outsider||'@example.invalid',now(),'{"first_name":"Other","last_name":"Fixture"}');
 update public.profiles set first_name='Personal',last_name='Fixture',phone='+27829999999',location='Johannesburg, Gauteng',is_verified=true,
  curriculum_codes='{caps-dbe}',study_level_code='fet',study_grade=12,study_subject_ids=array[subject],profile_setup_pending=false where id in (student,outsider);
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data) values(tutor,'learning-tour-check-'||tutor||'@example.invalid',now(),'{"first_name":"Tutor","last_name":"Fixture"}');
 update public.profiles set role='tutor',first_name='Tutor',last_name='Fixture',phone='+27829999998',location='Johannesburg, Gauteng',is_verified=true,profile_setup_pending=false where id=tutor;
 insert into public.tutor_profiles(user_id,is_approved) values(tutor,true);
 insert into private.learner_age_profiles(student_id,birth_date) values(student,'2000-01-01'),(outsider,'2000-01-01');
 perform set_config('request.jwt.claim.sub',student::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);
 perform public.apply_learning_action('enable',null,null,gen_random_uuid(),'{}');

 if has_function_privilege('anon','public.my_learning_tutorial()','execute') or has_table_privilege('authenticated','private.learning_tutorial_progress','select') then raise exception 'Tutorial metadata privilege regression';end if;
 tour:=public.my_learning_tutorial()->'tutorial';if tour->>'status'<>'new' then raise exception 'Fixture tutorial was not new';end if;
 begin perform public.mark_learning_tutorial_seen();raise exception 'Legacy endpoint skipped procedures';exception when sqlstate 'PT409' then null;end;
 receipt:=public.apply_learning_action('startPersonalPlan',null,null,gen_random_uuid(),jsonb_build_object('subjectId',subject,'curriculumCode','caps-dbe','academicYear',2026,'title','Tutorial Mathematics','skills',jsonb_build_array('Algebra'),'reviewDate','2027-01-01'));
 plan:=(receipt->>'planId')::uuid;
 tour:=public.save_my_learning_tutorial('openPlan',0,gen_random_uuid(),plan,null)->'tutorial';
 receipt:=public.apply_learning_action('saveGoal',plan,(receipt#>>'{plan,version}')::integer,gen_random_uuid(),'{"type":"score","title":"Improve algebra","criteria":"Comparable independent algebra assessments.","target":75,"assessmentType":"school_test","requiredChecks":1,"minGapDays":1,"minQuestions":0,"dueDate":"2027-01-01"}');
 goal:=(receipt#>>'{plan,goals,0,id}')::uuid;
 tour:=public.save_my_learning_tutorial('savedGoal',(tour->>'version')::integer,gen_random_uuid(),plan,goal)->'tutorial';
 tour:=public.save_my_learning_tutorial('viewGoal',(tour->>'version')::integer,gen_random_uuid())->'tutorial';tour:=public.save_my_learning_tutorial('viewEvidence',(tour->>'version')::integer,gen_random_uuid())->'tutorial';
 begin perform public.save_my_learning_tutorial('savedEvidence',(tour->>'version')::integer,gen_random_uuid());raise exception 'Tutorial invented evidence';exception when sqlstate 'PT409' then null;end;
 receipt:=public.apply_learning_action('assessment',plan,(receipt#>>'{plan,version}')::integer,gen_random_uuid(),jsonb_build_object('goalId',goal,'title','Actual algebra test','score',45,'maxScore',100,'date','2026-11-01','category','school_test','questions',10,'conditions','Independent','comparable',true,'notes','Original independently completed algebra work.'));
 tour:=public.save_my_learning_tutorial('savedEvidence',(tour->>'version')::integer,gen_random_uuid())->'tutorial';
 receipt:=public.apply_learning_action('reflection',plan,(receipt#>>'{plan,version}')::integer,gen_random_uuid(),'{"notes":"I will practise the identified algebra gap and compare another independent result."}');
 tour:=public.save_my_learning_tutorial('savedNote',(tour->>'version')::integer,gen_random_uuid())->'tutorial';
 if tour->>'status'<>'complete' or tour->>'step'<>'6' then raise exception 'Saved work did not complete tutorial';end if;
 tour:=public.save_my_learning_tutorial('replay',(tour->>'version')::integer,gen_random_uuid())->'tutorial';tour:=public.save_my_learning_tutorial('pause',(tour->>'version')::integer,gen_random_uuid())->'tutorial';
 if tour->>'everCompleted'<>'true' or tour->>'status'<>'paused' or (select count(*) from private.learning_entries where plan_id=plan)<>2 then raise exception 'Replay changed learning records';end if;
 perform set_config('request.jwt.claim.sub',tutor::text,true);
 begin perform public.save_my_learning_tutorial('openPlan',0,gen_random_uuid(),plan);raise exception 'Tutorial bypassed consent';exception when insufficient_privilege then null;end;
 perform set_config('request.jwt.claim.sub',student::text,true);
 insert into public.bookings(id,student_id,tutor_id,subject_id,starts_at,ends_at,status,teaching_mode,duration_minutes,hourly_rate,total_amount,proposed_by,confirmed_at)
 values(booking,student,tutor,subject,now()+interval '1 day',now()+interval '1 day 1 hour','confirmed','online',60,300,300,student,now());
 progress:=public.my_learning_progress(plan);receipt:=public.apply_learning_action('linkPersonalPlan',plan,(progress#>>'{plan,version}')::integer,gen_random_uuid(),jsonb_build_object('bookingId',booking,'consent',true));
 perform set_config('request.jwt.claim.sub',tutor::text,true);teacher_tour:=public.save_my_learning_tutorial('openPlan',0,gen_random_uuid(),plan)->'tutorial';
 begin perform public.save_my_learning_tutorial('chooseGoal',(teacher_tour->>'version')::integer,gen_random_uuid(),plan,goal);raise exception 'Tutor used a private personal goal';exception when sqlstate 'PT409' then null;end;
 receipt:=public.apply_learning_action('saveGoal',plan,(receipt#>>'{plan,version}')::integer,gen_random_uuid(),'{"type":"habit","title":"Shared practice","criteria":"Complete the agreed real practice activities.","target":3,"dueDate":"2027-01-01","reason":""}');
 select id into shared from private.learning_goals where plan_id=plan and id<>goal;
 teacher_tour:=public.save_my_learning_tutorial('savedGoal',(teacher_tour->>'version')::integer,gen_random_uuid(),plan,shared)->'tutorial';teacher_tour:=public.save_my_learning_tutorial('viewGoal',(teacher_tour->>'version')::integer,gen_random_uuid())->'tutorial';teacher_tour:=public.save_my_learning_tutorial('viewEvidence',(teacher_tour->>'version')::integer,gen_random_uuid())->'tutorial';
 begin perform public.save_my_learning_tutorial('savedEvidence',(teacher_tour->>'version')::integer,gen_random_uuid());raise exception 'Pending goal accepted evidence';exception when sqlstate 'PT409' then null;end;
 perform set_config('request.jwt.claim.sub',student::text,true);receipt:=public.apply_learning_action('approveGoal',plan,(receipt#>>'{plan,version}')::integer,gen_random_uuid(),jsonb_build_object('id',shared,'version',1,'decision','accept'));
 perform set_config('request.jwt.claim.sub',tutor::text,true);receipt:=public.apply_learning_action('addActivity',plan,(receipt#>>'{plan,version}')::integer,gen_random_uuid(),jsonb_build_object('goalId',shared,'title','Real retrieval practice','dueDate','2027-01-01'));
 teacher_tour:=public.save_my_learning_tutorial('savedEvidence',(teacher_tour->>'version')::integer,gen_random_uuid())->'tutorial';receipt:=public.apply_learning_action('feedback',plan,(receipt#>>'{plan,version}')::integer,gen_random_uuid(),'{"title":"Check-in","notes":"Review the practice and choose an independent check.","nextStep":"Attempt a comparable independent task."}');
 teacher_tour:=public.save_my_learning_tutorial('savedNote',(teacher_tour->>'version')::integer,gen_random_uuid())->'tutorial';if teacher_tour->>'status'<>'complete' then raise exception 'Tutor walkthrough did not finish';end if;
 perform set_config('request.jwt.claim.sub',student::text,true);progress:=public.my_learning_progress(plan);perform public.apply_learning_action('revokeAccess',plan,(progress#>>'{plan,version}')::integer,gen_random_uuid(),jsonb_build_object('tutorId',tutor));
 perform set_config('request.jwt.claim.sub',tutor::text,true);teacher_tour:=public.my_learning_tutorial()->'tutorial';if teacher_tour->>'status'<>'complete' or teacher_tour->>'planUnavailable'<>'true' or teacher_tour->'planId'<>'null'::jsonb then raise exception 'Completion or revoked privacy regression';end if;
end;
$test$;
rollback;
