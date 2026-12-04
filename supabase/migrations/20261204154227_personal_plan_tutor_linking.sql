-- JOH-18: retain personal provenance; grant only explicit, scoped and expiring tutor access.
alter table private.learning_access add column consented_at timestamptz,add column booking_id uuid references public.bookings(id);

create or replace function private.guard_personal_plan_sharing() returns trigger language plpgsql set search_path='' as $$
declare owner uuid;
begin
 select student_id into owner from private.learning_plans where id=new.plan_id and visibility='personal';
 if owner is not null and new.status in ('pending','active') then
  if not exists(select 1 from public.bookings where id=new.booking_id and student_id=owner and tutor_id=new.tutor_id
    and status in ('confirmed','completed') and starts_at>=now()-interval '90 days')
   or not private.learning_tutor_approved(new.tutor_id)
   or (new.status='active' and (new.consented_at is null or auth.uid() is distinct from owner)) then
   raise exception 'Explicit learner consent and an eligible lesson are required.' using errcode='42501';end if;
 end if;
 return new;
end;
$$;

create function private.personal_link_options(_plan uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare p private.learning_plans;
begin
 select * into p from private.learning_plans where id=_plan and student_id=auth.uid() and visibility='personal';
 if not found then raise exception 'Personal subject plan unavailable.' using errcode='PT404';end if;
 perform private.assert_platform_available();perform private.assert_feature(p.student_id,'learning.core');
 if not private.guardian_sharing_allowed(p.student_id) then raise exception 'Current learner and guardian sharing permission is required.' using errcode='42501';end if;
 return jsonb_build_object('planId',p.id,'moduleCode',p.education_snapshot->>'moduleCode','options',coalesce((
  select jsonb_agg(jsonb_build_object('id',b.id,'tutorId',b.tutor_id,'name',concat_ws(' ',t.first_name,t.last_name),'subject',s.name,'date',b.starts_at) order by b.starts_at desc,b.id)
  from (select distinct on(tutor_id) * from public.bookings where student_id=p.student_id and status in ('confirmed','completed')
   and starts_at>=now()-interval '90 days' and (subject_id=p.subject_id or p.module_key is not null)
   and private.learning_tutor_approved(tutor_id) order by tutor_id,starts_at desc,id limit 100) b
  join public.profiles t on t.id=b.tutor_id join public.subjects s on s.id=b.subject_id),'[]'::jsonb));
end;
$$;
create function public.my_personal_plan_link_options(_plan uuid) returns jsonb language sql security invoker set search_path='' as $$select private.personal_link_options(_plan);$$;
revoke all on function private.personal_link_options(uuid),public.my_personal_plan_link_options(uuid) from public,anon,authenticated,service_role;
grant execute on function private.personal_link_options(uuid),public.my_personal_plan_link_options(uuid) to authenticated;

create function private.change_personal_plan_access(_action text,_plan uuid,_version integer,_request uuid,_data jsonb) returns jsonb language plpgsql set search_path='' as $$
declare actor uuid:=auth.uid();p private.learning_plans; lesson public.bookings; target uuid;old_tutor uuid; previous private.learning_requests;
 fingerprint bytea;receipt jsonb;withdrawal boolean:=_action in ('revokeAccess','declineAccess');
begin
 if _request is null or jsonb_typeof(_data) is distinct from 'object' or octet_length(_data::text)>16000 then raise exception 'Check the sharing form.' using errcode='22023';end if;
 if _action='requestPersonalPlanAccess' then
  lesson:=private.learning_eligible_booking(actor,(_data->>'bookingId')::uuid);
  if actor is distinct from lesson.tutor_id then raise exception 'Use the learner sharing form.' using errcode='42501';end if;
  select * into p from private.learning_plans where student_id=lesson.student_id and subject_id=lesson.subject_id and visibility='personal';
 else select * into p from private.learning_plans where id=_plan and visibility='personal' and student_id=actor;end if;
 if p.id is null then raise exception 'Personal plan unavailable for this lesson.' using errcode='PT404';end if;
 perform 1 from public.profiles where id=p.student_id for update;
 if not withdrawal then
  perform private.assert_platform_available();perform private.assert_feature(p.student_id,'learning.core');
  if private.learning_age_state(p.student_id)<>'enabled' or not private.guardian_sharing_allowed(p.student_id) then
   raise exception 'Current learner and guardian sharing permission is required.' using errcode='42501';end if;
  if actor<>p.student_id then perform private.assert_feature(actor,'booking.single');end if;
  perform private.limit_learning_requests(actor,_request);perform private.reconcile_learning_capacity(p.student_id);
 end if;
 select * into p from private.learning_plans where id=p.id for update;
 fingerprint:=sha256(convert_to(jsonb_build_array(_action,_plan,_version,_data)::text,'UTF8'));
 insert into private.learning_requests(actor_id,id,intent_hash) values(actor,_request,fingerprint) on conflict do nothing;
 if not found then
  select * into previous from private.learning_requests where actor_id=actor and id=_request;
  if previous.intent_hash is distinct from fingerprint then raise exception 'This request key has already been used.' using errcode='PT409';end if;
  return previous.result;
 end if;
 if _action<>'requestPersonalPlanAccess' and p.version is distinct from _version then raise exception 'The plan changed. Review the latest version and retry.' using errcode='PT409';end if;
 if _action='requestPersonalPlanAccess' then
  if p.status not in ('active','paused') then raise exception 'The learner must restore this plan before sharing.' using errcode='PT409';end if;
  if exists(select 1 from private.learning_access where plan_id=p.id and tutor_id=actor and
   (status in ('active','pending') and expires_at>now() or status='revoked' and updated_at>now()-interval '24 hours')) then
   receipt:=jsonb_build_object('planId',p.id,'requested',true);
  else
   insert into private.learning_access(plan_id,tutor_id,status,expires_at,booking_id) values(p.id,actor,'pending',now()+interval '14 days',lesson.id)
    on conflict(plan_id,tutor_id) do update set status='pending',expires_at=excluded.expires_at,booking_id=excluded.booking_id,consented_at=null,updated_at=now();
   perform private.learning_notice(p.student_id,p.id,'Tutor requests personal-plan access','Review this request before sharing this subject’s goals, results and history.');
  end if;
 elsif withdrawal then
  target:=(_data->>'tutorId')::uuid;
  update private.learning_access set status='revoked',updated_at=now() where plan_id=p.id and tutor_id=target
   and status=case when _action='revokeAccess' then 'active' else 'pending' end;
  if not found then raise exception 'This access request is no longer available.' using errcode='PT409';end if;
  update private.learning_goal_versions v set state='declined',reviewed_at=now() from private.learning_goals g
   where g.id=v.goal_id and g.plan_id=p.id and v.proposer=target and v.state='proposed';
  perform private.bump_workspace(target);
  perform private.learning_notice(target,p.id,'Learning access withdrawn','The learner withdrew your access to this plan. Its records remain with the learner.');
 else
  if _data->'consent' is distinct from 'true'::jsonb then raise exception 'Confirm the tutor, scope and sharing period.' using errcode='22023';end if;
  if p.status not in ('active','paused') then raise exception 'Restore this plan before sharing it.' using errcode='PT409';end if;
  if _action='approveAccess' then
   select booking_id into lesson.id from private.learning_access where plan_id=p.id and tutor_id=(_data->>'tutorId')::uuid and status='pending' and expires_at>now();
   if lesson.id is null then raise exception 'This access request expired.' using errcode='PT409';end if;
   lesson:=private.learning_eligible_booking(actor,lesson.id);
  else lesson:=private.learning_eligible_booking(actor,(_data->>'bookingId')::uuid);end if;
  if lesson.student_id<>p.student_id or (p.subject_id is not null and lesson.subject_id<>p.subject_id)
   or (p.module_key is not null and _data->'moduleConfirmed' is distinct from 'true'::jsonb) then
   raise exception 'Choose a matching subject lesson, or confirm the lesson supports this named module.' using errcode='22023';end if;
  perform 1 from public.tutor_profiles where user_id=lesson.tutor_id and is_approved for share;
  if not found then raise exception 'An approved tutor is required.' using errcode='42501';end if;
  target:=lesson.tutor_id;old_tutor:=private.learning_current_tutor(p.id);
  update private.learning_access set status='revoked',updated_at=now() where plan_id=p.id and tutor_id<>target and status='active';
  if old_tutor is not null and old_tutor<>target then
   update private.learning_goal_versions v set state='declined',reviewed_at=now() from private.learning_goals g
    where g.id=v.goal_id and g.plan_id=p.id and v.proposer=old_tutor and v.state='proposed';
   perform private.bump_workspace(old_tutor);
   perform private.learning_notice(old_tutor,p.id,'Learning access replaced','The learner chose another tutor for this plan. Your access has ended.');
  end if;
  insert into private.learning_access(plan_id,tutor_id,status,expires_at,booking_id,consented_at)
   values(p.id,target,'active',now()+interval '90 days',lesson.id,now()) on conflict(plan_id,tutor_id) do update
   set status='active',expires_at=excluded.expires_at,booking_id=excluded.booking_id,consented_at=excluded.consented_at,updated_at=now();
  perform private.bump_workspace(target);perform private.learning_notice(target,p.id,'Personal plan shared with you','The learner approved 90-day access to this subject. Earlier personal evidence remains self-recorded.');
 end if;
 if receipt is null then
  insert into private.learning_events(plan_id,actor_id,kind,summary,details) values(p.id,actor,_action,
   case when _action='requestPersonalPlanAccess' then 'Requested personal plan access' when withdrawal then 'Withdrew tutor access' else 'Learner approved scoped tutor access for 90 days' end,
   jsonb_build_object('tutorId',coalesce(target,actor),'bookingId',lesson.id,'scope',coalesce(p.education_snapshot->>'moduleCode',p.education_snapshot->>'subjectName'),'consent',not withdrawal and _action<>'requestPersonalPlanAccess'));
  update private.learning_plans set version=version+1,updated_at=clock_timestamp() where id=p.id;
  perform private.bump_workspace(p.student_id);
  receipt:=jsonb_build_object('planId',p.id,'requested',_action='requestPersonalPlanAccess');
 end if;
 update private.learning_requests set result=receipt where actor_id=actor and id=_request;return receipt;
exception when invalid_text_representation then raise exception 'Check the sharing form values.' using errcode='22023';
end;
$$;

-- A goal's original source survives sharing, expiry, tutor replacement and revocation.
create or replace function private.learning_goal_result(_goal private.learning_goals,_config jsonb) returns jsonb language plpgsql stable set search_path='' as $$
begin
 if _config->>'source'='self_recorded' then return private.personal_goal_result(_goal,_config);end if;
 return private.learning_goal_result_before_personal(_goal,_config);
end;
$$;

create or replace function private.dispatch_learning_action(_action text,_plan uuid,_version integer,_request uuid,_data jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare p private.learning_plans;receipt jsonb;config jsonb;target_goal uuid;actor uuid:=auth.uid();tutor uuid;
begin
 -- Tutor actor scope precedes learner scope, matching overview entitlement reads.
 if exists(select 1 from public.profiles where id=actor and role='tutor') then perform private.learning_quota_lock(actor);end if;
 if _action in ('linkPersonalPlan','requestPersonalPlanAccess') or (_action in ('approveAccess','declineAccess','revokeAccess') and exists(select 1 from private.learning_plans where id=_plan and visibility='personal')) then
  receipt:=private.change_personal_plan_access(_action,_plan,_version,_request,_data);
 elsif _action='startPersonalPlan' then receipt:=private.apply_personal_learning_action(_action,_plan,_version,_request,_data);
 else
  select * into p from private.learning_plans where id=_plan and visibility='personal';
  if p.id is not null then
   tutor:=private.learning_current_tutor(p.id);
   if actor is distinct from p.student_id and actor is distinct from tutor then raise exception 'Personal plan unavailable.' using errcode='PT404';end if;
   target_goal:=case when _action in ('saveGoal','goalStatus','approveGoal','confirmGoal') then (_data->>'id')::uuid else (_data->>'goalId')::uuid end;
   if _action in ('verifyAssessment','correctAssessment','reviewEvidence','toggleActivity') then select e.goal_id into target_goal from private.learning_entries e where id=(_data->>'id')::uuid and plan_id=p.id;end if;
   select v.config into config from private.learning_goals g join private.learning_goal_versions v on v.goal_id=g.id and v.version=g.active_revision where g.id=target_goal and g.plan_id=p.id;
   if config->>'source'='self_recorded' or (_action='saveGoal' and target_goal is null and tutor is null) or (_action in ('reflection','planStatus','restoreGoals') and actor=p.student_id) then
    if actor<>p.student_id then raise exception 'Personal goals and evidence remain learner-recorded. Propose a separate shared goal.' using errcode='42501';end if;
    receipt:=private.apply_personal_learning_action(_action,_plan,_version,_request,_data);
   else receipt:=public.apply_learning_action_before_personal(_action,_plan,_version,_request,_data);end if;
  else
   if _action='startPlan' and exists(select 1 from public.bookings b join private.learning_plans lp on lp.student_id=b.student_id and lp.subject_id=b.subject_id
    where b.id=(_data->>'bookingId')::uuid and actor in (b.student_id,b.tutor_id) and lp.visibility='personal') then
    raise exception 'Use the explicit personal-plan sharing flow for this subject.' using errcode='PT409';end if;
   return public.apply_learning_action_before_personal(_action,_plan,_version,_request,_data);
  end if;
 end if;
 if _action in ('revokeAccess','declineAccess','requestPersonalPlanAccess') then return receipt;end if;
 return receipt||jsonb_build_object('personal',true,'plan',private.personal_plan_json((receipt->>'planId')::uuid,true));
end;
$$;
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
 select coalesce(jsonb_agg(case when item->>'source'='self_recorded' then item||jsonb_build_object('personal',true,
  'status',case when g.status='archived' and g.archive_reason='personal_completed' then 'completed' else g.status end,'pendingRevision',null,
  'chart',coalesce((select jsonb_agg(e.data||jsonb_build_object('id',e.id,'date',e.recorded_on,'createdAt',e.created_at) order by e.recorded_on,e.created_at,e.id)
    from ((select e0.* from private.learning_entries e0 where e0.goal_id=g.id and e0.kind='assessment' and e0.id is distinct from g.baseline_id
     and private.personal_assessment_qualifies(e0.data,item) and e0.recorded_on>=(select recorded_on from private.learning_entries where id=g.baseline_id)
     order by e0.recorded_on desc,e0.created_at desc,e0.id desc limit 99)
     union all (select baseline.* from private.learning_entries baseline where baseline.id=g.baseline_id and private.personal_assessment_qualifies(baseline.data,item))) e),'[]'::jsonb))
  else item||jsonb_build_object('personal',false) end order by n),'[]'::jsonb)
 into rows from jsonb_array_elements(detail->'goals') with ordinality items(item,n) join private.learning_goals g on g.id=(item->>'id')::uuid;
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

create or replace function private.read_learning_progress(_plan uuid default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();result jsonb;rows jsonb;learner uuid;
begin
 if _plan is not null and exists(select 1 from private.learning_plans where id=_plan and visibility='personal') then
  perform private.assert_platform_available();
  return jsonb_build_object('plan',private.personal_plan_json(_plan,true));
 end if;
 result:=public.my_learning_progress_before_personal(_plan);
 if _plan is not null then return result;end if;
 -- An overview may read several learners. Lock their quota scopes in a stable order.
 for learner in select distinct p.student_id from private.learning_plans p where p.visibility='personal'
  and (p.student_id=actor or actor=private.learning_current_tutor(p.id)) order by p.student_id loop
  perform private.learning_quota_lock(learner);
 end loop;
 select coalesce(jsonb_agg(private.personal_plan_json(p.id,false) order by p.updated_at desc,p.id),'[]'::jsonb) into rows
 from private.learning_plans p where p.visibility='personal' and private.learning_age_state(p.student_id)='enabled' and
  (p.student_id=actor or actor=private.learning_current_tutor(p.id) or exists(select 1 from private.learning_access a where a.plan_id=p.id and a.tutor_id=actor and a.status='pending' and a.expires_at>now() and private.learning_tutor_approved(actor) and private.guardian_sharing_allowed(p.student_id)));
 result:=jsonb_set(result,'{plans}',rows||coalesce((select jsonb_agg(item) from jsonb_array_elements(result->'plans') item
  where not exists(select 1 from private.learning_plans where id=(item->>'id')::uuid and visibility='personal')),'[]'::jsonb));
 return jsonb_set(result,'{candidates}',coalesce((select jsonb_agg(item||jsonb_build_object('personalPlan',exists(
  select 1 from public.bookings b join private.learning_plans p on p.student_id=b.student_id and p.subject_id=b.subject_id and p.visibility='personal'
   where b.id=(item->>'id')::uuid and actor in (b.student_id,b.tutor_id)))) from jsonb_array_elements(result->'candidates') item),'[]'::jsonb));
end;
$$;
revoke all on function private.change_personal_plan_access(text,uuid,integer,uuid,jsonb) from public,anon,authenticated,service_role;
notify pgrst,'reload schema';
