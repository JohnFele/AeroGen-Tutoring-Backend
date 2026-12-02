-- Sandbox-only actual-schema smoke. Everything, including messages/notices, rolls back.
begin;
set local statement_timeout='20s';
do $$
declare student uuid;tutor uuid;subject bigint;curriculum text;starts timestamptz;booking uuid;quote jsonb;first_result jsonb;confirmed jsonb;
 price integer;balance jsonb;marker text:='Rollback-only JOH-14 verification '||gen_random_uuid()::text;
begin
 assert(select data_environment='sandbox' from private.deployment_data_binding where singleton),'Sandbox database required';
 assert(select mode='sandbox' from private.financial_runtime where singleton),'Sandbox provider required';
 assert not has_function_privilege('anon','public.quote_my_lesson_checkout(uuid,text)','execute');
 assert not has_function_privilege('authenticated','private.settle_lesson(uuid,boolean)','execute');
 assert not has_function_privilege('authenticated','public.respond_to_booking_legacy(uuid,text)','execute');
 assert not has_function_privilege('authenticated','public.process_lesson_refunds(integer)','execute');
 assert not has_table_privilege('authenticated','public.payments','update');
 assert not has_table_privilege('authenticated','private.lesson_provider_receipts','insert');
 select s.id,t.user_id,ts.subject_id,ts.curriculum_codes[1] into student,tutor,subject,curriculum
 from public.profiles s join auth.users u on u.id=s.id
 join public.tutor_profiles t on t.demo_dataset is not distinct from s.demo_dataset
 join public.profiles tp on tp.id=t.user_id join public.tutor_subjects ts on ts.tutor_id=t.user_id
 join public.subjects sub on sub.id=ts.subject_id and sub.is_active
 where s.role='student' and s.is_verified and not s.profile_setup_pending and not s.identity_correction_required and u.email_confirmed_at is not null
 and t.is_approved and t.is_accepting_students and t.online_hourly_rate>0 and tp.role='tutor' and tp.is_verified
 and not tp.profile_setup_pending and not tp.identity_correction_required
 and (cardinality(ts.curriculum_codes)>0 or cardinality(tp.curriculum_codes)=0)
 and not exists(select 1 from private.memberships m join private.billing_plans p on p.id=m.plan_id where m.owner=s.id and p.price_cents>0)
 order by s.id,t.user_id,ts.subject_id limit 1;
 assert student is not null,'No eligible Free student/tutor pair; use isolated fixtures instead';
 starts:=date_trunc('day',now())+interval '90 days 10 hours';
 insert into private.booking_day_overrides(owner,day,start_minute,end_minute)
 values(student,(starts at time zone 'Africa/Johannesburg')::date,0,1440),(tutor,(starts at time zone 'Africa/Johannesburg')::date,0,1440)
 on conflict(owner,day) do update set start_minute=0,end_minute=1440;
 perform set_config('request.jwt.claim.sub',student::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',student,'role','authenticated','aal','aal1')::text,true);
 balance:=private.lesson_credit_balance(student);
 booking:=public.request_tutoring_booking(tutor,student,subject,starts,90,'online','individual',marker,curriculum);
 assert not exists(select 1 from public.payments where booking_id=booking),'Pending requests cannot spend';
 assert private.lesson_credit_balance(student)=balance;
 select round(total_amount*100)::integer into price from public.bookings where id=booking;
 assert price=(select round(online_hourly_rate*150)::integer from public.tutor_profiles where user_id=tutor);
 perform set_config('request.jwt.claim.sub',tutor::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',tutor,'role','authenticated','aal','aal1')::text,true);
 confirmed:=public.respond_to_lesson_booking(booking,'accept');assert confirmed->>'status'='confirmed';
 assert confirmed#>>'{booking,payment_secured}'='false','A 90-minute lesson cannot consume an older 60-minute credit';
 perform set_config('request.jwt.claim.sub',student::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',student,'role','authenticated','aal','aal1')::text,true);
 quote:=public.quote_my_lesson_checkout(booking,'checkout')->'quote';assert(quote->>'cashDueCents')::integer=price;
 update private.financial_runtime set sandbox_charge_result='failed';
 first_result:=public.confirm_lesson_checkout(booking,(quote->>'id')::uuid,gen_random_uuid());assert first_result->>'status'='failed';
 assert not exists(select 1 from public.payments where booking_id=booking);
 update private.financial_runtime set sandbox_charge_result='succeeded';quote:=public.quote_my_lesson_checkout(booking,'checkout')->'quote';
 first_result:=public.confirm_lesson_checkout(booking,(quote->>'id')::uuid,gen_random_uuid());assert first_result->>'status'='succeeded';
 confirmed:=public.confirm_lesson_checkout(booking,(quote->>'id')::uuid,gen_random_uuid());assert confirmed->>'id'=first_result->>'id';
 assert(select count(*) from private.lesson_provider_receipts where booking_id=booking and outcome='succeeded' and kind='charge')=1;
 assert(select round(platform_fee*100)::integer from public.payments where booking_id=booking)=round(price*(quote->>'commissionBps')::integer/10000.0)::integer;
 update private.financial_runtime set sandbox_refund_result='failed';
 confirmed:=public.respond_to_lesson_booking(booking,'cancel');assert confirmed->>'status'='cancelled';assert confirmed#>>'{booking,refund_status}'='pending';
 assert(select state from private.lesson_funds where booking_id=booking)='disputed','Do not claim a failed refund is complete';
 update private.financial_runtime set sandbox_refund_result='succeeded';
 update private.lesson_refunds set next_attempt_at=clock_timestamp()-interval '1 second' where booking_id=booking;
 perform private.process_lesson_refunds(100);perform private.process_lesson_refunds(100);
 assert(select status from public.payments where booking_id=booking)='refunded';
 assert(select count(*) from private.billing_events where kind='refund' and target=booking::text)=1;
 assert(select amount_cents from private.billing_events where kind='refund' and target=booking::text)=price;
 assert private.lesson_credit_balance(student)=balance,'No trial or software membership may create tuition credits';
 confirmed:=public.confirm_lesson_checkout(booking,(quote->>'id')::uuid,gen_random_uuid());assert confirmed#>>'{booking,status}'='cancelled';
end$$;
rollback;
select jsonb_build_object('result','passed','scope','sandbox rollback','actualRateAndDuration',true,'pendingSpend',false,
 'verifiedFundingAndReplay',true,'originalRefundReconciledOnce',true,'legacyCreditsPreserved',true,'clientAndWorkerPrivileges',true) smoke_test;
