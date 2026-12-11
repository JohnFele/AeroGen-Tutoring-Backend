-- Rollback-only. No fixture identities or learning records survive.
begin;
do $$
declare actor uuid:=gen_random_uuid();p uuid:=gen_random_uuid();g uuid:=gen_random_uuid();subject bigint;r jsonb;denied boolean;
begin
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data,raw_app_meta_data) values(actor,'report-check-'||actor||'@example.invalid',now(),'{"role":"student","firstName":"Report","lastName":"Validation"}','{"provider":"email"}');
 update public.profiles set phone='+27820000001',location='Verification fixture',profile_setup_pending=false where id=actor;
 insert into private.learner_age_profiles(student_id,birth_date) values(actor,'2000-01-01');insert into private.learning_clearances(student_id,basis,recorded_by) values(actor,'adult_declaration',actor);
 insert into private.memberships(owner,plan_id,period_start,period_end) select actor,id,now(),now()+interval '30 days' from private.billing_plans where audience='student' and tier='pro' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton);
 select id into subject from public.subjects order by id limit 1;
 insert into private.learning_plans(id,student_id,subject_id,title,context,review_date,skills) values(p,actor,subject,'Report verification','Rollback-only context',current_date+30,'[{"id":"equations","title":"Equations"}]');
 insert into private.learning_goals(id,plan_id,status) values(g,p,'proposed');
 insert into private.learning_goal_versions(goal_id,version,proposer,reviewer,state,config,reviewed_at) values(g,1,actor,actor,'accepted','{"type":"score","source":"self_recorded","title":"Independent checks","criteria":"Complete comparable independent scored tasks.","target":75,"assessmentType":"school_test","requiredChecks":1,"minGapDays":7,"minQuestions":5,"dueDate":"2027-01-01"}',now());
 update private.learning_goals set active_revision=1,status='active' where id=g;
 insert into private.learning_entries(plan_id,goal_id,kind,author_id,recorded_on,data) values
 (p,g,'assessment',actor,'2026-11-01','{"title":"First check","score":45,"maxScore":100,"source":"Self-recorded","conditions":"Independent","comparable":true,"category":"school_test","questions":10}'),
 (p,g,'assessment',actor,'2026-11-10','{"title":"Follow-up","score":30,"maxScore":50,"source":"Self-recorded","conditions":"Independent","comparable":true,"category":"school_test","questions":10}');
 perform set_config('request.jwt.claim.sub',actor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);execute 'set local role authenticated';
 r:=public.my_learning_report(p,'2026-11-01','2026-11-30','monthly');
 if r#>>'{goals,0,result,change}'<>'15.0' or (r#>>'{goals,0,result,progress}')::numeric<>50 or r#>>'{goals,0,result,source}'<>'self_recorded' then raise exception 'Report calculation or provenance mismatch.';end if;
 if r->>'recipientId'<>actor::text then raise exception 'Wrong recipient.';end if;
 denied:=false;begin perform public.my_learning_report(p,'2026-11-10','2026-11-12','custom');exception when sqlstate '42501' then denied:=true;end;
 if not denied then raise exception 'Pro accessed custom reporting.';end if;
 execute 'reset role';update private.memberships set plan_id=(select id from private.billing_plans where audience='student' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)) where owner=actor;execute 'set local role authenticated';
 r:=public.my_learning_report(p,'2026-11-10','2026-11-12','custom');if r#>'{goals,0,result,change}'<>'null'::jsonb or jsonb_array_length(r#>'{observations,assessments}')<>1 then raise exception 'Custom period borrowed outside evidence.';end if;
 execute 'reset role';update private.memberships set plan_id=(select id from private.billing_plans where audience='student' and tier='free' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)) where owner=actor;execute 'set local role authenticated';
 denied:=false;begin perform public.check_learning_report_access(p,'2026-11-01','2026-11-30','monthly');exception when sqlstate '42501' then denied:=true;end;
 if not denied then raise exception 'Downgraded user retained delivery permission.';end if;execute 'reset role';
end;
$$;
rollback;
select 'Monthly Pro, flexible Premium, original marks, canonical progress, self-recorded labels and downgraded delivery denial passed; all fixtures rolled back.' as verification;
