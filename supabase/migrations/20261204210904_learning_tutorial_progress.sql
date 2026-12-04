-- JOH-21: tutorial state is private, account-owned metadata, independent of memberships.
create table private.learning_tutorial_progress(
 owner uuid primary key references public.profiles(id) on delete cascade,
 audience text not null check(audience in ('student','tutor')),
 step smallint not null default 0 check(step between 0 and 6),
 status text not null default 'new' check(status in ('new','in_progress','paused','complete')),
 plan_id uuid references private.learning_plans(id) on delete set null,
 goal_id uuid references private.learning_goals(id) on delete set null,
 version integer not null default 0 check(version>=0),
 run_number integer not null default 1 check(run_number>0),
 started_at timestamptz not null default now(),phase_started_at timestamptz not null default now(),
 completed_at timestamptz,updated_at timestamptz not null default now(),
 last_request uuid,last_intent jsonb,
 check((status='complete')=(step=6))
);
alter table private.learning_tutorial_progress enable row level security;
create index learning_tutorial_plan on private.learning_tutorial_progress(plan_id);
create index learning_tutorial_goal on private.learning_tutorial_progress(goal_id);
revoke all on private.learning_tutorial_progress from public,anon,authenticated,service_role;

create function private.tutorial_plan_detail(_id uuid) returns jsonb language plpgsql set search_path='' as $$
begin
 if _id is null then return null;end if;
 return public.my_learning_progress(_id)->'plan';
exception when sqlstate 'PT404' or insufficient_privilege then return null;
end;
$$;

create function private.my_learning_tutorial() returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();saved private.learning_tutorial_progress;legacy timestamptz;detail jsonb;role_name text;
begin
 select role into role_name from public.profiles where id=actor;
 if role_name not in ('student','tutor') or role_name is null or (role_name='tutor' and not private.learning_tutor_approved(actor)) then raise exception 'A learner or approved tutor account is required.' using errcode='42501';end if;
 select * into saved from private.learning_tutorial_progress where owner=actor;
 if saved.owner is null then
  select seen_at into legacy from private.learning_tutorial_views where user_id=actor;
  return jsonb_build_object('tutorial',jsonb_build_object('ownerId',actor,'modelVersion',1,'step',case when legacy is null then 0 else 6 end,
   'status',case when legacy is null then 'new' else 'complete' end,'version',0,'planId',null,'goalId',null,'everCompleted',legacy is not null,'planUnavailable',false));
 end if;
 detail:=private.tutorial_plan_detail(saved.plan_id);
 return jsonb_build_object('tutorial',jsonb_build_object('ownerId',actor,'modelVersion',1,'step',saved.step,'status',saved.status,'version',saved.version,
  'planId',case when (detail->>'canRead')::boolean then saved.plan_id end,'goalId',case when (detail->>'canRead')::boolean then saved.goal_id end,
  'everCompleted',saved.completed_at is not null,'planUnavailable',saved.plan_id is not null and not coalesce((detail->>'canRead')::boolean,false),
  'run',saved.run_number,'updatedAt',saved.updated_at));
end;
$$;

