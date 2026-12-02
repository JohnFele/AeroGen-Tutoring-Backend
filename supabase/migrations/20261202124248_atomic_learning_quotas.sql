-- JOH-10: one transaction lock per learner, shared by every activation path.
alter table private.learning_requests add column created_at timestamptz not null default now();
create index learning_requests_actor_time on private.learning_requests(actor_id,created_at desc);
create function private.limit_learning_requests(_actor uuid,_request uuid) returns void language plpgsql set search_path='' as $$
begin
 perform pg_advisory_xact_lock(71011,hashtext(_actor::text));
 if not exists(select 1 from private.learning_requests where actor_id=_actor and id=_request)
  and (select count(*) from private.learning_requests where actor_id=_actor and created_at>clock_timestamp()-interval '1 minute')>=60 then
  raise exception 'Learning updates are arriving too quickly. Please wait a minute and retry.' using errcode='PT429';
 end if;
end;
$$;
revoke all on function private.limit_learning_requests(uuid,uuid) from public,anon,authenticated,service_role;
alter table private.learning_plans
 add column status text not null default 'active' check(status in ('active','paused','proposed','completed','archived','cancelled')),
 add column created_at timestamptz not null default now(),
 add column last_activity_at timestamptz not null default now(),
 add column archive_reason text,add column prior_status text,add column archived_at timestamptz;
update private.learning_plans set created_at=updated_at,last_activity_at=updated_at;
alter table private.learning_goals
 add column created_at timestamptz not null default now(),add column last_activity_at timestamptz not null default now(),
 add column archive_reason text,add column prior_status text,add column archived_at timestamptz;
update private.learning_goals g set created_at=coalesce((select min(created_at) from private.learning_goal_versions where goal_id=g.id),now()),
 last_activity_at=coalesce((select max(created_at) from private.learning_entries where goal_id=g.id),
 (select max(created_at) from private.learning_goal_versions where goal_id=g.id),now());
-- Existing habits already shown as achieved by the domain calculation must not
-- consume a new active slot merely because their old row lacked a timestamp.
update private.learning_goals g set achieved_at=g.last_activity_at from private.learning_goal_versions v
 where v.goal_id=g.id and v.version=g.active_revision and v.config->>'type'='habit' and g.status='active'
 and g.achieved_at is null and (private.learning_goal_result(g,v.config)->>'status')='achieved';
create index learning_plans_capacity on private.learning_plans(student_id,status,last_activity_at desc,id);
create index learning_goals_capacity on private.learning_goals(plan_id,status,last_activity_at desc,id) where achieved_at is null;
create table private.learning_capacity_state (
 owner uuid primary key references public.profiles(id) on delete cascade,
 signature text not null,reconciled_at timestamptz not null default now()
);
create table private.learning_retention_preferences (
 owner uuid primary key references public.profiles(id) on delete cascade,
 target_plan_id text not null references private.billing_plans(id),
 plan_ids uuid[] not null default '{}',goal_ids uuid[] not null default '{}',
 version integer not null default 1,updated_at timestamptz not null default now(),
 check(cardinality(plan_ids)<=15 and cardinality(goal_ids)<=60)
);
alter table private.learning_capacity_state enable row level security;
alter table private.learning_retention_preferences enable row level security;
revoke all on private.learning_capacity_state,private.learning_retention_preferences from public,anon,authenticated,service_role;

alter function private.feature_snapshot(uuid) rename to feature_snapshot_base;
create function private.learning_quota_lock(_owner uuid) returns void language sql set search_path='' as $$
 select pg_advisory_xact_lock(71010,hashtext(_owner::text));
$$;
create function private.learning_quota_usage(_owner uuid) returns jsonb language sql set search_path='' as $$
 select jsonb_build_object(
  'activePlans',(select count(*) from private.learning_plans where student_id=_owner and status in ('active','paused')),
  'pendingPlans',(select count(*) from private.learning_plans p where student_id=_owner and status='proposed'
    and exists(select 1 from private.learning_access where plan_id=p.id and status='pending' and expires_at>clock_timestamp())),
  'activeGoals',(select count(*) from private.learning_goals g join private.learning_plans p on p.id=g.plan_id
    where p.student_id=_owner and p.status in ('active','paused') and g.status in ('active','paused') and g.achieved_at is null),
  'pendingGoals',(select count(*) from private.learning_goal_versions v join private.learning_goals g on g.id=v.goal_id
    join private.learning_plans p on p.id=g.plan_id where p.student_id=_owner and p.status in ('active','paused','proposed')
    and g.status<>'archived' and v.state='proposed'));
