-- JOH-15: email ownership is one factor; independently reviewed adult authority is required.
create table private.guardian_policy (
 singleton boolean primary key default true check(singleton), enabled boolean not null default false,
 version integer not null default 0, procedure text not null default '', retention text not null default '',
 validity_days integer not null default 365 check(validity_days between 1 and 730),
 retention_days integer not null default 365 check(retention_days between 30 and 3650),
 accepted_by uuid references public.profiles(id), accepted_at timestamptz
);
insert into private.guardian_policy(singleton) values(true);
create table private.guardian_requests (
 id uuid primary key default gen_random_uuid(), student_id uuid not null references public.profiles(id) on delete cascade,
 request_key uuid not null, email text not null check(length(email)<=254), birth_date date,
 status text not null default 'invited' check(status in ('invited','submitted','approved','declined','revoked','cancelled','expired')),
 version integer not null default 1, policy_version integer not null, policy_snapshot jsonb not null,
 guardian_name text, guardian_birth_date date, relationship text, authority text,
 contact_verified_at timestamptz, consent_at timestamptz, sharing boolean not null default false,
 reviewed_by uuid references public.profiles(id), verification_method text, verification_reference text, decision_reason text,
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
 expires_at timestamptz, retain_until timestamptz, unique(student_id,request_key)
);
create index guardian_request_student on private.guardian_requests(student_id,created_at desc,id desc);
create index guardian_review_queue on private.guardian_requests(status,updated_at,id);
create unique index guardian_one_open on private.guardian_requests(student_id) where status in ('invited','submitted','approved');
create table private.guardian_links (
 request_id uuid primary key references private.guardian_requests(id) on delete cascade,
 token_hash text not null unique check(token_hash ~ '^[0-9a-f]{64}$'),
 issued_at timestamptz not null default now(), expires_at timestamptz not null default now()+interval '24 hours',
 used_at timestamptz, delivery_status text not null default 'pending' check(delivery_status in ('pending','sent','failed'))
);
create table private.guardian_audit (
 id bigint generated always as identity primary key, request_id uuid references private.guardian_requests(id) on delete cascade,
 actor uuid references public.profiles(id), action text not null, occurred_at timestamptz not null default now(), details jsonb not null default '{}'
);
create index guardian_audit_request on private.guardian_audit(request_id,id);
alter table private.guardian_policy enable row level security;
alter table private.guardian_requests enable row level security;
alter table private.guardian_links enable row level security;
alter table private.guardian_audit enable row level security;
revoke all on private.guardian_policy,private.guardian_requests,private.guardian_links,private.guardian_audit from public,anon,authenticated,service_role;
alter table private.learning_clearances add column guardian_request_id uuid references private.guardian_requests(id);

create function private.guardian_summary(r private.guardian_requests) returns jsonb
language sql stable set search_path='' as $$
 select case when r.id is null then null else jsonb_build_object('id',r.id,'status',
  case when r.expires_at<=now() and r.status='approved' then 'expired' else r.status end,
  'email',r.email,'version',r.version,'sharing',r.sharing,'createdAt',r.created_at,'updatedAt',r.updated_at,
  'expiresAt',r.expires_at,'reason',r.decision_reason,'deliveryStatus',
  (select delivery_status from private.guardian_links where request_id=r.id)) end;
$$;

alter function private.learning_age_state(uuid) rename to learning_age_state_before_guardian;
create function private.learning_age_state(_student uuid) returns text
language plpgsql stable set search_path='' as $$
declare c private.learning_clearances; r private.guardian_requests; birthday date;
begin
 select birth_date into birthday from private.learner_age_profiles where student_id=_student;
 select * into c from private.learning_clearances where student_id=_student;
 if c.guardian_request_id is not null then
  select * into r from private.guardian_requests where id=c.guardian_request_id;
  if birthday is null then return 'missing_birth_date'; end if;
  if private.learning_adult(birthday) then return 'adult_eligible'; end if;
  if r.status='approved' and r.expires_at>now() and r.birth_date=birthday and c.revoked_at is null then return 'enabled'; end if;
  return 'guardian_required';
 end if;
 -- Preserve documented existing approvals and explicit staff restrictions.
 if c.basis='adult_declaration' and birthday is not null and not private.learning_adult(birthday) then return 'guardian_required'; end if;
 return private.learning_age_state_before_guardian(_student);
end;
$$;

