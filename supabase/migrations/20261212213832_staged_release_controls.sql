-- Restrictive staged switches; never grant a tier, consent, lessons, payment or achievement.
create table private.release_controls(
 feature text primary key check(feature in('advanced_tools','report_automation')),
 stage text not null default 'public' check(stage in('paused','pilot','public')),
 pilots uuid[] not null default '{}', version integer not null default 1,
 updated_at timestamptz not null default now(),updated_by uuid references public.profiles(id),
 reason text not null default 'Preserve existing availability on installation.'
);
insert into private.release_controls(feature) values('advanced_tools'),('report_automation');
create table private.release_control_history(
 id bigint generated always as identity primary key,feature text not null,
 previous jsonb not null,current jsonb not null,actor uuid not null references public.profiles(id),created_at timestamptz not null default now()
);
alter table private.release_controls enable row level security;
alter table private.release_control_history enable row level security;
revoke all on private.release_controls,private.release_control_history from public,anon,authenticated,service_role;
create table private.release_pilot_results(
 id uuid primary key default gen_random_uuid(),recorded_by uuid not null references public.profiles(id),created_at timestamptz not null default now(),
 participant_ref text not null check(participant_ref ~ '^P-[A-Z0-9]{4,12}$'),
 scenario text not null check(scenario in('trial','learning','sharing','quota_downgrade','featured','accessibility')),
 audience text not null check(audience in('student','tutor')),tier text not null check(tier in('free','premium')),
 device text not null check(device in('mobile','desktop')),theme text not null check(theme in('light','dark')),
 outcome text not null check(outcome in('passed','blocked','needs_help')),
 teachback text not null check(teachback in('accurate','needs_help','not_tested')),
 build_ref text not null check(build_ref ~ '^[a-zA-Z0-9._-]{5,80}$'),
 issue_ref text not null default '' check(length(issue_ref)<=80 and issue_ref ~ '^[a-zA-Z0-9._-]*$')
);
alter table private.release_pilot_results enable row level security;
revoke all on private.release_pilot_results from public,anon,authenticated,service_role;
create function private.release_pilots(_result jsonb default null) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if not private.is_platform_admin() then raise exception 'Administrator verification required.' using errcode='42501';end if;
 if _result is not null then
  if jsonb_typeof(_result)<>'object' or _result-array['participant_ref','scenario','audience','tier','device','theme','outcome','teachback','build_ref','issue_ref']<>'{}' or _result->>'outcome'='passed' and _result->>'teachback'<>'accurate' then raise exception 'Record the actual task outcome and accurate teach-back before marking a pass.' using errcode='22023';end if;
  insert into private.release_pilot_results(recorded_by,participant_ref,scenario,audience,tier,device,theme,outcome,teachback,build_ref,issue_ref)
   values((select auth.uid()),_result->>'participant_ref',_result->>'scenario',_result->>'audience',_result->>'tier',_result->>'device',_result->>'theme',_result->>'outcome',_result->>'teachback',_result->>'build_ref',coalesce(_result->>'issue_ref',''));
 end if;
 return jsonb_build_object('results',(select coalesce(jsonb_agg(to_jsonb(r)),'[]') from(select * from private.release_pilot_results order by created_at desc,id desc limit 50) r),'total',(select count(*) from private.release_pilot_results),'definition','Human-observed task results only. Rehearsals and automated tests do not prove user comprehension. Teach-back covers target vs improvement, self-recorded vs verified results, tools vs tuition, and Featured meaning.');
end;$$;
revoke all on function private.release_pilots(jsonb) from public,anon,authenticated,service_role;
grant execute on function private.release_pilots(jsonb) to authenticated;
create function public.admin_release_pilots(_result jsonb default null) returns jsonb language sql security invoker set search_path='' as $$select private.release_pilots(_result)$$;
revoke all on function public.admin_release_pilots(jsonb) from public,anon,authenticated,service_role;
grant execute on function public.admin_release_pilots(jsonb) to authenticated;
create function private.admin_release_controls() returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if not private.is_platform_admin() then raise exception 'Administrator verification required.' using errcode='42501';end if;
 return jsonb_build_object('controls',(select jsonb_agg(to_jsonb(c) order by feature) from private.release_controls c),'history',(select coalesce(jsonb_agg(to_jsonb(h)),'[]') from(select * from private.release_control_history order by id desc limit 20) h));
