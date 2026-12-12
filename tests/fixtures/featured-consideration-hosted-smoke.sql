-- Rollback-only integration: no fixture identities, training, billing or awards survive.
begin;
do $$
declare tutor uuid:=gen_random_uuid();staff uuid:=gen_random_uuid();other_staff uuid:=gen_random_uuid();subject bigint;
 tier_name text;plan text;baseline boolean;request uuid:=gen_random_uuid();payload jsonb;initial_award jsonb;result jsonb;award jsonb;quote jsonb;free_plan text;course record;lesson jsonb;denied boolean;claims jsonb;
begin
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data,raw_app_meta_data) values
 (tutor,'featured-check-'||tutor||'@example.invalid',now(),'{"role":"tutor","firstName":"Featured","lastName":"Validation"}','{"provider":"email"}'),
 (staff,'featured-check-'||staff||'@example.invalid',now(),'{"role":"student","firstName":"Staff","lastName":"Validation"}','{"provider":"email"}'),
 (other_staff,'featured-check-'||other_staff||'@example.invalid',now(),'{"role":"student","firstName":"Independent","lastName":"Validation"}','{"provider":"email"}');
 update public.profiles set role='admin' where id in(staff,other_staff);
 update public.profiles set is_verified=true,profile_setup_pending=false,phone='+27820000001',location='Johannesburg',curriculum_codes=array['caps-dbe'],teaching_level_codes=array['fet'] where id=tutor;
 insert into public.tutor_profiles(user_id,public_name,bio,qualification,city,province,teaching_modes,hourly_rate,online_hourly_rate,in_person_hourly_rate,is_approved,is_accepting_students)
 values(tutor,'Featured validation tutor','Reviewed subject profile for rollback verification only.','Degree','Johannesburg','Gauteng',array['online'],200,200,300,true,true)
 on conflict(user_id) do update set public_name=excluded.public_name,bio=excluded.bio,qualification=excluded.qualification,city=excluded.city,province=excluded.province,teaching_modes=excluded.teaching_modes,hourly_rate=200,online_hourly_rate=200,in_person_hourly_rate=300,is_approved=true,is_accepting_students=true;
 select id into strict subject from public.subjects where name='Physical Sciences' and is_active limit 1;
 insert into public.tutor_subjects(tutor_id,subject_id,curriculum_codes) values(tutor,subject,array['caps-dbe']);
 insert into public.tutor_booking_hours(tutor_id,weekday,start_minute,end_minute) select tutor,d,540,1020 from generate_series(1,7)d;
 insert into private.memberships(owner,plan_id,period_start,period_end) select tutor,id,now(),now()+interval '720 hours' from private.billing_plans where audience='tutor' and tier='pro' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton);
 select id into strict free_plan from private.billing_plans where audience='tutor' and tier='free' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton);
 -- Fixture-only identities and signed-claim shape; this does not simulate an actual Auth login.
 update public.profiles set phone='+2782'||lpad((abs(hashtext(tutor::text)::bigint)%10000000)::text,7,'0') where id=tutor;
 -- Synthetic namespace hash models a cleared identity claim; no real ID or document is introduced.
 insert into private.tutor_identity_claims(identity_key,owner) values(private.identity_key('featured-fixture-'||tutor::text),tutor);
 update private.memberships set plan_id=free_plan,period_start=null,period_end=null where owner=tutor;
 perform set_config('request.jwt.claim.sub',tutor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);
 for course in select id,lessons,content_version from private.tutor_library_items where id in('platform-practice','goal-setting-lab','safeguarding-practice') loop
  for lesson in select value from jsonb_array_elements(course.lessons) loop
   execute 'set local role authenticated';perform public.answer_tutor_course_lesson(course.id,lesson->>'id',(lesson->>'answer')::integer,course.content_version);execute 'reset role';
  end loop;
 end loop;
 -- Exercise actual catalogue memberships, not client-supplied tier labels.
 foreach tier_name in array array['free','pro','premium'] loop
  select id into strict plan from private.billing_plans where audience='tutor' and tier=tier_name and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton);
  update private.memberships set plan_id=plan,period_start=case when tier_name='free' then null else now() end,period_end=case when tier_name='free' then null else now()+interval '720 hours' end where owner=tutor;
  execute 'set local role authenticated';result:=public.my_featured_status();execute 'reset role';
  if result->>'canSubmit' is distinct from 'true' or result->>'ownerId' is distinct from tutor::text then raise exception 'Membership tier changed Featured eligibility: %',tier_name;end if;
 end loop;
 update private.memberships set plan_id=free_plan,period_start=null,period_end=null where owner=tutor;
 execute 'set local role authenticated';perform public.start_my_feature_trial(gen_random_uuid());result:=public.my_featured_status();execute 'reset role';
 if not exists(select 1 from private.membership_feature_trials where owner=tutor) or result->>'canSubmit' is distinct from 'true' then raise exception 'Feature trial did not preserve free editorial access.';end if;
 payload:='{"reason":"curriculum_support","motivation":"A curriculum-specific demonstration with genuine local tutoring availability."}';
 execute 'set local role authenticated';result:=public.save_my_featured_request(request,null,payload);
 if result#>>'{request,pending}' is distinct from 'true' then raise exception 'Request did not enter editorial review.';end if;
 result:=public.save_my_featured_request(request,null,payload);
 if (result#>>'{request,version}')::integer<>1 then raise exception 'Retry created or changed a request.';end if;
 denied:=false;begin perform public.save_my_featured_request(gen_random_uuid(),null,payload);exception when sqlstate 'PT409' then denied:=true;end;
 if not denied then raise exception 'Duplicate request succeeded.';end if;
 denied:=false;begin perform 1 from private.featured_consideration_requests;exception when insufficient_privilege then denied:=true;end;
 if not denied then raise exception 'Private request table exposed.';end if;
 execute 'reset role';
 claims:=jsonb_build_object('role','authenticated','aal','aal2','amr',jsonb_build_array(jsonb_build_object('method','totp','timestamp',extract(epoch from now())::bigint)));
 perform set_config('request.jwt.claim.sub',staff::text,true);perform set_config('request.jwt.claims',claims::text,true);execute 'set local role authenticated';
 result:=public.admin_featured_review(tutor,null);initial_award:=result#>'{selections,0}';
 if result#>>'{considerationRequest,motivation}' is distinct from payload->>'motivation' then raise exception 'Tutor context did not reach staff.';end if;
 execute 'reset role';perform set_config('request.jwt.claim.sub',tutor::text,true);execute 'set local role authenticated';
 payload:=payload||'{"motivation":"Updated curriculum-specific demonstration and corrected local booking hours."}';result:=public.save_my_featured_request(request,1,payload);
 if (result#>>'{request,version}')::integer<>2 then raise exception 'Pending request edit was not saved.';end if;
 execute 'reset role';perform set_config('request.jwt.claim.sub',staff::text,true);execute 'set local role authenticated';
 denied:=false;begin perform public.admin_featured_decision(tutor,'decline','{"notes":"PRIVATE-STAFF-ONLY-42 confidential review details.","feedbackCode":"profile_evidence"}',(initial_award->>'id')::uuid,(initial_award->>'version')::integer);exception when sqlstate 'PT409' then denied:=true;end;
 if not denied then raise exception 'A staff decision used outdated tutor evidence.';end if;
 result:=public.admin_featured_review(tutor,null);award:=result#>'{selections,0}';
 perform public.admin_featured_decision(tutor,'decline','{"notes":"PRIVATE-STAFF-ONLY-42 confidential review details.","feedbackCode":"profile_evidence"}',(award->>'id')::uuid,(award->>'version')::integer);
 execute 'reset role';perform set_config('request.jwt.claim.sub',tutor::text,true);execute 'set local role authenticated';result:=public.my_featured_status();
 if result#>>'{latestDecision,feedbackCode}' is distinct from 'profile_evidence' or position('PRIVATE-STAFF-ONLY-42' in result::text)>0 or result->>'canSubmit' is distinct from 'false' then raise exception 'Outcome privacy or cooldown failed.';end if;
 if (result->>'cooldownEndsAt')::timestamptz-(result#>>'{latestDecision,decidedAt}')::timestamptz<>interval '720 hours' then raise exception 'Cooldown is not exactly 30 elapsed days.';end if;
 denied:=false;begin perform public.save_my_featured_request(gen_random_uuid(),null,payload);exception when sqlstate 'PT409' then denied:=true;end;
 if not denied then raise exception 'Cooldown was bypassed.';end if;
 execute 'reset role';update private.featured_history h set created_at=statement_timestamp()-interval '720 hours' from private.featured_selections s where h.selection_id=s.id and s.tutor_id=tutor and h.actor_id is not null and h.actor_id<>tutor;
 execute 'set local role authenticated';request:=gen_random_uuid();result:=public.save_my_featured_request(request,null,payload);
 if result#>>'{request,reconsideration}' is distinct from 'true' then raise exception 'Reconsideration was not recorded.';end if;
 execute 'reset role';perform set_config('request.jwt.claim.sub',staff::text,true);execute 'set local role authenticated';result:=public.admin_featured_review(tutor,null);award:=result#>'{selections,0}';
 if result#>>'{considerationRequest,requiresDifferentReviewer}' is distinct from 'true' then raise exception 'Original reviewer was not warned.';end if;
 denied:=false;begin perform public.admin_featured_decision(tutor,'decline','{"notes":"Another reviewer must consider the updated demonstration.","feedbackCode":"selection_capacity"}',(award->>'id')::uuid,(award->>'version')::integer);exception when insufficient_privilege then denied:=true;end;
 if not denied then raise exception 'Original reviewer decided the reconsideration.';end if;
 execute 'reset role';perform set_config('request.jwt.claim.sub',other_staff::text,true);execute 'set local role authenticated';
 perform public.admin_featured_decision(tutor,'approve',jsonb_build_object('notes','PRIVATE-STAFF-ONLY-42 independently reviewed evidence.','feedbackCode','selected','conflictFree',true,'evidence',jsonb_build_object('reference','PRIVATE-EVIDENCE-42'),'endsAt',now()+interval '24 hours'),(award->>'id')::uuid,(award->>'version')::integer);
 execute 'reset role';perform set_config('request.jwt.claim.sub',tutor::text,true);execute 'set local role authenticated';result:=public.my_featured_status();
 if result#>>'{selection,visible}' is distinct from 'true' or position('PRIVATE-EVIDENCE-42' in result::text)>0 or result->>'canSubmit' is distinct from 'false' then raise exception 'Approved outcome or evidence privacy failed.';end if;
 execute 'reset role';
end;$$;
rollback;
select 'Actual Free/Pro/Premium/feature-trial parity, no-review eligibility, server quizzes, one request, idempotency, private-note protection, pending edit conflict, exact cooldown and independent reconsideration passed; all fixtures rolled back.' verification;
