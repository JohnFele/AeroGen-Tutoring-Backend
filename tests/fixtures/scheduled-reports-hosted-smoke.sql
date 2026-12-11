-- Rollback-only sandbox check. Fixture identities, snapshots and notifications never commit.
begin;
do $$
declare actor uuid:=gen_random_uuid();p uuid:=gen_random_uuid();subject bigint;schedule uuid;report uuid;r jsonb;denied boolean;
begin
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data,raw_app_meta_data) values(actor,'scheduled-report-check-'||actor||'@example.invalid',now(),'{"role":"student","firstName":"Report","lastName":"Validation"}','{"provider":"email"}');
 update public.profiles set phone='+27820000001',location='Verification fixture',profile_setup_pending=false,is_verified=true where id=actor;
 insert into private.learner_age_profiles(student_id,birth_date) values(actor,'2000-01-01');
 insert into private.learning_clearances(student_id,basis,recorded_by) values(actor,'adult_declaration',actor);
 insert into private.memberships(owner,plan_id,period_start,period_end) select actor,id,now(),now()+interval '30 days' from private.billing_plans where audience='student' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton);
 select id into subject from public.subjects order by id limit 1;
 insert into private.learning_plans(id,student_id,subject_id,title,context,review_date,skills) values(p,actor,subject,'Scheduled report verification','Rollback-only context',current_date+30,'[]');
 perform set_config('request.jwt.claim.sub',actor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);execute 'set local role authenticated';
 r:=public.change_my_report_schedule(p,'save',null,'{"frequency":"weekly","weekday":1,"monthday":1,"time":"08:00","timeZone":"Africa/Johannesburg"}');
 schedule:=(r#>>'{schedule,id}')::uuid;
 if schedule is null or r#>>'{schedule,enabled}'<>'true' then raise exception 'Schedule was not saved.';end if;
 denied:=false;begin perform public.process_learning_reports(1);exception when sqlstate '42501' then denied:=true;end;
 if not denied then raise exception 'An ordinary user invoked the worker.';end if;
 execute 'reset role';
 -- This uncommitted fixture sorts first and remains invisible to the real cron worker.
 update private.learning_report_schedules set next_due='1901-01-01' where id=schedule;
 r:=private.process_learning_reports(1);
 if (r->>'ready')::integer<>1 then raise exception 'Scheduled generation/delivery failed: %',r;end if;
 select id into report from private.learning_report_runs where schedule_id=schedule and status='ready';
 if (select count(*) from public.notifications where user_id=actor and data->>'reportId'=report::text)<>1 then raise exception 'Missing or duplicate delivery.';end if;
 r:=private.process_learning_reports(1);
 if (select count(*) from private.learning_report_runs where schedule_id=schedule)<>1 then raise exception 'Duplicate snapshot.';end if;
 perform set_config('request.jwt.claim.sub',actor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);execute 'set local role authenticated';
 r:=public.read_my_scheduled_report(report);
 if r#>>'{snapshot,recipientId}'<>actor::text or r#>>'{snapshot,plan,id}'<>p::text then raise exception 'Wrong private snapshot recipient or plan.';end if;
 execute 'reset role';
 update private.memberships set plan_id=(select id from private.billing_plans where audience='student' and tier='free' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)) where owner=actor;
 execute 'set local role authenticated';denied:=false;
 begin perform public.read_my_scheduled_report(report);exception when sqlstate '42501' then denied:=true;end;
 if not denied then raise exception 'Downgraded recipient retained report access.';end if;
 execute 'reset role';
 update private.learning_report_schedules set local_time=local_time+interval '1 minute',next_due='1901-01-01' where id=schedule;
 r:=private.process_learning_reports(1);
 if (r->>'paused')::integer<>1 or exists(select 1 from private.learning_report_schedules where id=schedule and enabled) then raise exception 'Downgraded queued schedule did not pause.';end if;
end;
$$;
rollback;
select 'Scheduled snapshot, private delivery, deduplication, worker denial, downgrade delivery denial and queue pause passed; all fixtures rolled back.' as verification;
