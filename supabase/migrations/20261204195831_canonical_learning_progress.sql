-- JOH-19: one source-aware, versioned read model. Stored evidence/history is not rewritten.
create index if not exists learning_entries_progress_order on private.learning_entries(goal_id,kind,recorded_on,created_at,id);

create function private.progress_assessment_qualifies(_data jsonb,_config jsonb) returns boolean
language sql immutable set search_path='' as $$
 select case when jsonb_typeof(_data->'score')='number' and jsonb_typeof(_data->'maxScore')='number' then
  (_data->>'score')::numeric>=0 and (_data->>'maxScore')::numeric>0 and (_data->>'score')::numeric<=(_data->>'maxScore')::numeric
  and _data->>'conditions'='Independent' and coalesce((_data->>'comparable')::boolean,false)
  and _data->>'category'=_config->>'assessmentType' and coalesce((_data->>'questions')::integer,0)>=coalesce((_config->>'minQuestions')::integer,0)
  and case when _config->>'source'='self_recorded' then _data->>'source'='Self-recorded'
   else _data->>'source' is distinct from 'Self-recorded' and coalesce((_data->>'verified')::boolean,false) and coalesce((_data->>'reviewed')::boolean,false) end
 else false end;
$$;

create function private.canonical_learning_progress(_goal private.learning_goals,_config jsonb) returns jsonb
language plpgsql stable set search_path='' as $$
declare self_recorded boolean:=coalesce(_config->>'source'='self_recorded',false);metric text:=_config->>'type';
 anchor private.learning_entries;observation private.learning_entries;academic jsonb;scope jsonb;chart jsonb:='[]'::jsonb;
 baseline numeric;current_score numeric;previous_score numeric;target numeric:=(_config->>'target')::numeric;
 observations integer:=0;qualifying integer:=0;required_n integer;gap integer:=coalesce((_config->>'minGapDays')::integer,0);last_success date;
 progress numeric;detail text;met boolean:=false;already_met boolean:=false;eligible boolean:=false;academic_achievement boolean:=false;
 state text:=_goal.status;baseline_state text:='missing';completed integer:=0;
begin
 select coalesce(nullif(p.education_snapshot,'{}'::jsonb),jsonb_build_object('subjectId',p.subject_id,'context',p.context)) into academic from private.learning_plans p where p.id=_goal.plan_id;
 scope:=jsonb_build_object('planId',_goal.plan_id,'goalId',_goal.id,'goalRevision',_goal.active_revision,'education',academic);
 if metric='score' then
  required_n:=coalesce((_config->>'requiredChecks')::integer,1);
  if _goal.baseline_id is not null then
   select * into anchor from private.learning_entries e where e.id=_goal.baseline_id and e.goal_id=_goal.id and e.plan_id=_goal.plan_id
    and e.kind='assessment' and private.progress_assessment_qualifies(e.data,_config);
   baseline_state:=case when anchor.id is null then 'invalid' else 'recorded' end;
  else
   -- Legacy records can resolve a baseline from genuine qualifying evidence, never from a browser fallback.
   select * into anchor from private.learning_entries e where e.goal_id=_goal.id and e.plan_id=_goal.plan_id and e.kind='assessment'
    and private.progress_assessment_qualifies(e.data,_config) order by e.recorded_on,e.created_at,e.id limit 1;
   if anchor.id is not null then baseline_state:='derived_from_evidence';end if;
  end if;
  if anchor.id is not null then
   baseline:=round((anchor.data->>'score')::numeric/(anchor.data->>'maxScore')::numeric*100,1);
   already_met:=baseline>=target;
   for observation in select * from private.learning_entries e where e.goal_id=_goal.id and e.plan_id=_goal.plan_id and e.kind='assessment'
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
  for observation in select * from private.learning_entries e where e.goal_id=_goal.id and e.plan_id=_goal.plan_id and e.kind='work'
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
   from private.learning_entries e where e.goal_id=_goal.id and e.plan_id=_goal.plan_id and e.kind='practice'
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

