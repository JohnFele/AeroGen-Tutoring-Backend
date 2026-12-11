-- JOH-30: paid analysis reads the same canonical per-goal calculations as core progress.
alter function private.feature_policy(text) rename to feature_policy_before_contextual_analytics;
create function private.feature_policy(_feature text) returns jsonb language sql immutable set search_path='' as $$
 select private.feature_policy_before_contextual_analytics(_feature)||case when _feature in ('learning.analysis.subject','learning.analysis.comparison','tutor.analytics.monthly','tutor.analytics.comparison') then '{"ready":true}'::jsonb else '{}'::jsonb end;
$$;
revoke all on function private.feature_policy(text) from public,anon,authenticated,service_role;

create function private.analytics_plan_context(_plan uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();detail jsonb;
begin
 detail:=public.my_learning_progress(_plan)->'plan';
 if detail is null or detail->>'canRead' is distinct from 'true' then raise exception 'This subject plan is unavailable.' using errcode='42501';end if;
 perform private.assert_feature((detail->>'studentId')::uuid,'learning.core');
 if actor<>(detail->>'studentId')::uuid and not private.guardian_sharing_allowed((detail->>'studentId')::uuid) then raise exception 'Current learner sharing permission is required.' using errcode='42501';end if;
 return detail;
end;$$;
create function private.analytics_study_scope(_plan private.learning_plans) returns jsonb language sql stable set search_path='' as $$
 select jsonb_strip_nulls(jsonb_build_object('subjectId',coalesce(_plan.education_snapshot->'subjectId',to_jsonb(_plan.subject_id)),
 'curriculumCode',nullif(_plan.education_snapshot->>'curriculumCode',''),'grade',_plan.education_snapshot->'grade','levelCode',nullif(_plan.education_snapshot->>'levelCode',''),
 'academicYear',_plan.education_snapshot->'academicYear','institution',nullif(lower(btrim(_plan.education_snapshot->>'institution')),''),
 'programme',nullif(lower(btrim(_plan.education_snapshot->>'programme')),''),'moduleCode',nullif(lower(btrim(_plan.education_snapshot->>'moduleCode')),''),'studyYear',_plan.education_snapshot->'studyYear'));
$$;
create function private.my_learning_analytics(_plans uuid[],_from date,_to date,_mode text,_previous_from date,_previous_to date) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.billing_account();role_name text;feature text;today date:=(clock_timestamp() at time zone 'Africa/Johannesburg')::date;
 selected uuid;detail jsonb;p private.learning_plans;g private.learning_goals;config jsonb;current_result jsonb;previous_result jsonb;comparison jsonb;
 rows jsonb:='[]';plans jsonb:='[]';study_scope jsonb;first_scope jsonb;first_learner uuid;learners uuid[]:='{}';follow_up uuid[]:='{}';
 compatible boolean:=true;scope_known boolean;records integer;previous_records integer;goals integer:=0;row_count integer;agreement date;reason text;versions jsonb:='{}';
begin
 perform private.assert_platform_available();select role into role_name from public.profiles where id=actor;
 if _mode is null or _mode not in ('subject','periods','subjects','cohort') or _plans is null or cardinality(_plans) not between 1 and 10 or array_ndims(_plans)<>1 or array_position(_plans,null) is not null or cardinality(_plans)<>(select count(distinct v) from unnest(_plans)v)
  or (_mode in ('subject','periods') and cardinality(_plans)<>1) then raise exception 'Choose one subject plan, or up to ten plans for comparison.' using errcode='22023';end if;
 if _from is null or _to is null or _from<date '1900-01-01' or _to>today or _to<_from or _to-_from>365 then raise exception 'Choose a reporting period of up to 366 days ending no later than today.' using errcode='22023';end if;
 if _mode='periods' then
  if _previous_from is null or _previous_to is null or _previous_from<date '1900-01-01' or _previous_to>today or _previous_to<_previous_from or _previous_to-_previous_from>365 then raise exception 'Choose a valid comparison period of up to 366 days.' using errcode='22023';end if;
 elsif _previous_from is not null or _previous_to is not null then raise exception 'Comparison dates are only accepted for period comparisons.' using errcode='22023';end if;
 if _mode='cohort' and role_name<>'tutor' then raise exception 'Use your approved tutor account to compare an authorised learner group.' using errcode='42501';end if;
 feature:=case when role_name='tutor' then case when _mode='subject' then 'tutor.analytics.monthly' else 'tutor.analytics.comparison' end else case when _mode='subject' then 'learning.analysis.subject' else 'learning.analysis.comparison' end end;
 perform private.assert_feature(actor,feature);
 foreach selected in array _plans loop
  detail:=private.analytics_plan_context(selected);select * into p from private.learning_plans where id=selected;
  versions:=jsonb_set(versions,array[selected::text],to_jsonb(p.version));
  if first_learner is null then first_learner:=p.student_id;end if;
  if _mode='subjects' and first_learner<>p.student_id then raise exception 'Choose one learner for subject comparisons, or use the learner-group view.' using errcode='22023';end if;
  if not p.student_id=any(learners) then learners:=array_append(learners,p.student_id);end if;
  study_scope:=private.analytics_study_scope(p);
  scope_known:=(study_scope?'subjectId' and study_scope?'grade' and study_scope?'curriculumCode' and study_scope?'academicYear') or (study_scope?'institution' and study_scope?'programme' and study_scope?'moduleCode' and study_scope?'studyYear' and study_scope?'academicYear');
  if first_scope is null then first_scope:=study_scope;end if;
  if not scope_known or first_scope<>study_scope then compatible:=false;end if;
  row_count:=jsonb_array_length(detail->'goals');goals:=goals+row_count;
  if goals>100 or (select count(*) from private.learning_entries where plan_id=selected and (recorded_on between _from and _to or (_mode='periods' and recorded_on between _previous_from and _previous_to)))>2000 then raise exception 'Choose fewer plans or a shorter period for this analysis.' using errcode='22023';end if;
  plans:=plans||jsonb_build_array(jsonb_build_object('id',p.id,'studentId',p.student_id,'studentName',detail->>'studentName','title',detail->>'title','subject',detail->>'subject','level',detail->>'level','context',detail->>'context','educationSnapshot',p.education_snapshot,'studyScope',study_scope,'goalCount',row_count,'version',p.version));
  for config in select value from jsonb_array_elements(detail->'goals') loop
   select * into g from private.learning_goals where id=(config->>'id')::uuid and plan_id=selected;
   current_result:=private.canonical_learning_progress(g,config,_from,_to);previous_result:=null;comparison:=null;
   select count(*) into records from private.learning_entries where plan_id=selected and goal_id=g.id and recorded_on between _from and _to and kind=case config->>'type' when 'score' then 'assessment' when 'skill' then 'work' else 'practice' end;
   previous_records:=null;
   if _mode='periods' then
    previous_result:=private.canonical_learning_progress(g,config,_previous_from,_previous_to);
    select count(*) into previous_records from private.learning_entries where plan_id=selected and goal_id=g.id and recorded_on between _previous_from and _previous_to and kind=case config->>'type' when 'score' then 'assessment' when 'skill' then 'work' else 'practice' end;
    select (reviewed_at at time zone 'Africa/Johannesburg')::date into agreement from private.learning_goal_versions where goal_id=g.id and version=g.active_revision;
    reason:=case when _from<=_previous_to and _previous_from<=_to then 'These periods overlap. Their evidence is shown separately.'
     when g.active_revision>1 and (agreement is null or least(_from,_previous_from)<=agreement) then 'Goal criteria changed after an older period. Review its agreement history before comparing.'
     when (current_result->>'sampleCount')::integer<2 or (previous_result->>'sampleCount')::integer<2 then 'At least two suitable observations per period are needed. Missing evidence is not a zero result.' end;
    comparison:=jsonb_build_object('compatible',reason is null,'reason',reason,'latestDifferencePp',case when reason is null and config->>'type'='score' then round((current_result->>'current')::numeric-(previous_result->>'current')::numeric,1) end);
   end if;
   if config->>'type'='score' and (current_result->>'sampleCount')::integer>=2 and current_result->>'source'='tutor_reviewed' and not p.student_id=any(follow_up) then follow_up:=array_append(follow_up,p.student_id);end if;
   rows:=rows||jsonb_build_array(jsonb_build_object('planId',p.id,'studentId',p.student_id,'goal',jsonb_build_object('id',g.id,'title',config->>'title','type',config->>'type','criteria',config->>'criteria','assessmentType',config->>'assessmentType','target',config->'target','status',config->>'status','revision',g.active_revision),
    'current',current_result,'previous',previous_result,'comparison',comparison,'records',records,'previousRecords',previous_records,'excluded',greatest(0,records-(current_result->>'sampleCount')::integer)));
  end loop;
 end loop;
 -- Read again before delivery: plan edits or withdrawn permissions invalidate this live result.
 foreach selected in array _plans loop
  detail:=private.analytics_plan_context(selected);
  if detail->'version' is distinct from versions->selected::text then raise exception 'A plan changed during analysis. Refresh and retry.' using errcode='PT409';end if;
 end loop;
 perform private.assert_feature(actor,feature);
 if octet_length(rows::text)>2097152 then raise exception 'Choose fewer plans or a shorter period for this analysis.' using errcode='22023';end if;
 return jsonb_build_object('modelVersion',1,'ownerId',actor,'mode',_mode,'feature',feature,'dataAsOf',clock_timestamp(),
  'period',jsonb_build_object('from',_from,'to',_to,'timeZone','Africa/Johannesburg'),'previousPeriod',case when _mode='periods' then jsonb_build_object('from',_previous_from,'to',_previous_to) end,
  'plans',plans,'rows',rows,'cohort',case when _mode='cohort' then jsonb_build_object('compatible',compatible and cardinality(learners)>=2,'reason',case when cardinality(learners)<2 then 'Select at least two authorised learners.' when not compatible then 'The subject, curriculum or institution/module context differs or is incomplete. Results remain separate.' end,'learners',cardinality(learners),'withFollowUp',case when compatible and cardinality(learners)>=2 then cardinality(follow_up) end,'missingFollowUp',case when compatible and cardinality(learners)>=2 then cardinality(learners)-cardinality(follow_up) end) end);
end;$$;
create function public.my_learning_analytics(_plans uuid[],_from date,_to date,_mode text default 'subject',_previous_from date default null,_previous_to date default null) returns jsonb language sql security invoker set search_path='' as $$select private.my_learning_analytics(_plans,_from,_to,_mode,_previous_from,_previous_to);$$;
revoke all on function private.analytics_plan_context(uuid),private.analytics_study_scope(private.learning_plans),private.my_learning_analytics(uuid[],date,date,text,date,date),public.my_learning_analytics(uuid[],date,date,text,date,date) from public,anon,authenticated,service_role;
grant execute on function private.my_learning_analytics(uuid[],date,date,text,date,date),public.my_learning_analytics(uuid[],date,date,text,date,date) to authenticated;
notify pgrst,'reload schema';
