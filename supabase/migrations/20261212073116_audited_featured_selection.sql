-- JOH-31. No legacy flag is promoted into a verified editorial selection.
create table private.featured_selections (
 id uuid primary key default gen_random_uuid(), tutor_id uuid not null references public.profiles(id),
 state text not null default 'nominated' check(state in('nominated','active','declined','expired','suspended','revoked')),
 reason text not null check(reason in('subject_demonstration','curriculum_support','local_availability','underserved_support')),
 nominated_by uuid not null references public.profiles(id), reviewer_id uuid references public.profiles(id),
 notes text not null check(length(btrim(notes)) between 20 and 2000), evidence jsonb not null default '{}' check(jsonb_typeof(evidence)='object'),
 eligibility jsonb, conflict_free boolean not null default false,
 starts_at timestamptz, ends_at timestamptz, version integer not null default 1,
 created_at timestamptz not null default clock_timestamp(), updated_at timestamptz not null default clock_timestamp(),
 check(starts_at is null and ends_at is null or starts_at is not null and ends_at is not null and isfinite(starts_at) and isfinite(ends_at) and ends_at>starts_at and ends_at<=starts_at+interval '720 hours'),
 check(state<>'active' or (reviewer_id is not null and reviewer_id<>tutor_id and conflict_free and starts_at is not null and eligibility is not null))
);
create unique index featured_one_open on private.featured_selections(tutor_id) where state in('nominated','active');
create index featured_due on private.featured_selections(ends_at,id) where state='active';
create index featured_tutor_history on private.featured_selections(tutor_id,created_at desc,id);
create index featured_nominator on private.featured_selections(nominated_by);
create index featured_reviewer on private.featured_selections(reviewer_id);
create table private.featured_history (
 id bigint generated always as identity primary key, selection_id uuid not null references private.featured_selections(id),
 actor_id uuid references public.profiles(id), action text not null, snapshot jsonb not null, created_at timestamptz not null default clock_timestamp()
);
create index featured_history_selection on private.featured_history(selection_id,id desc);
create index featured_history_actor on private.featured_history(actor_id);
create table private.featured_safety_restrictions (
 tutor_id uuid primary key references public.profiles(id), restricted boolean not null,
 decision_reference text not null check(length(btrim(decision_reference)) between 5 and 200),
 notes text not null check(length(btrim(notes)) between 20 and 2000), recorded_by uuid not null references public.profiles(id), updated_at timestamptz not null default clock_timestamp()
);
create table private.featured_safety_history (
 id bigint generated always as identity primary key, tutor_id uuid not null references public.profiles(id), snapshot jsonb not null, created_at timestamptz not null default clock_timestamp()
);
create index featured_safety_recorder on private.featured_safety_restrictions(recorded_by);
create index featured_safety_history_tutor on private.featured_safety_history(tutor_id,id desc);
alter table private.featured_selections enable row level security;
alter table private.featured_history enable row level security;
alter table private.featured_safety_restrictions enable row level security;
alter table private.featured_safety_history enable row level security;
revoke all on private.featured_selections,private.featured_history,private.featured_safety_restrictions,private.featured_safety_history from public,anon,authenticated,service_role;

-- Validated safeguarding training supplements the existing essential guide.
insert into private.tutor_library_items(id,kind,title,description,category,format,minutes,status,minimum_tier,mandatory_free,audience,lessons,supporting_resource_id)
values('safeguarding-practice','course','Safeguarding in practice','Check professional boundaries, factual reporting and learner privacy before editorial consideration.','Safeguarding','Course',10,'published','free',true,'tutors',
'[{"id":"boundaries","title":"Keep professional boundaries","body":"Keep tutoring communication appropriate to the learner’s age. Use the platform’s booking, communication and guardian rules. Never request unnecessary personal details or private off-platform contact with children.","question":"What is appropriate for a tutor working with a child?","options":["Ask for private off-platform contact","Use age-appropriate platform communication and guardian rules","Collect unrelated personal details"],"answer":1,"explanation":"Use professional, age-appropriate boundaries and authorised guardian arrangements."},{"id":"concerns","title":"Report facts, protect privacy","body":"Report factual safety concerns through Safety & quality or support. Do not publish allegations or learner records. A pending allegation needs triage; it is not a finding of misconduct. If someone is in immediate danger, contact local emergency services rather than waiting for a ticket.","question":"What should happen when a concern is not yet investigated?","options":["Publish it as proven misconduct","Ignore it","Report facts privately for safety triage"],"answer":2,"explanation":"Private factual triage protects learners without presenting an allegation as a confirmed finding."}]', 'safeguarding-basics');