create or replace function private.learning_goal_result(_goal private.learning_goals,_config jsonb) returns jsonb
language sql stable set search_path='' as $$select private.canonical_learning_progress(_goal,_config);$$;
create or replace function private.personal_goal_result(_goal private.learning_goals,_config jsonb) returns jsonb
language sql stable set search_path='' as $$select private.canonical_learning_progress(_goal,_config);$$;

create function private.canonical_plan_summary(_plan private.learning_plans,_detail jsonb) returns jsonb language plpgsql stable set search_path='' as $$
declare personal_view boolean:=_plan.visibility='personal' and private.learning_current_tutor(_plan.id) is null;summary jsonb;pending integer;done integer;
begin
 select jsonb_build_object('modelVersion',1,
  'goals',count(*) filter(where item->>'type' in ('score','skill') and (item->>'personal')::boolean=personal_view),
  'achieved',count(*) filter(where item->>'type' in ('score','skill') and item#>>'{result,status}'='achieved' and item#>>'{result,academicAchievement}'='true' and (item->>'personal')::boolean=personal_view),
  'completedGoals',count(*) filter(where item->>'type' in ('score','skill') and item->>'personal'='true' and item#>>'{result,status}'='completed'),
  'selfRecordedGoals',count(*) filter(where item->>'personal'='true'),'selfCompletedGoals',count(*) filter(where item->>'personal'='true' and item#>>'{result,status}'='completed'),
  'practiceGoals',count(*) filter(where item->>'type'='habit' and (item->>'personal')::boolean=personal_view),
  'practiceTargetsCompleted',count(*) filter(where item->>'type'='habit' and item#>>'{result,targetMet}'='true' and (item->>'personal')::boolean=personal_view)) into summary
 from jsonb_array_elements(_detail->'goals') item where item#>>'{result,status}' not in ('archived','proposed');
 select count(*) into pending from private.learning_entries e where e.plan_id=_plan.id and e.data->>'source' is distinct from 'Self-recorded'
  and ((e.kind='work' and e.data->>'status'='pending') or (e.kind='assessment' and not coalesce((e.data->>'reviewed')::boolean,false)));
 select count(*) into done from private.learning_entries e where e.plan_id=_plan.id and e.kind='practice' and (e.data->>'completed')::boolean;
 return summary||jsonb_build_object('independent',(select count(*) from jsonb_array_elements(_detail->'skills') s where s->>'level' in ('Independent','Secure')),
  'assessed',(select count(*) from jsonb_array_elements(_detail->'skills') s where s->>'level'<>'Not assessed'),'pending',pending,'completed',done,
  'selfSkillObservations',(select count(*) from private.learning_entries e where e.plan_id=_plan.id and e.kind='work' and e.data->>'source'='Self-recorded'));
end;
$$;

alter function private.learning_plan_detail(private.learning_plans,uuid,uuid) rename to learning_plan_detail_before_canonical;
create function private.learning_plan_detail(_plan private.learning_plans,_actor uuid,_tutor uuid) returns jsonb language plpgsql stable set search_path='' as $$
declare detail jsonb;goals jsonb;
begin
 detail:=private.learning_plan_detail_before_canonical(_plan,_actor,_tutor);
 select coalesce(jsonb_agg(item||jsonb_build_object('source',item#>>'{result,source}','personal',item#>>'{result,source}'='self_recorded',
  'status',case when item#>>'{result,source}'='self_recorded' then item#>>'{result,status}' else item->>'status' end,
  'chart',item#>'{result,chart}') order by position),'[]'::jsonb) into goals from jsonb_array_elements(detail->'goals') with ordinality rows(item,position);
 detail:=jsonb_set(detail,'{goals}',goals);
 -- Individual evidence displays use the same mark normalisation as the chart, not a stale cached percentage.
 detail:=jsonb_set(detail,'{assessments}',coalesce((select jsonb_agg(item||jsonb_build_object('percentage',case when jsonb_typeof(item->'score')='number' and (item->>'maxScore')::numeric>0 then round((item->>'score')::numeric/(item->>'maxScore')::numeric*100,1) end) order by n)
  from jsonb_array_elements(detail->'assessments') with ordinality rows(item,n)),'[]'::jsonb));
 return detail||jsonb_build_object('progressSummary',private.canonical_plan_summary(_plan,detail));
end;
$$;

revoke all on function private.progress_assessment_qualifies(jsonb,jsonb),private.canonical_learning_progress(private.learning_goals,jsonb),
 private.canonical_plan_summary(private.learning_plans,jsonb),private.learning_plan_detail(private.learning_plans,uuid,uuid),private.learning_plan_detail_before_canonical(private.learning_plans,uuid,uuid) from public,anon,authenticated,service_role;
notify pgrst,'reload schema';

-- Reuse the canonical goal chart rather than replacing it with the legacy personal series.
create or replace function private.personal_plan_json(_id uuid,_detail boolean default false) returns jsonb language plpgsql set search_path='' as $$
declare p private.learning_plans;actor uuid:=auth.uid();tutor uuid;result jsonb;detail jsonb;rows jsonb;snapshot jsonb;
begin
 select * into p from private.learning_plans where id=_id and visibility='personal';
 if not found then raise exception 'Personal plan unavailable.' using errcode='PT404';end if;
 tutor:=private.learning_current_tutor(p.id);
 if actor is distinct from p.student_id and actor is distinct from tutor then
  if exists(select 1 from private.learning_access where plan_id=p.id and tutor_id=actor and status='pending' and expires_at>now())
   and private.learning_tutor_approved(actor) and private.learning_age_state(p.student_id)='enabled' and private.guardian_sharing_allowed(p.student_id) then
   return jsonb_build_object('id',p.id,'subject',p.education_snapshot->>'subjectName','title',p.education_snapshot->>'subjectName','studentId',p.student_id,
    'studentName',(select concat_ws(' ',first_name,last_name) from public.profiles where id=p.student_id),'canRead',false,'access','pending','originPersonal',true);
  end if;
  raise exception 'Personal plan unavailable.' using errcode='PT404';
 end if;
 if actor<>p.student_id then perform private.assert_feature(actor,'booking.single');end if;
 perform private.assert_feature(p.student_id,'learning.core');
 result:=jsonb_build_object('id',p.id,'title',p.title,'subject',p.education_snapshot->>'subjectName','studentId',p.student_id,
  'studentName',(select concat_ws(' ',first_name,last_name) from public.profiles where id=p.student_id),'version',p.version,
  'level',coalesce('Grade '||(p.education_snapshot->>'grade'),p.education_snapshot->>'levelName',p.education_snapshot->>'levelCode'),
  'status',p.status,'readOnly',p.status in ('archived','completed','cancelled'),'access',case when actor=p.student_id then 'owner' else 'active' end,'canRead',true,
  'personal',tutor is null,'originPersonal',true,'linked',tutor is not null,'source','mixed','educationSnapshot',p.education_snapshot,'archiveReason',p.archive_reason,'archivedAt',p.archived_at);
 if not _detail then return result;end if;
 detail:=private.learning_plan_detail(p,actor,tutor);
 rows:=detail->'goals';
 snapshot:=private.feature_snapshot(p.student_id);
 return result||detail||jsonb_build_object('goals',rows,'context',p.context,'reviewDate',p.review_date,'tutorId',tutor,
  'tutorName',(select concat_ws(' ',first_name,last_name) from public.profiles where id=tutor),
  'sharingExpiresAt',(select expires_at from private.learning_access where plan_id=p.id and tutor_id=tutor and status='active'),
  'requests',case when actor=p.student_id then coalesce((select jsonb_agg(jsonb_build_object('id',a.tutor_id,'name',concat_ws(' ',u.first_name,u.last_name),'expiresAt',a.expires_at)) from private.learning_access a
    join public.profiles u on u.id=a.tutor_id where a.plan_id=p.id and a.status='pending' and a.expires_at>now() and private.learning_tutor_approved(a.tutor_id)),'[]'::jsonb) else '[]'::jsonb end,
  'pendingCount',(select count(*) from private.learning_entries where plan_id=p.id and data->>'source' is distinct from 'Self-recorded' and
    ((kind='work' and data->>'status'='pending') or (kind='assessment' and not (data->>'verified')::boolean and not (data->>'reviewed')::boolean))),
  'capacity',jsonb_build_object('ownerId',p.student_id,'tier',snapshot#>>'{features,tier}','limits',snapshot->'limits','usage',snapshot->'usage'));
end;
$$;

