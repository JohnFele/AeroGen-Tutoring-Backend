-- JOH-23: learner-owned preparation. No assessed evidence or bookings are created here.
alter function private.feature_policy(text) rename to feature_policy_before_exam_planner;
create function private.feature_policy(_feature text) returns jsonb language sql immutable set search_path='' as $$
 select private.feature_policy_before_exam_planner(_feature)||case when _feature='learning.examPlanner' then '{"ready":true}'::jsonb else '{}'::jsonb end;
$$;
create table private.exam_plans(
 id uuid primary key default gen_random_uuid(),owner uuid not null references public.profiles(id) on delete cascade,
 plan_id uuid not null references private.learning_plans(id) on delete cascade,
 title text not null check(length(btrim(title)) between 3 and 160),kind text not null check(kind in ('exam','review')),
 exam_date date not null check(isfinite(exam_date)),exam_time time,study_start date not null check(isfinite(study_start)),
 daily_minutes integer not null check(daily_minutes between 15 and 240),topics uuid[] not null default '{}',
 reminders boolean not null default false,reminder_days integer not null default 1 check(reminder_days in (0,1,3,7)),
 status text not null default 'active' check(status in ('active','archived')),version integer not null default 1,
 created_at timestamptz not null default now(),updated_at timestamptz not null default now(),check(study_start<=exam_date)
);
create index exam_owner_date on private.exam_plans(owner,status,exam_date,id);
create index exam_reminder_candidates on private.exam_plans(exam_date,owner) where status='active' and reminders;
create index exam_linked_plan on private.exam_plans(plan_id);
alter table private.study_checklist_items add column exam_id uuid references private.exam_plans(id) on delete set null,
 add column estimated_minutes integer not null default 30 check(estimated_minutes between 15 and 180);
create index checklist_exam on private.study_checklist_items(exam_id) where exam_id is not null;
create table private.exam_plan_requests(owner uuid not null references public.profiles(id) on delete cascade,id uuid not null,
 intent jsonb not null,exam_id uuid not null references private.exam_plans(id) on delete cascade,created_at timestamptz not null default now(),primary key(owner,id));
create index exam_request_time on private.exam_plan_requests(owner,created_at desc);
create table private.exam_reminder_days(owner uuid not null references public.profiles(id) on delete cascade,day date not null,
 exam_ids uuid[] not null,notification_id uuid references public.notifications(id) on delete set null,created_at timestamptz not null default now(),primary key(owner,day));
alter table private.exam_plans enable row level security;
alter table private.exam_plan_requests enable row level security;
alter table private.exam_reminder_days enable row level security;
revoke all on private.exam_plans,private.exam_plan_requests,private.exam_reminder_days from public,anon,authenticated,service_role;

create function private.exam_deadline(_exam private.exam_plans) returns timestamptz language sql stable set search_path='' as $$
 select (_exam.exam_date+coalesce(_exam.exam_time,time '23:59:59')) at time zone 'Africa/Johannesburg';
$$;
create function private.exam_reminder_at(_exam private.exam_plans) returns timestamptz language sql stable set search_path='' as $$
 select least(((_exam.exam_date-_exam.reminder_days)+time '09:00') at time zone 'Africa/Johannesburg',private.exam_deadline(_exam)-interval '1 hour');
$$;
create function private.exam_day_load(_owner uuid,_day date,_exclude uuid) returns integer language sql stable set search_path='' as $$
 select coalesce((select sum(estimated_minutes) from private.study_checklist_items where owner=_owner and status='open' and due_date=_day and (_exclude is null or exam_id is distinct from _exclude)),0)::integer+
 coalesce((select sum(coalesce(duration_minutes,60)) from public.bookings where student_id=_owner and status='confirmed' and starts_at>=(_day::timestamp at time zone 'Africa/Johannesburg') and starts_at<((_day+1)::timestamp at time zone 'Africa/Johannesburg')),0)::integer;
