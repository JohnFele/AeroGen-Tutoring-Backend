-- JOH-16: personal learning records are owned by the learner and never imply tutor verification.
alter table private.learning_plans add column visibility text not null default 'shared' check(visibility in ('shared','personal')),
 add column education_snapshot jsonb not null default '{}',add column module_key text;
alter table private.learning_plans alter column subject_id drop not null;
alter table private.learning_plans add constraint learning_plan_subject_or_module check(
 (subject_id is not null and module_key is null) or (visibility='personal' and subject_id is null and module_key is not null));
create unique index learning_personal_module on private.learning_plans(student_id,module_key) where module_key is not null;

create function private.personal_learning_profile(_owner uuid) returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('curriculumCodes',p.curriculum_codes,'grade',p.study_grade,'levelCode',
 coalesce(p.study_level_code,case when p.study_grade between 0 and 3 then 'foundation' when p.study_grade between 4 and 6 then 'intermediate'
  when p.study_grade between 7 and 9 then 'senior' when p.study_grade between 10 and 12 then 'fet' end),
 'institution',p.study_institution,'programme',p.study_programme,'subjectIds',p.study_subject_ids)
 from public.profiles p where id=_owner;
$$;

create function private.personal_learning_options() returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); saved jsonb; level text;
begin
 if not exists(select 1 from public.profiles where id=actor and role='student') then raise exception 'A learner account is required.' using errcode='42501'; end if;
 perform private.assert_platform_available();perform private.assert_feature(actor,'learning.core');
 saved:=private.personal_learning_profile(actor);level:=saved->>'levelCode';
 return jsonb_build_object('profile',saved,'available',level is not null,
  'canUseModule',level in ('college','undergraduate','postgraduate','adult') and coalesce(btrim(saved->>'institution'),'')<>'',
  'curricula',coalesce((select jsonb_agg(jsonb_build_object('code',p.code,'name',coalesce(p.details->>'name',p.code)) order by p.code)
   from public.education_pathways p where saved->'curriculumCodes' ? p.code),'[]'::jsonb),
  'subjects',coalesce((select jsonb_agg(jsonb_build_object('id',s.id,'name',s.name,'curriculumCodes',
   coalesce((select jsonb_agg(distinct v.curriculum_code) from public.teaching_subject_options_by_level v
    where v.subject_id=s.id and v.level_code=level and saved->'curriculumCodes' ? v.curriculum_code),'[]'::jsonb)) order by s.name,s.id)
   from public.subjects s where s.is_active and saved->'subjectIds' @> to_jsonb(array[s.id]) and
    (case when jsonb_array_length(saved->'curriculumCodes')=0 then exists(select 1 from public.subject_education_levels l where l.subject_id=s.id and l.level_code=level)
     else exists(select 1 from public.teaching_subject_options_by_level v where v.subject_id=s.id and v.level_code=level and saved->'curriculumCodes' ? v.curriculum_code) end)),'[]'::jsonb));
end;
$$;

create function private.personal_assessment_qualifies(_data jsonb,_config jsonb) returns boolean language sql immutable set search_path='' as $$
 select coalesce(_data->>'source'='Self-recorded' and _data->>'conditions'='Independent' and (_data->>'comparable')::boolean
  and _data->>'category'=_config->>'assessmentType' and (_data->>'questions')::integer>=(_config->>'minQuestions')::integer,false);
$$;

create function private.personal_goal_result(_goal private.learning_goals,_config jsonb) returns jsonb language plpgsql stable set search_path='' as $$
declare baseline numeric; current_score numeric; previous_score numeric; target numeric:=(_config->>'target')::numeric;
 n integer:=0; required_n integer; gap integer:=coalesce((_config->>'minGapDays')::integer,0); previous_date date;
 row record; progress numeric; met boolean:=false; detail text:='Starting self-recorded assessment needed';
