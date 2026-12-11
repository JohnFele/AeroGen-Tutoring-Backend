-- JOH-28: the existing canonical calculator gains an optional date scope; all-time callers stay unchanged.
alter function private.feature_policy(text) rename to feature_policy_before_on_demand_reports;
create function private.feature_policy(_feature text) returns jsonb language sql immutable set search_path='' as $$
 select private.feature_policy_before_on_demand_reports(_feature)||case when _feature in ('learning.report.monthly','learning.report.flexible','tutor.report.individual') then '{"ready":true}'::jsonb else '{}'::jsonb end;
$$;
revoke all on function private.feature_policy(text) from public,anon,authenticated,service_role;
create index if not exists learning_entries_report_period on private.learning_entries(plan_id,recorded_on,created_at,id);
create function private.canonical_learning_progress(_goal private.learning_goals,_config jsonb,_from date,_to date) returns jsonb
language plpgsql stable set search_path='' as $$
declare self_recorded boolean:=coalesce(_config->>'source'='self_recorded',false);metric text:=_config->>'type';
 anchor private.learning_entries;observation private.learning_entries;academic jsonb;scope jsonb;chart jsonb:='[]'::jsonb;
 baseline numeric;current_score numeric;previous_score numeric;target numeric:=(_config->>'target')::numeric;
 observations integer:=0;qualifying integer:=0;required_n integer;gap integer:=coalesce((_config->>'minGapDays')::integer,0);last_success date;
 progress numeric;detail text;met boolean:=false;already_met boolean:=false;eligible boolean:=false;academic_achievement boolean:=false;
 state text:=_goal.status;baseline_state text:='missing';completed integer:=0;
