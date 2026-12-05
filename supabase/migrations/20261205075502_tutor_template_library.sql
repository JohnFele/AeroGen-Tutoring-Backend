-- JOH-24: private reusable structures. No learner evidence is imported into the library.
create table private.tutor_templates(
 id uuid primary key default gen_random_uuid(),owner uuid not null references public.profiles(id) on delete cascade,
 name text not null,kind text not null check(kind in ('goal','lesson')),focus text not null,intended_context text not null,
 blueprint jsonb not null,lesson_outline jsonb not null default '{}',priority bigint not null default 0,
 status text not null default 'active' check(status in ('active','excess')),version integer not null default 1 check(version>0),
 created_at timestamptz not null default now(),updated_at timestamptz not null default now()
);
create index tutor_templates_owner_rank on private.tutor_templates(owner,priority desc,created_at,id);
create index tutor_templates_owner_status on private.tutor_templates(owner,status,created_at,id);
create table private.tutor_template_requests(owner uuid not null references public.profiles(id) on delete cascade,id uuid not null,
 intent jsonb not null,item_id uuid references private.tutor_templates(id) on delete set null,created_at timestamptz not null default now(),primary key(owner,id));
create index tutor_template_request_time on private.tutor_template_requests(owner,created_at desc);
create index tutor_template_request_item on private.tutor_template_requests(item_id);
create table private.learning_template_preparations(
 goal_id uuid not null,goal_version integer not null,plan_id uuid not null references private.learning_plans(id) on delete cascade,
 proposer uuid not null references public.profiles(id) on delete cascade,template_id uuid references private.tutor_templates(id) on delete set null,
 template_name text not null,adaptation_note text not null,lesson_outline jsonb not null,created_at timestamptz not null default now(),
 primary key(goal_id,goal_version),foreign key(goal_id,goal_version) references private.learning_goal_versions(goal_id,version) on delete cascade
);
create index template_preparation_plan on private.learning_template_preparations(plan_id);
create index template_preparation_tutor on private.learning_template_preparations(proposer);
create index template_preparation_source on private.learning_template_preparations(template_id);
create table private.tutor_template_applications(owner uuid not null references public.profiles(id) on delete cascade,id uuid not null,
 intent jsonb not null,plan_id uuid not null references private.learning_plans(id) on delete cascade,goal_id uuid not null references private.learning_goals(id) on delete cascade,
 created_at timestamptz not null default now(),primary key(owner,id));
create index template_application_plan on private.tutor_template_applications(plan_id);
create index template_application_goal on private.tutor_template_applications(goal_id);
create index template_application_time on private.tutor_template_applications(owner,created_at desc);
alter table private.tutor_templates enable row level security;
alter table private.tutor_template_requests enable row level security;
alter table private.learning_template_preparations enable row level security;
alter table private.tutor_template_applications enable row level security;
revoke all on private.tutor_templates,private.tutor_template_requests,private.learning_template_preparations,private.tutor_template_applications from public,anon,authenticated,service_role;

alter function private.feature_policy(text) rename to feature_policy_before_tutor_templates;
create function private.feature_policy(_feature text) returns jsonb language sql immutable set search_path='' as $$
 select private.feature_policy_before_tutor_templates(_feature)||case when _feature='tutor.templates' then '{"ready":true}'::jsonb else '{}'::jsonb end;
