-- Opt-in private report snapshots. No academic records or subscriptions are changed.
alter function private.feature_policy(text) rename to feature_policy_before_scheduled_reports;
create function private.feature_policy(_feature text) returns jsonb language sql immutable set search_path='' as $$
 select private.feature_policy_before_scheduled_reports(_feature)||case when _feature in ('learning.report.scheduled','tutor.report.scheduled') then '{"ready":true}'::jsonb else '{}'::jsonb end;
$$;
revoke all on function private.feature_policy(text) from public,anon,authenticated,service_role;

create table private.learning_report_schedules(
 id uuid primary key default gen_random_uuid(),owner uuid not null references public.profiles(id) on delete cascade,
 plan_id uuid not null references private.learning_plans(id) on delete cascade,plan_label text not null,
 frequency text not null check(frequency in ('weekly','monthly')),weekday integer not null check(weekday between 0 and 6),
 monthday integer not null check(monthday between 1 and 28),local_time time not null,time_zone text not null,
 enabled boolean not null default true,next_due timestamptz not null,retry_at timestamptz,pause_reason text,
 version integer not null default 1 check(version>0),updated_at timestamptz not null default now(),unique(owner,plan_id)
);
create index learning_report_schedules_due on private.learning_report_schedules(next_due,id) where enabled;
create index learning_report_schedules_plan on private.learning_report_schedules(plan_id);
create table private.learning_report_runs(
 id uuid primary key default gen_random_uuid(),schedule_id uuid not null references private.learning_report_schedules(id) on delete cascade,
 owner uuid not null references public.profiles(id) on delete cascade,plan_id uuid not null references private.learning_plans(id) on delete cascade,
 scheduled_for timestamptz not null,period_from date not null,period_to date not null,
 status text not null check(status in ('pending','ready','failed','blocked')),attempts integer not null default 0,
 snapshot jsonb,notification_id uuid,last_attempt_at timestamptz,error_code text,
 created_at timestamptz not null default now(),expires_at timestamptz not null default (now()+interval '90 days'),
 unique(schedule_id,scheduled_for),check((status='ready')=(snapshot is not null))
);
create index learning_report_runs_owner_history on private.learning_report_runs(owner,created_at desc,id);
create index learning_report_runs_expiry on private.learning_report_runs(expires_at);
create index learning_report_runs_plan on private.learning_report_runs(plan_id);
alter table private.learning_report_schedules enable row level security;
alter table private.learning_report_runs enable row level security;
revoke all on private.learning_report_schedules,private.learning_report_runs from public,anon,authenticated,service_role;

create function private.report_delivery_at(_frequency text,_weekday integer,_monthday integer,_time time,_zone text,_at timestamptz,_next boolean)
 returns timestamptz language plpgsql stable set search_path='' as $$
declare local_day date:=(_at at time zone _zone)::date;chosen date;instant timestamptz;
begin
 if _frequency='weekly' then chosen:=local_day-((extract(dow from local_day)::integer-_weekday+7)%7);
 else chosen:=date_trunc('month',local_day)::date+_monthday-1;end if;
 instant:=(chosen+_time) at time zone _zone;
 if _next and instant<=_at then chosen:=case when _frequency='weekly' then chosen+7 else (chosen+interval '1 month')::date end;
 elsif not _next and instant>_at then chosen:=case when _frequency='weekly' then chosen-7 else (chosen-interval '1 month')::date end;end if;
 return (chosen+_time) at time zone _zone;
end;$$;

create function private.process_learning_reports(_batch integer default 10) returns jsonb language plpgsql security definer set search_path='' as $$
declare saved private.learning_report_schedules;run private.learning_report_runs;context jsonb;body jsonb;slot timestamptz;local_day date;first_day date;last_day date;notice uuid;
 original_sub text:=coalesce(current_setting('request.jwt.claim.sub',true),'');original_claims text:=coalesce(current_setting('request.jwt.claims',true),'{}');
 delivered integer:=0;paused integer:=0;failed integer:=0;code text;