create function private.featured_training(_tutor uuid) returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('complete',bool_and(coalesce(i.kind='course' and i.status='published' and i.audience='tutors' and i.minimum_tier='free' and i.mandatory_free and jsonb_array_length(i.lessons)>0 and
  not exists(select 1 from jsonb_array_elements(i.lessons) l where not exists(select 1 from private.tutor_course_progress p where p.owner=_tutor and p.item_id=i.id and p.content_version=i.content_version and p.lesson_id=l->>'id' and p.source='quiz')),false)),
 'versions',jsonb_object_agg(required.id,coalesce(i.content_version,0)))
 from (values('platform-practice'),('goal-setting-lab'),('safeguarding-practice')) required(id) left join private.tutor_library_items i on i.id=required.id;
$$;
create function private.featured_eligibility(_tutor uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare t public.tutor_profiles;p public.profiles;training jsonb:=private.featured_training(_tutor);checks jsonb;
begin
 select * into t from public.tutor_profiles where user_id=_tutor;
 select * into p from public.profiles where id=_tutor;
 checks:=jsonb_build_object(
 'approval',coalesce(t.is_approved and p.role='tutor' and t.demo_dataset is null,false),
 'identity',coalesce(private.tutor_identity_is_clear(_tutor) and p.is_verified and not p.profile_setup_pending,false),
 'profile',coalesce(length(btrim(t.public_name))>=2 and length(btrim(t.bio))>=20 and length(btrim(t.qualification))>=2 and length(btrim(t.city))>=2 and cardinality(p.curriculum_codes)>0 and cardinality(p.teaching_level_codes)>0 and cardinality(t.teaching_modes)>0 and t.teaching_modes<@array['online','in-person'] and (not('online'=any(t.teaching_modes)) or t.online_hourly_rate>0) and (not('in-person'=any(t.teaching_modes)) or t.in_person_hourly_rate>0) and exists(select 1 from public.tutor_subjects ts join public.subjects s on s.id=ts.subject_id where ts.tutor_id=_tutor and s.is_active and ts.curriculum_codes&&p.curriculum_codes),false),
 'training',coalesce((training->>'complete')::boolean,false),
 'safeguarding',not exists(select 1 from private.featured_safety_restrictions where tutor_id=_tutor and restricted),
 'availability',coalesce(t.is_accepting_students and exists(select 1 from private.matching_booking_starts(_tutor,null,30) limit 1),false));
 return jsonb_build_object('eligible',not exists(select 1 from jsonb_each(checks) c where c.value<>'true'::jsonb),'checks',checks,'trainingVersions',training->'versions','checkedAt',statement_timestamp());
end;$$;
create function private.featured_active(_tutor uuid) returns boolean language plpgsql stable security definer set search_path='' as $$
begin
 if not exists(select 1 from private.featured_selections s where s.tutor_id=_tutor and s.state='active' and s.starts_at<=statement_timestamp() and s.ends_at>statement_timestamp()) then return false;end if;
 return (private.featured_eligibility(_tutor)->>'eligible')::boolean;
end;
$$;
create function private.featured_audit() returns trigger language plpgsql security definer set search_path='' as $$
begin
 insert into private.featured_history(selection_id,actor_id,action,snapshot) values(new.id,(select auth.uid()),new.state,to_jsonb(new));return new;
end;$$;
create trigger featured_audit after insert or update on private.featured_selections for each row execute function private.featured_audit();

create function private.process_featured_selections(_batch integer default 100) returns jsonb language plpgsql security definer set search_path='' as $$
declare s private.featured_selections;e jsonb;counted integer:=0;
begin
 if _batch is null or _batch not between 1 and 500 then raise exception 'Choose a batch between 1 and 500.' using errcode='22023';end if;
 for s in select * from private.featured_selections where state='active' and (ends_at<=statement_timestamp() or not ((private.featured_eligibility(tutor_id)->'checks')-'availability' @> '{"approval":true,"identity":true,"profile":true,"training":true,"safeguarding":true}'::jsonb)) order by ends_at,id limit _batch for update skip locked loop
  e:=private.featured_eligibility(s.tutor_id);
  update private.featured_selections set state=case when ends_at<=statement_timestamp() then 'expired' else 'suspended' end,notes=case when ends_at<=statement_timestamp() then 'Selection reached its effective end; a fresh review is required.' else 'Eligibility changed; staff must review the recorded checks before a new selection.' end,eligibility=e,updated_at=clock_timestamp(),version=version+1 where id=s.id;
  counted:=counted+1;
 end loop;
 return jsonb_build_object('processed',counted);
end;$$;

create function private.admin_featured_selection(_tutor uuid,_action text,_data jsonb default '{}',_selection uuid default null,_version integer default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=(select auth.uid());s private.featured_selections;e jsonb;finish timestamptz;
begin
 if not private.is_platform_admin() then raise exception 'Administrator MFA required.' using errcode='42501';end if;
 if _tutor is null or not exists(select 1 from public.tutor_profiles where user_id=_tutor) then raise exception 'Tutor not found.' using errcode='PT404';end if;
 if _action is null or _action not in('read','nominate','approve','decline','suspend','revoke','restrict','clear_restriction') or jsonb_typeof(_data) is distinct from 'object' then raise exception 'Choose a valid Featured action.' using errcode='22023';end if;
 if _action<>'read' then
  if actor=_tutor or exists(select 1 from public.profiles a join public.profiles t on lower(a.email)=lower(t.email) where a.id=actor and t.id=_tutor) then raise exception 'An independent reviewer is required.' using errcode='42501';end if;
  perform pg_advisory_xact_lock(hashtextextended('featured:'||_tutor::text,0));
  if _data-array['reason','notes','evidence','endsAt','conflictFree','decisionReference']<>'{}' or length(btrim(coalesce(_data->>'notes',''))) not between 20 and 2000 then raise exception 'Provide a private review rationale of 20–2000 characters.' using errcode='22023';end if;
 end if;
 if _action in('restrict','clear_restriction') then
  if length(btrim(coalesce(_data->>'decisionReference',''))) not between 5 and 200 or _data->'conflictFree' is distinct from 'true'::jsonb then raise exception 'Provide a confirmed safety decision reference and declare no conflict.' using errcode='22023';end if;
  insert into private.featured_safety_restrictions(tutor_id,restricted,decision_reference,notes,recorded_by) values(_tutor,_action='restrict',_data->>'decisionReference',_data->>'notes',actor) on conflict(tutor_id) do update set restricted=excluded.restricted,decision_reference=excluded.decision_reference,notes=excluded.notes,recorded_by=actor,updated_at=clock_timestamp();
  insert into private.featured_safety_history(tutor_id,snapshot) select _tutor,to_jsonb(r) from private.featured_safety_restrictions r where tutor_id=_tutor;
  if _action='restrict' then update private.featured_selections set state='suspended',notes=_data->>'notes',version=version+1,updated_at=clock_timestamp() where tutor_id=_tutor and state='active';end if;
 elsif _action='nominate' then
  -- Persist due expiry before checking the unique open-selection boundary.
  update private.featured_selections set state='expired',notes='Selection reached its effective end; a fresh review is required.',version=version+1,updated_at=clock_timestamp() where tutor_id=_tutor and state='active' and ends_at<=statement_timestamp();
  if exists(select 1 from private.featured_selections where tutor_id=_tutor and state in('nominated','active')) then raise exception 'This tutor already has an open nomination or active selection.' using errcode='PT409';end if;
  if _data->>'reason' is null or _data->>'reason' not in('subject_demonstration','curriculum_support','local_availability','underserved_support') then raise exception 'Choose a safe public selection reason.' using errcode='22023';end if;
  insert into private.featured_selections(tutor_id,reason,nominated_by,notes) values(_tutor,_data->>'reason',actor,_data->>'notes') returning * into s;
 elsif _action in('approve','decline','suspend','revoke') then
  select * into s from private.featured_selections where id=_selection and tutor_id=_tutor for update;
  if not found then raise exception 'Selection not found.' using errcode='PT404';end if;
  if _version is distinct from s.version then raise exception 'This selection changed. Reload before deciding.' using errcode='PT409';end if;
  if _action in('approve','decline') and s.state<>'nominated' or _action in('suspend','revoke') and s.state not in('active','suspended') then raise exception 'This selection is no longer in a reviewable state.' using errcode='PT409';end if;
  if _action='approve' then
   if _data->'conflictFree' is distinct from 'true'::jsonb then raise exception 'A conflict-free reviewer is required.' using errcode='42501';end if;
   e:=private.featured_eligibility(_tutor);
   if not (e->>'eligible')::boolean then raise exception 'Featured eligibility is incomplete. Review the eligibility checks.' using errcode='22023';end if;
   if jsonb_typeof(_data->'evidence') is distinct from 'object' or length(coalesce(_data#>>'{evidence,reference}','')) not between 5 and 500 or octet_length((_data->'evidence')::text)>6000 then raise exception 'Provide reviewed evidence and a reference (5–500 characters).' using errcode='22023';end if;
   begin finish:=(_data->>'endsAt')::timestamptz;exception when invalid_datetime_format or datetime_field_overflow then raise exception 'Choose a valid end time.' using errcode='22023';end;
   if finish is null or not isfinite(finish) or finish<=statement_timestamp() or finish>statement_timestamp()+interval '720 hours' then raise exception 'A selection must end within 30 days.' using errcode='22023';end if;
   update private.featured_selections set state='active',reviewer_id=actor,notes=_data->>'notes',evidence=_data->'evidence',eligibility=e,conflict_free=true,starts_at=statement_timestamp(),ends_at=finish,version=version+1,updated_at=clock_timestamp() where id=s.id;
  else
   update private.featured_selections set state=case _action when 'decline' then 'declined' when 'suspend' then 'suspended' else 'revoked' end,notes=_data->>'notes',version=version+1,updated_at=clock_timestamp() where id=s.id;
  end if;
 end if;
 return jsonb_build_object('eligibility',private.featured_eligibility(_tutor),'selections',coalesce((select jsonb_agg(to_jsonb(r)||jsonb_build_object('effectiveState',case when r.state='active' and r.ends_at<=statement_timestamp() then 'expired' else r.state end) order by r.created_at desc,r.id) from (select * from private.featured_selections where tutor_id=_tutor order by created_at desc,id limit 50) r),'[]'),
 'safeguardingRestriction',(select to_jsonb(restriction) from private.featured_safety_restrictions restriction where restriction.tutor_id=_tutor),'history',coalesce((select jsonb_agg(to_jsonb(h) order by h.id desc) from (select h.* from private.featured_history h join private.featured_selections award on award.id=h.selection_id where award.tutor_id=_tutor order by h.id desc limit 100) h),'[]'));
end;$$;
create function public.admin_featured_selection(_tutor uuid,_action text,_data jsonb default '{}',_selection uuid default null,_version integer default null) returns jsonb language sql security invoker set search_path='' as $$select private.admin_featured_selection(_tutor,_action,_data,_selection,_version);$$;
create function public.process_featured_selections(_batch integer default 100) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.jwt()->>'role' is distinct from 'service_role' then raise exception 'Worker access required.' using errcode='42501';end if;
 return private.process_featured_selections(_batch);
end;$$;

-- Raw writes may clear a legacy value; no caller can turn a flag into a new award.
create function private.guard_featured_flag() returns trigger language plpgsql set search_path='' as $$
begin
 if new.is_featured and (tg_op='INSERT' or not old.is_featured) then raise exception 'Use an audited Featured selection, not a profile flag.' using errcode='22023';end if;return new;
end;$$;
create trigger guard_featured_flag before insert or update of is_featured on public.tutor_profiles for each row execute function private.guard_featured_flag();
-- Keep the existing directory shape and all its current filtering and statistics.
do $$declare definition text;
begin
 select pg_get_viewdef('public.tutor_directory'::regclass,true) into definition;
 if position('tp.is_featured' in definition)=0 then raise exception 'Review the current directory definition before applying Featured selection.';end if;
 execute 'create or replace view public.tutor_directory with(security_invoker=true,security_barrier=true) as '||replace(definition,'tp.is_featured,','private.featured_active(tp.user_id) AS is_featured,');
end;$$;
revoke all on function private.featured_training(uuid),private.featured_eligibility(uuid),private.featured_active(uuid),private.featured_audit(),private.process_featured_selections(integer),private.admin_featured_selection(uuid,text,jsonb,uuid,integer),public.admin_featured_selection(uuid,text,jsonb,uuid,integer),public.process_featured_selections(integer),private.guard_featured_flag() from public,anon,authenticated,service_role;
grant execute on function private.featured_active(uuid) to anon,authenticated;
grant execute on function private.admin_featured_selection(uuid,text,jsonb,uuid,integer),public.admin_featured_selection(uuid,text,jsonb,uuid,integer) to authenticated;
grant execute on function public.process_featured_selections(integer) to service_role;
do $$begin
 if exists(select 1 from pg_extension where extname='pg_cron') then perform cron.schedule('aerogen-featured-review','*/5 * * * *','set statement_timeout=''45s'';select private.process_featured_selections(100)');end if;
end;$$;
notify pgrst,'reload schema';