$$;
create function private.exam_plan_json(_exam private.exam_plans) returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('id',_exam.id,'ownerId',_exam.owner,'planId',_exam.plan_id,'planTitle',p.title,'education',p.education_snapshot,
 'title',_exam.title,'kind',_exam.kind,'examDate',_exam.exam_date,'examTime',to_char(_exam.exam_time,'HH24:MI'),'studyStart',_exam.study_start,
 'dailyMinutes',_exam.daily_minutes,'reminders',_exam.reminders,'reminderDays',_exam.reminder_days,'reminderAt',private.exam_reminder_at(_exam),
 'status',_exam.status,'version',_exam.version,'timeZone','Africa/Johannesburg','editable',p.status='active' and private.exam_deadline(_exam)>clock_timestamp(),
 'topics',coalesce((select jsonb_agg(private.study_checklist_item(i)||jsonb_build_object('taskId',i.id,'minutes',i.estimated_minutes) order by n)
  from unnest(_exam.topics) with ordinality keys(key,n) join private.study_checklist_items i on i.id=key and i.owner=_exam.owner),'[]'::jsonb),
 'lastReminderAt',(select max(d.created_at) from private.exam_reminder_days d where d.owner=_exam.owner and _exam.id=any(d.exam_ids)))
 from private.learning_plans p where p.id=_exam.plan_id and p.student_id=_exam.owner;
$$;

create function private.preview_exam_schedule(_exam uuid,_data jsonb,_suggest boolean) returns jsonb language plpgsql set search_path='' as $$
declare actor uuid:=auth.uid();saved private.exam_plans;existing private.study_checklist_items;selected_plan uuid;selected_goal uuid;task_id uuid;
 today date:=(clock_timestamp() at time zone 'Africa/Johannesburg')::date;exam_date date;study_start date;exam_time time;chosen date;topic jsonb;normalized jsonb:='[]';
 task_title text;next_action text;minutes integer;budget integer;days jsonb;warnings jsonb;key text;base_loads jsonb;
