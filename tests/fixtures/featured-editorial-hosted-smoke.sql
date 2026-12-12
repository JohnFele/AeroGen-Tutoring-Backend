-- Rollback-only integration: no fixture identities, training, billing or awards survive.
begin;
do $$
declare tutor uuid:=gen_random_uuid();staff uuid:=gen_random_uuid();other_staff uuid:=gen_random_uuid();subject bigint;
 result jsonb;award jsonb;quote jsonb;free_plan text;course record;lesson jsonb;denied boolean;claims jsonb;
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
 claims:=jsonb_build_object('role','authenticated','aal','aal2','amr',jsonb_build_array(jsonb_build_object('method','totp','timestamp',extract(epoch from now())::bigint)));
 perform set_config('request.jwt.claim.sub',staff::text,true);perform set_config('request.jwt.claims',claims::text,true);execute 'set local role authenticated';
 denied:=false;begin update public.tutor_profiles set is_featured=true where user_id=tutor;exception when sqlstate '22023' then denied:=true;end;
 if not denied then raise exception 'Raw Featured flag was writable.';end if;
 result:=public.admin_featured_selection(tutor,'nominate','{"reason":"curriculum_support","notes":"Reviewed subject demonstration for a rollback-only test."}');award:=result#>'{selections,0}';
 denied:=false;begin perform public.admin_featured_selection(tutor,'nominate','{"reason":"curriculum_support","notes":"Reviewed subject demonstration for a rollback-only test."}');exception when sqlstate 'PT409' then denied:=true;end;
 if not denied then raise exception 'Duplicate nomination succeeded.';end if;
 execute 'reset role';
 perform set_config('request.jwt.claim.sub',tutor::text,true);
 insert into private.tutor_course_progress(owner,item_id,content_version,lesson_id,source)
 select tutor,i.id,i.content_version,l->>'id','browser_import' from private.tutor_library_items i cross join lateral jsonb_array_elements(i.lessons)l where i.id in('platform-practice','goal-setting-lab','safeguarding-practice');
 if (private.featured_eligibility(tutor)#>>'{checks,training}')::boolean then raise exception 'Imported training qualified.';end if;
 -- Exercise the actual server answer path, not direct completion writes.
 for course in select id,lessons,content_version from private.tutor_library_items where id in('platform-practice','goal-setting-lab','safeguarding-practice') loop
  for lesson in select value from jsonb_array_elements(course.lessons) loop
   perform set_config('request.jwt.claim.sub',tutor::text,true);execute 'set local role authenticated';
   perform public.answer_tutor_course_lesson(course.id,lesson->>'id',(lesson->>'answer')::integer,course.content_version);
   execute 'reset role';
  end loop;
 end loop;
 if not (private.featured_eligibility(tutor)->>'eligible')::boolean then raise exception 'Fixture eligibility incomplete: %',private.featured_eligibility(tutor);end if;
 perform set_config('request.jwt.claim.sub',other_staff::text,true);execute 'set local role authenticated';
 denied:=false;begin perform public.admin_featured_selection(tutor,'approve',jsonb_build_object('notes','Reviewed all evidence for the rollback-only award.','conflictFree',true,'evidence',jsonb_build_object('reference','ROLLBACK-SUBJECT-DEMONSTRATION'),'endsAt',now()+interval '721 hours'),(award->>'id')::uuid,1);exception when sqlstate '22023' then denied:=true;end;
 if not denied then raise exception 'More than 30 elapsed days accepted.';end if;
 result:=public.admin_featured_selection(tutor,'approve',jsonb_build_object('notes','Reviewed all evidence for the rollback-only award.','conflictFree',true,'evidence',jsonb_build_object('reference','ROLLBACK-SUBJECT-DEMONSTRATION'),'endsAt',now()+interval '24 hours'),(award->>'id')::uuid,1);award:=result#>'{selections,0}';
 if not private.featured_active(tutor) then raise exception 'Reviewed selection did not activate.';end if;
 -- Use the existing subscription cancellation flow; it must not revoke editorial status.
 perform set_config('request.jwt.claim.sub',tutor::text,true);
 quote:=(public.quote_my_subscription_change(free_plan))->'quote';
 if quote->>'action' is distinct from 'cancel' then raise exception 'Expected an actual cancellation quote.';end if;
 perform public.confirm_subscription_quote((quote->>'id')::uuid,gen_random_uuid());
 if not private.featured_active(tutor) then raise exception 'Subscription cancellation removed Featured.';end if;
 execute 'set local role anon';
 if (select is_featured from public.tutor_directory where id=tutor) is distinct from true then raise exception 'Anonymous directory lost the selection.';end if;
 denied:=false;begin perform private.featured_eligibility(tutor);exception when insufficient_privilege then denied:=true;end;
 if not denied then raise exception 'Anonymous caller read private evidence.';end if;
 execute 'reset role';
 update public.profiles set identity_correction_required=true where id=tutor;
 if private.featured_active(tutor) then raise exception 'Changed identity remained eligible.';end if;
 perform private.process_featured_selections(100);
 if (select state from private.featured_selections where id=(award->>'id')::uuid)<>'suspended' then raise exception 'Worker did not suspend changed eligibility.';end if;
 -- The rollback test processes no live awards: there are none before this fixture.
 perform set_config('request.jwt.claim.sub',staff::text,true);execute 'set local role authenticated';
 perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);
 denied:=false;begin perform public.admin_featured_selection(tutor,'read');exception when insufficient_privilege then denied:=true;end;
 if not denied then raise exception 'Staff review did not require MFA.';end if;
 execute 'reset role';
 if not exists(select 1 from private.featured_history where selection_id=(award->>'id')::uuid and action='active') then raise exception 'Selection evidence history missing.';end if;

 -- JOH-32 uses the actual guarded review/queue/renewal functions. Claims are fixture-only, not an Auth login.
 perform set_config('request.jwt.claim.sub',staff::text,true);perform set_config('request.jwt.claims',claims::text,true);execute 'set local role authenticated';
 result:=public.admin_featured_review(tutor,null);award:=result#>'{selections,0}';
 if result#>>'{tutor,user_id}' is distinct from tutor::text or jsonb_array_length(result->'history')=0 then raise exception 'Review did not return scoped evidence and history.';end if;
 quote:=public.admin_featured_queue('suspended','featured-check-'||tutor::text,1);
 if (quote->>'total')::integer<>1 or quote#>>'{items,0,tutorId}' is distinct from tutor::text then raise exception 'Scoped suspended queue was incorrect.';end if;
 denied:=false;begin perform public.admin_renew_featured_selection(tutor,(award->>'id')::uuid,(award->>'version')::integer,jsonb_build_object('reason','subject_demonstration','notes','A fresh review of the current demonstration and training.','conflictFree',false,'evidence',jsonb_build_object('reference','ROLLBACK-FRESH-REVIEW'),'endsAt',now()+interval '48 hours'));exception when insufficient_privilege then denied:=true;end;
 if not denied then raise exception 'Conflicted renewal succeeded.';end if;
 if (public.admin_featured_review(tutor,null)#>>'{selections,0,id}') is distinct from award->>'id' then raise exception 'Failed renewal replaced the previous award.';end if;
 execute 'reset role';update public.profiles set identity_correction_required=false where id=tutor;execute 'set local role authenticated';
 result:=public.admin_renew_featured_selection(tutor,(award->>'id')::uuid,(award->>'version')::integer,jsonb_build_object('reason','subject_demonstration','notes','A fresh review of the current demonstration and training.','conflictFree',true,'evidence',jsonb_build_object('reference','ROLLBACK-FRESH-REVIEW'),'endsAt',now()+interval '48 hours'));
 if result#>>'{selections,0,renewed_from}' is distinct from award->>'id' or not (result->>'publicVisible')::boolean then raise exception 'Fresh renewal linkage or public validity missing.';end if;
 award:=result#>'{selections,0}';quote:=public.admin_featured_queue('expiring','featured-check-'||tutor::text,1);
 if (quote->>'total')::integer<>1 or quote#>>'{items,0,effectiveState}' is distinct from 'expiring' then raise exception 'Expiring queue incorrect.';end if;
 result:=public.admin_featured_decision(tutor,'restrict','{"notes":"Confirmed safety finding reviewed only in this rollback fixture.","decisionReference":"ROLLBACK-CONFIRMED-42","conflictFree":true}',null,null);
 if (result->>'publicVisible')::boolean or result#>>'{selections,0,state}' is distinct from 'suspended' then raise exception 'Confirmed restriction did not affect visibility.';end if;
 result:=public.admin_featured_decision(tutor,'clear_restriction','{"notes":"Confirmed safety decision reviewed and cleared in this rollback fixture.","decisionReference":"ROLLBACK-CLEARED-42","conflictFree":true}',null,null);
 if (result->>'publicVisible')::boolean then raise exception 'Clearing a restriction silently reinstated a selection.';end if;
 perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','aal','aal2','amr',jsonb_build_array(jsonb_build_object('method','totp','timestamp',extract(epoch from now()-interval '8 days')::bigint)))::text,true);
 denied:=false;begin perform public.admin_featured_queue('all','',1);exception when insufficient_privilege then denied:=true;end;
 if not denied then raise exception 'Stale MFA accessed private queue.';end if;
 execute 'reset role';
end;$$;
rollback;
select 'JOH-31 integration plus JOH-32 scoped queues, private evidence/history, failed-renewal rollback, fresh award linkage, expiry classification, confirmed restrictions and stale-MFA checks passed; all fixtures rolled back.' verification;
