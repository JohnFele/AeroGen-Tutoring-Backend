-- JOH-22: personal study tasks are practice metadata, never assessed evidence.
alter function private.feature_policy(text) rename to feature_policy_before_checklist;
create function private.feature_policy(_feature text) returns jsonb language sql immutable set search_path='' as $$
 select private.feature_policy_before_checklist(_feature)||case when _feature='learning.checklist' then '{"ready":true}'::jsonb else '{}'::jsonb end;
$$;
create table private.study_checklist_items(
 id uuid primary key default gen_random_uuid(),
 owner uuid not null references public.profiles(id) on delete cascade,
 plan_id uuid not null references private.learning_plans(id) on delete cascade,
 goal_id uuid not null references private.learning_goals(id) on delete cascade,
 title text not null check(length(btrim(title)) between 3 and 160),
 next_action text not null check(length(btrim(next_action)) between 10 and 1000),
 due_date date not null check(isfinite(due_date)),
 status text not null default 'open' check(status in ('open','completed','archived')),
 prior_status text check(prior_status in ('open','completed')),
 completed_at timestamptz,archived_at timestamptz,
 version integer not null default 1 check(version>0),
 created_at timestamptz not null default now(),updated_at timestamptz not null default now()
);
create index study_checklist_owner_due on private.study_checklist_items(owner,status,due_date,id);
create index study_checklist_plan on private.study_checklist_items(plan_id);
create index study_checklist_goal on private.study_checklist_items(goal_id);
create table private.study_checklist_requests(
 owner uuid not null references public.profiles(id) on delete cascade,
 id uuid not null,intent jsonb not null,result jsonb not null,created_at timestamptz not null default now(),primary key(owner,id)
);
create index study_checklist_request_time on private.study_checklist_requests(owner,created_at desc);
alter table private.study_checklist_items enable row level security;
alter table private.study_checklist_requests enable row level security;
revoke all on private.study_checklist_items,private.study_checklist_requests from public,anon,authenticated,service_role;

create function private.study_checklist_item(_item private.study_checklist_items) returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('id',_item.id,'ownerId',_item.owner,'planId',_item.plan_id,'goalId',_item.goal_id,
  'planTitle',p.title,'goalTitle',v.config->>'title','title',_item.title,'nextAction',_item.next_action,'dueDate',_item.due_date,
  'status',_item.status,'completedAt',_item.completed_at,'version',_item.version,'updatedAt',_item.updated_at,'source','self_recorded',
  'editable',p.status='active' and g.status='active' and g.achieved_at is null)
 from private.learning_plans p join private.learning_goals g on g.plan_id=p.id and g.id=_item.goal_id
 left join private.learning_goal_versions v on v.goal_id=g.id and v.version=g.active_revision
 where p.id=_item.plan_id and p.student_id=_item.owner;
$$;
create function private.study_checklist_receipt(_item private.study_checklist_items) returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('ownerId',_item.owner,'item',private.study_checklist_item(_item),'counts',
  (select jsonb_build_object('open',count(*) filter(where status='open'),'completed',count(*) filter(where status='completed'),
   'archived',count(*) filter(where status='archived'),'all',count(*)) from private.study_checklist_items where owner=_item.owner));
$$;

create function private.my_study_checklist(_status text,_page integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();decision jsonb;rows jsonb;options jsonb;total integer;
begin
 if not exists(select 1 from public.profiles where id=actor and role='student') then raise exception 'Use your own learner account.' using errcode='42501';end if;
 perform private.assert_platform_available();perform private.assert_feature(actor,'learning.core');perform private.reconcile_learning_capacity(actor);
 if _status not in ('open','completed','archived','all') or _status is null or _page is null or _page<1 or _page>10000 then raise exception 'Choose a valid checklist view.' using errcode='22023';end if;
 decision:=private.feature_decision(actor,'learning.checklist');
 select count(*) into total from private.study_checklist_items where owner=actor and (_status='all' or status=_status);
 select coalesce(jsonb_agg(private.study_checklist_item(i) order by i.due_date,i.id),'[]'::jsonb) into rows
 from (select * from private.study_checklist_items where owner=actor and (_status='all' or status=_status) order by due_date,id limit 20 offset (_page-1)*20)i;
 select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'title',p.title,'goals',goals.rows) order by p.title,p.id),'[]'::jsonb) into options
 from private.learning_plans p cross join lateral(select jsonb_agg(jsonb_build_object('id',g.id,'title',v.config->>'title') order by g.created_at,g.id) rows
  from private.learning_goals g join private.learning_goal_versions v on v.goal_id=g.id and v.version=g.active_revision
  where g.plan_id=p.id and g.status='active' and g.achieved_at is null)goals
 where p.student_id=actor and p.status='active' and goals.rows is not null;
 return jsonb_build_object('ownerId',actor,'access',decision,'items',rows,'options',options,'page',_page,'pageSize',20,'total',total,
  'openCount',(select count(*) from private.study_checklist_items where owner=actor and status='open'),
  'completedCount',(select count(*) from private.study_checklist_items where owner=actor and status='completed'));