begin
 if _from is not null then
  -- A period starts with its own first qualifying observation; do not borrow an outside baseline.
  _goal.baseline_id:=null;
  if (_goal.achieved_at at time zone 'Africa/Johannesburg')::date not between _from and _to then _goal.achieved_at:=null;end if;
 end if;
 select coalesce(nullif(p.education_snapshot,'{}'::jsonb),jsonb_build_object('subjectId',p.subject_id,'context',p.context)) into academic from private.learning_plans p where p.id=_goal.plan_id;
 scope:=jsonb_build_object('planId',_goal.plan_id,'goalId',_goal.id,'goalRevision',_goal.active_revision,'education',academic);
 if metric='score' then
  required_n:=coalesce((_config->>'requiredChecks')::integer,1);
  if _goal.baseline_id is not null then
   select * into anchor from private.learning_entries e where e.id=_goal.baseline_id and e.goal_id=_goal.id and (_from is null or e.recorded_on>=_from) and (_to is null or e.recorded_on<=_to) and e.plan_id=_goal.plan_id
    and e.kind='assessment' and private.progress_assessment_qualifies(e.data,_config);
   baseline_state:=case when anchor.id is null then 'invalid' else 'recorded' end;
  else
   -- Legacy records can resolve a baseline from genuine qualifying evidence, never from a browser fallback.
   select * into anchor from private.learning_entries e where e.goal_id=_goal.id and (_from is null or e.recorded_on>=_from) and (_to is null or e.recorded_on<=_to) and e.plan_id=_goal.plan_id and e.kind='assessment'
    and private.progress_assessment_qualifies(e.data,_config) order by e.recorded_on,e.created_at,e.id limit 1;
   if anchor.id is not null then baseline_state:='derived_from_evidence';end if;
  end if;
  if anchor.id is not null then
   baseline:=round((anchor.data->>'score')::numeric/(anchor.data->>'maxScore')::numeric*100,1);
   already_met:=baseline>=target;
   for observation in select * from private.learning_entries e where e.goal_id=_goal.id and (_from is null or e.recorded_on>=_from) and (_to is null or e.recorded_on<=_to) and e.plan_id=_goal.plan_id and e.kind='assessment'
    and (e.recorded_on,e.created_at,e.id)>=(anchor.recorded_on,anchor.created_at,anchor.id)
    and private.progress_assessment_qualifies(e.data,_config) order by e.recorded_on,e.created_at,e.id loop
    previous_score:=current_score;current_score:=round((observation.data->>'score')::numeric/(observation.data->>'maxScore')::numeric*100,1);
    observations:=observations+1;
    if current_score>=target and (last_success is null or observation.recorded_on-last_success>=gap) then qualifying:=qualifying+1;last_success:=observation.recorded_on;end if;
    chart:=chart||jsonb_build_array(observation.data||jsonb_build_object('id',observation.id,'date',observation.recorded_on,'createdAt',observation.created_at,'percentage',current_score));
    -- Keep the original baseline and latest 99 points. Calculation still uses every observation.
    if jsonb_array_length(chart)>100 then chart:=chart-1;end if;
   end loop;
  end if;
  met:=coalesce(not already_met and observations>=2 and current_score>=target and qualifying>=required_n,false);
  if anchor.id is null then detail:=case when baseline_state='invalid' then 'The recorded baseline no longer qualifies. Review its evidence requirements.' else 'Starting assessment needed' end;
  elsif already_met then detail:='The baseline already meets this target. Agree a higher target to measure improvement.';
  elsif observations<2 then detail:=format('Baseline %s%% recorded. Add a comparable independent follow-up result.',baseline);
  else
   progress:=least(100,greatest(0,round((current_score-baseline)/(target-baseline)*100)));
   detail:=format('%s%% → %s%% · target %s%% · %s/%s qualifying checks',baseline,current_score,target,least(qualifying,required_n),required_n);
  end if;
 elsif metric='skill' then
  required_n:=coalesce((_config->>'requiredDemonstrations')::integer,1);
  for observation in select * from private.learning_entries e where e.goal_id=_goal.id and (_from is null or e.recorded_on>=_from) and (_to is null or e.recorded_on<=_to) and e.plan_id=_goal.plan_id and e.kind='work'
   and e.data->>'skillId'=_config->>'skillId' and case when self_recorded then e.data->>'source'='Self-recorded' and e.data ? 'selfLevel'
    else e.data->>'source' is distinct from 'Self-recorded' and e.data->>'status' in ('reviewed','revision') end
   order by e.recorded_on,e.created_at,e.id loop
   observations:=observations+1;
   if observation.data->>'conditions'='Independent'
    and (case when self_recorded then observation.data->>'selfLevel' in ('Independent','Secure')
     else observation.data->>'status'='reviewed' and observation.data->>'level' in ('Independent','Secure') end)
    and (last_success is null or observation.recorded_on-last_success>=gap) then qualifying:=qualifying+1;last_success:=observation.recorded_on;end if;
  end loop;
  if observations>0 then progress:=least(100,round(qualifying::numeric/required_n*100));end if;
  met:=qualifying>=required_n;
  detail:=case when observations=0 then 'Not assessed yet. Record suitable skill evidence.' else format('%s / %s independent demonstrations',qualifying,required_n) end;
 elsif metric='habit' then
  required_n:=target;
  select count(*),count(*) filter(where coalesce((e.data->>'completed')::boolean,false)) into observations,completed
   from private.learning_entries e where e.goal_id=_goal.id and (_from is null or e.recorded_on>=_from) and (_to is null or e.recorded_on<=_to) and e.plan_id=_goal.plan_id and e.kind='practice'
    and case when self_recorded then e.data->>'source'='Self-recorded' else e.data->>'source' is distinct from 'Self-recorded' end;
  qualifying:=completed;progress:=least(100,round(completed::numeric/nullif(target,0)*100));met:=completed>=target;
  detail:=format('%s / %s practice activities completed',completed,target);
 end if;
 if self_recorded then detail:=detail||' · self-recorded';end if;
 if _goal.active_revision is null then progress:=null;met:=false;detail:='Agree this goal before recording evidence.';end if;
 eligible:=not self_recorded and met and not already_met and _goal.active_revision is not null;
 academic_achievement:=eligible and metric in ('score','skill') and _goal.achieved_at is not null;
 if self_recorded and state='archived' and _goal.archive_reason='personal_completed' then state:='completed';
 elsif not self_recorded and state='active' and (academic_achievement or (metric='habit' and met)) then state:='achieved';end if;
 return jsonb_build_object('modelVersion',1,'metric',metric,'source',case when self_recorded then 'self_recorded' when metric='habit' then 'agreed_practice' else 'tutor_reviewed' end,
  'scope',scope,'baseline',baseline,'current',current_score,'baselineId',anchor.id,'baselineState',baseline_state,'targetAlreadyMet',already_met,
  'progress',progress,'detail',detail,'status',state,'eligible',eligible,'targetMet',met,'academicAchievement',academic_achievement,
  'change',case when observations>=2 and metric='score' then round(current_score-baseline,1) end,'previousChange',case when metric='score' then round(current_score-previous_score,1) end,
  'sampleCount',observations,'qualifyingCount',qualifying,'requiredCount',required_n,'minimumGapDays',gap,'chart',chart,'chartTruncated',observations>jsonb_array_length(chart) and metric='score');