$$;
create function private.learning_capacity_error(_owner uuid,_key text,_used integer,_adding integer) returns void
language plpgsql set search_path='' as $$
declare snapshot jsonb:=private.feature_snapshot_base(_owner); capacity integer;
begin
 capacity:=(snapshot->'limits'->>case when _key='pendingPlans' then 'activePlans' when _key='pendingGoals' then 'activeGoals' else _key end)::integer;
 if capacity is null then raise exception 'A learner package is required.' using errcode='42501'; end if;
 if _used+_adding>capacity then raise exception using errcode='42501',
  message='Your learner package has no available '||case when _key like 'pending%' then 'proposal' else 'active' end||' slots. Complete or archive a record, or compare packages.',
  detail=jsonb_build_object('kind','entitlement','code','FEATURE_LIMIT_REACHED','ownerId',_owner,'limitKey',_key,
   'limit',capacity,'used',_used,'requested',_adding,'currentTier',snapshot#>>'{features,tier}')::text;
 end if;
end;
$$;

create function private.reconcile_learning_capacity(_owner uuid) returns void language plpgsql set search_path='' as $$
declare snapshot jsonb; limits jsonb; signature text; previous text; preference private.learning_retention_preferences;
 keep_plans uuid[]; keep_goals uuid[]; row_id uuid; plan_limit integer; goal_limit integer;
begin
 perform private.learning_quota_lock(_owner);
 if not exists(select 1 from public.profiles where id=_owner and role='student') then return; end if;
 snapshot:=private.feature_snapshot_base(_owner); limits:=snapshot->'limits'; signature:=md5(limits::text);
 select s.signature into previous from private.learning_capacity_state s where owner=_owner;
 if previous=signature then return; end if;
 plan_limit:=(limits->>'activePlans')::integer; goal_limit:=(limits->>'activeGoals')::integer;
 select * into preference from private.learning_retention_preferences where owner=_owner;
 -- Explicit choices first, then substantive activity, creation time and a stable tie-breaker.
 select coalesce(array_agg(id),'{}'::uuid[]) into keep_plans from (
  select p.id from private.learning_plans p where student_id=_owner and status in ('active','paused')
  order by coalesce(array_position(preference.plan_ids,p.id),2147483647),last_activity_at desc,created_at desc,id desc limit plan_limit) ranked;
 for row_id in update private.learning_plans set prior_status=status,status='archived',archive_reason='package_capacity',
  archived_at=clock_timestamp(),version=version+1,updated_at=clock_timestamp()
  where student_id=_owner and status in ('active','paused') and not(id=any(keep_plans)) returning id loop
  insert into private.learning_events(plan_id,kind,summary,details) values(row_id,'capacityArchive',
   'Subject plan archived to fit the current package.',jsonb_build_object('reason','package_capacity','limits',limits));
 end loop;
 select coalesce(array_agg(id),'{}'::uuid[]) into keep_goals from (
  select g.id from private.learning_goals g join private.learning_plans p on p.id=g.plan_id where p.student_id=_owner
   and p.status in ('active','paused') and g.status in ('active','paused') and g.achieved_at is null
  order by coalesce(array_position(preference.goal_ids,g.id),2147483647),g.last_activity_at desc,g.created_at desc,g.id desc limit goal_limit) ranked;
 for row_id in update private.learning_goals g set prior_status=g.status,status='archived',archive_reason='package_capacity',archived_at=clock_timestamp()
  from private.learning_plans p where p.id=g.plan_id and p.student_id=_owner and p.status in ('active','paused')
   and g.status in ('active','paused') and g.achieved_at is null and not(g.id=any(keep_goals)) returning g.plan_id loop
  insert into private.learning_events(plan_id,kind,summary,details) values(row_id,'capacityArchive',
   'A goal was archived to fit the current package.',jsonb_build_object('reason','package_capacity','limits',limits));
  update private.learning_plans set version=version+1,updated_at=clock_timestamp() where id=row_id;
 end loop;
 -- Pending queues also shrink, without accepting proposals or losing their history.
 with ranked as (select p.id,row_number() over(order by p.last_activity_at desc,p.created_at desc,p.id desc) n
  from private.learning_plans p where p.student_id=_owner and p.status='proposed')
 update private.learning_plans p set prior_status=p.status,status='archived',archive_reason='package_capacity',archived_at=clock_timestamp(),version=version+1
 from ranked r where r.id=p.id and r.n>plan_limit;
 with ranked as (select v.goal_id,v.version,row_number() over(order by v.created_at desc,v.goal_id desc,v.version desc) n
  from private.learning_goal_versions v join private.learning_goals g on g.id=v.goal_id join private.learning_plans p on p.id=g.plan_id
  where p.student_id=_owner and p.status in ('active','paused','proposed') and g.status<>'archived' and v.state='proposed')
 update private.learning_goal_versions v set state='declined',reviewed_at=clock_timestamp(),reason=left(coalesce(v.reason,'')||' [Package capacity transition]',500)
 from ranked r where r.goal_id=v.goal_id and r.version=v.version and r.n>goal_limit;
 insert into private.learning_capacity_state(owner,signature) values(_owner,signature)
 on conflict(owner) do update set signature=excluded.signature,reconciled_at=clock_timestamp();
end;
$$;
create function private.feature_snapshot(_owner uuid) returns jsonb language plpgsql set search_path='' as $$
declare snapshot jsonb;
begin
 perform private.reconcile_learning_capacity(_owner);
 snapshot:=private.feature_snapshot_base(_owner)||jsonb_build_object('quotaEnforcementReady',true,
  'usage',private.learning_quota_usage(_owner));
 return snapshot||jsonb_build_object('version','2:'||md5((snapshot-'serverTime'-'version')::text));
end;
$$;

create function private.guard_learning_plan_capacity() returns trigger language plpgsql set search_path='' as $$
declare usage jsonb; goals integer; proposals integer;
begin
 if tg_op='UPDATE' and new.student_id is distinct from old.student_id then raise exception 'Plan ownership cannot be changed.' using errcode='42501'; end if;
 perform private.learning_quota_lock(new.student_id);
 if tg_op='INSERT' then
  -- INSERT ON CONFLICT for an existing subject is a sharing request, not a new slot.
  if exists(select 1 from private.learning_plans where student_id=new.student_id and subject_id=new.subject_id) then return new; end if;
  if auth.uid() is not null and auth.uid() is distinct from new.student_id then new.status:='proposed'; end if;
 end if;
 usage:=private.learning_quota_usage(new.student_id);
 if new.status in ('active','paused') and (tg_op='INSERT' or old.status not in ('active','paused')) then
  perform private.learning_capacity_error(new.student_id,'activePlans',(usage->>'activePlans')::integer,1);
  select count(*) into goals from private.learning_goals where plan_id=new.id and status in ('active','paused') and achieved_at is null;
  perform private.learning_capacity_error(new.student_id,'activeGoals',(usage->>'activeGoals')::integer,goals);
  if tg_op='UPDATE' and old.status not in ('active','paused','proposed') then
   select count(*) into proposals from private.learning_goal_versions v join private.learning_goals g on g.id=v.goal_id
    where g.plan_id=new.id and g.status<>'archived' and v.state='proposed';
   perform private.learning_capacity_error(new.student_id,'pendingGoals',(usage->>'pendingGoals')::integer,proposals);
  end if;
 elsif new.status='proposed' and tg_op='INSERT' then
  perform private.learning_capacity_error(new.student_id,'pendingPlans',(usage->>'pendingPlans')::integer,1);
 end if;
 return new;
end;
$$;
create trigger learning_plan_capacity before insert or update on private.learning_plans for each row execute function private.guard_learning_plan_capacity();
create function private.guard_learning_goal_capacity() returns trigger language plpgsql set search_path='' as $$
declare owner_id uuid; plan_status text; usage jsonb; adding integer; config jsonb;
begin
 select student_id,status into owner_id,plan_status from private.learning_plans where id=new.plan_id;
 if tg_op='UPDATE' and old.status='archived' and new.status in ('active','paused') then
  new.achieved_at:=null;new.archive_reason:=null;new.archived_at:=null;
 end if;
 if tg_op='UPDATE' and new.status='archived' and old.status<>'archived' then
  new.prior_status:=old.status;new.archived_at:=coalesce(new.archived_at,clock_timestamp());
  new.archive_reason:=coalesce(new.archive_reason,'manual');
 end if;
 if new.status='active' and new.achieved_at is null and new.active_revision is not null then
  select v.config into config from private.learning_goal_versions v where goal_id=new.id and version=new.active_revision;
  if config->>'type'='habit' then
   if (private.learning_goal_result(new,config)->>'status')='achieved' then new.achieved_at:=clock_timestamp(); end if;
  end if;
 end if;
 if tg_op='UPDATE' and new.plan_id is distinct from old.plan_id then raise exception 'Goal ownership cannot be changed.' using errcode='42501'; end if;
 perform private.learning_quota_lock(owner_id);
 if tg_op='UPDATE' and old.status='archived' and new.status<>'archived' and plan_status in ('active','paused','proposed')
  and exists(select 1 from private.learning_goal_versions where goal_id=new.id and state='proposed') then
  usage:=private.learning_quota_usage(owner_id);
  perform private.learning_capacity_error(owner_id,'pendingGoals',(usage->>'pendingGoals')::integer,1);
 end if;
 if new.status in ('active','paused') and new.achieved_at is null and plan_status in ('active','paused') then
  adding:=case when tg_op='UPDATE' and old.status in ('active','paused') and old.achieved_at is null then 0 else 1 end;
  if adding=1 then
   usage:=private.learning_quota_usage(owner_id);
   perform private.learning_capacity_error(owner_id,'activeGoals',(usage->>'activeGoals')::integer,adding);
  end if;
 end if;
 return new;
end;
$$;
create trigger learning_goal_capacity before insert or update on private.learning_goals for each row execute function private.guard_learning_goal_capacity();
create function private.guard_learning_proposal_capacity() returns trigger language plpgsql set search_path='' as $$
declare owner_id uuid; usage jsonb;
begin
 if new.state<>'proposed' or (tg_op='UPDATE' and old.state='proposed') then return new; end if;
 select p.student_id into owner_id from private.learning_goals g join private.learning_plans p on p.id=g.plan_id where g.id=new.goal_id;
 perform private.learning_quota_lock(owner_id); usage:=private.learning_quota_usage(owner_id);
 perform private.learning_capacity_error(owner_id,'pendingGoals',(usage->>'pendingGoals')::integer,1); return new;
end;
$$;
create trigger learning_proposal_capacity before insert or update on private.learning_goal_versions for each row execute function private.guard_learning_proposal_capacity();

-- A confirmed goal frees a slot; a completed practice habit does too. Unchecking
-- a completed activity must reacquire its slot atomically or roll back the edit.
create function private.learning_substantive_activity() returns trigger language plpgsql set search_path='' as $$
declare goal private.learning_goals; config jsonb; eligible boolean;
begin
 update private.learning_plans set last_activity_at=clock_timestamp() where id=new.plan_id;
 if new.goal_id is not null then
  update private.learning_goals set last_activity_at=clock_timestamp() where id=new.goal_id returning * into goal;
  select v.config into config from private.learning_goal_versions v where goal_id=goal.id and version=goal.active_revision;
  if config->>'type'='habit' and goal.status in ('active','paused') then
   eligible:=coalesce((private.learning_goal_result(goal,config)->>'eligible')::boolean,false);
   update private.learning_goals set achieved_at=case when eligible and goal.status='active' then coalesce(achieved_at,clock_timestamp()) end where id=goal.id;
  end if;
 end if;
 return new;
end;
$$;
create trigger learning_entry_activity after insert or update on private.learning_entries for each row execute function private.learning_substantive_activity();
create function private.learning_goal_revision_activity() returns trigger language plpgsql set search_path='' as $$
begin
 if (new.state='proposed' and new.proposer=auth.uid()) or (new.state in ('accepted','declined') and new.reviewer=auth.uid()) then
  update private.learning_goals set last_activity_at=clock_timestamp() where id=new.goal_id;
  update private.learning_plans set last_activity_at=clock_timestamp() where id=(select plan_id from private.learning_goals where id=new.goal_id);
 end if;
 return new;
end;
$$;
create trigger learning_revision_activity after insert or update on private.learning_goal_versions for each row execute function private.learning_goal_revision_activity();
revoke all on function private.learning_goal_revision_activity() from public,anon,authenticated,service_role;

-- Private helpers are not Data API endpoints.
revoke all on function private.feature_snapshot_base(uuid),private.learning_quota_lock(uuid),private.learning_quota_usage(uuid),
 private.learning_capacity_error(uuid,text,integer,integer),private.reconcile_learning_capacity(uuid),private.feature_snapshot(uuid),
 private.guard_learning_plan_capacity(),private.guard_learning_goal_capacity(),private.guard_learning_proposal_capacity(),
 private.learning_substantive_activity() from public,anon,authenticated,service_role;
-- The public learning surface retains the existing consent/domain writer.
CREATE OR REPLACE FUNCTION public.apply_learning_action(_action text, _plan uuid, _version integer, _request uuid, _data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare actor uuid := (select auth.uid()); lesson public.bookings%rowtype; owner_id uuid; lifecycle text; receipt jsonb;
begin
  if _action not in ('revokeAccess','declineAccess') then perform private.limit_learning_requests(actor,_request); end if;
  if _action='enable' then
    perform private.assert_platform_available();
    if not exists(select 1 from public.profiles where id=actor and role='student') then
      raise exception 'A learner account is required.' using errcode='42501';
    end if;
    perform private.assert_feature(actor,'booking.single');
    perform private.activate_learning_from_profile(actor);
    perform private.bump_workspace(actor);
    return jsonb_build_object('enabled',true);
  elsif _action='startPlan' then
    perform private.assert_platform_available();
    lesson := private.learning_eligible_booking(actor,(_data->>'bookingId')::uuid);
    perform private.assert_feature(actor,'booking.single');
    perform private.assert_feature(lesson.student_id,'learning.core');
    if private.learning_age_state(lesson.student_id)<>'enabled' then
      raise exception 'The learner must complete their profile and learning authorisation before sharing a new plan.' using errcode='42501';
    end if;
  elsif _action='approveAccess' and exists (
    select 1 from private.learning_plans where id=_plan and student_id=actor
  ) and private.learning_age_state(actor)<>'enabled' then
    raise exception 'Complete your learning profile before granting new tutor access.' using errcode='42501';
  end if;
  if _action not in ('enable','startPlan') then
    -- Consent withdrawal is never gated by membership or an incomplete profile.
    if _action not in ('revokeAccess','declineAccess') then
      perform private.assert_feature(private.feature_owner(actor,'learning.core',_plan),'learning.core');
      if not exists(select 1 from private.learning_plans where id=_plan and student_id=actor) then
        perform private.assert_feature(actor,'booking.single');
      end if;
    end if;
  end if;
  if _action='startPlan' then owner_id:=lesson.student_id;
  elsif _action<>'enable' then
    select p.student_id,p.status into owner_id,lifecycle from private.learning_plans p
      where p.id=_plan and (p.student_id=actor or actor=private.learning_current_tutor(p.id));
    if owner_id is null then raise exception 'Learning plan unavailable.' using errcode='42501'; end if;
  end if;
  if owner_id is not null then
    perform private.reconcile_learning_capacity(owner_id);
    if _action='startPlan' then
      select status into lifecycle from private.learning_plans where student_id=lesson.student_id and subject_id=lesson.subject_id;
    else select status into lifecycle from private.learning_plans where id=_plan; end if;
    if _action in ('planStatus','restoreGoals') then
      return private.apply_learning_lifecycle(_action,_plan,_version,_request,_data);
    end if;
    if exists(select 1 from private.learning_requests where actor_id=actor and id=_request) then
      return private.apply_learning_action(_action,_plan,_version,_request,_data);
    end if;
    if lifecycle in ('archived','completed','cancelled') and _action not in ('revokeAccess','declineAccess','approveAccess') then
      raise exception 'This subject plan is read-only. Restore it within your package capacity before making changes.' using errcode='PT409';
    end if;
    if _action='approveAccess' and lifecycle='proposed' then
      update private.learning_plans set status='active' where id=_plan;
    end if;
  end if;
  receipt:=private.apply_learning_action(_action,_plan,_version,_request,_data);
  if _action='startPlan' and actor=owner_id then
    update private.learning_plans set status='active' where id=(receipt->>'planId')::uuid and status='proposed';
  end if;
  return receipt;
exception when invalid_text_representation then
  raise exception 'Choose a valid lesson.' using errcode='22023';
end;
$function$;

create function private.decorate_learning_lifecycle(_progress jsonb,_plan uuid) returns jsonb language plpgsql set search_path='' as $$
declare result jsonb:=_progress; plan private.learning_plans; snapshot jsonb; goal_rows jsonb;
begin
 if _plan is null then
  return result||jsonb_build_object('plans',coalesce((select jsonb_agg(item||jsonb_build_object('status',p.status,
   'readOnly',p.status in ('archived','completed','cancelled'),'archiveReason',p.archive_reason,'archivedAt',p.archived_at) order by n)
   from jsonb_array_elements(_progress->'plans') with ordinality as rows(item,n)
   join private.learning_plans p on p.id=(item->>'id')::uuid),'[]'::jsonb));
 end if;
 select * into plan from private.learning_plans where id=_plan;
 result:=jsonb_set(result,'{plan}',(result->'plan')||jsonb_build_object('status',plan.status,
  'readOnly',plan.status in ('archived','completed','cancelled'),'archiveReason',plan.archive_reason,'archivedAt',plan.archived_at));
 if (result#>>'{plan,canRead}')::boolean is not true then return result; end if;
 snapshot:=private.feature_snapshot(plan.student_id);
 select coalesce(jsonb_agg(item||jsonb_build_object('archiveReason',g.archive_reason,'archivedAt',g.archived_at,'priorStatus',g.prior_status) order by n),'[]'::jsonb)
 into goal_rows from jsonb_array_elements(result#>'{plan,goals}') with ordinality rows(item,n)
 join private.learning_goals g on g.id=(item->>'id')::uuid;
 return jsonb_set(result,'{plan}',(result->'plan')||jsonb_build_object('goals',goal_rows,
  'capacity',jsonb_build_object('ownerId',plan.student_id,'tier',snapshot#>>'{features,tier}','limits',snapshot->'limits','usage',snapshot->'usage')));
end;
$$;

create function private.learning_uuid_list(_value jsonb,_maximum integer) returns uuid[] language plpgsql set search_path='' as $$
declare result uuid[];
begin
 if jsonb_typeof(_value) is distinct from 'array' or jsonb_array_length(_value)>_maximum then raise exception 'Choose a valid set of records.' using errcode='22023'; end if;
 select coalesce(array_agg(value::uuid),'{}'::uuid[]) into result from jsonb_array_elements_text(_value);
 if cardinality(result)<>(select count(distinct item) from unnest(result) item) then raise exception 'Choose each record once.' using errcode='22023'; end if;
 return result;
exception when invalid_text_representation then raise exception 'Choose valid learning records.' using errcode='22023';
end;
$$;

create function private.apply_learning_lifecycle(_action text,_plan uuid,_version integer,_request uuid,_data jsonb) returns jsonb
language plpgsql set search_path='' as $$
declare actor uuid:=auth.uid(); plan private.learning_plans; fingerprint bytea; previous private.learning_requests;
 keep uuid[]; chosen uuid[]; target text; receipt jsonb;
begin
 if _request is null or jsonb_typeof(_data) is distinct from 'object' or octet_length(_data::text)>16000 then raise exception 'Check your learning request.' using errcode='22023'; end if;
 fingerprint:=sha256(convert_to(jsonb_build_array(_action,_plan,_version,_data)::text,'UTF8'));
 insert into private.learning_requests(actor_id,id,intent_hash) values(actor,_request,fingerprint) on conflict do nothing;
 if not found then
  select * into previous from private.learning_requests where actor_id=actor and id=_request;
  if previous.intent_hash is distinct from fingerprint then raise exception 'This request key has already been used.' using errcode='PT409'; end if;
  return previous.result;
 end if;
 select * into plan from private.learning_plans where id=_plan for update;
 if _version is distinct from plan.version then raise exception 'The plan changed. Review its latest version.' using errcode='PT409'; end if;
 if _action='planStatus' then
  if actor is distinct from plan.student_id then raise exception 'Only the learner can change their subject plan status.' using errcode='42501'; end if;
  target:=_data->>'status';
  if target is null or target not in ('active','paused','completed','archived') then raise exception 'Choose a valid plan status.' using errcode='22023'; end if;
  if target in ('active','paused') and plan.status not in ('active','paused') and _data ? 'keepGoalIds' then
   keep:=private.learning_uuid_list(_data->'keepGoalIds',60);
   if exists(select 1 from unnest(keep) chosen(id) where not exists(select 1 from private.learning_goals g where g.id=chosen.id and g.plan_id=_plan
    and g.status in ('active','paused') and g.achieved_at is null)) then raise exception 'Choose goals from this plan.' using errcode='22023'; end if;
   update private.learning_goals set prior_status=status,status='archived',archive_reason='restore_selection',archived_at=clock_timestamp()
    where plan_id=_plan and ((status in ('active','paused') and achieved_at is null and not(id=any(keep))) or status='proposed');
  end if;
  update private.learning_plans set prior_status=case when target in ('archived','completed') then status else prior_status end,status=target,
   archive_reason=case when target='archived' then 'manual' end,archived_at=case when target='archived' then clock_timestamp() end where id=_plan;
 elsif _action='restoreGoals' then
  if actor is distinct from private.learning_current_tutor(_plan) then raise exception 'Only the assigned tutor can restore shared goals.' using errcode='42501'; end if;
  if plan.status not in ('active','paused') then raise exception 'Restore the subject plan first.' using errcode='PT409'; end if;
  chosen:=private.learning_uuid_list(_data->'goalIds',60);
  if cardinality(chosen)=0 or exists(select 1 from unnest(chosen) row(id) where not exists(select 1 from private.learning_goals g where g.id=row.id and g.plan_id=_plan and g.status='archived' and g.active_revision is not null)) then
   raise exception 'Choose archived agreed goals from this plan.' using errcode='22023'; end if;
  update private.learning_goals set status=case when prior_status='paused' then 'paused' else 'active' end,achieved_at=null,
   archive_reason=null,archived_at=null,last_activity_at=clock_timestamp() where id=any(chosen);
 else raise exception 'Choose a valid lifecycle action.' using errcode='22023'; end if;
 update private.learning_plans set version=version+1,updated_at=clock_timestamp() where id=_plan;
 insert into private.learning_events(plan_id,actor_id,kind,summary,details) values(_plan,actor,_action,
  case when _action='planStatus' then 'Changed subject plan status to '||target else 'Restored selected goals.' end,_data);
 perform private.bump_workspace(plan.student_id);
 receipt:=jsonb_build_object('planId',_plan);
 update private.learning_requests set result=receipt where actor_id=actor and id=_request;
 return receipt;
end;
$$;

revoke all on function private.decorate_learning_lifecycle(jsonb,uuid),private.learning_uuid_list(jsonb,integer),
 private.apply_learning_lifecycle(text,uuid,integer,uuid,jsonb) from public,anon,authenticated,service_role;

create function private.learning_retention_state(_target text default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); target private.billing_plans; preference private.learning_retention_preferences; snapshot jsonb; limits jsonb;
begin
 perform private.assert_platform_available();perform private.assert_feature(actor,'learning.core');
 perform private.reconcile_learning_capacity(actor);snapshot:=private.feature_snapshot_base(actor);
 select * into target from private.billing_plans where id=coalesce(_target,private.current_free_plan('student')) and audience='student'
  and (catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)
   or id=(select next_plan_id from private.memberships where owner=actor));
 if target.id is null then raise exception 'Choose an available student package.' using errcode='22023'; end if;
 limits:=jsonb_build_object('activePlans',coalesce((target.limits->>'activePlans')::integer,case target.tier when 'premium' then 15 when 'pro' then 5 else 1 end),
  'activeGoals',coalesce((target.limits->>'activeGoals')::integer,case target.tier when 'premium' then 60 when 'pro' then 20 else 3 end));
 select * into preference from private.learning_retention_preferences where owner=actor;
 return jsonb_build_object('target',jsonb_build_object('id',target.id,'name',target.name,'tier',target.tier,'limits',limits),
  'currentLimits',snapshot->'limits','effectiveAt',snapshot#>'{features,validUntil}','version',coalesce(preference.version,0),
  'planIds',case when preference.target_plan_id=target.id then to_jsonb(preference.plan_ids) else '[]'::jsonb end,
  'goalIds',case when preference.target_plan_id=target.id then to_jsonb(preference.goal_ids) else '[]'::jsonb end,
  'plans',coalesce((select jsonb_agg(jsonb_build_object('id',id,'title',title,'status',status) order by last_activity_at desc,created_at desc,id desc)
   from private.learning_plans where student_id=actor and status in ('active','paused')),'[]'::jsonb),
  'goals',coalesce((select jsonb_agg(jsonb_build_object('id',g.id,'planId',p.id,'title',v.config->>'title','status',g.status)
    order by g.last_activity_at desc,g.created_at desc,g.id desc) from private.learning_goals g join private.learning_plans p on p.id=g.plan_id
    join private.learning_goal_versions v on v.goal_id=g.id and v.version=g.active_revision where p.student_id=actor
    and p.status in ('active','paused') and g.status in ('active','paused') and g.achieved_at is null),'[]'::jsonb));
end;
$$;
create function private.save_learning_retention(_target text,_plans jsonb,_goals jsonb,_version integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); state jsonb; plans uuid[]; goals uuid[]; current_version integer;
begin
 perform private.learning_quota_lock(actor);state:=private.learning_retention_state(_target);
 plans:=private.learning_uuid_list(_plans,15);goals:=private.learning_uuid_list(_goals,60);
 current_version:=(state->>'version')::integer;
 if _version is distinct from current_version then raise exception 'Your saved choices changed. Refresh and review them.' using errcode='PT409'; end if;
 if cardinality(plans)>(state#>>'{target,limits,activePlans}')::integer or cardinality(goals)>(state#>>'{target,limits,activeGoals}')::integer then
  raise exception 'Choose records within the target package limits.' using errcode='22023'; end if;
 if exists(select 1 from unnest(plans) row(id) where not exists(select 1 from private.learning_plans p where p.id=row.id and p.student_id=actor and p.status in ('active','paused')))
  or exists(select 1 from unnest(goals) row(id) where not exists(select 1 from private.learning_goals g join private.learning_plans p on p.id=g.plan_id
   where g.id=row.id and p.student_id=actor and p.id=any(plans) and p.status in ('active','paused') and g.status in ('active','paused') and g.achieved_at is null)) then
  raise exception 'Choose your active goals within the selected subject plans.' using errcode='22023'; end if;
 insert into private.learning_retention_preferences(owner,target_plan_id,plan_ids,goal_ids,version)
 values(actor,state#>>'{target,id}',plans,goals,1) on conflict(owner) do update set target_plan_id=excluded.target_plan_id,
  plan_ids=excluded.plan_ids,goal_ids=excluded.goal_ids,version=private.learning_retention_preferences.version+1,updated_at=clock_timestamp();
 return private.learning_retention_state(_target);
end;
$$;
revoke all on function private.learning_retention_state(text),private.save_learning_retention(text,jsonb,jsonb,integer) from public,anon,authenticated,service_role;
grant execute on function private.learning_retention_state(text),private.save_learning_retention(text,jsonb,jsonb,integer) to authenticated;
create function public.my_learning_retention(_target text default null) returns jsonb language sql security invoker set search_path='' as $$select private.learning_retention_state(_target)$$;
create function public.save_my_learning_retention(_target text,_plans jsonb,_goals jsonb,_version integer) returns jsonb language sql security invoker set search_path='' as $$select private.save_learning_retention(_target,_plans,_goals,_version)$$;
revoke all on function public.my_learning_retention(text),public.save_my_learning_retention(text,jsonb,jsonb,integer) from public,anon,authenticated,service_role;
grant execute on function public.my_learning_retention(text),public.save_my_learning_retention(text,jsonb,jsonb,integer) to authenticated;
notify pgrst,'reload schema';

CREATE OR REPLACE FUNCTION public.my_learning_progress(_plan uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare actor uuid := (select auth.uid()); progress jsonb; age_state text;
begin
  if _plan is not null then
    perform private.assert_feature(private.feature_owner(actor,'learning.core',_plan),'learning.core');
    if not exists(select 1 from private.learning_plans where id=_plan and student_id=actor) then
      perform private.assert_feature(actor,'booking.single');
    end if;
  elsif exists(select 1 from public.profiles where id=actor and role='student') then
    if not (private.feature_decision(actor,'learning.core')->>'allowed')::boolean then
      return jsonb_build_object('plans','[]'::jsonb,'candidates','[]'::jsonb,'enabled',false,
        'ageState',private.learning_age_state(actor),'access',private.feature_decision(actor,'learning.core'),
        'tutorialSeen',exists(select 1 from private.learning_tutorial_views where user_id=actor));
    end if;
  else
    perform private.assert_feature(actor,'booking.single');
  end if;
  if _plan is not null then
    perform private.reconcile_learning_capacity((select student_id from private.learning_plans where id=_plan));
  elsif exists(select 1 from public.profiles where id=actor and role='student') then
    perform private.reconcile_learning_capacity(actor);
  end if;
  progress := private.decorate_learning_lifecycle(private.my_learning_progress(_plan),_plan);
  if _plan is not null then return progress; end if;
  if exists(select 1 from public.profiles where id=actor and role='student') then
    age_state := private.learning_age_state(actor);
  end if;
  return progress || jsonb_build_object(
    'ageState',age_state,
    'candidates',coalesce((select jsonb_agg(candidate || jsonb_build_object('ready',
      (candidate->>'ready')::boolean and private.learning_age_state((candidate->>'studentId')::uuid)='enabled') order by seq)
      from jsonb_array_elements(progress->'candidates') with ordinality as items(candidate,seq)),'[]'::jsonb),
    'tutorialSeen',exists(select 1 from private.learning_tutorial_views where user_id=actor)
  );
end;
$function$;