$$;
alter function private.feature_snapshot(uuid) rename to feature_snapshot_before_tutor_templates;
create function private.feature_snapshot(_owner uuid) returns jsonb language plpgsql set search_path='' as $$
declare result jsonb;stored integer;capacity integer;
begin
 result:=private.feature_snapshot_before_tutor_templates(_owner);
 if result->>'audience'='tutor' then
  select count(*) into stored from private.tutor_templates where owner=_owner;capacity:=(result#>>'{limits,templates}')::integer;
  result:=jsonb_set(result,'{usage}',coalesce(result->'usage','{}')||jsonb_build_object('templates',least(stored,capacity),'storedTemplates',stored));
 end if;
 return result;
end;
$$;
create function private.tutor_template_usage(_owner uuid) returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('stored',count(*),'active',count(*) filter(where status='active'),'excess',count(*) filter(where status='excess')) from private.tutor_templates where owner=_owner;
$$;
create function private.reconcile_tutor_templates(_owner uuid) returns void language plpgsql set search_path='' as $$
declare capacity integer;
begin
 perform pg_advisory_xact_lock(71012,hashtext(_owner::text));
 capacity:=coalesce((private.feature_snapshot_before_tutor_templates(_owner)#>>'{limits,templates}')::integer,0);
 with ranked as(select id,case when row_number() over(order by priority desc,created_at,id)<=capacity then 'active' else 'excess' end status from private.tutor_templates where owner=_owner)
 update private.tutor_templates t set status=r.status,version=t.version+1,updated_at=clock_timestamp() from ranked r where t.id=r.id and t.status<>r.status;
end;
$$;
create function private.template_outline(_kind text,_data jsonb) returns jsonb language plpgsql immutable set search_path='' as $$
declare result jsonb:='{}';key text;
begin
 if jsonb_typeof(_data) is distinct from 'object' then raise exception 'Check the lesson outline.' using errcode='22023';end if;
 if _kind='goal' then
  if _data<>'{}' then raise exception 'Goal templates do not contain lesson sections.' using errcode='22023';end if;return result;
 end if;
 if _kind is distinct from 'lesson' or exists(select 1 from jsonb_object_keys(_data) k where k not in ('minutes','objective','retrieval','explanation','guidedPractice','independentCheck','nextPractice')) then raise exception 'Choose goal or lesson template fields.' using errcode='22023';end if;
 result:=jsonb_build_object('minutes',private.learning_number(_data,'minutes',15,180,true));
 foreach key in array array['objective','retrieval','explanation','guidedPractice','independentCheck','nextPractice'] loop
  if jsonb_typeof(_data->key) is distinct from 'string' or length(btrim(_data->>key)) not between 10 and 1500 or (_data->>key)!~'[^[:space:]]' then raise exception 'Enter reusable lesson % instructions (10–1500 characters).',key using errcode='22023';end if;
  result:=result||jsonb_build_object(key,btrim(_data->>key));
 end loop;return result;
end;
$$;
create function private.validate_tutor_template(_data jsonb) returns jsonb language plpgsql stable set search_path='' as $$
declare goal jsonb;config jsonb;outline jsonb;dummy private.learning_plans;key text;review_days integer;serialized text;
begin
 if jsonb_typeof(_data) is distinct from 'object' or octet_length(_data::text)>18000 or _data->'privacyReviewed' is distinct from 'true'::jsonb
  or exists(select 1 from jsonb_object_keys(_data) k where k not in ('name','kind','focus','intendedContext','goal','lessonOutline','privacyReviewed')) then raise exception 'Review the generic template fields and confirm no learner personal data is included.' using errcode='22023';end if;
 foreach key in array array['name','focus','intendedContext'] loop
  if jsonb_typeof(_data->key) is distinct from 'string' or length(btrim(_data->>key)) not between 3 and 180 or (_data->>key)!~'[^[:space:]]' then raise exception 'Enter reusable % text (3–180 characters).',key using errcode='22023';end if;
 end loop;
 goal:=_data->'goal';
 if jsonb_typeof(goal) is distinct from 'object' or exists(select 1 from jsonb_object_keys(goal) k where k not in ('type','title','criteria','target','assessmentType','requiredChecks','minGapDays','minQuestions','skillLabel','requiredDemonstrations','reviewAfterDays'))
  or jsonb_typeof(goal->'title') is distinct from 'string' or jsonb_typeof(goal->'criteria') is distinct from 'string' or length(btrim(goal->>'criteria'))<20 then raise exception 'Provide a generic goal and measurable success criteria without learner results or identifiers.' using errcode='22023';end if;
 review_days:=private.learning_number(goal,'reviewAfterDays',1,365,true);
 dummy.skills:='[{"id":"template-skill","title":"Reusable skill"}]';
 config:=private.learning_goal_config(goal||jsonb_build_object('dueDate',(clock_timestamp() at time zone 'Africa/Johannesburg')::date+review_days,'skillId','template-skill'),dummy)-'dueDate'-'skillId';
 if config->>'type'='skill' then config:=config||jsonb_build_object('skillLabel',private.learning_text(goal,'skillLabel',3,160));end if;
 config:=config||jsonb_build_object('reviewAfterDays',review_days);
 outline:=private.template_outline(_data->>'kind',coalesce(_data->'lessonOutline','{}'));
 serialized:=lower((_data-'privacyReviewed')::text);
 if serialized~'[[:alnum:]._%+-]+@[[:alnum:].-]+\.[[:alpha:]]{2,}' or serialized~'[0-9]{10,}' or serialized~'[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}' or serialized~'(https?://|mailto:)'
  or exists(select 1 from private.learning_access a join private.learning_plans p on p.id=a.plan_id join public.profiles s on s.id=p.student_id
   where a.tutor_id=auth.uid() and a.status='active' and a.expires_at>clock_timestamp() and length(concat_ws(' ',s.first_name,s.last_name))>=6
    and position(lower(concat_ws(' ',s.first_name,s.last_name)) in serialized)>0) then raise exception 'Remove contact details, identifiers, links and learner names from the reusable template.' using errcode='22023';end if;
 return jsonb_build_object('name',btrim(_data->>'name'),'kind',_data->>'kind','focus',btrim(_data->>'focus'),'intendedContext',btrim(_data->>'intendedContext'),'goal',config,'lessonOutline',outline);
end;
$$;
create function private.tutor_template_json(_item private.tutor_templates) returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('id',_item.id,'ownerId',_item.owner,'name',_item.name,'kind',_item.kind,'focus',_item.focus,'intendedContext',_item.intended_context,
 'goal',_item.blueprint,'lessonOutline',_item.lesson_outline,'status',_item.status,'version',_item.version,'createdAt',_item.created_at);
$$;
create function private.tutor_template_receipt(_owner uuid,_item uuid,_deleted uuid default null) returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('ownerId',_owner,'item',(select private.tutor_template_json(t) from private.tutor_templates t where id=_item and owner=_owner),'deletedId',_deleted,
 'usage',private.tutor_template_usage(_owner),'limit',private.feature_snapshot(_owner)#>'{limits,templates}',
 'states',coalesce((select jsonb_agg(jsonb_build_object('id',id,'status',status,'version',version)) from private.tutor_templates where owner=_owner),'[]'));
$$;
create function private.my_tutor_templates(_status text,_page integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();rows jsonb;plans jsonb;total integer;
begin
 perform private.assert_platform_available();perform private.assert_feature(actor,'tutor.templates');perform private.reconcile_tutor_templates(actor);
 if _status is null or _status not in ('all','active','excess') or _page is null or _page not between 1 and 10000 then raise exception 'Choose a valid template view.' using errcode='22023';end if;
 select count(*) into total from private.tutor_templates where owner=actor and (_status='all' or status=_status);
 select coalesce(jsonb_agg(private.tutor_template_json(t) order by t.created_at,t.id),'[]') into rows from(select * from private.tutor_templates where owner=actor and (_status='all' or status=_status) order by created_at,id limit 10 offset (_page-1)*10)t;
 select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'title',p.title,'studentName',concat_ws(' ',s.first_name,s.last_name)) order by s.first_name,p.title,p.id),'[]') into plans
  from private.learning_plans p join public.profiles s on s.id=p.student_id where p.status='active' and actor=private.learning_current_tutor(p.id)
   and private.learning_age_state(p.student_id)='enabled' and private.guardian_sharing_allowed(p.student_id);
 return jsonb_build_object('ownerId',actor,'items',rows,'total',total,'page',_page,'pageSize',10,'usage',private.tutor_template_usage(actor),
  'limit',private.feature_snapshot(actor)#>'{limits,templates}','plans',plans);
end;
$$;
create function private.change_my_tutor_template(_action text,_id uuid,_version integer,_request uuid,_data jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();saved private.tutor_templates;previous private.tutor_template_requests;intent jsonb;validated jsonb;stored integer;deleted uuid;
begin
 perform private.assert_platform_available();perform 1 from public.profiles where id=actor and role='tutor' for update;
 if not found then raise exception 'Use your own approved tutor account.' using errcode='42501';end if;
 perform private.assert_feature(actor,'tutor.templates');perform private.reconcile_tutor_templates(actor);
 if _request is null or _action is null or _action not in ('create','edit','duplicate','prioritize','delete') or jsonb_typeof(_data) is distinct from 'object' or octet_length(_data::text)>18000 then raise exception 'Check the template form.' using errcode='22023';end if;
 intent:=jsonb_build_array(_action,_id,_version,_data);select * into previous from private.tutor_template_requests where owner=actor and id=_request;
 if found then
  if previous.intent is distinct from intent then raise exception 'This request key has already been used.' using errcode='PT409';end if;
  return private.tutor_template_receipt(actor,previous.item_id,case when previous.item_id is null then _id end);
 end if;
 if (select count(*) from private.tutor_template_requests where owner=actor and created_at>clock_timestamp()-interval '1 minute')>=60 then raise exception 'Wait a minute before saving more templates.' using errcode='PT429';end if;
 if _action='create' then
  if _id is not null or _version is not null then raise exception 'A new template cannot replace another.' using errcode='22023';end if;
 else
  select * into saved from private.tutor_templates where id=_id and owner=actor for update;
  if not found then raise exception 'Template unavailable.' using errcode='PT404';end if;
  if saved.version is distinct from _version or _version>=2147483647 then raise exception 'This template changed. Refresh and retry.' using errcode='PT409';end if;
  if _action in ('edit','duplicate') and saved.status<>'active' then raise exception 'Make this template active within your current limit first.' using errcode='PT409';end if;
 end if;
 if _action in ('create','duplicate') then
  select count(*) into stored from private.tutor_templates where owner=actor;perform private.assert_feature_capacity(actor,'templates',stored,1);
 end if;
 if _action='duplicate' then
  if exists(select 1 from jsonb_object_keys(_data)k where k not in ('name','privacyReviewed')) then raise exception 'Duplicate only the generic structure.' using errcode='22023';end if;
  validated:=private.validate_tutor_template(private.tutor_template_json(saved)-'id'-'ownerId'-'status'-'version'-'createdAt'||_data);
 elsif _action in ('create','edit') then validated:=private.validate_tutor_template(_data);
 elsif _data<>'{}' then raise exception 'This action does not accept template content.' using errcode='22023';end if;
 if _action in ('create','duplicate') then
  insert into private.tutor_templates(owner,name,kind,focus,intended_context,blueprint,lesson_outline) values(actor,validated->>'name',validated->>'kind',validated->>'focus',validated->>'intendedContext',validated->'goal',validated->'lessonOutline') returning * into saved;
 elsif _action='edit' then
  update private.tutor_templates set name=validated->>'name',kind=validated->>'kind',focus=validated->>'focus',intended_context=validated->>'intendedContext',blueprint=validated->'goal',lesson_outline=validated->'lessonOutline',version=version+1,updated_at=clock_timestamp() where id=saved.id returning * into saved;
 elsif _action='prioritize' then
  update private.tutor_templates set priority=(select coalesce(max(priority),0)+1 from private.tutor_templates where owner=actor),version=version+1,updated_at=clock_timestamp() where id=saved.id returning * into saved;perform private.reconcile_tutor_templates(actor);
 elsif _action='delete' then deleted:=saved.id;delete from private.tutor_templates where id=saved.id;saved.id:=null;perform private.reconcile_tutor_templates(actor);
 end if;
 insert into private.tutor_template_requests(owner,id,intent,item_id) values(actor,_request,intent,saved.id);
 return private.tutor_template_receipt(actor,saved.id,deleted);
end;
$$;
create function public.my_tutor_templates(_status text default 'all',_page integer default 1) returns jsonb language sql security invoker set search_path='' as $$select private.my_tutor_templates(_status,_page);$$;
create function public.change_my_tutor_template(_action text,_id uuid,_version integer,_request uuid,_data jsonb) returns jsonb language sql security invoker set search_path='' as $$select private.change_my_tutor_template(_action,_id,_version,_request,_data);$$;
revoke all on function private.feature_policy(text),private.feature_snapshot(uuid),private.tutor_template_usage(uuid),private.reconcile_tutor_templates(uuid),private.template_outline(text,jsonb),
 private.validate_tutor_template(jsonb),private.tutor_template_json(private.tutor_templates),private.tutor_template_receipt(uuid,uuid,uuid),private.my_tutor_templates(text,integer),private.change_my_tutor_template(text,uuid,integer,uuid,jsonb),
 public.my_tutor_templates(text,integer),public.change_my_tutor_template(text,uuid,integer,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.my_tutor_templates(text,integer),private.change_my_tutor_template(text,uuid,integer,uuid,jsonb),public.my_tutor_templates(text,integer),public.change_my_tutor_template(text,uuid,integer,uuid,jsonb) to authenticated;

create function private.tutor_template_target(_id uuid,_plan uuid) returns jsonb language plpgsql set search_path='' as $$
declare actor uuid:=auth.uid();saved private.tutor_templates;detail jsonb;snapshot jsonb;capacity integer;
begin
 perform private.assert_platform_available();perform private.assert_feature(actor,'tutor.templates');
 select * into saved from private.tutor_templates where id=_id and owner=actor;
 if not found then raise exception 'Template unavailable.' using errcode='PT404';end if;
 capacity:=(private.feature_snapshot(actor)#>>'{limits,templates}')::integer;
 if not exists(select 1 from(select id from private.tutor_templates where owner=actor order by priority desc,created_at,id limit capacity)usable where id=saved.id) then raise exception 'Make this template active within your current limit first.' using errcode='PT409';end if;
 detail:=public.my_learning_progress(_plan)->'plan';
 if _plan is null or not coalesce((detail->>'canRead')::boolean,false) or (detail->>'readOnly')::boolean or detail->>'status'<>'active'
  or (detail->>'tutorId')::uuid is distinct from actor or (detail->>'studentId')::uuid=actor then raise exception 'Choose an active learner-approved shared plan.' using errcode='42501';end if;
 perform private.assert_feature((detail->>'studentId')::uuid,'learning.core');
 snapshot:=private.feature_snapshot((detail->>'studentId')::uuid);
 return jsonb_build_object('ownerId',actor,'template',private.tutor_template_json(saved),
  'target',jsonb_build_object('id',_plan,'version',detail->'version','studentName',detail->'studentName','studentId',detail->'studentId','title',detail->'title',
   'educationSnapshot',detail->'educationSnapshot','context',detail->'context','level',detail->'level','skills',detail->'skills','capacity',jsonb_build_object('limits',snapshot->'limits','usage',snapshot->'usage')),
  'suggestedGoal',(saved.blueprint-'skillLabel'-'reviewAfterDays')||jsonb_build_object('dueDate',(clock_timestamp() at time zone 'Africa/Johannesburg')::date+(saved.blueprint->>'reviewAfterDays')::integer),
  'lessonOutline',saved.lesson_outline);
end;
$$;
create function private.preview_my_tutor_template(_id uuid,_plan uuid) returns jsonb language sql security definer set search_path='' as $$select private.tutor_template_target(_id,_plan);$$;

create function private.apply_my_tutor_template(_id uuid,_template_version integer,_plan uuid,_plan_version integer,_request uuid,_data jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();student uuid;context jsonb;saved private.tutor_templates;before_ids uuid[];goal_id uuid;new_count integer;
 previous private.tutor_template_applications;intent jsonb;goal jsonb;outline jsonb;receipt jsonb;detail jsonb;adaptation text;
begin
 -- Do not acquire quota/template locks before the established learner-first participant locks.
 perform private.assert_platform_available();perform private.assert_feature(actor,'tutor.templates');
 select student_id into student from private.learning_plans where id=_plan and status='active' and actor=private.learning_current_tutor(id);
 if student is null then raise exception 'Choose an active learner-approved shared plan.' using errcode='42501';end if;
 perform 1 from public.profiles where id=student for update;
 perform 1 from public.profiles where id=actor for update;
 perform pg_advisory_xact_lock(71012,hashtext(actor::text));
 perform private.reconcile_tutor_templates(actor);
 context:=private.tutor_template_target(_id,_plan);
 if _request is null or jsonb_typeof(_data) is distinct from 'object' or octet_length(_data::text)>18000
  or exists(select 1 from jsonb_object_keys(_data) k where k not in ('goal','lessonOutline','adaptationNote','contextReviewed'))
  or _data->'contextReviewed' is distinct from 'true'::jsonb then raise exception 'Review this learner’s context, success criteria and date before proposing.' using errcode='22023';end if;
 intent:=jsonb_build_array(_id,_template_version,_plan,_plan_version,_data);
 select * into previous from private.tutor_template_applications where owner=actor and id=_request;
 if found then
  if previous.intent is distinct from intent then raise exception 'This request key has already been used.' using errcode='PT409';end if;
  return jsonb_build_object('ownerId',actor,'planId',previous.plan_id,'goalId',previous.goal_id,'plan',public.my_learning_progress(previous.plan_id)->'plan');
 end if;
 select * into saved from private.tutor_templates where id=_id and owner=actor;
 if saved.version is distinct from _template_version or (context#>>'{target,version}')::integer is distinct from _plan_version then raise exception 'The template or learner plan changed. Refresh the adaptation and review again.' using errcode='PT409';end if;
 if (select count(*) from private.tutor_template_applications where owner=actor and created_at>clock_timestamp()-interval '1 minute')>=30 then raise exception 'Wait a minute before sending more template proposals.' using errcode='PT429';end if;
 goal:=_data->'goal';
 if jsonb_typeof(goal) is distinct from 'object' or exists(select 1 from jsonb_object_keys(goal) k where k not in ('type','title','criteria','dueDate','skillId','target','assessmentType','requiredChecks','minGapDays','minQuestions','requiredDemonstrations'))
  or goal->>'type' is distinct from saved.blueprint->>'type' or length(btrim(coalesce(goal->>'criteria','')))<20 then raise exception 'Adapt the same goal type with measurable criteria; do not copy results or a learner record.' using errcode='22023';end if;
 if private.learning_date(goal,'dueDate')<(clock_timestamp() at time zone 'Africa/Johannesburg')::date
  or private.learning_date(goal,'dueDate')>(clock_timestamp() at time zone 'Africa/Johannesburg')::date+730 then raise exception 'Choose a review date from today to two years ahead.' using errcode='22023';end if;
 adaptation:=private.learning_text(_data,'adaptationNote',10,1000);
 outline:=private.template_outline(saved.kind,coalesce(_data->'lessonOutline','{}'));
 perform 1 from private.learning_plans where id=_plan for update;
 select coalesce(array_agg(id),'{}') into before_ids from private.learning_goals where plan_id=_plan;
 receipt:=public.apply_learning_action('saveGoal',_plan,_plan_version,_request,goal);
 select count(*),(array_agg(id))[1] into new_count,goal_id from private.learning_goals where plan_id=_plan and not(id=any(before_ids));
 if new_count<>1 then raise exception 'The goal proposal could not be identified. No template changes were applied.' using errcode='PT409';end if;
 insert into private.learning_template_preparations(goal_id,goal_version,plan_id,proposer,template_id,template_name,adaptation_note,lesson_outline)
  values(goal_id,1,_plan,actor,saved.id,saved.name,adaptation,outline);
 insert into private.tutor_template_applications(owner,id,intent,plan_id,goal_id) values(actor,_request,intent,_plan,goal_id);
 return jsonb_build_object('ownerId',actor,'planId',_plan,'goalId',goal_id,'plan',public.my_learning_progress(_plan)->'plan');
end;
$$;

-- Add preparation only after the existing record reader has authorised the exact plan.
alter function private.read_learning_progress(uuid) rename to read_learning_progress_before_templates;
create function private.read_learning_progress(_plan uuid default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;goals jsonb;
begin
 result:=private.read_learning_progress_before_templates(_plan);
 if _plan is null or not coalesce((result#>>'{plan,canRead}')::boolean,false) then return result;end if;
 select coalesce(jsonb_agg(item||case when p.goal_id is null then '{}'::jsonb else jsonb_build_object('preparation',jsonb_build_object('templateName',p.template_name,
  'goalVersion',p.goal_version,'adaptationNote',p.adaptation_note,'lessonOutline',p.lesson_outline,'createdAt',p.created_at)) end order by n),'[]') into goals
  from jsonb_array_elements(result#>'{plan,goals}') with ordinality rows(item,n) left join private.learning_template_preparations p on p.plan_id=_plan and p.goal_id=(item->>'id')::uuid;
 return jsonb_set(result,'{plan,goals}',goals);
end;
$$;
create function public.preview_my_tutor_template(_id uuid,_plan uuid) returns jsonb language sql security invoker set search_path='' as $$select private.preview_my_tutor_template(_id,_plan);$$;
create function public.apply_my_tutor_template(_id uuid,_template_version integer,_plan uuid,_plan_version integer,_request uuid,_data jsonb) returns jsonb language sql security invoker set search_path='' as $$select private.apply_my_tutor_template(_id,_template_version,_plan,_plan_version,_request,_data);$$;
revoke all on function private.tutor_template_target(uuid,uuid),private.preview_my_tutor_template(uuid,uuid),private.apply_my_tutor_template(uuid,integer,uuid,integer,uuid,jsonb),
 private.read_learning_progress_before_templates(uuid),private.read_learning_progress(uuid),public.preview_my_tutor_template(uuid,uuid),public.apply_my_tutor_template(uuid,integer,uuid,integer,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.read_learning_progress(uuid),private.preview_my_tutor_template(uuid,uuid),private.apply_my_tutor_template(uuid,integer,uuid,integer,uuid,jsonb),public.preview_my_tutor_template(uuid,uuid),public.apply_my_tutor_template(uuid,integer,uuid,integer,uuid,jsonb) to authenticated;
notify pgrst,'reload schema';