begin
 if _batch is null or _batch not between 1 and 25 then raise exception 'Choose a report batch between 1 and 25.' using errcode='22023';end if;
 begin perform private.assert_platform_available();exception when sqlstate 'PT503' then return jsonb_build_object('ready',0,'paused',0,'failed',0,'maintenance',true);end;
 delete from private.learning_report_runs where id in(select id from private.learning_report_runs where expires_at<=clock_timestamp() order by expires_at limit 500);
 for saved in select * from private.learning_report_schedules where enabled and next_due<=clock_timestamp() and (retry_at is null or retry_at<=clock_timestamp()) order by next_due,id limit _batch for update skip locked loop
  select * into run from private.learning_report_runs where schedule_id=saved.id and scheduled_for=saved.next_due;
  if run.id is null then
   -- Coalesce downtime into the latest completed period, without a backlog of notifications.
   slot:=private.report_delivery_at(saved.frequency,saved.weekday,saved.monthday,saved.local_time,saved.time_zone,clock_timestamp(),false);
   local_day:=(slot at time zone saved.time_zone)::date;
   if saved.frequency='weekly' then first_day:=local_day-7;last_day:=local_day-1;
   else first_day:=(date_trunc('month',local_day)-interval '1 month')::date;last_day:=date_trunc('month',local_day)::date-1;end if;
   insert into private.learning_report_runs(schedule_id,owner,plan_id,scheduled_for,period_from,period_to,status)
    values(saved.id,saved.owner,saved.plan_id,slot,first_day,last_day,'pending') on conflict(schedule_id,scheduled_for) do nothing returning * into run;
   if run.id is null then continue;end if;
   update private.learning_report_schedules set next_due=slot where id=saved.id;
  end if;
  if run.status in ('ready','blocked') then
   update private.learning_report_schedules set next_due=private.report_delivery_at(saved.frequency,saved.weekday,saved.monthday,saved.local_time,saved.time_zone,clock_timestamp(),true),retry_at=null where id=saved.id;continue;
  end if;
  update private.learning_report_runs set attempts=attempts+1,last_attempt_at=clock_timestamp() where id=run.id returning * into run;
  begin
   if exists(select 1 from public.user_notification_preferences where user_id=saved.owner and push_booking_updates=false) then raise exception 'Report notifications are disabled.' using errcode='42501';end if;
   -- Private-only worker: establish exactly this schedule owner's context, never the service tier.
   perform set_config('request.jwt.claim.sub',saved.owner::text,true);perform set_config('request.jwt.claims',jsonb_build_object('sub',saved.owner,'role','authenticated','aal','aal1')::text,true);
   context:=private.scheduled_report_context(saved.plan_id);
   body:=private.my_learning_report(saved.plan_id,run.period_from,run.period_to,'custom')||jsonb_build_object('reportId',run.id,'scheduledFor',run.scheduled_for,'deliveryTimeZone',saved.time_zone);
   perform private.scheduled_report_context(saved.plan_id);
   if body->>'recipientId' is distinct from saved.owner::text then raise exception 'Report recipient changed.' using errcode='42501';end if;
   -- A scheduled service update is not a self-action notification.
   perform set_config('request.jwt.claim.sub','',true);perform set_config('request.jwt.claims','{"role":"service_role"}',true);
   notice:=null;
   insert into public.notifications(user_id,kind,title,body,data) values(saved.owner,'calendar','Your scheduled learning report is ready',
    'Your private dated report is ready. Sign in to view its reporting period and download it. No marks or learner details are included in this notification.',
    jsonb_build_object('event','learning_report_ready','tab','progress','learningView','reports','reportId',run.id)) returning id into notice;
   if notice is null then raise exception 'Delivery preferences have changed.' using errcode='42501';end if;
   update private.learning_report_runs set status='ready',snapshot=body,notification_id=notice,error_code=null where id=run.id;
   update private.learning_report_schedules set next_due=private.report_delivery_at(saved.frequency,saved.weekday,saved.monthday,saved.local_time,saved.time_zone,clock_timestamp(),true),retry_at=null,pause_reason=null where id=saved.id;
   delivered:=delivered+1;
  exception when others then
   code:=sqlstate;
   if code in ('42501','PT404') then
    update private.learning_report_runs set status='blocked',snapshot=null,error_code='access_changed' where id=run.id;
    update private.learning_report_schedules set enabled=false,pause_reason='access_changed',retry_at=null,version=version+1,updated_at=clock_timestamp() where id=saved.id;
    paused:=paused+1;
   else
    update private.learning_report_runs set status='failed',snapshot=null,error_code=case when code='22023' then 'report_too_large' else 'generation_failed' end where id=run.id;
    update private.learning_report_schedules set enabled=run.attempts<3,retry_at=clock_timestamp()+interval '10 minutes',pause_reason=case when run.attempts>=3 then 'generation_failed' end,version=version+1,updated_at=clock_timestamp() where id=saved.id;
    failed:=failed+1;
   end if;
  end;
  perform set_config('request.jwt.claim.sub',original_sub,true);perform set_config('request.jwt.claims',original_claims,true);
 end loop;
 return jsonb_build_object('ready',delivered,'paused',paused,'failed',failed,'maintenance',false);