end;
$$;

create or replace function private.canonical_learning_progress(_goal private.learning_goals,_config jsonb) returns jsonb language sql stable set search_path='' as $$select private.canonical_learning_progress(_goal,_config,null,null);$$;
revoke all on function private.canonical_learning_progress(private.learning_goals,jsonb,date,date) from public,anon,authenticated,service_role;

create function private.learning_report_context(_plan uuid,_from date,_to date,_mode text) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();role_name text;detail jsonb;snapshot jsonb;today date:=(statement_timestamp() at time zone 'Africa/Johannesburg')::date;
begin
 perform private.assert_platform_available();
 select role into role_name from public.profiles where id=actor;
 if actor is null or role_name not in ('student','tutor') then raise exception 'Sign in with a learner or approved tutor account.' using errcode='42501';end if;
 if _mode is null or _mode not in ('monthly','custom') or _from is null or _to is null or _from<date '1900-01-01' or _from>today or _to<_from or _to-_from>365 then raise exception 'Choose a valid reporting period of up to 366 days.' using errcode='22023';end if;
 if _mode='monthly' and (_from<>date_trunc('month',_from)::date or _to<>(date_trunc('month',_from)+interval '1 month - 1 day')::date) then raise exception 'Monthly reports must cover one calendar month.' using errcode='22023';end if;
 if _mode='custom' and _to>today then raise exception 'The report end date cannot be in the future.' using errcode='22023';end if;
 if role_name='student' then perform private.assert_feature(actor,case when _mode='custom' then 'learning.report.flexible' else 'learning.report.monthly' end);
 else
  perform private.assert_feature(actor,'tutor.report.individual');snapshot:=private.feature_snapshot(actor);
  if _mode='custom' and private.feature_rank(snapshot#>>'{features,tier}')<2 then raise exception 'Premium is required for custom-period reports.' using errcode='42501';end if;
 end if;
 detail:=public.my_learning_progress(_plan)->'plan';
 if detail is null or detail->>'canRead' is distinct from 'true' then raise exception 'This subject plan is unavailable.' using errcode='42501';end if;
 perform private.assert_feature((detail->>'studentId')::uuid,'learning.core');
 if actor<>(detail->>'studentId')::uuid and not private.guardian_sharing_allowed((detail->>'studentId')::uuid) then raise exception 'Current learner sharing permission is required.' using errcode='42501';end if;
 return jsonb_build_object('ownerId',actor,'role',role_name,'plan',detail);
end;$$;

create function private.my_learning_report(_plan uuid,_from date,_to date,_mode text) returns jsonb language plpgsql security definer set search_path='' as $$
declare context jsonb:=private.learning_report_context(_plan,_from,_to,_mode);detail jsonb:=context->'plan';through date:=least(_to,(statement_timestamp() at time zone 'Africa/Johannesburg')::date);
 goals jsonb;rows jsonb;entry_kind text;observations jsonb:='{}';goal_data jsonb;g private.learning_goals;result jsonb;version_now integer;
begin
 if jsonb_array_length(detail->'goals')>100 or (select count(*) from private.learning_entries where plan_id=_plan and recorded_on between _from and through)>500 then raise exception 'This report is too large. Choose a shorter period.' using errcode='22023';end if;
 goals:='[]';
 for goal_data in select value from jsonb_array_elements(detail->'goals') loop
  select * into g from private.learning_goals where id=(goal_data->>'id')::uuid and plan_id=_plan;
  result:=private.canonical_learning_progress(g,goal_data,_from,through);
  goals:=goals||jsonb_build_array(jsonb_build_object('id',g.id,'title',goal_data->>'title','type',goal_data->>'type','criteria',goal_data->>'criteria','target',goal_data->'target','currentStatus',goal_data->>'status','goalRevision',g.active_revision,'dueDate',goal_data->>'dueDate','result',result));
 end loop;
 foreach entry_kind in array array['assessment','work','practice','note'] loop
  select coalesce(jsonb_agg(e.data||jsonb_build_object('id',e.id,'goalId',e.goal_id,'date',e.recorded_on,
    'percentage',case when e.kind='assessment' and jsonb_typeof(e.data->'score')='number' and (e.data->>'maxScore')::numeric>0 then round((e.data->>'score')::numeric/(e.data->>'maxScore')::numeric*100,1) end) order by e.recorded_on,e.created_at,e.id),'[]') into rows
  from private.learning_entries e where e.plan_id=_plan and e.kind=entry_kind and e.recorded_on between _from and through
   and (e.goal_id is null or exists(select 1 from jsonb_array_elements(detail->'goals')visible where visible->>'id'=e.goal_id::text));
  observations:=jsonb_set(observations,array[case entry_kind when 'assessment' then 'assessments' when 'work' then 'work' when 'practice' then 'practice' else 'notes' end],rows);
 end loop;
 select version into version_now from private.learning_plans where id=_plan;
 if version_now is distinct from (detail->>'version')::integer then raise exception 'The plan changed while preparing this report. Retry to use the latest records.' using errcode='PT409';end if;
 return jsonb_build_object('schemaVersion',1,'reportId',gen_random_uuid(),'generatedAt',clock_timestamp(),'dataAsOf',statement_timestamp(),
  'recipientId',context->>'ownerId','requestedBy',jsonb_build_object('id',context->>'ownerId','role',context->>'role','name',(select concat_ws(' ',first_name,last_name) from public.profiles where id=auth.uid())),
  'period',jsonb_build_object('from',_from,'to',_to,'through',through,'mode',_mode,'timeZone','Africa/Johannesburg'),
  'plan',(detail-'goals'-'assessments'-'evidence'-'activities'-'notes'-'skills'-'requests'-'completedLessons'-'progressSummary'-'capacity'),
  'goals',goals,'observations',observations);
end;$$;
create function public.my_learning_report(_plan uuid,_from date,_to date,_mode text default 'monthly') returns jsonb language sql security invoker set search_path='' as $$select private.my_learning_report(_plan,_from,_to,_mode);$$;
create function private.check_learning_report_access(_plan uuid,_from date,_to date,_mode text) returns jsonb language plpgsql security definer set search_path='' as $$
declare context jsonb:=private.learning_report_context(_plan,_from,_to,_mode);
begin return jsonb_build_object('ownerId',context->>'ownerId','planVersion',context#>'{plan,version}');end;$$;
create function public.check_learning_report_access(_plan uuid,_from date,_to date,_mode text default 'monthly') returns jsonb language sql security invoker set search_path='' as $$select private.check_learning_report_access(_plan,_from,_to,_mode);$$;
revoke all on function private.learning_report_context(uuid,date,date,text),private.my_learning_report(uuid,date,date,text),private.check_learning_report_access(uuid,date,date,text),public.my_learning_report(uuid,date,date,text),public.check_learning_report_access(uuid,date,date,text) from public,anon,authenticated,service_role;
grant execute on function private.my_learning_report(uuid,date,date,text),private.check_learning_report_access(uuid,date,date,text),public.my_learning_report(uuid,date,date,text),public.check_learning_report_access(uuid,date,date,text) to authenticated;
notify pgrst,'reload schema';