begin
 if _config->>'type'='score' then
  select (data->>'percentage')::numeric into baseline from private.learning_entries where id=_goal.baseline_id;
  required_n:=(_config->>'requiredChecks')::integer;
  for row in select e.* from private.learning_entries e where e.goal_id=_goal.id and e.kind='assessment'
   and e.recorded_on>=(select recorded_on from private.learning_entries where id=_goal.baseline_id)
   and private.personal_assessment_qualifies(e.data,_config) order by e.recorded_on,e.created_at,e.id loop
   previous_score:=current_score;current_score:=(row.data->>'percentage')::numeric;
   if current_score>=target and (previous_date is null or row.recorded_on-previous_date>=gap) then n:=n+1;previous_date:=row.recorded_on;end if;
  end loop;
  if baseline is not null and current_score is not null then
   progress:=case when target<=baseline then case when current_score>=target then 100 else 0 end else least(100,greatest(0,round((current_score-baseline)/(target-baseline)*100))) end;
   met:=current_score>=target and n>=required_n;
   detail:=format('%s%% → %s%% · target %s%% · self-recorded',baseline,current_score,target);
  end if;
 elsif _config->>'type'='skill' then
  required_n:=(_config->>'requiredDemonstrations')::integer;
  for row in select recorded_on from private.learning_entries where goal_id=_goal.id and kind='work' and data->>'source'='Self-recorded'
   and data->>'conditions'='Independent' and data->>'selfLevel' in ('Independent','Secure') order by recorded_on,created_at,id loop
   if previous_date is null or row.recorded_on-previous_date>=gap then n:=n+1;previous_date:=row.recorded_on;end if;
  end loop;
  progress:=least(100,round(n::numeric/required_n*100));met:=n>=required_n;
  detail:=format('%s / %s self-recorded demonstrations',n,required_n);
 else
  select count(*) into n from private.learning_entries where goal_id=_goal.id and kind='practice' and (data->>'completed')::boolean;
  progress:=least(100,round(n/target*100));met:=n>=target;detail:=format('%s / %s practice activities completed · self-recorded',n,target);
 end if;
 return jsonb_build_object('baseline',baseline,'current',current_score,'progress',progress,'detail',detail,'targetMet',met,
  'eligible',false,'status',case when _goal.status='archived' and _goal.archive_reason='personal_completed' then 'completed' else _goal.status end,
  'change',round(current_score-baseline,1),'previousChange',round(current_score-previous_score,1),'source','self_recorded');
end;
$$;
alter function private.learning_goal_result(private.learning_goals,jsonb) rename to learning_goal_result_before_personal;
create function private.learning_goal_result(_goal private.learning_goals,_config jsonb) returns jsonb language plpgsql stable set search_path='' as $$
begin
 if exists(select 1 from private.learning_plans where id=_goal.plan_id and visibility='personal') then return private.personal_goal_result(_goal,_config);end if;
 return private.learning_goal_result_before_personal(_goal,_config);
end;
$$;