end;$$;
create function private.scheduled_report_context(_plan uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare context jsonb;actor uuid:=auth.uid();today date:=(clock_timestamp() at time zone 'Africa/Johannesburg')::date;
begin
 if not exists(select 1 from auth.users where id=actor and email_confirmed_at is not null) then raise exception 'Verify your email before using scheduled reports.' using errcode='42501';end if;
 perform private.assert_feature(actor,case when (select role from public.profiles where id=actor)='tutor' then 'tutor.report.scheduled' else 'learning.report.scheduled' end);
 context:=private.learning_report_context(_plan,date_trunc('month',today)::date,(date_trunc('month',today)+interval '1 month - 1 day')::date,'monthly');
 if context#>>'{plan,status}' is distinct from 'active' or context#>>'{plan,readOnly}'='true' then raise exception 'Restore this subject plan and its current sharing permission before scheduling reports.' using errcode='42501';end if;
 return context;
end;$$;
create function private.report_schedule_json(_row private.learning_report_schedules) returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('id',_row.id,'ownerId',_row.owner,'planId',_row.plan_id,'planTitle',_row.plan_label,'frequency',_row.frequency,'weekday',_row.weekday,'monthday',_row.monthday,'time',to_char(_row.local_time,'HH24:MI'),'timeZone',_row.time_zone,'enabled',_row.enabled,'nextDue',_row.next_due,'retryAt',_row.retry_at,'pauseReason',_row.pause_reason,'version',_row.version);
$$;
create function private.my_report_schedules(_plan uuid,_page integer,_report uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.billing_account();saved private.learning_report_schedules;items jsonb;total integer;schedules jsonb;
begin
 if _page is null or _page not between 1 and 10000 then raise exception 'Choose a valid report page.' using errcode='22023';end if;
 select * into saved from private.learning_report_schedules where owner=actor and plan_id=_plan;
 select coalesce(jsonb_agg(private.report_schedule_json(s) order by s.updated_at desc),'[]') into schedules from private.learning_report_schedules s where owner=actor and (_plan is null or plan_id=_plan);
 select count(*) into total from private.learning_report_runs r where r.owner=actor and (_plan is null or r.plan_id=_plan) and (_report is null or r.id=_report) and r.expires_at>clock_timestamp();
 select coalesce(jsonb_agg(to_jsonb(row) order by row."createdAt" desc,row.id),'[]') into items from
  (select r.id,r.owner "ownerId",r.plan_id "planId",s.plan_label "planTitle",r.status,r.period_from "from",r.period_to "to",r.scheduled_for "scheduledFor",r.created_at "createdAt",r.expires_at "expiresAt",r.attempts,r.error_code "errorCode",r.snapshot->>'generatedAt' "generatedAt",r.snapshot->>'dataAsOf' "dataAsOf"
   from private.learning_report_runs r join private.learning_report_schedules s on s.id=r.schedule_id where r.owner=actor and (_plan is null or r.plan_id=_plan) and (_report is null or r.id=_report) and r.expires_at>clock_timestamp()
   order by r.created_at desc,r.id limit 10 offset ((_page-1)*10))row;
 return jsonb_build_object('ownerId',actor,'schedule',case when saved.id is not null then private.report_schedule_json(saved) end,'schedules',schedules,'items',items,'total',total,'page',_page);
end;$$;
create function private.change_my_report_schedule(_plan uuid,_action text,_version integer,_data jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.billing_account();saved private.learning_report_schedules;context jsonb;zone text;
begin
 if _plan is null or _action is null or _action not in ('save','pause','resume','retry') or jsonb_typeof(_data) is distinct from 'object' or octet_length(_data::text)>2000 then raise exception 'Check the report schedule form.' using errcode='22023';end if;
 perform pg_advisory_xact_lock(hashtextextended(actor::text||_plan::text,2929));
 select * into saved from private.learning_report_schedules where owner=actor and plan_id=_plan for update;
 if saved.id is not null and _version is distinct from saved.version then
  if _action='save' and _version is null and saved.enabled and jsonb_build_object('frequency',saved.frequency,'weekday',saved.weekday,'monthday',saved.monthday,'time',to_char(saved.local_time,'HH24:MI'),'timeZone',saved.time_zone)=_data then return private.my_report_schedules(_plan,1,null);end if;
  raise exception 'This schedule changed. Refresh its details before saving.' using errcode='PT409';
 end if;
 if _action<>'save' and saved.id is null then raise exception 'Report schedule unavailable.' using errcode='PT404';end if;
 -- Withdrawal remains possible after expiry, revocation, or an incomplete profile.
 if _action='pause' then
  if _data<>'{}' then raise exception 'Pause does not accept other fields.' using errcode='22023';end if;
  update private.learning_report_schedules set enabled=false,pause_reason='user_paused',retry_at=null,version=version+1,updated_at=clock_timestamp() where id=saved.id;
  return private.my_report_schedules(_plan,1,null);
 end if;
 context:=private.scheduled_report_context(_plan);
 if _action='save' then
  if _data - array['frequency','weekday','monthday','time','timeZone']<>'{}' or _data->>'frequency' is null or _data->>'frequency' not in ('weekly','monthly')
   or coalesce(_data->>'weekday','')!~'^[0-6]$' or coalesce(_data->>'monthday','')!~'^([1-9]|1[0-9]|2[0-8])$' or coalesce(_data->>'time','')!~'^([01][0-9]|2[0-3]):[0-5][0-9]$' then raise exception 'Choose a frequency, valid delivery day and time.' using errcode='22023';end if;
  zone:=_data->>'timeZone';if zone is null or length(zone)>64 or not exists(select 1 from pg_timezone_names where name=zone) then raise exception 'Choose a recognised IANA time zone.' using errcode='22023';end if;
  if saved.id is null and (select count(*) from private.learning_report_schedules where owner=actor)>=100 then raise exception 'Reuse an existing report schedule; this account has reached 100 schedules.' using errcode='22023';end if;
  insert into private.learning_report_schedules(owner,plan_id,plan_label,frequency,weekday,monthday,local_time,time_zone,next_due)
   values(actor,_plan,case when context->>'role'='tutor' then concat_ws(' · ',context#>>'{plan,studentName}',context#>>'{plan,title}') else context#>>'{plan,title}' end,_data->>'frequency',(_data->>'weekday')::integer,(_data->>'monthday')::integer,(_data->>'time')::time,zone,private.report_delivery_at(_data->>'frequency',(_data->>'weekday')::integer,(_data->>'monthday')::integer,(_data->>'time')::time,zone,clock_timestamp(),true))
   on conflict(owner,plan_id) do update set plan_label=excluded.plan_label,frequency=excluded.frequency,weekday=excluded.weekday,monthday=excluded.monthday,local_time=excluded.local_time,time_zone=excluded.time_zone,next_due=excluded.next_due,enabled=true,pause_reason=null,retry_at=null,version=private.learning_report_schedules.version+1,updated_at=clock_timestamp();
 else
  if _data<>'{}' then raise exception 'This action does not accept other fields.' using errcode='22023';end if;
  if _action='retry' then
   if not exists(select 1 from private.learning_report_runs where schedule_id=saved.id and scheduled_for=saved.next_due and status='failed' and last_attempt_at<clock_timestamp()-interval '1 minute') then raise exception 'There is no failed report ready to retry. Wait a minute or refresh.' using errcode='PT409';end if;
   update private.learning_report_runs set attempts=0 where schedule_id=saved.id and scheduled_for=saved.next_due and status='failed';
  end if;
  update private.learning_report_schedules set enabled=true,pause_reason=null,retry_at=null,next_due=case when _action='retry' then next_due else private.report_delivery_at(frequency,weekday,monthday,local_time,time_zone,clock_timestamp(),true) end,version=version+1,updated_at=clock_timestamp() where id=saved.id;
 end if;
 return private.my_report_schedules(_plan,1,null);
end;$$;

create function private.read_my_scheduled_report(_report uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.billing_account();run private.learning_report_runs;context jsonb;
begin
 select * into run from private.learning_report_runs where id=_report and owner=actor and status='ready' and expires_at>clock_timestamp();
 if not found then raise exception 'This report is unavailable or its 90-day retention period has ended.' using errcode='PT404';end if;
 context:=private.scheduled_report_context(run.plan_id);
 if run.snapshot->>'recipientId' is distinct from actor::text or run.snapshot#>>'{plan,id}' is distinct from run.plan_id::text then raise exception 'Report unavailable.' using errcode='42501';end if;
 return jsonb_build_object('snapshot',run.snapshot,'ownerId',actor,'planVersion',context#>'{plan,version}');
end;$$;
create function private.check_scheduled_report_access(_report uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare report jsonb:=private.read_my_scheduled_report(_report);
begin return report-'snapshot';end;$$;
create function public.my_report_schedules(_plan uuid default null,_page integer default 1,_report uuid default null) returns jsonb language sql security invoker set search_path='' as $$select private.my_report_schedules(_plan,_page,_report);$$;
create function public.change_my_report_schedule(_plan uuid,_action text,_version integer,_data jsonb) returns jsonb language sql security invoker set search_path='' as $$select private.change_my_report_schedule(_plan,_action,_version,_data);$$;
create function public.read_my_scheduled_report(_report uuid) returns jsonb language sql security invoker set search_path='' as $$select private.read_my_scheduled_report(_report);$$;
create function public.check_scheduled_report_access(_report uuid) returns jsonb language sql security invoker set search_path='' as $$select private.check_scheduled_report_access(_report);$$;
create function public.process_learning_reports(_batch integer default 10) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.jwt()->>'role' is distinct from 'service_role' then raise exception 'Worker access required.' using errcode='42501';end if;
 return private.process_learning_reports(_batch);
end;$$;
revoke all on function private.report_delivery_at(text,integer,integer,time,text,timestamptz,boolean),private.scheduled_report_context(uuid),private.report_schedule_json(private.learning_report_schedules),private.process_learning_reports(integer),
 private.my_report_schedules(uuid,integer,uuid),private.change_my_report_schedule(uuid,text,integer,jsonb),private.read_my_scheduled_report(uuid),private.check_scheduled_report_access(uuid),
 public.my_report_schedules(uuid,integer,uuid),public.change_my_report_schedule(uuid,text,integer,jsonb),public.read_my_scheduled_report(uuid),public.check_scheduled_report_access(uuid),public.process_learning_reports(integer) from public,anon,authenticated,service_role;
grant execute on function private.my_report_schedules(uuid,integer,uuid),private.change_my_report_schedule(uuid,text,integer,jsonb),private.read_my_scheduled_report(uuid),private.check_scheduled_report_access(uuid),
 public.my_report_schedules(uuid,integer,uuid),public.change_my_report_schedule(uuid,text,integer,jsonb),public.read_my_scheduled_report(uuid),public.check_scheduled_report_access(uuid) to authenticated;
grant execute on function public.process_learning_reports(integer) to service_role;
do $$begin
 if exists(select 1 from pg_extension where extname='pg_cron') then
  perform cron.schedule('aerogen-learning-reports','*/5 * * * *','set statement_timeout=''45s''; select private.process_learning_reports(10)');
 end if;
end$$;
notify pgrst,'reload schema';
