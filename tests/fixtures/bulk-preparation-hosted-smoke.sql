-- Rollback-only hosted verification: no fixture users, notices or proposals survive.
begin;
do $$
declare tutor uuid:=gen_random_uuid();free uuid:=gen_random_uuid();premium uuid:=gen_random_uuid();plan_a uuid:=gen_random_uuid();plan_b uuid:=gen_random_uuid();subject bigint;
 body jsonb;item jsonb;preview jsonb;rows jsonb;result jsonb;replay jsonb;goal jsonb;p jsonb;denied boolean:=false;
begin
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data,raw_app_meta_data)
 values(tutor,'bulk-check-'||tutor||'@example.invalid',now(),'{"role":"tutor","firstName":"Bulk","lastName":"Reviewer"}','{"provider":"email"}'),
 (free,'bulk-check-'||free||'@example.invalid',now(),'{"role":"student","firstName":"Free","lastName":"Learner"}','{"provider":"email"}'),
 (premium,'bulk-check-'||premium||'@example.invalid',now(),'{"role":"student","firstName":"Premium","lastName":"Learner"}','{"provider":"email"}');
 update public.profiles set phone='+27820000001',location='Verification fixture',profile_setup_pending=false where id in(tutor,free,premium);
 insert into public.tutor_profiles(user_id,is_approved) values(tutor,true) on conflict(user_id) do update set is_approved=true;
 insert into private.learner_age_profiles(student_id,birth_date) values(free,'2000-01-01'),(premium,'2000-01-01');
 insert into private.learning_clearances(student_id,basis,recorded_by) values(free,'adult_declaration',free),(premium,'adult_declaration',premium);
 insert into private.memberships(owner,plan_id,period_start,period_end) select tutor,id,now(),now()+interval '30 days' from private.billing_plans where audience='tutor' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton);
 insert into private.memberships(owner,plan_id,period_start,period_end) select premium,id,now(),now()+interval '30 days' from private.billing_plans where audience='student' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton);
 select id into subject from public.subjects order by id limit 1;
 insert into private.learning_plans(id,student_id,subject_id,title,context,review_date,skills) values(plan_a,free,subject,'Free learner plan','Authorised shared study',current_date+30,'[{"id":"equations","title":"Equations"}]'),(plan_b,premium,subject,'Premium learner plan','Authorised shared study',current_date+30,'[{"id":"equations","title":"Equations"}]');
 insert into private.learning_access(plan_id,tutor_id,status,expires_at) values(plan_a,tutor,'active',now()+interval '30 days'),(plan_b,tutor,'active',now()+interval '30 days');
 perform set_config('request.jwt.claim.sub',tutor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal2"}',true);
 execute 'set local role authenticated';
 body:='{"name":"Independent checkpoint","kind":"goal","focus":"Algebra","intendedContext":"Review scope for each learner.","privacyReviewed":true,"goal":{"type":"score","title":"Solve equations independently","criteria":"Complete five comparable independent equations without hints.","target":75,"assessmentType":"tutor_checkpoint","requiredChecks":1,"minGapDays":7,"minQuestions":5,"reviewAfterDays":28},"lessonOutline":{}}';
 item:=public.change_my_tutor_template('create',null,null,gen_random_uuid(),body)->'item';
 goal:=public.preview_my_tutor_template((item->>'id')::uuid,plan_a)->'suggestedGoal';
 for n in 1..3 loop
  p:=public.my_learning_progress(plan_a)->'plan';perform public.apply_learning_action('saveGoal',plan_a,(p->>'version')::integer,gen_random_uuid(),goal||jsonb_build_object('title','Existing proposal '||n));
 end loop;
 preview:=public.preview_my_bulk_templates((item->>'id')::uuid,jsonb_build_array(plan_a,plan_b));
 select jsonb_agg(jsonb_build_object('planId',value->'planId','planVersion',value#>'{preview,target,version}','requestId',gen_random_uuid(),'data',jsonb_build_object('goal',value#>'{preview,suggestedGoal}','lessonOutline','{}'::jsonb,'adaptationNote','Review scope and independent criteria for this learner.','contextReviewed',true)) order by ord) into rows from jsonb_array_elements(preview->'items') with ordinality a(value,ord);
 result:=public.apply_my_bulk_templates((item->>'id')::uuid,(item->>'version')::integer,rows);
 if result#>>'{items,0,status}'<>'failed' or result#>>'{items,1,status}'<>'proposed' or result#>>'{items,1,receipt,plan,goals,0,status}'<>'proposed' then raise exception 'Mixed learner quotas/normal proposal were not preserved: %',result;end if;
 replay:=public.apply_my_bulk_templates((item->>'id')::uuid,(item->>'version')::integer,rows);
 if replay#>>'{items,1,status}'<>'already_sent' or replay#>>'{items,1,receipt,goalId}'<>result#>>'{items,1,receipt,goalId}' or jsonb_array_length(replay#>'{items,1,receipt,plan,goals}')<>1 then raise exception 'Retry duplicated a proposal.';end if;
 execute 'reset role';perform set_config('request.jwt.claim.sub',premium::text,true);execute 'set local role authenticated';
 p:=public.my_learning_progress(plan_b)->'plan';perform public.apply_learning_action('approveGoal',plan_b,(p->>'version')::integer,gen_random_uuid(),jsonb_build_object('id',result#>'{items,1,receipt,goalId}','version',1,'decision','accept'));
 if public.my_learning_progress(plan_b)#>>'{plan,goals,0,status}'<>'active' then raise exception 'Normal learner approval failed.';end if;
 execute 'reset role';
 if exists(select 1 from private.learning_entries where plan_id in(plan_a,plan_b)) then raise exception 'Preparation created academic evidence.';end if;
 update private.memberships set plan_id=(select id from private.billing_plans where audience='tutor' and tier='pro' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)) where owner=tutor;
 perform set_config('request.jwt.claim.sub',tutor::text,true);execute 'set local role authenticated';
 begin perform public.preview_my_bulk_templates((item->>'id')::uuid,jsonb_build_array(plan_a));exception when sqlstate '42501' then denied:=true;end;
 if not denied then raise exception 'Pro account fetched Premium bulk context.';end if;
 execute 'reset role';
end;
$$;
rollback;
select 'Bulk preview, mixed quotas, partial outcomes, safe retry, learner approval and Pro denial passed; all fixture changes rolled back.' as verification;