end;$$;
create function private.change_release_control(_feature text,_stage text,_version integer,_reason text,_pilots uuid[]) returns jsonb language plpgsql security definer set search_path='' as $$
declare old private.release_controls; saved private.release_controls;
begin
 if not private.is_platform_admin() or not exists(select 1 from public.profiles where id=(select auth.uid()) and role='superUser') then raise exception 'Verified superuser required.' using errcode='42501';end if;
 if _feature is null or _stage is null or _stage not in('paused','pilot','public') or _version is null or _reason is null or length(btrim(_reason)) not between 20 and 500 or _pilots is null or cardinality(_pilots)>100 or array_position(_pilots,null) is not null then raise exception 'Check the stage, pilot IDs and reason.' using errcode='22023';end if;
 if exists(select 1 from unnest(_pilots) u(id) where not exists(select 1 from public.profiles p where p.id=u.id and p.role in('student','tutor'))) then raise exception 'Pilot IDs must refer to existing learner or tutor accounts.' using errcode='22023';end if;
 if _stage='pilot' and cardinality(_pilots)=0 then raise exception 'Choose at least one pilot account.' using errcode='22023';end if;
 select * into old from private.release_controls where feature=_feature for update;
 if old.feature is null then raise exception 'Unknown release feature.' using errcode='22023';end if;
 if old.version<>_version then raise exception 'Release controls changed. Reload before saving.' using errcode='PT409';end if;
 update private.release_controls set stage=_stage,pilots=_pilots,version=version+1,updated_at=clock_timestamp(),updated_by=(select auth.uid()),reason=btrim(_reason) where feature=_feature returning * into saved;
 insert into private.release_control_history(feature,previous,current,actor) values(_feature,to_jsonb(old),to_jsonb(saved),(select auth.uid()));
 return private.admin_release_controls();
end;$$;
alter function private.feature_decision(uuid,text,jsonb) rename to feature_decision_before_release;
create function private.feature_decision(_owner uuid,_feature text,_snapshot jsonb default null) returns jsonb language plpgsql set search_path='' as $$
declare decision jsonb:=private.feature_decision_before_release(_owner,_feature,_snapshot);control private.release_controls;
begin
 if (decision->>'allowed')::boolean and private.feature_policy(_feature)->>'minimumTier' in('pro','premium') then
  select * into control from private.release_controls where feature=case when _feature in('learning.report.scheduled','tutor.report.scheduled') then 'report_automation' else 'advanced_tools' end;
  if control.stage='paused' or control.stage='pilot' and not(_owner=any(control.pilots)) then
   return decision||jsonb_build_object('allowed',false,'code','FEATURE_NOT_READY','releaseStage',control.stage);
  end if;
 end if;
 return decision;
end;$$;
alter function private.feature_snapshot(uuid) rename to feature_snapshot_before_release;
create function private.feature_snapshot(_owner uuid) returns jsonb language plpgsql set search_path='' as $$
declare snapshot jsonb:=private.feature_snapshot_before_release(_owner);revision text;
begin
 select string_agg(feature||':'||version,',' order by feature) into revision from private.release_controls;
 return snapshot||jsonb_build_object('releaseVersion',revision,'version',(snapshot->>'version')||':release:'||md5(revision));
end;$$;
revoke all on function private.admin_release_controls(),private.change_release_control(text,text,integer,text,uuid[]),private.feature_decision(uuid,text,jsonb),private.feature_snapshot(uuid) from public,anon,authenticated,service_role;
grant execute on function private.admin_release_controls(),private.change_release_control(text,text,integer,text,uuid[]) to authenticated;
create function public.admin_release_controls() returns jsonb language sql security invoker set search_path='' as $$select private.admin_release_controls()$$;
create function public.change_release_control(_feature text,_stage text,_version integer,_reason text,_pilots uuid[]) returns jsonb language sql security invoker set search_path='' as $$select private.change_release_control(_feature,_stage,_version,_reason,_pilots)$$;
revoke all on function public.admin_release_controls(),public.change_release_control(text,text,integer,text,uuid[]) from public,anon,authenticated,service_role;
grant execute on function public.admin_release_controls(),public.change_release_control(text,text,integer,text,uuid[]) to authenticated;