create function private.personal_plan_json(_id uuid,_detail boolean default false) returns jsonb language plpgsql set search_path='' as $$
declare p private.learning_plans; result jsonb; detail jsonb; rows jsonb; snapshot jsonb;
begin
 select * into p from private.learning_plans where id=_id and student_id=auth.uid() and visibility='personal';
 if not found then raise exception 'Personal subject plan unavailable.' using errcode='PT404';end if;
 result:=jsonb_build_object('id',p.id,'title',p.title,'subject',p.education_snapshot->>'subjectName','studentId',p.student_id,
  'studentName',(select concat_ws(' ',first_name,last_name) from public.profiles where id=p.student_id),'version',p.version,
  'level',coalesce('Grade '||(p.education_snapshot->>'grade'),p.education_snapshot->>'levelName',p.education_snapshot->>'levelCode'),
  'status',p.status,'readOnly',p.status in ('archived','completed','cancelled'),'access','owner','canRead',true,
  'personal',true,'source','self_recorded','educationSnapshot',p.education_snapshot,'archiveReason',p.archive_reason,'archivedAt',p.archived_at);
 if not _detail then return result;end if;
 detail:=private.learning_plan_detail(p,p.student_id,null);
 select coalesce(jsonb_agg(item||jsonb_build_object('source','self_recorded','status',case when g.status='archived' and g.archive_reason='personal_completed' then 'completed' else g.status end,
  'pendingRevision',null,'chart',coalesce((select jsonb_agg(e.data||jsonb_build_object('id',e.id,'date',e.recorded_on,'createdAt',e.created_at) order by e.recorded_on,e.created_at,e.id)
    from ((select e0.* from private.learning_entries e0 where e0.goal_id=g.id and e0.kind='assessment' and e0.id is distinct from g.baseline_id
     and private.personal_assessment_qualifies(e0.data,item) and e0.recorded_on>=(select recorded_on from private.learning_entries where id=g.baseline_id)
     order by e0.recorded_on desc,e0.created_at desc,e0.id desc limit 99)
     union all (select baseline.* from private.learning_entries baseline where baseline.id=g.baseline_id and private.personal_assessment_qualifies(baseline.data,item))) e),'[]'::jsonb)) order by n),'[]'::jsonb)
 into rows from jsonb_array_elements(detail->'goals') with ordinality items(item,n) join private.learning_goals g on g.id=(item->>'id')::uuid;
 snapshot:=private.feature_snapshot(p.student_id);
 return result||detail||jsonb_build_object('goals',rows,'context',p.context,'reviewDate',p.review_date,'tutorId',null,'tutorName',null,'requests','[]'::jsonb,
  'pendingCount',0,'completedLessons','[]'::jsonb,'capacity',jsonb_build_object('ownerId',p.student_id,'tier',snapshot#>>'{features,tier}','limits',snapshot->'limits','usage',snapshot->'usage'));
end;
$$;

create function private.apply_personal_learning_action(_action text,_plan uuid,_version integer,_request uuid,_data jsonb) returns jsonb
language plpgsql set search_path='' as $$
declare actor uuid:=auth.uid(); p private.learning_plans; g private.learning_goals; entry private.learning_entries; before_data jsonb;
 previous private.learning_requests; fingerprint bytea; receipt jsonb; saved jsonb; config jsonb; old_config jsonb;
 edu jsonb; curriculum text; level text; selected_subject bigint; module text; module_code text; subject_name text; next_revision integer;
 summary text; details jsonb; state text; amount numeric; max_amount numeric; skills jsonb; expected record;
begin
 perform private.assert_platform_available();
 perform 1 from public.profiles where id=actor and role='student' for update;
 if not found then raise exception 'Use your own learner account.' using errcode='42501';end if;
 perform private.assert_feature(actor,'learning.core');
 if _request is null or jsonb_typeof(_data) is distinct from 'object' or octet_length(_data::text)>16000 then raise exception 'Check the learning form.' using errcode='22023';end if;
 perform private.limit_learning_requests(actor,_request);perform private.reconcile_learning_capacity(actor);
 if _action in ('planStatus','restoreGoals') then return private.apply_learning_lifecycle(_action,_plan,_version,_request,_data);end if;
 fingerprint:=sha256(convert_to(jsonb_build_array(_action,_plan,_version,_data)::text,'UTF8'));
 insert into private.learning_requests(actor_id,id,intent_hash) values(actor,_request,fingerprint) on conflict do nothing;
 if not found then
  select * into previous from private.learning_requests where actor_id=actor and id=_request;
  if previous.intent_hash is distinct from fingerprint then raise exception 'This request key has already been used.' using errcode='PT409';end if;
  return previous.result;
 end if;
 if _action='startPersonalPlan' then
  saved:=private.personal_learning_profile(actor);curriculum:=coalesce(_data->>'curriculumCode','');level:=saved->>'levelCode';
  if level is null or (jsonb_array_length(saved->'curriculumCodes')>0 and not(saved->'curriculumCodes' ? curriculum))
   or (jsonb_array_length(saved->'curriculumCodes')=0 and curriculum<>'') then
   raise exception 'Choose a curriculum and study phase saved in your profile.' using errcode='22023';end if;
  if _data->>'kind'='module' then
   if level not in ('college','undergraduate','postgraduate','adult') or coalesce(btrim(saved->>'institution'),'')='' then
    raise exception 'Save your tertiary institution and study phase in Profile settings first.' using errcode='22023';end if;
   module_code:=private.learning_text(_data,'moduleCode',1,60);subject_name:=private.learning_text(_data,'moduleTitle',1,120);
   module:=md5(lower(btrim(saved->>'institution'))||':'||lower(regexp_replace(module_code,'[[:space:]]+','','g')));
  else
   selected_subject:=private.learning_number(_data,'subjectId',1,9007199254740991,true)::bigint;
   select s.name into subject_name from public.subjects s where s.id=selected_subject and s.is_active
    and saved->'subjectIds' @> to_jsonb(array[s.id]) and (case when curriculum='' then
     exists(select 1 from public.subject_education_levels l where l.subject_id=s.id and l.level_code=level)
     else exists(select 1 from public.teaching_subject_options_by_level v where v.subject_id=s.id and v.level_code=level and v.curriculum_code=curriculum) end);
   if subject_name is null then raise exception 'Choose a saved subject compatible with your curriculum and study phase.' using errcode='22023';end if;
  end if;
  select * into p from private.learning_plans where student_id=actor and (selected_subject is not null and learning_plans.subject_id=selected_subject or module is not null and module_key=module) for update;
  if p.id is not null then
   if p.visibility<>'personal' then raise exception 'A shared plan already exists for this subject. Open the existing plan.' using errcode='PT409';end if;
   receipt:=jsonb_build_object('planId',p.id,'reused',true);
  else
   if jsonb_typeof(_data->'skills') is distinct from 'array' or jsonb_array_length(_data->'skills') not between 1 and 20
    or exists(select 1 from jsonb_array_elements(_data->'skills') s where jsonb_typeof(s)<>'string' or char_length(btrim(s#>>'{}')) not between 1 and 120) then
    raise exception 'Enter 1–20 topics, each between 1 and 120 characters.' using errcode='22023';end if;
   select jsonb_agg(jsonb_build_object('id',gen_random_uuid(),'title',btrim(s),'criteria','Personal learning success criteria.')) into skills from jsonb_array_elements_text(_data->'skills') s;
   edu:=saved-'subjectIds'-'curriculumCodes'||jsonb_build_object('curriculumCode',nullif(curriculum,''),'curriculumName',(select coalesce(c.details->>'name',c.code) from public.education_pathways c where c.code=curriculum),
    'levelName',(select name from public.education_levels where code=level),'subjectId',selected_subject,'subjectName',subject_name,'academicYear',private.learning_number(_data,'academicYear',1900,2100,true),
    'moduleCode',module_code,'studyYear',case when level in ('college','undergraduate','postgraduate','adult') then private.learning_text(_data,'studyYear',1,80) end,'capturedAt',clock_timestamp());
   insert into private.learning_plans(student_id,subject_id,title,context,review_date,skills,visibility,education_snapshot,module_key)
   values(actor,selected_subject,private.learning_text(_data,'title',1,120),left(concat_ws(' · ',edu->>'curriculumName',edu->>'academicYear',edu->>'studyYear',module_code),180),
    private.learning_date(_data,'reviewDate'),skills,'personal',edu,module) returning * into p;
   summary:='Created a private personal subject plan';details:=jsonb_build_object('educationSnapshot',edu);
   receipt:=jsonb_build_object('planId',p.id,'reused',false);
  end if;
 else
  select * into p from private.learning_plans where id=_plan and student_id=actor and visibility='personal' for update;
  if not found then raise exception 'Personal subject plan unavailable.' using errcode='PT404';end if;
  if p.version is distinct from _version then raise exception 'The plan changed. Review the latest version and retry.' using errcode='PT409';end if;
  if p.status not in ('active','paused') then raise exception 'Restore this read-only plan before editing.' using errcode='PT409';end if;
  if _action='saveGoal' then
   config:=private.learning_goal_config(_data,p)||jsonb_build_object('source','self_recorded');
   perform private.learning_text(_data,'criteria',20,1500);
   if _data->>'id' is null then insert into private.learning_goals(plan_id) values(p.id) returning * into g;next_revision:=1;
   else
    select * into g from private.learning_goals where id=(_data->>'id')::uuid and plan_id=p.id and status in ('active','paused');
    if not found then raise exception 'Reopen this personal goal before editing.' using errcode='PT409';end if;
    select v.config into old_config from private.learning_goal_versions v where v.goal_id=g.id and version=g.active_revision;
    if old_config->>'type' is distinct from config->>'type' or old_config->>'skillId' is distinct from config->>'skillId' or old_config->>'assessmentType' is distinct from config->>'assessmentType'
     or (old_config->>'criteria' is distinct from config->>'criteria' and exists(select 1 from private.learning_entries where goal_id=g.id)) then
     raise exception 'Start a new goal when the measure or evidence criteria change.' using errcode='22023';end if;
    if g.baseline_id is not null and not exists(select 1 from private.learning_entries where id=g.baseline_id and private.personal_assessment_qualifies(data,config)) then
     raise exception 'Start a new goal when baseline evidence requirements change.' using errcode='22023';end if;
    perform private.learning_text(_data,'reason',5,500);next_revision:=g.active_revision+1;
   end if;
   insert into private.learning_goal_versions(goal_id,version,proposer,reviewer,state,config,reason,reviewed_at)
    values(g.id,next_revision,actor,actor,'accepted',config,coalesce(_data->>'reason',''),now());
   update private.learning_goals set status='active',active_revision=next_revision,achieved_at=null where id=g.id;
   summary:='Saved personal goal: '||(config->>'title');details:=jsonb_build_object('config',config,'version',next_revision,'source','self_recorded');
  elsif _action='goalStatus' then
   state:=_data->>'status';
   if coalesce(state,'') not in ('active','paused','archived','completed') then raise exception 'Choose a valid personal goal status.' using errcode='22023';end if;
   update private.learning_goals set status=case when state='completed' then 'archived' else state end,
    archive_reason=case when state='completed' then 'personal_completed' when state='archived' then 'manual' end,achieved_at=null
    where id=(_data->>'id')::uuid and plan_id=p.id;
   if not found then raise exception 'Personal goal unavailable.' using errcode='PT404';end if;
   summary:='Marked personal goal '||state||' (self-recorded)';
  elsif _action='reflection' then
   insert into private.learning_entries(plan_id,kind,author_id,recorded_on,data) values(p.id,'note',actor,(now() at time zone 'Africa/Johannesburg')::date,
    jsonb_build_object('title','Learner reflection','notes',private.learning_text(_data,'notes',1,1000),'fromTutor',false,'source','Self-recorded'));
   summary:='Recorded a private learner reflection';
  else
   if _action in ('correctAssessment','toggleActivity') then
    select * into entry from private.learning_entries where id=(_data->>'id')::uuid and plan_id=p.id;
    if not found then raise exception 'Personal evidence unavailable.' using errcode='PT404';end if;
   end if;
   select * into g from private.learning_goals where id=coalesce(entry.goal_id,(_data->>'goalId')::uuid) and plan_id=p.id and status='active';
   if not found then raise exception 'Choose an active personal goal.' using errcode='PT409';end if;
   select v.config into config from private.learning_goal_versions v where v.goal_id=g.id and version=g.active_revision;
   if _action='assessment' and config->>'type'='score' then
    amount:=private.learning_number(_data,'score',0,1000000);max_amount:=private.learning_number(_data,'maxScore',0.001,1000000);
    if amount>max_amount or coalesce(_data->>'category','') not in ('school_test','school_exam','tutor_checkpoint','course_assessment','rubric')
     or coalesce(_data->>'conditions','') not in ('Independent','Guided') or jsonb_typeof(_data->'comparable') is distinct from 'boolean' then
     raise exception 'Check the assessment marks, category and conditions.' using errcode='22023';end if;
    insert into private.learning_entries(plan_id,goal_id,kind,author_id,recorded_on,data) values(p.id,g.id,'assessment',actor,private.learning_date(_data,'date',true),
     jsonb_build_object('title',private.learning_text(_data,'title',1,120),'score',amount,'maxScore',max_amount,'percentage',round(amount/max_amount*100,1),
      'category',_data->>'category','conditions',_data->>'conditions','comparable',(_data->>'comparable')::boolean,'questions',private.learning_number(_data,'questions',0,500,true),
      'notes',private.learning_text(_data,'notes',1,2000),'source','Self-recorded','verified',false,'reviewed',false)) returning * into entry;
    if g.baseline_id is null and private.personal_assessment_qualifies(entry.data,config) then update private.learning_goals set baseline_id=entry.id where id=g.id;end if;
    summary:='Recorded a personal assessment';details:=jsonb_build_object('entryId',entry.id,'after',entry.data);
   elsif _action='correctAssessment' and entry.kind='assessment' then
    amount:=private.learning_number(_data,'score',0,1000000);max_amount:=private.learning_number(_data,'maxScore',0.001,1000000);
    if amount>max_amount then raise exception 'The mark cannot exceed the maximum.' using errcode='22023';end if;
    before_data:=entry.data;
    update private.learning_entries set data=data||jsonb_build_object('score',amount,'maxScore',max_amount,'percentage',round(amount/max_amount*100,1),'correctedAt',clock_timestamp()) where id=entry.id returning * into entry;
    summary:='Corrected a self-recorded result: '||private.learning_text(_data,'reason',5,500);details:=jsonb_build_object('before',before_data,'after',entry.data,'entryId',entry.id);
   elsif _action='submitEvidence' and config->>'type'='skill' then
    if coalesce(_data->>'conditions','') not in ('Independent','Guided') or coalesce(_data->>'selfLevel','') not in ('Needs support','Developing','Independent','Secure') then
     raise exception 'Choose your work conditions and self-assessed skill level.' using errcode='22023';end if;
    insert into private.learning_entries(plan_id,goal_id,kind,author_id,recorded_on,data) values(p.id,g.id,'work',actor,private.learning_date(_data,'date',true),
     jsonb_build_object('title',private.learning_text(_data,'title',1,120),'notes',private.learning_text(_data,'notes',1,5000),'conditions',_data->>'conditions',
      'selfLevel',_data->>'selfLevel','skillId',config->>'skillId','status','self_recorded','source','Self-recorded','verified',false,
      'confidence',private.learning_text(_data,'confidence',0,30)));
    summary:='Recorded personal skill evidence';
   elsif _action='addActivity' and config->>'type'='habit' then
    insert into private.learning_entries(plan_id,goal_id,kind,author_id,recorded_on,data) values(p.id,g.id,'practice',actor,private.learning_date(_data,'dueDate'),
     jsonb_build_object('title',private.learning_text(_data,'title',1,160),'completed',false,'source','Self-recorded'));
    summary:='Added personal practice';
   elsif _action='toggleActivity' and entry.kind='practice' and jsonb_typeof(_data->'completed')='boolean' then
    update private.learning_entries set data=data||jsonb_build_object('completed',(_data->>'completed')::boolean) where id=entry.id;
    summary:='Updated personal practice completion';
   else raise exception 'This action is unavailable for a personal record. Tutor verification cannot be self-recorded.' using errcode='42501';end if;
  end if;
  receipt:=jsonb_build_object('planId',p.id);
 end if;
 if summary is not null then
  insert into private.learning_events(plan_id,actor_id,kind,summary,details) values(p.id,actor,_action,summary,details);
  update private.learning_plans set version=version+1,updated_at=clock_timestamp() where id=p.id;
  perform private.bump_workspace(actor);
 end if;
 update private.learning_requests set result=receipt where actor_id=actor and id=_request;
 return receipt;
exception when invalid_text_representation or invalid_datetime_format or datetime_field_overflow or numeric_value_out_of_range then
 raise exception 'Check the values entered in the personal learning form.' using errcode='22023';
end;
$$;

-- Preserve the mature shared-plan writer and guardian enforcement behind a narrow dispatcher.
alter function public.apply_learning_action(text,uuid,integer,uuid,jsonb) rename to apply_learning_action_before_personal;
revoke all on function public.apply_learning_action_before_personal(text,uuid,integer,uuid,jsonb) from public,anon,authenticated,service_role;
create function private.dispatch_learning_action(_action text,_plan uuid,_version integer,_request uuid,_data jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); p private.learning_plans; receipt jsonb;
begin
 select * into p from private.learning_plans where id=_plan and visibility='personal';
 if p.id is not null and actor is distinct from p.student_id then raise exception 'Personal subject plan unavailable.' using errcode='PT404';end if;
 if _action='startPersonalPlan' or p.id is not null then
  receipt:=private.apply_personal_learning_action(_action,_plan,_version,_request,_data);
  return receipt||jsonb_build_object('personal',true,'plan',private.personal_plan_json((receipt->>'planId')::uuid,true));
 end if;
 if _action='startPlan' and exists(select 1 from public.bookings b join private.learning_plans lp on lp.student_id=b.student_id and lp.subject_id=b.subject_id
  where b.id=(_data->>'bookingId')::uuid and actor in (b.student_id,b.tutor_id) and lp.visibility='personal') then
  raise exception 'This subject has a private personal plan. Tutor linking requires a separate explicit sharing flow.' using errcode='PT409';end if;
 return public.apply_learning_action_before_personal(_action,_plan,_version,_request,_data);
end;
$$;
create function public.apply_learning_action(_action text,_plan uuid,_version integer,_request uuid,_data jsonb) returns jsonb
language sql security invoker set search_path='' as $$select private.dispatch_learning_action(_action,_plan,_version,_request,_data);$$;

alter function public.my_learning_progress(uuid) rename to my_learning_progress_before_personal;
revoke all on function public.my_learning_progress_before_personal(uuid) from public,anon,authenticated,service_role;
create function private.read_learning_progress(_plan uuid default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); p private.learning_plans; result jsonb; personal_rows jsonb;
begin
 if _plan is not null then
  select * into p from private.learning_plans where id=_plan and visibility='personal';
  if p.id is not null then
   if p.student_id is distinct from actor then raise exception 'Personal subject plan unavailable.' using errcode='PT404';end if;
   perform private.assert_platform_available();perform private.assert_feature(actor,'learning.core');perform private.reconcile_learning_capacity(actor);
   return jsonb_build_object('plan',private.personal_plan_json(_plan,true));
  end if;
 end if;
 result:=public.my_learning_progress_before_personal(_plan);
 if _plan is not null then return result;end if;
 result:=jsonb_set(result,'{plans}',coalesce((select jsonb_agg(item) from jsonb_array_elements(result->'plans') item
  where not exists(select 1 from private.learning_plans where id=(item->>'id')::uuid and visibility='personal')),'[]'::jsonb));
 if exists(select 1 from public.profiles where id=actor and role='student') and (result->>'enabled')::boolean then
  select coalesce(jsonb_agg(private.personal_plan_json(id,false) order by updated_at desc,id desc),'[]'::jsonb) into personal_rows
   from (select * from private.learning_plans where student_id=actor and visibility='personal' order by updated_at desc,id desc limit 100) p;
  result:=jsonb_set(result,'{plans}',personal_rows||(result->'plans'));
 end if;
 return result;
end;
$$;
create function public.my_learning_progress(_plan uuid default null) returns jsonb language sql security invoker set search_path='' as $$select private.read_learning_progress(_plan);$$;

-- Personal records cannot acquire grants through any retained grant helper.
create function private.guard_personal_plan_sharing() returns trigger language plpgsql set search_path='' as $$
begin
 if new.status in ('pending','active') and exists(select 1 from private.learning_plans where id=new.plan_id and visibility='personal') then
  raise exception 'Personal plans require the separate learner-controlled sharing flow.' using errcode='42501';end if;
 return new;
end;
$$;
create trigger personal_plan_sharing_guard before insert or update on private.learning_access for each row execute function private.guard_personal_plan_sharing();

revoke all on function private.personal_learning_profile(uuid),private.personal_assessment_qualifies(jsonb,jsonb),private.personal_goal_result(private.learning_goals,jsonb),
 private.learning_goal_result(private.learning_goals,jsonb),private.learning_goal_result_before_personal(private.learning_goals,jsonb),private.personal_plan_json(uuid,boolean),
 private.apply_personal_learning_action(text,uuid,integer,uuid,jsonb),private.guard_personal_plan_sharing() from public,anon,authenticated,service_role;
revoke all on function private.personal_learning_options(),private.dispatch_learning_action(text,uuid,integer,uuid,jsonb),private.read_learning_progress(uuid) from public,anon,authenticated,service_role;
grant execute on function private.personal_learning_options(),private.dispatch_learning_action(text,uuid,integer,uuid,jsonb),private.read_learning_progress(uuid) to authenticated;
create function public.my_personal_learning_options() returns jsonb language sql security invoker set search_path='' as $$select private.personal_learning_options();$$;
revoke all on function public.my_personal_learning_options(),public.apply_learning_action(text,uuid,integer,uuid,jsonb),public.my_learning_progress(uuid) from public,anon,authenticated,service_role;
grant execute on function public.my_personal_learning_options(),public.apply_learning_action(text,uuid,integer,uuid,jsonb),public.my_learning_progress(uuid) to authenticated;
notify pgrst,'reload schema';