create function private.save_my_learning_tutorial(_event text,_version integer,_request uuid,_plan uuid,_goal uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();role_name text;saved private.learning_tutorial_progress;legacy timestamptz;detail jsonb;chosen uuid;config jsonb;intent jsonb;next_step integer;
begin
 perform private.assert_platform_available();
 -- This also validates the current account role, without requiring learning consent just to pause the guide.
 perform private.my_learning_tutorial();select role into role_name from public.profiles where id=actor;
 if _event is null or _event not in ('begin','pause','resume','replay','openPlan','savedGoal','chooseGoal','viewGoal','viewEvidence','savedEvidence','savedNote')
  or _version is null or _version<0 or _request is null then raise exception 'Choose a valid tutorial action.' using errcode='22023';end if;
 if (_event='openPlan' and _plan is null) or (_event='chooseGoal' and _goal is null) then raise exception 'Choose the tutorial plan or goal.' using errcode='22023';end if;
 select seen_at into legacy from private.learning_tutorial_views where user_id=actor;
 insert into private.learning_tutorial_progress(owner,audience,step,status,completed_at)
 values(actor,role_name,case when legacy is null then 0 else 6 end,case when legacy is null then 'new' else 'complete' end,legacy) on conflict(owner) do nothing;
 select * into saved from private.learning_tutorial_progress where owner=actor for update;
 intent:=jsonb_build_object('event',_event,'version',_version,'plan',_plan,'goal',_goal);
 if saved.last_request=_request then
  if saved.last_intent is distinct from intent then raise exception 'This tutorial request changed. Reload its current progress.' using errcode='PT409';end if;
  return private.my_learning_tutorial();
 end if;
 if _version<>saved.version then raise exception 'Tutorial progress changed on another device. Reload it before continuing.' using errcode='PT409';end if;
 next_step:=saved.step;
 if _event='replay' then
  saved.step:=0;saved.status:='in_progress';saved.plan_id:=null;saved.goal_id:=null;saved.run_number:=saved.run_number+1;saved.started_at:=now();saved.phase_started_at:=now();
 elsif _event in ('pause','resume','begin') then
  if saved.status<>'complete' then saved.status:=case when _event='pause' then 'paused' else 'in_progress' end;end if;
 else
  if saved.status='complete' then raise exception 'Replay the tutorial explicitly before starting a new walkthrough.' using errcode='PT409';end if;
  detail:=private.tutorial_plan_detail(coalesce(_plan,saved.plan_id));
  if not coalesce((detail->>'canRead')::boolean,false) then raise exception 'The learner must approve access to this plan before continuing.' using errcode='42501';end if;
  if _event='openPlan' then
   if saved.step=0 or saved.plan_id is distinct from _plan then saved.plan_id:=_plan;saved.goal_id:=null;next_step:=1;
   else raise exception 'Continue the current tutorial procedure.' using errcode='PT409';end if;
  elsif _plan is not null and _plan is distinct from saved.plan_id then raise exception 'Open this subject plan before continuing its tutorial.' using errcode='PT409';
  elsif saved.step=1 and _event in ('savedGoal','chooseGoal') then
   select g.id,v.config into chosen,config from private.learning_goals g join private.learning_goal_versions v on v.goal_id=g.id
    and (v.version=g.active_revision or (g.active_revision is null and v.state='proposed'))
    where g.plan_id=saved.plan_id and g.status in ('active','proposed') and (_goal is null or g.id=_goal)
     and (role_name='student' or v.config->>'source' is distinct from 'self_recorded')
     and (_event='chooseGoal' or (v.proposer=actor and v.created_at>=saved.phase_started_at))
    order by v.created_at desc,v.version desc limit 1;
   if chosen is null then raise exception 'Save or select a suitable goal in this plan first.' using errcode='PT409';end if;
   saved.goal_id:=chosen;next_step:=2;
  elsif saved.step=2 and _event='viewGoal' then next_step:=3;
  elsif saved.step=3 and _event='viewEvidence' then next_step:=4;
  elsif saved.step=4 and _event='savedEvidence' then
   select v.config into config from private.learning_goals g join private.learning_goal_versions v on v.goal_id=g.id and v.version=g.active_revision
    where g.id=saved.goal_id and g.plan_id=saved.plan_id and g.status='active';
   if config is null or not exists(select 1 from private.learning_entries e where e.plan_id=saved.plan_id and e.goal_id=saved.goal_id and e.author_id=actor
     and e.created_at>=saved.phase_started_at and e.kind=case config->>'type' when 'score' then 'assessment' when 'skill' then 'work' when 'habit' then 'practice' end) then
    raise exception 'Save genuine evidence for the selected active, agreed goal first.' using errcode='PT409';end if;
   next_step:=5;
  elsif saved.step=5 and _event='savedNote' then
   if not exists(select 1 from private.learning_entries e where e.plan_id=saved.plan_id and e.kind='note' and e.author_id=actor and e.created_at>=saved.phase_started_at
     and length(btrim(e.data->>'notes'))>0) then raise exception 'Save your reflection or learner check-in before finishing.' using errcode='PT409';end if;
   next_step:=6;
  else raise exception 'Complete the current tutorial procedure first.' using errcode='PT409';end if;
  saved.step:=next_step;saved.phase_started_at:=now();saved.status:=case when next_step=6 then 'complete' else 'in_progress' end;
  if next_step=6 then
   saved.completed_at:=coalesce(saved.completed_at,now());insert into private.learning_tutorial_views(user_id) values(actor) on conflict do nothing;
  end if;
 end if;
 update private.learning_tutorial_progress set audience=role_name,step=saved.step,status=saved.status,plan_id=saved.plan_id,goal_id=saved.goal_id,
  version=version+1,run_number=saved.run_number,started_at=saved.started_at,phase_started_at=saved.phase_started_at,completed_at=saved.completed_at,
  updated_at=now(),last_request=_request,last_intent=intent where owner=actor;
 return private.my_learning_tutorial();
end;
$$;

create function public.my_learning_tutorial() returns jsonb language sql security invoker set search_path='' as $$select private.my_learning_tutorial();$$;
create function public.save_my_learning_tutorial(_event text,_version integer,_request uuid,_plan uuid default null,_goal uuid default null) returns jsonb
 language sql security invoker set search_path='' as $$select private.save_my_learning_tutorial(_event,_version,_request,_plan,_goal);$$;
-- Legacy completion calls can acknowledge a completed walkthrough but cannot skip its procedures.
create or replace function public.mark_learning_tutorial_seen() returns void language plpgsql security definer set search_path='' as $$
begin
 if not exists(select 1 from private.learning_tutorial_views where user_id=auth.uid()) then
  raise exception 'Complete the saved tutorial procedures before marking it complete.' using errcode='PT409';end if;
end;
$$;
revoke all on function private.tutorial_plan_detail(uuid),private.my_learning_tutorial(),private.save_my_learning_tutorial(text,integer,uuid,uuid,uuid),
 public.my_learning_tutorial(),public.save_my_learning_tutorial(text,integer,uuid,uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.my_learning_tutorial(),private.save_my_learning_tutorial(text,integer,uuid,uuid,uuid),public.my_learning_tutorial(),public.save_my_learning_tutorial(text,integer,uuid,uuid,uuid) to authenticated;
notify pgrst,'reload schema';
