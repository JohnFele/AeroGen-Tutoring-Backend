-- Isolated synthetic accounts and ledger rows; everything rolls back.
begin;
set local statement_timeout='30s';
do $$
declare student uuid:=gen_random_uuid();tutor uuid:=gen_random_uuid();subject bigint;booking uuid;payment uuid;result jsonb;statement jsonb;i integer;gross numeric;fee numeric;fund_state text;denied boolean;
begin
 if not exists(select 1 from private.deployment_data_binding where singleton and data_environment='sandbox') then raise exception 'Sandbox required';end if;
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data,raw_app_meta_data) values
 (student,'economics-check-'||student||'@example.invalid',now(),'{"firstName":"Economics","lastName":"Student"}','{"provider":"email"}'),
 (tutor,'economics-check-'||tutor||'@example.invalid',now(),'{"firstName":"Economics","lastName":"Tutor"}','{"provider":"email"}');
 update public.profiles set role='tutor' where id=tutor;
 update public.profiles set is_verified=true,profile_setup_pending=false,phone='+2782'||lpad((abs(hashtext(id::text)::bigint)%10000000)::text,7,'0'),location='Johannesburg',curriculum_codes=array['caps-dbe'],teaching_level_codes=array['fet'] where id in(student,tutor);
 insert into public.tutor_profiles(user_id,public_name,bio,qualification,city,province,teaching_modes,hourly_rate,online_hourly_rate,in_person_hourly_rate,is_approved,is_accepting_students)
 values(tutor,'Economics test tutor','Rollback-only tutor profile.','Degree','Johannesburg','Gauteng',array['online'],200,200,300,true,true)
 on conflict(user_id) do update set is_approved=true;
 select id into strict subject from public.subjects where name='Physical Sciences' and is_active limit 1;
 for i in 1..5 loop
  gross:=case i when 1 then 4000 when 2 then 6000 when 3 then 1000 when 4 then 500 else 2000 end;
  fee:=case i when 1 then 800 when 2 then 600 when 3 then 150 when 4 then 75 else 300 end;
  fund_state:=case when i<3 then 'released' when i=3 then 'held' when i=4 then 'disputed' else 'refunded' end;
  booking:=gen_random_uuid();payment:=gen_random_uuid();
  insert into public.bookings(id,student_id,tutor_id,subject_id,starts_at,ends_at,status,duration_minutes,hourly_rate,total_amount,teaching_mode)
  values(booking,student,tutor,subject,now()-interval '1 day',now()-interval '23 hours','completed',60,gross,gross,'online');
  insert into public.payments(id,booking_id,payer_id,payee_id,provider,status,amount,platform_fee,currency,paid_at,financial_environment)
  values(payment,booking,student,tutor,'demo',case when i=5 then 'refunded' else 'paid' end,gross,fee,'ZAR',now()-interval '1 day','sandbox');
  insert into private.lesson_funds(booking_id,payment_id,source,state,funded_at,funded_commission_bps,settled_at)
  values(booking,payment,'checkout',fund_state,now()-interval '1 day',round(fee/gross*10000)::integer,case when i<3 then now()-interval '1 day' end);
 end loop;
 insert into private.memberships(owner,plan_id) select tutor,id from private.billing_plans where audience='tutor' and tier='free' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton) on conflict(owner) do update set plan_id=excluded.plan_id,period_start=null,period_end=null;
 insert into private.billing_events(owner,request_id,kind,target,amount_cents,status,financial_environment) values(tutor,gen_random_uuid(),'subscription','previous-tutor-contract',14900,'succeeded','sandbox');
 perform set_config('request.jwt.claim.sub',tutor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);execute 'set local role authenticated';
 result:=public.my_tutor_commission_economics();
 if (result#>>'{totals,releasedCents}')::bigint<>860000 or (result#>>'{totals,heldCents}')::bigint<>85000 or (result#>>'{totals,disputedCents}')::bigint<>42500 then raise exception 'Incorrect fund totals';end if;
 if (result#>>'{period,grossCents}')::bigint<>1000000 or (result#>>'{period,historicalCommissionCents}')::bigint<>140000 or (result#>>'{period,netAfterPaidFeesCents}')::bigint<>845100 then raise exception 'Incorrect period economics';end if;
 if result#>>'{financial,tier}'<>'free' or (result->>'historyCount')::integer<>5 then raise exception 'Wrong owner or financial tier';end if;
 statement:=public.my_tutor_earnings_statement(((now() at time zone 'Africa/Johannesburg')::date-2),((now() at time zone 'Africa/Johannesburg')::date));
 if statement is null then raise exception 'Free statement unavailable';end if;
 execute 'reset role';perform set_config('request.jwt.claim.sub',student::text,true);execute 'set local role authenticated';
 denied:=false;begin perform public.my_tutor_commission_economics();exception when insufficient_privilege then denied:=true;end;
 if not denied then raise exception 'Student read tutor economics';end if;
 execute 'reset role';
 if has_function_privilege('anon','public.my_tutor_commission_economics()','execute') then raise exception 'Anonymous income access';end if;
 if not(public.public_membership_catalogue()?'delivery') then raise exception 'Missing delivery manifest';end if;
end;$$;
rollback;
select 'R10,000, frozen commission, held/released/disputed/refunded, membership fees, Free statement, owner/role checks and catalogue manifest passed; fixtures rolled back.' verification;
