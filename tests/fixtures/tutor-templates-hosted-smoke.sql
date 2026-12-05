-- Explicitly rollback-only: no fixture users, notifications or academic records survive.
begin;
do $$
declare tutor uuid:=gen_random_uuid();student uuid:=gen_random_uuid();plan uuid:=gen_random_uuid();subject bigint;
 body jsonb;item jsonb;preview jsonb;receipt jsonb;request uuid:=gen_random_uuid();payload jsonb;denied boolean:=false;copy jsonb;copy_request uuid:=gen_random_uuid();
begin
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data,raw_app_meta_data)
 values(tutor,'template-check-'||tutor||'@example.invalid',now(),'{"role":"tutor","firstName":"Template","lastName":"Reviewer"}','{"provider":"email"}'),
 (student,'template-check-'||student||'@example.invalid',now(),'{"role":"student","firstName":"Template","lastName":"Learner"}','{"provider":"email"}');
 update public.profiles set phone='+27820000001',location='Verification fixture',profile_setup_pending=false where id in(tutor,student);
 insert into public.tutor_profiles(user_id,is_approved) values(tutor,true) on conflict(user_id) do update set is_approved=true;
 insert into private.learner_age_profiles(student_id,birth_date) values(student,'2000-01-01');
 insert into private.learning_clearances(student_id,basis,recorded_by) values(student,'adult_declaration',student);
 insert into private.memberships(owner,plan_id,period_start,period_end) select tutor,id,now(),now()+interval '30 days' from private.billing_plans
  where audience='tutor' and tier='pro' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton);
 select id into subject from public.subjects order by id limit 1;
 insert into private.learning_plans(id,student_id,subject_id,title,context,review_date,skills) values(plan,student,subject,'Template verification','Authorised shared study',current_date+30,'[{"id":"equations","title":"Equations"}]');
 insert into private.learning_access(plan_id,tutor_id,status,expires_at) values(plan,tutor,'active',now()+interval '30 days');
 perform set_config('request.jwt.claim.sub',tutor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal2"}',true);
 execute 'set local role authenticated';
 body:='{"name":"Independent checkpoint","kind":"goal","focus":"Algebra","intendedContext":"Adapt curriculum and difficulty for the learner.","privacyReviewed":true,"goal":{"type":"score","title":"Solve equations independently","criteria":"Complete five comparable independent equations without hints.","target":75,"assessmentType":"tutor_checkpoint","requiredChecks":1,"minGapDays":7,"minQuestions":5,"reviewAfterDays":28},"lessonOutline":{}}';
 item:=public.change_my_tutor_template('create',null,null,gen_random_uuid(),body)->'item';
 if (public.my_tutor_templates('all',1)#>>'{usage,stored}')::integer<>1 then raise exception 'Unexpected template usage.';end if;
 copy:=public.change_my_tutor_template('duplicate',(item->>'id')::uuid,(item->>'version')::integer,copy_request,'{"name":"Temporary duplicate","privacyReviewed":true}')->'item';
 perform public.change_my_tutor_template('delete',(copy->>'id')::uuid,(copy->>'version')::integer,gen_random_uuid(),'{}');
 if public.change_my_tutor_template('duplicate',(item->>'id')::uuid,(item->>'version')::integer,copy_request,'{"name":"Temporary duplicate","privacyReviewed":true}')->>'deletedId' is not null then raise exception 'Retry incorrectly reports the surviving source as deleted.';end if;
 preview:=public.preview_my_tutor_template((item->>'id')::uuid,plan);
 payload:=jsonb_build_object('goal',preview->'suggestedGoal','lessonOutline','{}'::jsonb,'adaptationNote','Review scope and independence for this learner.','contextReviewed',true);
 receipt:=public.apply_my_tutor_template((item->>'id')::uuid,(item->>'version')::integer,plan,(preview#>>'{target,version}')::integer,request,payload);
 if receipt#>>'{plan,goals,0,status}'<>'proposed' or receipt#>'{plan,goals,0,preparation}' is null then raise exception 'Normal goal proposal or preparation missing.';end if;
 if public.apply_my_tutor_template((item->>'id')::uuid,(item->>'version')::integer,plan,(preview#>>'{target,version}')::integer,request,payload)->>'goalId'<>receipt->>'goalId' then raise exception 'Retry created a different proposal.';end if;
 execute 'reset role';
 if exists(select 1 from private.learning_entries where plan_id=plan) then raise exception 'Preparation created academic evidence.';end if;
 update private.memberships set plan_id=(select id from private.billing_plans where audience='tutor' and tier='free' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)) where owner=tutor;
 execute 'set local role authenticated';
 begin perform public.my_tutor_templates('all',1);exception when sqlstate '42501' then denied:=true;end;
 if not denied then raise exception 'Free account fetched paid template content.';end if;
 execute 'reset role';
end;
$$;
rollback;
select 'Template CRUD, learner proposal, retry and Free API denial passed; all fixture changes rolled back.' as verification;