begin
 if not exists(select 1 from public.profiles where id=actor and role='student') then raise exception 'Use your own learner account.' using errcode='42501';end if;
 perform private.assert_platform_available();perform private.assert_feature(actor,'learning.examPlanner');
 if jsonb_typeof(_data) is distinct from 'object' or octet_length(_data::text)>40000 or _suggest is null then raise exception 'Check the exam form.' using errcode='22023';end if;
 for key in select jsonb_object_keys(_data) loop
  if key not in ('planId','title','kind','examDate','examTime','studyStart','dailyMinutes','reminders','reminderDays','topics','reviewedSchedule','acknowledgeWorkload') then raise exception 'Unknown exam field.' using errcode='22023';end if;
 end loop;
 if _exam is not null then
  select * into saved from private.exam_plans where id=_exam and owner=actor;
  if not found then raise exception 'Exam plan unavailable.' using errcode='PT404';end if;
 end if;
 begin
  selected_plan:=(_data->>'planId')::uuid;exam_date:=private.learning_date(_data,'examDate');study_start:=private.learning_date(_data,'studyStart');
  if coalesce(_data->>'examTime','')<>'' then
   if (_data->>'examTime')!~'^([01][0-9]|2[0-3]):[0-5][0-9]$' then raise exception 'Choose a valid local exam time.' using errcode='22023';end if;
   exam_time:=(_data->>'examTime')::time;
  end if;
 exception when invalid_text_representation or datetime_field_overflow or invalid_datetime_format then raise exception 'Choose valid dates, time and a saved plan.' using errcode='22023';end;
 if not exists(select 1 from private.learning_plans where id=selected_plan and student_id=actor and status='active') then raise exception 'Choose your own active subject plan or module.' using errcode='PT409';end if;
 if exam_date<today or exam_date>today+730 or study_start<today or study_start>exam_date or exam_date-study_start>365
  or (exam_date+coalesce(exam_time,time '23:59:59')) at time zone 'Africa/Johannesburg'<=clock_timestamp() then raise exception 'Choose a future exam/review and a study window from today, at most one year long.' using errcode='22023';end if;
 task_title:=private.learning_text(_data,'title',3,160);
 budget:=private.learning_number(_data,'dailyMinutes',15,240,true);
 if _data->>'kind' not in ('exam','review') or _data->>'kind' is null or jsonb_typeof(_data->'reminders') is distinct from 'boolean'
  or coalesce(_data->>'reminderDays','') not in ('0','1','3','7') or jsonb_typeof(_data->'topics') is distinct from 'array'
  or jsonb_array_length(_data->'topics') not between 1 and 20 then raise exception 'Choose the event type, reminder choice and 1–20 topics.' using errcode='22023';end if;
 if (_data->>'reminders')::boolean and exam_date-(_data->>'reminderDays')::integer<today then raise exception 'That reminder date has passed. Choose a shorter lead time or turn reminders off.' using errcode='22023';end if;
 select jsonb_object_agg(day::date::text,private.exam_day_load(actor,day::date,_exam)) into base_loads
  from generate_series(study_start::timestamp,exam_date::timestamp,interval '1 day')d(day);
 for topic in select value from jsonb_array_elements(_data->'topics') loop
  if jsonb_typeof(topic) is distinct from 'object' or exists(select 1 from jsonb_object_keys(topic) k where k not in ('taskId','goalId','title','nextAction','minutes','dueDate')) then raise exception 'Check the topic fields.' using errcode='22023';end if;
  begin selected_goal:=(topic->>'goalId')::uuid;task_id:=nullif(topic->>'taskId','')::uuid;
  exception when invalid_text_representation then raise exception 'Choose a valid saved goal.' using errcode='22023';end;
  existing:=null;
  if task_id is not null then
   select * into existing from private.study_checklist_items where id=task_id and owner=actor and exam_id=_exam;
   if not found then raise exception 'This topic does not belong to your exam plan.' using errcode='PT404';end if;
   if normalized @> jsonb_build_array(jsonb_build_object('taskId',task_id)) then raise exception 'Each topic can appear only once.' using errcode='22023';end if;
  end if;
  task_title:=private.learning_text(topic,'title',3,160);next_action:=private.learning_text(topic,'nextAction',10,1000);minutes:=private.learning_number(topic,'minutes',15,180,true);
  if existing.id is not null and existing.status<>'open' then
   if (existing.plan_id,existing.goal_id,existing.title,existing.next_action,existing.estimated_minutes,existing.due_date::text) is distinct from (selected_plan,selected_goal,task_title,next_action,minutes,topic->>'dueDate') then raise exception 'Keep completed or archived practice unchanged.' using errcode='PT409';end if;
   chosen:=existing.due_date;
  else
   if not exists(select 1 from private.learning_goals where id=selected_goal and plan_id=selected_plan and status='active' and active_revision is not null and achieved_at is null) then raise exception 'Choose an active goal in this exam subject plan.' using errcode='PT409';end if;
   if _suggest or coalesce(topic->>'dueDate','')='' then
    select day into chosen from generate_series(study_start::timestamp,exam_date::timestamp,interval '1 day') d(day)
     order by coalesce((base_loads->>day::date::text)::integer,0)+coalesce((select sum((v->>'minutes')::integer) from jsonb_array_elements(normalized)v where v->>'dueDate'=day::date::text),0),day limit 1;
   else
    begin chosen:=private.learning_date(topic,'dueDate');exception when datetime_field_overflow or invalid_datetime_format then raise exception 'Choose a valid practice date.' using errcode='22023';end;
   end if;
   if chosen>exam_date or (chosen<study_start and chosen is distinct from existing.due_date) then raise exception 'Practice dates must fall within the study window and before the exam/review.' using errcode='22023';end if;
  end if;
  normalized:=normalized||jsonb_build_array(jsonb_build_object('taskId',task_id,'goalId',selected_goal,'title',task_title,'nextAction',next_action,'minutes',minutes,'dueDate',chosen));
 end loop;
 if _exam is not null and exists(select 1 from private.study_checklist_items i where i.id=any(saved.topics)
  and not exists(select 1 from jsonb_array_elements(normalized)t where t->>'taskId'=i.id::text)) then raise exception 'Keep saved topics in the plan history. Archive unwanted practice from the checklist.' using errcode='PT409';end if;
 select coalesce(jsonb_agg(jsonb_build_object('date',schedule_date,'minutes',load,'limit',budget) order by schedule_date),'[]'),
  coalesce(jsonb_agg(format('%s: %s study/lesson minutes exceed your %s-minute daily budget.',schedule_date,load,budget) order by schedule_date) filter(where load>budget),'[]') into days,warnings
  from (select (t->>'dueDate')::date as schedule_date,private.exam_day_load(actor,(t->>'dueDate')::date,_exam)+sum((t->>'minutes')::integer) load
   from jsonb_array_elements(normalized)t where not exists(select 1 from private.study_checklist_items i where i.id::text=t->>'taskId' and i.status<>'open') group by t->>'dueDate')workload;
 return jsonb_build_object('ownerId',actor,'timeZone','Africa/Johannesburg','days',days,'warnings',warnings,'payload',_data||jsonb_build_object('topics',normalized));
