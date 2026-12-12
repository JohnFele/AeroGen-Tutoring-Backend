-- Rollback-only real-schema checks. No real users, invitations or funds survive.
begin;
set local statement_timeout='30s';
do $$
declare student uuid:=gen_random_uuid();tutor uuid:=gen_random_uuid();subject bigint;start_time timestamptz;
 key uuid:=gen_random_uuid();series jsonb;replayed jsonb;second uuid;denied boolean;preview jsonb;role_name text;actor uuid;tier_name text;
begin
 if not exists(select 1 from private.deployment_data_binding where singleton and data_environment='sandbox') then raise exception 'Sandbox required.';end if;
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data,raw_app_meta_data) values
 (student,'recurrence-check-'||student||'@example.invalid',now(),'{"firstName":"Recurrence","lastName":"Student"}','{"provider":"email"}'),
 (tutor,'recurrence-check-'||tutor||'@example.invalid',now(),'{"firstName":"Recurrence","lastName":"Tutor"}','{"provider":"email"}');
 update public.profiles set role='tutor' where id=tutor;
 update public.profiles set is_verified=true,profile_setup_pending=false,phone='+2782'||lpad((abs(hashtext(id::text)::bigint)%10000000)::text,7,'0'),location='Johannesburg',curriculum_codes=array['caps-dbe'],teaching_level_codes=array['fet'] where id in(student,tutor);
 insert into public.tutor_profiles(user_id,public_name,bio,qualification,city,province,teaching_modes,hourly_rate,online_hourly_rate,in_person_hourly_rate,is_approved,is_accepting_students)
 values(tutor,'Recurrence test tutor','Rollback-only verified teaching profile.','Degree','Johannesburg','Gauteng',array['online'],200,200,300,true,true)
 on conflict(user_id) do update set public_name=excluded.public_name,is_approved=true,is_accepting_students=true,teaching_modes=excluded.teaching_modes,online_hourly_rate=200,in_person_hourly_rate=300;
 select id into strict subject from public.subjects where name='Physical Sciences' and is_active limit 1;
 insert into public.tutor_subjects(tutor_id,subject_id,curriculum_codes) values(tutor,subject,array['caps-dbe']);
 -- Use the actual availability API so preferences and required parent rows are created together.
 foreach actor in array array[tutor,student] loop
  perform set_config('request.jwt.claim.sub',actor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);execute 'set local role authenticated';
  perform public.save_booking_availability((select jsonb_agg(jsonb_build_object('weekday',d,'start_minute',540,'end_minute',1020)) from generate_series(1,7)d),false);
  execute 'reset role';
 end loop;
 start_time:=((now() at time zone 'Africa/Johannesburg')::date+3+time '10:00') at time zone 'Africa/Johannesburg';
 -- Actual catalogue tiers, not client metadata. The recipient stays Free.
 foreach actor in array array[student,tutor] loop
  update private.memberships set plan_id=(select p.id from private.billing_plans p where p.audience=(select role from public.profiles where id=owner) and p.tier='free' and p.catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)),period_start=null,period_end=null where owner in(student,tutor);
  foreach tier_name in array array['free','pro','premium'] loop
   insert into private.memberships(owner,plan_id,period_start,period_end) select actor,id,now(),now()+interval '30 days' from private.billing_plans where audience=(select role from public.profiles where id=actor) and tier=tier_name and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)
   on conflict(owner) do update set plan_id=excluded.plan_id,period_start=excluded.period_start,period_end=excluded.period_end;
   perform set_config('request.jwt.claim.sub',actor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);execute 'set local role authenticated';
   denied:=false;begin preview:=public.recurring_booking_options(tutor,student,start_time,60,'weekly',2);exception when insufficient_privilege then denied:=true;end;
   if denied is distinct from (tier_name='free') then raise exception 'Weekly preview ignored the initiator tier.';end if;
   denied:=false;begin preview:=public.recurring_booking_options(tutor,student,start_time,60,'daily',2);exception when insufficient_privilege then denied:=true;end;
   if denied is distinct from (tier_name<>'premium') then raise exception 'Daily preview ignored the initiator tier.';end if;
   execute 'reset role';
  end loop;
 end loop;
 -- Free student accepts a Premium tutor's occurrence. Later downgrade preserves it.
 update private.memberships set plan_id=(select id from private.billing_plans where audience='student' and tier='free' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)),period_start=null,period_end=null where owner=student;
 perform set_config('request.jwt.claim.sub',tutor::text,true);execute 'set local role authenticated';
 series:=public.request_recurring_tutoring_booking(tutor,student,subject,start_time,60,'online','individual','',null,'daily',2,key);
 execute 'reset role';update private.memberships set plan_id=(select id from private.billing_plans where audience='tutor' and tier='free' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)),period_start=null,period_end=null where owner=tutor;
 execute 'set local role authenticated';replayed:=public.request_recurring_tutoring_booking(tutor,student,subject,start_time,60,'online','individual','',null,'daily',2,key);
 if replayed<>series then raise exception 'Receipt replay changed an existing series.';end if;
 denied:=false;begin perform public.request_recurring_tutoring_booking(tutor,student,subject,start_time+interval '10 days',60,'online','individual','',null,'daily',2,gen_random_uuid());exception when insufficient_privilege then denied:=true;end;
 if not denied then raise exception 'Downgraded creator extended repeating lessons.';end if;
 execute 'reset role';perform set_config('request.jwt.claim.sub',student::text,true);execute 'set local role authenticated';
 perform public.respond_to_lesson_booking((series->>'id')::uuid,'accept');
 execute 'reset role';select id into second from public.bookings where series_id=(series->>'seriesId')::uuid and series_occurrence=2;
 if not exists(select 1 from public.bookings where id=(series->>'id')::uuid and status='confirmed') or not exists(select 1 from public.bookings where id=second and status='pending') then raise exception 'Occurrences did not accept independently.';end if;
 if exists(select 1 from public.payments where booking_id in((series->>'id')::uuid,second)) then raise exception 'An invitation created unverified funding.';end if;
 execute 'set local role authenticated';perform public.respond_to_lesson_booking(second,'decline');execute 'reset role';
 if not exists(select 1 from public.bookings where id=(series->>'id')::uuid and status='confirmed') then raise exception 'Declining one occurrence cancelled another.';end if;
 if has_table_privilege('authenticated','private.recurring_booking_requests','insert') or has_function_privilege('anon','public.recurring_booking_options(uuid,uuid,timestamptz,integer,text,integer)','execute') then raise exception 'Recurrence privilege leak.';end if;
end;$$;
rollback;
select 'Student/tutor initiator tiers, direct preview/writer checks, Free acceptance, downgrade/replay preservation, independent decline and no unverified funds passed; fixtures rolled back.' verification;
