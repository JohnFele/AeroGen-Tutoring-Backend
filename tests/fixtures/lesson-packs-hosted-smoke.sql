-- Real schema and RPCs, synthetic users, all changes rolled back.
begin;
set local statement_timeout='40s';
do $$
declare student uuid:=gen_random_uuid();tutor uuid:=gen_random_uuid();subject bigint;actor uuid;starts timestamptz;q jsonb;bought jsonb;replay jsonb;pack uuid;booking uuid;result jsonb;key uuid:=gen_random_uuid();denied boolean;
begin
 if not exists(select 1 from private.deployment_data_binding where singleton and data_environment='sandbox') then raise exception 'Sandbox required';end if;
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data,raw_app_meta_data) values
 (student,'pack-check-'||student||'@example.invalid',now(),'{"firstName":"Pack","lastName":"Student"}','{"provider":"email"}'),
 (tutor,'pack-check-'||tutor||'@example.invalid',now(),'{"firstName":"Pack","lastName":"Tutor"}','{"provider":"email"}');
 update public.profiles set role='tutor' where id=tutor;
 update public.profiles set is_verified=true,profile_setup_pending=false,phone='+2782'||lpad((abs(hashtext(id::text)::bigint)%10000000)::text,7,'0'),location='Johannesburg',curriculum_codes=array['caps-dbe'],teaching_level_codes=array['fet'] where id in(student,tutor);
 insert into public.tutor_profiles(user_id,public_name,bio,qualification,city,province,teaching_modes,hourly_rate,online_hourly_rate,in_person_hourly_rate,is_approved,is_accepting_students)
 values(tutor,'Pack rollback tutor','Rollback-only tutor profile.','Degree','Johannesburg','Gauteng',array['online','in-person'],400,400,400,true,true)
 on conflict(user_id) do update set is_approved=true,is_accepting_students=true,teaching_modes=excluded.teaching_modes,online_hourly_rate=400,in_person_hourly_rate=400;
 select id into strict subject from public.subjects where name='Physical Sciences' and is_active limit 1;
 insert into public.tutor_subjects(tutor_id,subject_id,curriculum_codes) values(tutor,subject,array['caps-dbe']);
 foreach actor in array array[tutor,student] loop
  perform set_config('request.jwt.claim.sub',actor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);execute 'set local role authenticated';
  perform public.save_booking_availability((select jsonb_agg(jsonb_build_object('weekday',d,'start_minute',540,'end_minute',1020)) from generate_series(1,7)d),false);execute 'reset role';
 end loop;
 perform set_config('request.jwt.claim.sub',student::text,true);execute 'set local role authenticated';
 if jsonb_array_length(public.my_lesson_packs()->'packs')<>0 then raise exception 'Unfunded pack balance';end if;
 q:=public.quote_tutor_lesson_pack(tutor,'in-person',60,4)->'quote';
 if (q->>'totalCents')::integer<>160000 or (q->>'discountBps')::integer<>0 then raise exception 'Incorrect R1600 quote';end if;
 bought:=public.confirm_tutor_lesson_pack((q->>'id')::uuid,key);replay:=public.confirm_tutor_lesson_pack((q->>'id')::uuid,key);
 if bought#>>'{receipt,id}'<>replay#>>'{receipt,id}' or bought#>>'{receipt,status}'<>'succeeded' then raise exception 'Purchase replay mismatch';end if;
 pack:=(bought#>>'{packs,0,id}')::uuid;
 starts:=((now() at time zone 'Africa/Johannesburg')::date+7+time '10:00') at time zone 'Africa/Johannesburg';
 booking:=public.request_tutoring_booking(tutor,student,subject,starts,60,'in-person','individual','',null::text);
 execute 'reset role';perform set_config('request.jwt.claim.sub',tutor::text,true);execute 'set local role authenticated';
 result:=public.respond_to_lesson_booking(booking,'accept');execute 'reset role';
 if not exists(select 1 from private.lesson_funds f join public.payments p on p.id=f.payment_id where f.booking_id=booking and f.source='tutor_pack' and p.amount=400 and p.status='paid') then raise exception 'Acceptance did not reserve original-value pack unit';end if;
 perform set_config('request.jwt.claim.sub',student::text,true);execute 'set local role authenticated';
 result:=public.refund_tutor_lesson_pack(pack,gen_random_uuid(),3);
 if (result#>>'{receipt,amount_cents}')::integer<>120000 or (result#>>'{packs,0,reserved}')::integer<>1 then raise exception 'Partial refund mismatch';end if;
 perform public.respond_to_lesson_booking(booking,'cancel');
 result:=public.my_lesson_packs();if (result#>>'{packs,0,available}')::integer<>1 then raise exception 'Cancelled unit not restored';end if;
 result:=public.refund_tutor_lesson_pack(pack,gen_random_uuid(),1);
 if (result#>>'{receipt,amount_cents}')::integer<>40000 then raise exception 'Original-value refund mismatch';end if;
 execute 'reset role';
 if (select amount_cents from private.lesson_refunds where booking_id=booking)<>0 then raise exception 'Double cash refund';end if;
 if exists(select 1 from private.lesson_credit_lots where owner=student) then raise exception 'Pack fabricated legacy credits';end if;
 if has_function_privilege('anon','public.my_lesson_packs()','execute') or has_table_privilege('authenticated','private.tutor_pack_units','insert') then raise exception 'Pack privilege leak';end if;
end;$$;
rollback;
select 'R1600 quote/purchase, idempotency, actual acceptance, original-value unit, R1200 partial refund, cancellation restore, R400 final refund, no duplicate cash or legacy credit, and private access passed; all fixtures rolled back.' verification;