end;
$$;

create function private.change_my_study_checklist(_action text,_item uuid,_version integer,_request uuid,_data jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();saved private.study_checklist_items;previous private.study_checklist_requests;
 intent jsonb;response jsonb;selected_plan uuid;selected_goal uuid;task_title text;action_text text;due date;
begin
 perform private.assert_platform_available();
 perform 1 from public.profiles where id=actor and role='student' for update;
 if not found then raise exception 'Use your own learner account.' using errcode='42501';end if;
 perform private.learning_quota_lock(actor);perform private.reconcile_learning_capacity(actor);perform private.assert_feature(actor,'learning.checklist');
 if _request is null or _action is null or _action not in ('create','edit','complete','reopen','archive','restore')
  or jsonb_typeof(_data) is distinct from 'object' or octet_length(_data::text)>6000 then raise exception 'Check the checklist form.' using errcode='22023';end if;
 intent:=jsonb_build_array(_action,_item,_version,_data);
 select * into previous from private.study_checklist_requests where owner=actor and id=_request;
 if found then
  if previous.intent is distinct from intent then raise exception 'This request key has already been used.' using errcode='PT409';end if;
  select * into saved from private.study_checklist_items where id=(previous.result#>>'{item,id}')::uuid and owner=actor;
  return private.study_checklist_receipt(saved);
 end if;
 if (select count(*) from private.study_checklist_requests where owner=actor and created_at>clock_timestamp()-interval '1 minute')>=60 then raise exception 'Too many checklist updates. Wait a minute and retry.' using errcode='PT429';end if;
 if _action='create' then
  if _item is not null or _version is not null then raise exception 'A new task cannot replace an existing task.' using errcode='22023';end if;
  if (select count(*) from private.study_checklist_items where owner=actor and status='open')>=500 then raise exception 'Complete or archive some tasks before adding more. The open-task limit is 500.' using errcode='PT429';end if;
 else
  select * into saved from private.study_checklist_items where id=_item and owner=actor for update;
  if not found then raise exception 'This checklist task is unavailable.' using errcode='PT404';end if;
  if _version is null or saved.version<>_version or _version>=2147483647 then raise exception 'This task changed. Refresh the checklist and try again.' using errcode='PT409';end if;
 end if;
 if _action in ('create','edit') then
  if exists(select 1 from jsonb_object_keys(_data) k where k not in ('planId','goalId','title','nextAction','dueDate'))
   or jsonb_typeof(_data->'title') is distinct from 'string' or jsonb_typeof(_data->'nextAction') is distinct from 'string'
   or jsonb_typeof(_data->'dueDate') is distinct from 'string' or coalesce(_data->>'dueDate','')!~'^\d{4}-\d{2}-\d{2}$' then raise exception 'Choose a plan, goal, task, next action and date.' using errcode='22023';end if;
  begin selected_plan:=(_data->>'planId')::uuid;selected_goal:=(_data->>'goalId')::uuid;due:=(_data->>'dueDate')::date;
  exception when invalid_text_representation or datetime_field_overflow or invalid_datetime_format then raise exception 'Choose a valid goal and due date.' using errcode='22023';end;
  task_title:=btrim(_data->>'title');action_text:=btrim(_data->>'nextAction');
  if length(task_title) not between 3 and 160 or length(action_text) not between 10 and 1000 or task_title!~'[^[:space:]]' or action_text!~'[^[:space:]]' or not isfinite(due)
   or due>(clock_timestamp() at time zone 'Africa/Johannesburg')::date+1826
   or (due<(clock_timestamp() at time zone 'Africa/Johannesburg')::date and (_action='create' or due is distinct from saved.due_date)) then raise exception 'Enter a task (3–160 characters), next action (10–1000 characters) and a date from today to five years ahead. An unchanged overdue date can be retained.' using errcode='22023';end if;
  if _action='edit' and saved.status<>'open' then raise exception 'Reopen or restore this task before editing.' using errcode='PT409';end if;
 else
  if _data<>'{}'::jsonb then raise exception 'This action does not accept extra task fields.' using errcode='22023';end if;
  selected_plan:=saved.plan_id;selected_goal:=saved.goal_id;
 end if;
 -- Archive can tidy up obsolete tasks; all other writes require an active owned plan and agreed goal.
 if _action<>'archive' and not exists(select 1 from private.learning_plans p join private.learning_goals g on g.plan_id=p.id
   where p.id=selected_plan and p.student_id=actor and p.status='active' and g.id=selected_goal and g.status='active' and g.active_revision is not null and g.achieved_at is null) then
  raise exception 'Choose an active goal in your own active plan. Restore the plan or goal first if needed.' using errcode='PT409';end if;
 if _action='create' then
  insert into private.study_checklist_items(owner,plan_id,goal_id,title,next_action,due_date) values(actor,selected_plan,selected_goal,task_title,action_text,due) returning * into saved;
 else
  if (_action in ('complete','archive') and saved.status<>'open' and not(_action='archive' and saved.status='completed'))
   or (_action='reopen' and saved.status<>'completed') or (_action='restore' and saved.status<>'archived') then raise exception 'This task changed. Refresh the checklist and try again.' using errcode='PT409';end if;
  if (_action='reopen' or (_action='restore' and saved.prior_status='open')) and (select count(*) from private.study_checklist_items where owner=actor and status='open')>=500 then raise exception 'Complete or archive some tasks before reopening this one.' using errcode='PT429';end if;
  update private.study_checklist_items set
   plan_id=coalesce(selected_plan,plan_id),goal_id=coalesce(selected_goal,goal_id),title=coalesce(task_title,study_checklist_items.title),
   next_action=coalesce(action_text,study_checklist_items.next_action),due_date=coalesce(due,due_date),
   status=case _action when 'complete' then 'completed' when 'reopen' then 'open' when 'archive' then 'archived' when 'restore' then saved.prior_status else status end,
   prior_status=case when _action='archive' then saved.status else prior_status end,
   completed_at=case when _action='complete' then clock_timestamp() when _action='reopen' then null else completed_at end,
   archived_at=case when _action='archive' then clock_timestamp() when _action='restore' then null else archived_at end,
   version=version+1,updated_at=clock_timestamp() where id=saved.id returning * into saved;
 end if;
 response:=private.study_checklist_receipt(saved);
 insert into private.study_checklist_requests(owner,id,intent,result) values(actor,_request,intent,response);
 return response;
end;
$$;
create function public.my_study_checklist(_status text default 'open',_page integer default 1) returns jsonb language sql security invoker set search_path='' as $$select private.my_study_checklist(_status,_page);$$;
create function public.change_my_study_checklist(_action text,_item uuid,_version integer,_request uuid,_data jsonb) returns jsonb language sql security invoker set search_path='' as $$select private.change_my_study_checklist(_action,_item,_version,_request,_data);$$;
revoke all on function private.feature_policy(text),private.study_checklist_item(private.study_checklist_items),private.study_checklist_receipt(private.study_checklist_items),private.my_study_checklist(text,integer),
 private.change_my_study_checklist(text,uuid,integer,uuid,jsonb),public.my_study_checklist(text,integer),public.change_my_study_checklist(text,uuid,integer,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.my_study_checklist(text,integer),private.change_my_study_checklist(text,uuid,integer,uuid,jsonb),public.my_study_checklist(text,integer),public.change_my_study_checklist(text,uuid,integer,uuid,jsonb) to authenticated;
notify pgrst,'reload schema';
