-- Rollback-only: no fixture identities, marks or plan records survive.
begin;
do $$
declare actor uuid:=gen_random_uuid();other uuid:=gen_random_uuid();p uuid:=gen_random_uuid();q uuid:=gen_random_uuid();g uuid:=gen_random_uuid();subject bigint;second_subject bigint;account uuid;r jsonb;denied boolean;
begin
 foreach account in array array[actor,other] loop
  insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data,raw_app_meta_data) values(account,'analysis-check-'||account||'@example.invalid',now(),'{"role":"student","firstName":"Analysis","lastName":"Validation"}','{"provider":"email"}');
  update public.profiles set phone='+27820000001',location='Verification fixture',profile_setup_pending=false,is_verified=true where id=account;
  insert into private.learner_age_profiles(student_id,birth_date) values(account,'2000-01-01');insert into private.learning_clearances(student_id,basis,recorded_by) values(account,'adult_declaration',account);
  insert into private.memberships(owner,plan_id,period_start,period_end) select account,id,now(),now()+interval '30 days' from private.billing_plans where audience='student' and tier=case when account=actor then 'pro' else 'premium' end and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton);
 end loop;
 select id into subject from public.subjects order by id limit 1;select id into second_subject from public.subjects where id<>subject order by id limit 1;
 insert into private.learning_plans(id,student_id,subject_id,title,context,review_date,skills,education_snapshot) values(p,actor,subject,'Analysis verification','Rollback only',current_date+30,'[]','{"grade":12,"curriculumCode":"caps-dbe","academicYear":2026}'),(q,actor,second_subject,'Separate subject','Rollback only',current_date+30,'[]','{}');
 insert into private.learning_goals(id,plan_id,status) values(g,p,'proposed');
 insert into private.learning_goal_versions(goal_id,version,proposer,reviewer,state,config,reviewed_at) values(g,1,actor,actor,'accepted','{"type":"score","source":"self_recorded","title":"Independent checks","criteria":"Comparable independent scored work.","target":75,"assessmentType":"school_test","requiredChecks":1,"minGapDays":7,"minQuestions":5,"dueDate":"2027-01-01"}',now());
 update private.learning_goals set active_revision=1,status='active' where id=g;
 insert into private.learning_entries(plan_id,goal_id,kind,author_id,recorded_on,data) values
 (p,g,'assessment',actor,'2026-10-01','{"title":"October baseline","score":40,"maxScore":100,"source":"Self-recorded","conditions":"Independent","comparable":true,"category":"school_test","questions":10}'),
 (p,g,'assessment',actor,'2026-10-15','{"title":"October follow-up","score":50,"maxScore":100,"source":"Self-recorded","conditions":"Independent","comparable":true,"category":"school_test","questions":10}'),
 (p,g,'assessment',actor,'2026-11-01','{"title":"November baseline","score":45,"maxScore":100,"source":"Self-recorded","conditions":"Independent","comparable":true,"category":"school_test","questions":10}'),
 (p,g,'assessment',actor,'2026-11-10','{"title":"November follow-up","score":30,"maxScore":50,"source":"Self-recorded","conditions":"Independent","comparable":true,"category":"school_test","questions":10}');
 perform set_config('request.jwt.claim.sub',actor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);execute 'set local role authenticated';
 r:=public.my_learning_analytics(array[p],'2026-11-01','2026-11-30','subject',null,null);
 if (r#>>'{rows,0,current,change}')::numeric<>15 or (r#>>'{rows,0,current,progress}')::numeric<>50 or r#>>'{rows,0,current,source}'<>'self_recorded' then raise exception 'Canonical period trend/provenance mismatch.';end if;
 denied:=false;begin perform public.my_learning_analytics(array[p],'2026-11-01','2026-11-30','periods','2026-10-01','2026-10-31');exception when sqlstate '42501' then denied:=true;end;
 if not denied then raise exception 'Pro accessed Premium comparison.';end if;
 execute 'reset role';update private.memberships set plan_id=(select id from private.billing_plans where audience='student' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)) where owner=actor;execute 'set local role authenticated';
 r:=public.my_learning_analytics(array[p],'2026-11-01','2026-11-30','periods','2026-10-01','2026-10-31');
 if (r#>>'{rows,0,comparison,latestDifferencePp}')::numeric<>10 then raise exception 'Same-goal period comparison mismatch.';end if;
 r:=public.my_learning_analytics(array[p,q],'2026-11-01','2026-11-30','subjects',null,null);
 if jsonb_array_length(r->'plans')<>2 or jsonb_array_length(r->'rows')<>1 or r?'averageScore' then raise exception 'Subject scope or missing-goal handling mismatch.';end if;
 perform set_config('request.jwt.claim.sub',other::text,true);denied:=false;begin perform public.my_learning_analytics(array[p],'2026-11-01','2026-11-30','subject',null,null);exception when sqlstate '42501' then denied:=true;end;
 if not denied then raise exception 'Another owner accessed analysis.';end if;
 execute 'reset role';update private.memberships set plan_id=(select id from private.billing_plans where audience='student' and tier='free' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)) where owner=actor;
 perform set_config('request.jwt.claim.sub',actor::text,true);execute 'set local role authenticated';denied:=false;
 begin perform public.my_learning_analytics(array[p],'2026-11-01','2026-11-30','subject',null,null);exception when sqlstate '42501' then denied:=true;end;
 if not denied or (public.my_learning_progress(p)#>>'{plan,canRead}') is distinct from 'true' then raise exception 'Free basic truth or paid denial mismatch.';end if;execute 'reset role';
end;
$$;
rollback;
select 'Pro canonical trend, Premium periods/subjects, missing evidence, self-recorded labels, cross-owner denial and Free basic truth passed; all fixtures rolled back.' as verification;