end;
$$;

create function private.my_exam_planner(_status text,_page integer,_exam uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();rows jsonb;total integer;
begin
 if not exists(select 1 from public.profiles where id=actor and role='student') then raise exception 'Use your own learner account.' using errcode='42501';end if;
 perform private.assert_platform_available();perform private.assert_feature(actor,'learning.core');perform private.reconcile_learning_capacity(actor);
 if _status is null or _status not in ('active','archived','all') or _page is null or _page not between 1 and 10000 then raise exception 'Choose a valid exam view.' using errcode='22023';end if;
 if _exam is not null and not exists(select 1 from private.exam_plans where id=_exam and owner=actor) then raise exception 'Exam plan unavailable.' using errcode='PT404';end if;
 select count(*) into total from private.exam_plans where owner=actor and (_status='all' or status=_status) and (_exam is null or id=_exam);
 select coalesce(jsonb_agg(private.exam_plan_json(e) order by e.exam_date,e.id),'[]') into rows from(select * from private.exam_plans
  where owner=actor and (_status='all' or status=_status) and (_exam is null or id=_exam) order by exam_date,id limit 10 offset (_page-1)*10)e;
 return jsonb_build_object('ownerId',actor,'access',private.feature_decision(actor,'learning.examPlanner'),'items',rows,'options',private.my_study_checklist('open',1)->'options',
  'page',_page,'pageSize',10,'total',total,'today',(clock_timestamp() at time zone 'Africa/Johannesburg')::date,'timeZone','Africa/Johannesburg');
end;
$$;

create function private.exam_receipt(_exam private.exam_plans) returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('ownerId',_exam.owner,'exam',private.exam_plan_json(_exam),
 'counts',(select jsonb_build_object('active',count(*) filter(where status='active'),'archived',count(*) filter(where status='archived'),'all',count(*)) from private.exam_plans where owner=_exam.owner),
 'changedTasks',coalesce((select jsonb_agg(private.study_checklist_item(i)) from private.study_checklist_items i where i.exam_id=_exam.id),'[]'),
 'checklistCounts',(select jsonb_build_object('open',count(*) filter(where status='open'),'completed',count(*) filter(where status='completed'),'archived',count(*) filter(where status='archived'),'all',count(*)) from private.study_checklist_items where owner=_exam.owner));
$$;
create function private.change_my_exam_planner(_action text,_exam uuid,_version integer,_request uuid,_data jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();saved private.exam_plans;previous private.exam_plan_requests;intent jsonb;preview jsonb;topic jsonb;
 task private.study_checklist_items;receipt jsonb;keys uuid[]:='{}';selected uuid;
begin
 perform private.assert_platform_available();perform 1 from public.profiles where id=actor and role='student' for update;
 if not found then raise exception 'Use your own learner account.' using errcode='42501';end if;
 perform private.learning_quota_lock(actor);perform private.reconcile_learning_capacity(actor);perform private.assert_feature(actor,'learning.examPlanner');
 if _request is null or _action is null or _action not in ('create','edit','archive','restore') or jsonb_typeof(_data) is distinct from 'object' or octet_length(_data::text)>40000 then raise exception 'Check the exam form.' using errcode='22023';end if;
 intent:=jsonb_build_array(_action,_exam,_version,_data);
 select * into previous from private.exam_plan_requests where owner=actor and id=_request;
 if found then
  if previous.intent is distinct from intent then raise exception 'This request key has already been used.' using errcode='PT409';end if;
  select * into saved from private.exam_plans where id=previous.exam_id;return private.exam_receipt(saved);
 end if;
 if (select count(*) from private.exam_plan_requests where owner=actor and created_at>clock_timestamp()-interval '1 minute')>=30 then raise exception 'Wait a minute before saving more exam plans.' using errcode='PT429';end if;
 if _action='create' then
  if _exam is not null or _version is not null then raise exception 'A new exam cannot replace an existing one.' using errcode='22023';end if;
  if (select count(*) from private.exam_plans where owner=actor and status='active')>=100 then raise exception 'Archive an older exam before adding more.' using errcode='PT429';end if;
 else
  select * into saved from private.exam_plans where id=_exam and owner=actor for update;
  if not found then raise exception 'Exam plan unavailable.' using errcode='PT404';end if;
  if saved.version is distinct from _version or _version>=2147483647 then raise exception 'This exam plan changed. Refresh and try again.' using errcode='PT409';end if;
 end if;
 if _action in ('create','edit') then
  if _action='edit' and saved.status<>'active' then raise exception 'Restore this exam plan before editing.' using errcode='PT409';end if;
  preview:=private.preview_exam_schedule(_exam,_data,false);
  if _data->'reviewedSchedule' is distinct from 'true'::jsonb then raise exception 'Review the suggested dates before saving.' using errcode='PT409';end if;
  if jsonb_array_length(preview->'warnings')>0 and _data->'acknowledgeWorkload' is distinct from 'true'::jsonb then raise exception 'Review the workload warnings and confirm or adjust the schedule.' using errcode='PT409';end if;
  if _action='create' then
   insert into private.exam_plans(owner,plan_id,title,kind,exam_date,exam_time,study_start,daily_minutes,reminders,reminder_days)
    values(actor,(_data->>'planId')::uuid,btrim(_data->>'title'),_data->>'kind',(_data->>'examDate')::date,nullif(_data->>'examTime','')::time,
     (_data->>'studyStart')::date,(_data->>'dailyMinutes')::integer,(_data->>'reminders')::boolean,(_data->>'reminderDays')::integer) returning * into saved;
  else
   update private.exam_plans set plan_id=(_data->>'planId')::uuid,title=btrim(_data->>'title'),kind=_data->>'kind',exam_date=(_data->>'examDate')::date,
    exam_time=nullif(_data->>'examTime','')::time,study_start=(_data->>'studyStart')::date,daily_minutes=(_data->>'dailyMinutes')::integer,
    reminders=(_data->>'reminders')::boolean,reminder_days=(_data->>'reminderDays')::integer,version=version+1,updated_at=clock_timestamp() where id=saved.id returning * into saved;
  end if;
  for topic in select value from jsonb_array_elements(preview#>'{payload,topics}') loop
   selected:=nullif(topic->>'taskId','')::uuid;
   if selected is null then
    receipt:=private.change_study_checklist_before_exam('create',null,null,gen_random_uuid(),jsonb_build_object('planId',saved.plan_id,'goalId',topic->>'goalId','title',topic->>'title','nextAction',topic->>'nextAction','dueDate',topic->>'dueDate'));
    selected:=(receipt#>>'{item,id}')::uuid;
   else
    select * into task from private.study_checklist_items where id=selected and exam_id=saved.id and owner=actor;
    if task.status='open' then
     -- Updating an existing overdue task can retain its original date.
     receipt:=private.change_study_checklist_before_exam('edit',task.id,task.version,gen_random_uuid(),jsonb_build_object('planId',saved.plan_id,'goalId',topic->>'goalId','title',topic->>'title','nextAction',topic->>'nextAction','dueDate',topic->>'dueDate'));
    end if;
   end if;
   update private.study_checklist_items set exam_id=saved.id,estimated_minutes=(topic->>'minutes')::integer where id=selected;
   keys:=array_append(keys,selected);
  end loop;
  update private.exam_plans set topics=keys where id=saved.id returning * into saved;
 else
  if _data<>'{}' then raise exception 'This action does not accept extra event fields.' using errcode='22023';end if;
  if (_action='archive' and saved.status<>'active') or (_action='restore' and saved.status<>'archived') then raise exception 'Refresh the exam plan before changing its status.' using errcode='PT409';end if;
  if _action='restore' then
   if (select count(*) from private.exam_plans where owner=actor and status='active')>=100 then raise exception 'Archive an older exam before restoring more.' using errcode='PT429';end if;
   if private.exam_deadline(saved)<=clock_timestamp() or not exists(select 1 from private.learning_plans where id=saved.plan_id and student_id=actor and status='active') then raise exception 'Restore the subject plan and choose an upcoming exam date first.' using errcode='PT409';end if;
   -- Restoration does not revive practice tasks or fabricate a new schedule.
  end if;
  update private.exam_plans set status=case when _action='archive' then 'archived' else 'active' end,version=version+1,updated_at=clock_timestamp() where id=saved.id returning * into saved;
  if _action='archive' then
   update private.study_checklist_items set status='archived',prior_status=status,archived_at=clock_timestamp(),version=version+1,updated_at=clock_timestamp() where exam_id=saved.id and status='open';
  end if;
 end if;
 insert into private.exam_plan_requests(owner,id,intent,exam_id) values(actor,_request,intent,saved.id);
 return private.exam_receipt(saved);
end;
$$;

-- Keep the original validated checklist writer private for transactional exam updates.
alter function private.change_my_study_checklist(text,uuid,integer,uuid,jsonb) rename to change_study_checklist_before_exam;
create function private.change_my_study_checklist(_action text,_item uuid,_version integer,_request uuid,_data jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if _action='edit' and exists(select 1 from private.study_checklist_items where id=_item and owner=auth.uid() and exam_id is not null) then raise exception 'Edit this topic in the exam planner to keep its schedule consistent.' using errcode='PT409';end if;
 if _action='restore' and exists(select 1 from private.study_checklist_items i join private.exam_plans e on e.id=i.exam_id where i.id=_item and i.owner=auth.uid() and e.status='archived') then raise exception 'Restore this exam plan before restoring its practice.' using errcode='PT409';end if;
 if _action='restore' and exists(select 1 from private.study_checklist_items where id=_item and owner=auth.uid() and exam_id is not null) then perform private.assert_feature(auth.uid(),'learning.examPlanner');end if;
 return private.change_study_checklist_before_exam(_action,_item,_version,_request,_data);
end;
$$;
alter function private.study_checklist_item(private.study_checklist_items) rename to study_checklist_item_before_exam;
create function private.study_checklist_item(_item private.study_checklist_items) returns jsonb language sql stable set search_path='' as $$
 select private.study_checklist_item_before_exam(_item)||jsonb_build_object('examId',_item.exam_id,'estimatedMinutes',_item.estimated_minutes);
$$;

create function public.my_exam_planner(_status text default 'active',_page integer default 1,_exam uuid default null) returns jsonb language sql security invoker set search_path='' as $$select private.my_exam_planner(_status,_page,_exam);$$;
create function private.preview_my_exam_schedule(_exam uuid,_data jsonb,_suggest boolean) returns jsonb language sql security definer set search_path='' as $$select private.preview_exam_schedule(_exam,_data,_suggest);$$;
create function public.preview_my_exam_schedule(_exam uuid,_data jsonb,_suggest boolean default true) returns jsonb language sql security invoker set search_path='' as $$select private.preview_my_exam_schedule(_exam,_data,_suggest);$$;
create function public.change_my_exam_planner(_action text,_exam uuid,_version integer,_request uuid,_data jsonb) returns jsonb language sql security invoker set search_path='' as $$select private.change_my_exam_planner(_action,_exam,_version,_request,_data);$$;
revoke all on function private.feature_policy(text),private.exam_deadline(private.exam_plans),private.exam_reminder_at(private.exam_plans),private.exam_day_load(uuid,date,uuid),
 private.exam_plan_json(private.exam_plans),private.preview_exam_schedule(uuid,jsonb,boolean),private.exam_receipt(private.exam_plans),
 private.change_study_checklist_before_exam(text,uuid,integer,uuid,jsonb),private.change_my_study_checklist(text,uuid,integer,uuid,jsonb),private.study_checklist_item(private.study_checklist_items),
 private.my_exam_planner(text,integer,uuid),private.preview_my_exam_schedule(uuid,jsonb,boolean),private.change_my_exam_planner(text,uuid,integer,uuid,jsonb),
 public.my_exam_planner(text,integer,uuid),public.preview_my_exam_schedule(uuid,jsonb,boolean),public.change_my_exam_planner(text,uuid,integer,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.change_my_study_checklist(text,uuid,integer,uuid,jsonb),private.my_exam_planner(text,integer,uuid),private.preview_my_exam_schedule(uuid,jsonb,boolean),private.change_my_exam_planner(text,uuid,integer,uuid,jsonb),
 public.my_exam_planner(text,integer,uuid),public.preview_my_exam_schedule(uuid,jsonb,boolean),public.change_my_exam_planner(text,uuid,integer,uuid,jsonb) to authenticated;

create function private.process_exam_reminders(_batch integer default 100) returns jsonb language plpgsql security definer set search_path='' as $$
declare account record;today date:=(clock_timestamp() at time zone 'Africa/Johannesburg')::date;
 due uuid[];notification uuid;delivered integer:=0;exam_count integer:=0;
begin
 if _batch is null or _batch not between 1 and 500 then raise exception 'Choose a reminder batch between 1 and 500.' using errcode='22023';end if;
 -- Pause during maintenance, and never use a worker credential as a recipient entitlement.
 begin perform private.assert_platform_available();exception when sqlstate 'PT503' then return jsonb_build_object('notifications',0,'paused',true);end;
 for account in select p.id from public.profiles p where p.role='student'
  and not exists(select 1 from private.exam_reminder_days d where d.owner=p.id and d.day=today)
  and not exists(select 1 from public.user_notification_preferences pref where pref.user_id=p.id and pref.push_booking_updates=false)
  and exists(select 1 from private.exam_plans e join private.learning_plans lp on lp.id=e.plan_id and lp.student_id=p.id and lp.status='active'
   where e.owner=p.id and e.status='active' and e.reminders and e.exam_date between today and today+7
    and private.exam_reminder_at(e)<=clock_timestamp() and private.exam_reminder_at(e)>clock_timestamp()-interval '24 hours' and private.exam_deadline(e)>clock_timestamp()
    and exists(select 1 from private.study_checklist_items i join private.learning_goals g on g.id=i.goal_id
     where i.id=any(e.topics) and i.owner=p.id and i.status='open' and g.status='active' and g.achieved_at is null))
  -- Exclude ineligible owners before LIMIT so paused records cannot starve the queue.
  and coalesce((private.feature_decision(p.id,'learning.examPlanner')->>'allowed')::boolean,false)
  order by p.id limit _batch for update of p skip locked loop
  perform private.learning_quota_lock(account.id);
  if not coalesce((private.feature_decision(account.id,'learning.examPlanner')->>'allowed')::boolean,false) then continue;end if;
  select array_agg(e.id order by e.exam_date,e.id) into due from (select e.* from private.exam_plans e join private.learning_plans p on p.id=e.plan_id
   where e.owner=account.id and p.student_id=account.id and p.status='active' and e.status='active' and e.reminders
    and private.exam_reminder_at(e)<=clock_timestamp() and private.exam_reminder_at(e)>clock_timestamp()-interval '24 hours' and private.exam_deadline(e)>clock_timestamp()
    and exists(select 1 from private.study_checklist_items i join private.learning_goals g on g.id=i.goal_id
     where i.id=any(e.topics) and i.owner=account.id and i.status='open' and g.status='active' and g.achieved_at is null)
   order by e.exam_date,e.id limit 100)e;
  if coalesce(cardinality(due),0)=0 then continue;end if;
  insert into public.notifications(user_id,kind,title,body,data) values(account.id,'calendar','Your exam preparation reminder',
   format('%s upcoming exam/review plan(s) have practice to revisit. Open your planner, check the dates and choose one manageable next step. This is a study reminder, not a prediction of your results.',cardinality(due)),
   jsonb_build_object('event','exam_reminder','tab','progress','learningView','exams','examId',case when cardinality(due)=1 then due[1] end,'timeZone','Africa/Johannesburg')) returning id into notification;
  if notification is not null then
   insert into private.exam_reminder_days(owner,day,exam_ids,notification_id) values(account.id,today,due,notification);
   delivered:=delivered+1;exam_count:=exam_count+cardinality(due);
  end if;
 end loop;
 return jsonb_build_object('notifications',delivered,'exams',exam_count,'paused',false);
end;
$$;
create function public.process_exam_reminders(_batch integer default 100) returns jsonb language sql security invoker set search_path='' as $$select private.process_exam_reminders(_batch);$$;
revoke all on function private.process_exam_reminders(integer),public.process_exam_reminders(integer) from public,anon,authenticated,service_role;
grant execute on function private.process_exam_reminders(integer),public.process_exam_reminders(integer) to service_role;
do $$begin
 if exists(select 1 from pg_extension where extname='pg_cron') then
  perform cron.schedule('aerogen-exam-reminders','*/5 * * * *','select private.process_exam_reminders(100)');
 end if;
end$$;
notify pgrst,'reload schema';
