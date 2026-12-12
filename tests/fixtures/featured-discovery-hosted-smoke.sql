-- Real booking, identity, training, membership and editorial functions; all rolled back.
begin;
do $$
declare tutor uuid:=gen_random_uuid();staff uuid:=gen_random_uuid();learner uuid:=gen_random_uuid();subject bigint;
 course record;lesson jsonb;result jsonb;award jsonb;claims jsonb;before_revision bigint;denied boolean;
begin
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data,raw_app_meta_data) values
 (tutor,'featured-discovery-'||tutor||'@example.invalid',now(),'{"role":"tutor","firstName":"Featured","lastName":"Validation"}','{"provider":"email"}'),
 (staff,'featured-discovery-'||staff||'@example.invalid',now(),'{"role":"student","firstName":"Staff","lastName":"Validation"}','{"provider":"email"}'),
 (learner,'featured-discovery-'||learner||'@example.invalid',now(),'{"role":"student","firstName":"Private","lastName":"Learner"}','{"provider":"email"}');
 update public.profiles set role='admin' where id=staff;
 update public.profiles set is_verified=true,profile_setup_pending=false,phone='+27820000001',location='Johannesburg',curriculum_codes=array['caps-dbe'],teaching_level_codes=array['fet'] where id=tutor;
 insert into public.tutor_profiles(user_id,public_name,bio,qualification,city,province,teaching_modes,hourly_rate,online_hourly_rate,in_person_hourly_rate,is_approved,is_accepting_students)
 values(tutor,'Discovery validation tutor','Reviewed subject profile for rollback verification only.','Degree','Johannesburg','Gauteng',array['online'],200,200,300,true,true)
 on conflict(user_id) do update set public_name=excluded.public_name,bio=excluded.bio,qualification=excluded.qualification,city=excluded.city,province=excluded.province,teaching_modes=excluded.teaching_modes,hourly_rate=200,online_hourly_rate=200,in_person_hourly_rate=300,is_approved=true,is_accepting_students=true;
 select id into strict subject from public.subjects where name='Physical Sciences' and is_active limit 1;
 insert into public.tutor_subjects(tutor_id,subject_id,curriculum_codes) values(tutor,subject,array['caps-dbe']);
 insert into public.tutor_booking_hours(tutor_id,weekday,start_minute,end_minute) select tutor,d,540,1020 from generate_series(1,7)d;
 insert into private.memberships(owner,plan_id,period_start,period_end) select tutor,id,now(),now()+interval '720 hours' from private.billing_plans where audience='tutor' and tier='pro' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton);
 perform set_config('request.jwt.claim.sub',tutor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);
 for course in select id,lessons,content_version from private.tutor_library_items where id in('platform-practice','goal-setting-lab','safeguarding-practice') loop
  for lesson in select value from jsonb_array_elements(course.lessons) loop
   execute 'set local role authenticated';perform public.answer_tutor_course_lesson(course.id,lesson->>'id',(lesson->>'answer')::integer,course.content_version);execute 'reset role';
  end loop;
 end loop;
 claims:=jsonb_build_object('role','authenticated','aal','aal2','amr',jsonb_build_array(jsonb_build_object('method','totp','timestamp',extract(epoch from now())::bigint)));
 perform set_config('request.jwt.claim.sub',staff::text,true);perform set_config('request.jwt.claims',claims::text,true);execute 'set local role authenticated';
 result:=public.admin_featured_decision(tutor,'nominate','{"reason":"curriculum_support","notes":"PRIVATE-STAFF-ONLY reviewed subject demonstration."}',null,null);award:=result#>'{selections,0}';
 perform public.admin_featured_decision(tutor,'approve',jsonb_build_object('notes','PRIVATE-STAFF-ONLY independent review evidence.','feedbackCode','selected','conflictFree',true,'evidence',jsonb_build_object('reference','PRIVATE-EVIDENCE-42'),'endsAt',now()+interval '24 hours'),(award->>'id')::uuid,(award->>'version')::integer);
 execute 'reset role';execute 'set local role anon';
 select to_jsonb(d) into strict result from public.tutor_directory d where id=tutor;
 if result->>'is_featured' is distinct from 'true' or result#>>'{featured_selection,reason}' is distinct from 'curriculum_support' then raise exception 'Anonymous canonical selection missing.';end if;
 if (select count(*) from jsonb_object_keys(result->'featured_selection'))<>4 or position('PRIVATE' in result::text)>0 then raise exception 'Editorial evidence leaked.';end if;
 if (result->>'discovery_valid_until')::timestamptz-(result->>'discovery_checked_at')::timestamptz<>interval '30 seconds' then raise exception 'Freshness lease is unbounded.';end if;
 denied:=false;begin update public.tutor_discovery_revisions set is_featured=true;exception when insufficient_privilege then denied:=true;end;
 if not denied then raise exception 'Anonymous discovery signal writes were allowed.';end if;
 execute 'reset role';select revision into before_revision from public.tutor_discovery_revisions where tutor_id=tutor;
 delete from private.tutor_course_progress where owner=tutor and item_id='platform-practice';
 execute 'set local role anon';select to_jsonb(d) into strict result from public.tutor_directory d where id=tutor;
 if result->>'is_featured' is distinct from 'false' or result->'featured_selection'<>'null'::jsonb then raise exception 'Training change kept a stale public badge.';end if;
 if not exists(select 1 from public.tutor_discovery_revisions where tutor_id=tutor and revision>before_revision and not is_featured) then raise exception 'Missing public revocation signal.';end if;
 execute 'reset role';perform set_config('request.jwt.claim.sub',tutor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);
 select * into course from private.tutor_library_items where id='platform-practice';
 for lesson in select value from jsonb_array_elements(course.lessons) loop
  execute 'set local role authenticated';perform public.answer_tutor_course_lesson(course.id,lesson->>'id',(lesson->>'answer')::integer,course.content_version);execute 'reset role';
 end loop;
 if not private.featured_active(tutor) then raise exception 'Current validated training did not restore eligibility.';end if;
 insert into private.featured_safety_restrictions(tutor_id,restricted,decision_reference,notes,recorded_by) values(tutor,true,'SAFE-FIXTURE','PRIVATE-SAFETY confirmed restriction for rollback only.',staff);
 if private.public_featured_selection(tutor) is not null or exists(select 1 from public.tutor_discovery_revisions where tutor_id=tutor and is_featured) then raise exception 'Safety restriction kept a public selection.';end if;
 delete from private.featured_safety_restrictions where tutor_id=tutor;
 update private.featured_selections set starts_at=now()-interval '2 days',ends_at=now()-interval '1 day' where tutor_id=tutor and state='active';
 execute 'set local role anon';select to_jsonb(d) into strict result from public.tutor_directory d where id=tutor;
 if result->>'is_featured' is distinct from 'false' or result->'featured_selection'<>'null'::jsonb then raise exception 'Expiry depended on the worker.';end if;
 if exists(select 1 from public.tutor_discovery_revisions where tutor_id in(staff,learner)) then raise exception 'A private identity leaked through discovery signals.';end if;
 execute 'reset role';
end;$$;
rollback;
select 'Public selection allowlist, anonymous permissions, freshness, actual course/safety invalidation, read-time expiry and private identity isolation passed; all fixtures rolled back.' verification;