create function private.guardian_sharing_allowed(_student uuid) returns boolean
language sql stable set search_path='' as $$
 select private.learning_age_state(_student)='enabled' and not exists (
  select 1 from private.learning_clearances c join private.guardian_requests r on r.id=c.guardian_request_id
  where c.student_id=_student and not r.sharing
 );
$$;

create function public.my_guardian_authorisation() returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare actor uuid:=(select auth.uid()); r private.guardian_requests; p private.guardian_policy;
begin
 if not exists(select 1 from public.profiles where id=actor and role='student') then
  raise exception 'A learner account is required.' using errcode='42501'; end if;
 select * into r from private.guardian_requests where student_id=actor order by created_at desc,id desc limit 1;
 select * into p from private.guardian_policy where singleton;
 return jsonb_build_object('ageState',private.learning_age_state(actor),'available',p.enabled,'policyVersion',p.version,
  'request',private.guardian_summary(r),'scope','Learning goals, activities, results and evidence. Tutor access requires separate learner approval.');
end;
$$;

create function public.request_my_guardian(_email text,_request uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=(select auth.uid()); p private.guardian_policy; r private.guardian_requests; birthday date;
begin
 perform private.assert_platform_available();
 perform 1 from public.profiles where id=actor and role='student' and is_verified and not profile_setup_pending for update;
 if not found then raise exception 'Complete and verify your learner profile first.' using errcode='42501'; end if;
 select * into p from private.guardian_policy where singleton;
 if not p.enabled then raise exception 'Guardian requests are not enabled yet. Your profile is saved.' using errcode='PT503'; end if;
 select birth_date into birthday from private.learner_age_profiles where student_id=actor;
 if birthday is null or private.learning_adult(birthday) then raise exception 'Use your saved learner date of birth to check eligibility.' using errcode='22023'; end if;
 if private.learning_age_state(actor)='restricted' then raise exception 'Learning access is paused by staff. Contact support before requesting permission.' using errcode='42501'; end if;
 if _request is null or length(coalesce(_email,''))>254 or btrim(_email)!~'^[^[:space:]@]+@[^[:space:]@]+\.[^[:space:]@]+$'
  or exists(select 1 from auth.users where id=actor and lower(email)=lower(btrim(_email))) then
  raise exception 'Enter a different, valid parent or guardian email address.' using errcode='22023'; end if;
 select * into r from private.guardian_requests where student_id=actor and request_key=_request;
 if found then return public.my_guardian_authorisation(); end if;
 select * into r from private.guardian_requests where student_id=actor and status in ('invited','submitted','approved') for update;
 if found and not (r.status='approved' and r.expires_at<=now()) then
  if r.email=lower(btrim(_email)) then return public.my_guardian_authorisation(); end if;
  raise exception 'Cancel the existing request before changing the guardian contact.' using errcode='PT409';
 end if;
 if r.id is not null then update private.guardian_requests set status='expired',updated_at=now(),version=version+1 where id=r.id; end if;
 if (select count(*) from private.guardian_requests where student_id=actor and created_at>now()-interval '1 day')>=3 then
  raise exception 'Please wait before creating another guardian request.' using errcode='PT429'; end if;
 insert into private.guardian_requests(student_id,request_key,email,birth_date,policy_version,policy_snapshot)
 values(actor,_request,lower(btrim(_email)),birthday,p.version,to_jsonb(p)-'accepted_by') returning * into r;
 insert into private.guardian_audit(request_id,actor,action) values(r.id,actor,'requested');
 perform private.bump_workspace(actor);
 return public.my_guardian_authorisation();
end;
$$;

create function private.withdraw_guardian(_id uuid,_status text,_actor uuid) returns void
language plpgsql set search_path='' as $$
declare r private.guardian_requests; recipient record;
begin
 select * into r from private.guardian_requests where id=_id for update;
 update private.guardian_requests set status=_status,version=version+1,updated_at=now(),
  retain_until=now()+make_interval(days=>(policy_snapshot->>'retention_days')::integer) where id=_id;
 update private.guardian_links set used_at=now() where request_id=_id;
 update private.learning_clearances set revoked_at=now() where guardian_request_id=_id;
 if found then
  for recipient in update private.learning_access a set status='revoked',updated_at=now() from private.learning_plans p
   where p.id=a.plan_id and p.student_id=r.student_id and a.status in ('pending','active') returning a.tutor_id
  loop perform private.bump_workspace(recipient.tutor_id); end loop;
 end if;
 insert into private.guardian_audit(request_id,actor,action) values(_id,_actor,_status);
 perform private.bump_workspace(r.student_id);
 -- Only a third-party decision generates an in-app notification for the learner.
 if _actor is distinct from r.student_id then
  insert into public.notifications(user_id,kind,title,body,data) values(r.student_id,'system','Learning permission updated',
   'Parent or guardian permission has changed. Open Profile settings to see the next step.',jsonb_build_object('href','/student/dashboard?tab=settings&section=profile'));
 end if;
end;
$$;

create function public.cancel_my_guardian(_id uuid) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=(select auth.uid());
begin
 perform 1 from public.profiles where id=actor for update;
 if not exists(select 1 from private.guardian_requests where id=_id and student_id=actor) then
  raise exception 'Guardian request unavailable.' using errcode='PT404'; end if;
 perform private.withdraw_guardian(_id,'cancelled',actor);
 return public.my_guardian_authorisation();
end;
$$;

-- Backend-only link issuance. A learner cannot choose a token and impersonate the guardian.
create function public.issue_guardian_link(_id uuid,_email text,_hash text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare r private.guardian_requests;
begin
 select * into r from private.guardian_requests where id=_id for update;
 if not found or r.email<>lower(btrim(_email)) or r.status not in ('invited','submitted','approved')
  or (r.status<>'approved' and not exists(select 1 from private.guardian_policy where enabled)) then return null; end if;
 if exists(select 1 from private.guardian_links where request_id=_id and issued_at>now()-interval '2 minutes') then return null; end if;
 if (select count(*) from private.guardian_audit a join private.guardian_requests g on g.id=a.request_id
  where g.email=r.email and a.action='link_issued' and a.occurred_at>now()-interval '1 day')>=10 then return null; end if;
 insert into private.guardian_links(request_id,token_hash) values(_id,_hash) on conflict(request_id)
 do update set token_hash=excluded.token_hash,issued_at=now(),expires_at=now()+interval '24 hours',used_at=null,delivery_status='pending';
 insert into private.guardian_audit(request_id,action) values(_id,'link_issued');
 return jsonb_build_object('email',r.email,'id',r.id);
end;
$$;
create function public.record_guardian_delivery(_id uuid,_hash text,_sent boolean) returns void
language sql security definer set search_path='' as $$
 update private.guardian_links set delivery_status=case when _sent then 'sent' else 'failed' end,
  used_at=case when _sent then used_at else now() end where request_id=_id and token_hash=_hash;
$$;

create function public.guardian_link_action(_action text,_hash text,_data jsonb default '{}') returns jsonb
language plpgsql security definer set search_path='' as $$
declare r private.guardian_requests; l private.guardian_links; p private.guardian_policy; birthday date;
begin
 select r0.* into r from private.guardian_requests r0 join private.guardian_links l0 on l0.request_id=r0.id where l0.token_hash=_hash;
 if not found then raise exception 'This guardian link is invalid or has expired. Request a new link.' using errcode='PT410'; end if;
 -- Same lock order for review, withdrawal and token replacement.
 perform 1 from public.profiles where id=r.student_id for update;
 select * into r from private.guardian_requests where id=r.id for update;
 select * into l from private.guardian_links where request_id=r.id for update;
 if l.token_hash is distinct from _hash or l.used_at is not null or l.expires_at<=now()
  or r.status not in ('invited','submitted','approved') then
  raise exception 'This guardian link is invalid or has expired. Request a new link.' using errcode='PT410'; end if;
 if _action='view' then
  return jsonb_build_object('id',r.id,'status',r.status,'version',r.version,'policyVersion',r.policy_version,
   'learnerFirstName',(select first_name from public.profiles where id=r.student_id),
   'scope','Learning goals, activities, assessment results and submitted evidence. No guardian access to academic records is granted.',
   'sharing',r.sharing,'retention',r.policy_snapshot->>'retention','validityDays',r.policy_snapshot->>'validity_days');
 elsif _action='withdraw' then
  perform private.withdraw_guardian(r.id,'revoked',null);
  return jsonb_build_object('status','revoked');
 elsif _action='decline' then
  perform private.withdraw_guardian(r.id,'declined',null);
  return jsonb_build_object('status','declined');
 elsif _action is distinct from 'consent' or r.status<>'invited' then
  raise exception 'Choose an available guardian action.' using errcode='PT409';
 end if;
 select * into p from private.guardian_policy where singleton;
 if not p.enabled or p.version<>r.policy_version or (_data->>'policyVersion')::integer is distinct from r.policy_version then
  raise exception 'The permission procedure changed. Ask the learner to start a new request.' using errcode='PT409'; end if;
 birthday:=(_data->>'birthDate')::date;
 if birthday is null or not private.learning_adult(birthday) or birthday<current_date-interval '130 years'
  or char_length(coalesce(btrim(_data->>'name'),'')) not between 2 and 120
  or coalesce(_data->>'relationship','') not in ('parent','legal_guardian','competent_person')
  or char_length(coalesce(btrim(_data->>'authority'),'')) not between 20 and 1000
  or (_data->>'consent')::boolean is distinct from true or jsonb_typeof(_data->'sharing') is distinct from 'boolean' then
  raise exception 'Complete the adult identity, relationship and permission fields.' using errcode='22023'; end if;
 update private.guardian_requests set guardian_name=btrim(_data->>'name'),guardian_birth_date=birthday,
  relationship=_data->>'relationship',authority=btrim(_data->>'authority'),sharing=(_data->>'sharing')::boolean,
  contact_verified_at=now(),consent_at=now(),status='submitted',updated_at=now(),version=version+1 where id=r.id;
 update private.guardian_links set used_at=now() where request_id=r.id;
 insert into private.guardian_audit(request_id,action,details) values(r.id,'guardian_submitted',jsonb_build_object('policyVersion',r.policy_version,'sharing',(_data->>'sharing')::boolean));
 insert into public.notifications(user_id,kind,title,body,data) values(r.student_id,'system','Guardian permission submitted',
  'Your guardian has responded. The team will check their identity and authority before enabling learning records.',jsonb_build_object('href','/student/dashboard?tab=settings&section=profile'));
 perform private.bump_workspace(r.student_id);
 return jsonb_build_object('status','submitted');
end;
$$;

create function public.admin_guardian_requests(_status text default 'submitted',_page integer default 1) returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 if not private.is_platform_admin() then raise exception 'Verified staff access required.' using errcode='42501'; end if;
 if _status not in ('all','invited','submitted','approved','declined','revoked','cancelled','expired') or _page not between 1 and 10000 then
  raise exception 'Choose a valid queue page.' using errcode='22023'; end if;
 return jsonb_build_object('page',_page,'total',(select count(*) from private.guardian_requests where _status='all' or status=_status),
 'requests',coalesce((select jsonb_agg(item order by updated_at desc,id desc) from (
  select r.id,r.updated_at,private.guardian_summary(r)||jsonb_build_object('studentId',r.student_id,
   'studentName',concat_ws(' ',p.first_name,p.last_name),'guardianName',r.guardian_name,'guardianBirthDate',r.guardian_birth_date,
   'relationship',r.relationship,'authority',r.authority,'contactVerifiedAt',r.contact_verified_at,'consentAt',r.consent_at,
   'policyVersion',r.policy_version,'reviewedBy',r.reviewed_by,'verificationMethod',r.verification_method,
   'verificationReference',r.verification_reference,'audit',coalesce((select jsonb_agg(jsonb_build_object('action',action,'at',occurred_at,'actor',actor) order by id)
    from private.guardian_audit where request_id=r.id),'[]'::jsonb)) item
  from private.guardian_requests r join public.profiles p on p.id=r.student_id
  where _status='all' or r.status=_status order by r.updated_at desc,r.id desc limit 20 offset (_page-1)*20
 ) page),'[]'::jsonb));
end;
$$;

create function public.review_guardian_request(_id uuid,_decision text,_version integer,_method text,_reference text,_identity_checked boolean,_authority_checked boolean) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=(select auth.uid()); r private.guardian_requests; p private.guardian_policy; birthday date;
begin
 if not private.is_platform_admin() then raise exception 'Verified staff access required.' using errcode='42501'; end if;
 perform 1 from public.profiles where id=(select student_id from private.guardian_requests where id=_id) for update;
 select * into r from private.guardian_requests where id=_id for update;
 if not found then raise exception 'Guardian request unavailable.' using errcode='PT404'; end if;
 if actor=r.student_id or exists(select 1 from auth.users where id=actor and lower(email)=r.email) then
  raise exception 'An independent staff reviewer is required.' using errcode='42501'; end if;
 if r.version is distinct from _version then raise exception 'This request changed. Reload it before reviewing.' using errcode='PT409'; end if;
 if _decision='revoke' then
  perform private.withdraw_guardian(_id,'revoked',actor);
 elsif _decision='decline' and r.status='submitted' then
  if char_length(coalesce(btrim(_reference),'')) not between 10 and 500 then raise exception 'Explain what needs correcting.' using errcode='22023'; end if;
  perform private.withdraw_guardian(_id,'declined',actor);
  update private.guardian_requests set decision_reason=btrim(_reference),reviewed_by=actor where id=_id;
 elsif _decision='approve' and r.status='submitted' then
  select * into p from private.guardian_policy where singleton for share;
  select birth_date into birthday from private.learner_age_profiles where student_id=r.student_id;
  if not p.enabled or r.policy_version<>p.version or r.birth_date is distinct from birthday or private.learning_adult(birthday)
   or r.contact_verified_at is null or r.consent_at is null or not private.learning_adult(r.guardian_birth_date)
   or _identity_checked is distinct from true or _authority_checked is distinct from true
   or char_length(coalesce(btrim(_method),'')) not between 20 and 300
   or char_length(coalesce(btrim(_reference),'')) not between 4 and 120 then
   raise exception 'Verify current consent, adult identity and legal authority, and record the method and evidence reference.' using errcode='22023'; end if;
  update private.guardian_requests set status='approved',reviewed_by=actor,verification_method=btrim(_method),verification_reference=btrim(_reference),
   expires_at=least(now()+make_interval(days=>p.validity_days),(birthday+interval '18 years')::timestamptz),updated_at=now(),version=version+1 where id=_id;
  insert into private.learning_clearances(student_id,basis,recorded_by,reference,guardian_request_id,needs_profile_age)
   values(r.student_id,'documented_authorisation',actor,btrim(_reference),_id,false)
   on conflict(student_id) do update set basis=excluded.basis,recorded_by=actor,reference=excluded.reference,guardian_request_id=_id,
    needs_profile_age=false,recorded_at=now(),revoked_at=null;
  insert into private.guardian_audit(request_id,actor,action) values(_id,actor,'approved');
  insert into public.notifications(user_id,kind,title,body,data) values(r.student_id,'system','Learning permission approved',
   'Your guardian permission has been checked. Open My learning to continue.',jsonb_build_object('href','/student/dashboard?tab=progress'));
  perform private.bump_workspace(r.student_id);
 else raise exception 'This decision is not available for this request.' using errcode='PT409'; end if;
 select * into r from private.guardian_requests where id=_id;
 return private.guardian_summary(r);
end;
$$;

create function public.admin_guardian_policy() returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 if not private.is_platform_admin() then raise exception 'Verified staff access required.' using errcode='42501'; end if;
 return (select to_jsonb(p) from private.guardian_policy p where singleton);
end;
$$;
create function public.save_guardian_policy(_enabled boolean,_procedure text,_retention text,_validity_days integer,_retention_days integer,_version integer) returns jsonb
language plpgsql security definer set search_path='' as $$
begin
 if not private.is_platform_admin() or not exists(select 1 from public.profiles where id=auth.uid() and role='superUser') then
  raise exception 'A verified superuser must accept this procedure.' using errcode='42501'; end if;
 if _enabled is null or char_length(coalesce(btrim(_procedure),'')) not between 80 and 2000
  or char_length(coalesce(btrim(_retention),'')) not between 40 and 2000
  or _validity_days not between 1 and 730 or _retention_days not between 30 and 3650 or _validity_days is null or _retention_days is null then
  raise exception 'Document the identity/authority checks and retention handling, and choose valid durations.' using errcode='22023'; end if;
 update private.guardian_policy set enabled=_enabled,procedure=btrim(_procedure),retention=btrim(_retention),validity_days=_validity_days,
  retention_days=_retention_days,version=version+1,accepted_at=now(),accepted_by=auth.uid() where singleton and version=_version;
 if not found then raise exception 'The policy changed. Reload before saving.' using errcode='PT409'; end if;
 return public.admin_guardian_policy();
end;
$$;

-- The old reference-only shortcut cannot approve new minor authorisations.
alter function public.manage_learning_clearance(uuid,text,text) rename to manage_learning_clearance_before_guardian;
revoke all on function public.manage_learning_clearance_before_guardian(uuid,text,text) from public,anon,authenticated;
create function public.manage_learning_clearance(_student uuid,_action text,_reference text default null) returns jsonb
language plpgsql security definer set search_path='' as $$
declare result jsonb; guardian uuid;
begin
 if _action='approve' and not exists(select 1 from private.learner_age_profiles where student_id=_student and private.learning_adult(birth_date)) then
  raise exception 'Review a verified guardian request; a reference alone cannot authorise a minor.' using errcode='42501'; end if;
  result:=public.manage_learning_clearance_before_guardian(_student,_action,_reference);
  if _action='revoke' then
   select guardian_request_id into guardian from private.learning_clearances where student_id=_student;
   if guardian is not null then perform private.withdraw_guardian(guardian,'revoked',auth.uid()); end if;
  end if;
  return result;
end;
$$;

-- On adulthood an explicit learner decision replaces the scoped guardian clearance.
alter function private.activate_learning_from_profile(uuid) rename to activate_learning_before_guardian;
create function private.activate_learning_from_profile(_student uuid) returns void
language plpgsql set search_path='' as $$
declare recipient record;
begin
 if exists(select 1 from private.learning_clearances where student_id=_student and guardian_request_id is not null)
  and exists(select 1 from private.learner_age_profiles where student_id=_student and private.learning_adult(birth_date)) then
  update private.learning_clearances set basis='adult_declaration',guardian_request_id=null,recorded_by=_student,recorded_at=now(),revoked_at=null,needs_profile_age=false where student_id=_student;
  -- Adulthood is a new learner decision, not a renewal of the guardian's tutor-sharing authority.
  for recipient in update private.learning_access a set status='revoked',updated_at=now() from private.learning_plans p
   where p.id=a.plan_id and p.student_id=_student and a.status in ('pending','active') returning a.tutor_id
  loop perform private.bump_workspace(recipient.tutor_id); end loop;
 else perform private.activate_learning_before_guardian(_student); end if;
end;
$$;

-- Ensure guardian scope is checked on every tutor read and write, not just the UI.
alter function private.learning_current_tutor(uuid) rename to learning_current_tutor_before_guardian;
create function private.learning_current_tutor(_plan uuid) returns uuid language sql stable set search_path='' as $$
 select private.learning_current_tutor_before_guardian(_plan) from private.learning_plans where id=_plan and private.guardian_sharing_allowed(student_id);
$$;
alter function public.apply_learning_action(text,uuid,integer,uuid,jsonb) rename to apply_learning_action_before_guardian;
revoke all on function public.apply_learning_action_before_guardian(text,uuid,integer,uuid,jsonb) from public,anon,authenticated;
create function public.apply_learning_action(_action text,_plan uuid,_version integer,_request uuid,_data jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare student uuid;
begin
 if _action='startPlan' then student:=(select student_id from public.bookings where id=(_data->>'bookingId')::uuid);
 else student:=(select student_id from private.learning_plans where id=_plan); end if;
 if _action not in ('enable','revokeAccess','declineAccess') and student is not null then
  perform 1 from public.profiles where id=student for update;
  if private.learning_age_state(student)<>'enabled' or not private.guardian_sharing_allowed(student) then
   raise exception 'Current learner and guardian permission is required for shared learning records.' using errcode='42501'; end if;
 end if;
 return public.apply_learning_action_before_guardian(_action,_plan,_version,_request,_data);
end;
$$;

-- Existing list/history implementations use the clearance join; require current permission there too.
do $migration$
declare f record; source text;
begin
 for f in select p.oid from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname='private' and p.proname in ('my_learning_progress','my_learning_history') loop
  source:=pg_get_functiondef(f.oid);
  source:=replace(source,'c.revoked_at is null','c.revoked_at is null and private.learning_age_state(c.student_id)=''enabled'' and (c.student_id=(select auth.uid()) or private.guardian_sharing_allowed(c.student_id))');
  execute source;
 end loop;
end;
$migration$;

-- Include exact permission expiry/adulthood in the browser's server-time entitlement lease.
alter function private.feature_snapshot_base(uuid) rename to feature_snapshot_before_guardian;
create function private.feature_snapshot_base(_owner uuid) returns jsonb language plpgsql set search_path='' as $$
declare result jsonb; boundary timestamptz;
begin
 result:=private.feature_snapshot_before_guardian(_owner);
 select least(r.expires_at,(r.birth_date+interval '18 years')::timestamptz) into boundary
 from private.learning_clearances c join private.guardian_requests r on r.id=c.guardian_request_id
 where c.student_id=_owner and c.revoked_at is null and r.status='approved' and r.expires_at>now()
  and not private.learning_adult(r.birth_date);
 if boundary is not null then result:=jsonb_set(result,'{nextChangeAt}',to_jsonb(least(boundary,(result->>'nextChangeAt')::timestamptz))); end if;
 return result;
end;
$$;

create function private.process_guardian_lifecycle() returns void language plpgsql security definer set search_path='' as $$
declare item record; r private.guardian_requests;
begin
 for item in select id,student_id from private.guardian_requests where
  (status='approved' and expires_at<=now()) or (status in ('invited','submitted') and created_at<=now()-interval '30 days')
  order by student_id,id limit 100 loop
  perform 1 from public.profiles where id=item.student_id for update skip locked;
  if not found then continue; end if;
  select * into r from private.guardian_requests where id=item.id for update;
  if (r.status='approved' and r.expires_at<=now()) or (r.status in ('invited','submitted') and r.created_at<=now()-interval '30 days') then
   perform private.withdraw_guardian(r.id,'expired',null);
  end if;
 end loop;
 -- Retain the minimal decision audit and learner link; remove closed-request contact/identity evidence.
 for item in select id from private.guardian_requests where retain_until<=now() and email<>'' and status in ('declined','revoked','cancelled','expired') limit 100 loop
  update private.guardian_requests set email='',birth_date=null,guardian_name=null,guardian_birth_date=null,relationship=null,
   authority=null,verification_method=null,verification_reference=null,decision_reason=null where id=item.id and retain_until<=now();
  delete from private.guardian_links where request_id=item.id;
  insert into private.guardian_audit(request_id,action) values(item.id,'contact_evidence_removed');
 end loop;
end;
$$;
do $$begin
 if to_regnamespace('cron') is not null then
  perform cron.schedule('guardian-authorisation-maintenance','*/15 * * * *','select private.process_guardian_lifecycle()');
 end if;
end;$$;
revoke all on function private.process_guardian_lifecycle(),private.feature_snapshot_base(uuid),private.feature_snapshot_before_guardian(uuid) from public,anon,authenticated,service_role;

-- All new definer RPCs have explicit role grants. Private helpers are never public endpoints.
revoke all on function private.guardian_summary(private.guardian_requests),private.withdraw_guardian(uuid,text,uuid),
 private.guardian_sharing_allowed(uuid),private.learning_age_state(uuid),private.learning_age_state_before_guardian(uuid),
 private.activate_learning_from_profile(uuid),private.activate_learning_before_guardian(uuid),
 private.learning_current_tutor(uuid),private.learning_current_tutor_before_guardian(uuid) from public,anon,authenticated,service_role;
revoke all on function public.my_guardian_authorisation(),public.request_my_guardian(text,uuid),public.cancel_my_guardian(uuid),
 public.issue_guardian_link(uuid,text,text),public.record_guardian_delivery(uuid,text,boolean),public.guardian_link_action(text,text,jsonb),
 public.admin_guardian_requests(text,integer),public.review_guardian_request(uuid,text,integer,text,text,boolean,boolean),
 public.admin_guardian_policy(),public.save_guardian_policy(boolean,text,text,integer,integer,integer),
 public.manage_learning_clearance(uuid,text,text),public.apply_learning_action(text,uuid,integer,uuid,jsonb) from public,anon,authenticated,service_role;
grant execute on function public.my_guardian_authorisation(),public.request_my_guardian(text,uuid),public.cancel_my_guardian(uuid),
 public.admin_guardian_requests(text,integer),public.review_guardian_request(uuid,text,integer,text,text,boolean,boolean),
 public.admin_guardian_policy(),public.save_guardian_policy(boolean,text,text,integer,integer,integer),
 public.manage_learning_clearance(uuid,text,text),public.apply_learning_action(text,uuid,integer,uuid,jsonb) to authenticated;
grant execute on function public.issue_guardian_link(uuid,text,text),public.record_guardian_delivery(uuid,text,boolean),public.guardian_link_action(text,text,jsonb) to service_role;
notify pgrst,'reload schema';
