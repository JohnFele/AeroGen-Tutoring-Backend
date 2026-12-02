-- JOH-11: an explicit software-only grant, never a billing membership.
create table private.membership_release_controls (
 singleton boolean primary key default true check(singleton),trial_enabled boolean not null default true
);
insert into private.membership_release_controls(singleton) values(true);
create table private.feature_trial_claims (
 claim_key text primary key,owner uuid references public.profiles(id) on delete set null,
 consumed_at timestamptz not null default now()
);
create index feature_trial_claims_owner on private.feature_trial_claims(owner);
create table private.feature_trial_reminders (
 owner uuid not null references public.profiles(id) on delete cascade,
 stage text not null check(stage in ('seven_days','one_day','expired')),
 delivered_at timestamptz not null default now(),primary key(owner,stage)
);
alter table private.membership_release_controls enable row level security;
alter table private.feature_trial_claims enable row level security;
alter table private.feature_trial_reminders enable row level security;
revoke all on private.membership_release_controls,private.feature_trial_claims,private.feature_trial_reminders from public,anon,authenticated,service_role;
create index feature_trials_expiry on private.membership_feature_trials(expires_at,owner) where revoked_at is null;

create function private.feature_trial_status(_owner uuid,_snapshot jsonb default null) returns jsonb language plpgsql set search_path='' as $$
declare snapshot jsonb:=coalesce(_snapshot,private.feature_snapshot_base(_owner)); trial private.membership_feature_trials; reason text; status text;
begin
 select * into trial from private.membership_feature_trials where owner=_owner;
 if trial.owner is not null then
  status:=case when trial.revoked_at is not null then 'ended'
   when exists(select 1 from private.billing_events e where e.owner=_owner and e.kind in ('subscription','renewal') and e.status='succeeded'
    and e.amount_cents>0 and e.created_at>=trial.starts_at) then 'converted'
   when trial.expires_at<=clock_timestamp() then 'expired'
   when snapshot#>>'{features,source}'='trial' then 'active' else 'paused' end;
  return jsonb_build_object('status',status,'canStart',false,'reason','TRIAL_ALREADY_USED','startsAt',trial.starts_at,'expiresAt',trial.expires_at);
 end if;
 if not coalesce((select trial_enabled from private.membership_release_controls where singleton),false) then reason:='TRIAL_UNAVAILABLE';
 elsif snapshot->>'audience' not in ('student','tutor') then reason:='FEATURE_ROLE_REQUIRED';
 elsif (snapshot#>>'{readiness,verifiedEmail}')::boolean is not true or not exists(select 1 from auth.users where id=_owner and email_confirmed_at is not null) then reason:='EMAIL_VERIFICATION_REQUIRED';
 elsif (snapshot#>>'{readiness,profileComplete}')::boolean is not true then reason:='PROFILE_REQUIRED';
 elsif snapshot->>'audience'='tutor' and ((snapshot#>>'{readiness,tutorApproved}')::boolean is not true
   or not exists(select 1 from private.tutor_identity_claims where owner=_owner)) then reason:='TUTOR_APPROVAL_REQUIRED';
 elsif snapshot->>'audience'='student' and snapshot#>>'{readiness,learningState}' is distinct from 'enabled' then reason:='LEARNING_READINESS_REQUIRED';
 elsif snapshot#>>'{financial,tier}'<>'free' then reason:='TRIAL_PAID_MEMBERSHIP'; end if;
 return jsonb_build_object('status','not_started','canStart',reason is null,'reason',reason,'startsAt',null,'expiresAt',null);
end;
$$;
create function private.reserve_feature_trial_claims(_owner uuid) returns void language plpgsql set search_path='' as $$
declare claim text; claimed_by uuid;
begin
 -- Reuse confirmed contact data and existing tutor identity hashes. No new ID
 -- collection or per-person guarantee is introduced for student trials.
 for claim in select key from (
  select 'email:'||encode(sha256(convert_to(lower(btrim(email)),'UTF8')),'hex') as key from auth.users
   where id=_owner and email_confirmed_at is not null and nullif(btrim(email),'') is not null
  union select 'phone:'||encode(sha256(convert_to(regexp_replace(phone,'[^0-9]','','g'),'UTF8')),'hex') from auth.users
   where id=_owner and phone_confirmed_at is not null and nullif(phone,'') is not null
  union select 'tutor:'||identity_key from private.tutor_identity_claims where owner=_owner
 ) claims order by key loop
  insert into private.feature_trial_claims(claim_key,owner) values(claim,_owner) on conflict do nothing;
  select owner into claimed_by from private.feature_trial_claims where claim_key=claim;
  if claimed_by is distinct from _owner then raise exception using errcode='42501',message='A trial has already been used for this verified identity or contact.',
   detail=jsonb_build_object('kind','entitlement','code','TRIAL_ALREADY_USED')::text; end if;
 end loop;
end;
$$;
create function private.start_feature_trial(_request uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid(); snapshot jsonb; state jsonb; plan_id text; started timestamptz;
begin
 if actor is null then raise exception 'Sign in to start your trial.' using errcode='42501'; end if;
 if _request is null then raise exception 'A valid trial request is required.' using errcode='22023'; end if;
 perform private.assert_platform_available();
 -- Billing writers already take this lock; keep a single lock order when a
 -- verified paid activation and a trial start arrive on different devices.
 perform private.billing_lock(actor);perform private.learning_quota_lock(actor);
 -- Hold the readiness decision through activation. A concurrent tutor rejection
 -- or guardian revocation either happens before this check or after commit.
 perform 1 from public.profiles where id=actor for share;
 perform 1 from public.tutor_profiles where user_id=actor for share;
 perform 1 from private.learning_clearances where student_id=actor for share;
 perform 1 from private.learner_age_profiles where student_id=actor for share;
 snapshot:=private.feature_snapshot_base(actor);state:=private.feature_trial_status(actor,snapshot);
 if state->>'status'<>'not_started' then return private.my_feature_entitlements(); end if;
 if (state->>'canStart')::boolean is not true then
  raise exception using errcode='42501',message=case state->>'reason'
   when 'EMAIL_VERIFICATION_REQUIRED' then 'Verify your email before starting the trial.'
   when 'PROFILE_REQUIRED' then 'Complete your profile before starting the trial.'
   when 'TUTOR_APPROVAL_REQUIRED' then 'Tutor approval and identity clearance are required before the trial can start.'
   when 'LEARNING_READINESS_REQUIRED' then 'Enable learning records and complete the required authorisation before starting the trial.'
   when 'TRIAL_PAID_MEMBERSHIP' then 'Your paid membership already provides package features.' else 'A trial is not available for this account.' end,
   detail=(state||jsonb_build_object('kind','entitlement','code',state->>'reason'))::text;
 end if;
 perform private.reserve_feature_trial_claims(actor);
 select p.id into plan_id from private.billing_plans p where p.audience=snapshot->>'audience' and p.tier='premium'
  and p.catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton);
 if plan_id is null then raise exception 'Trial access is temporarily unavailable.' using errcode='PT503'; end if;
 started:=clock_timestamp();
 insert into private.membership_feature_trials(owner,plan_id,starts_at,expires_at) values(actor,plan_id,started,started+interval '720 hours');
 -- No membership, payment, lesson, payout or self-action notification is written.
 return private.my_feature_entitlements();
end;
$$;
revoke all on function private.feature_trial_status(uuid,jsonb),private.reserve_feature_trial_claims(uuid),private.start_feature_trial(uuid) from public,anon,authenticated,service_role;
grant execute on function private.start_feature_trial(uuid) to authenticated;
create function public.start_my_feature_trial(_request uuid) returns jsonb language sql security invoker set search_path='' as $$select private.start_feature_trial(_request)$$;
revoke all on function public.start_my_feature_trial(uuid) from public,anon,authenticated,service_role;
grant execute on function public.start_my_feature_trial(uuid) to authenticated;

create or replace function private.feature_snapshot(_owner uuid) returns jsonb language plpgsql set search_path='' as $$
declare snapshot jsonb;
begin
 perform private.reconcile_learning_capacity(_owner);
 snapshot:=private.feature_snapshot_base(_owner);
 snapshot:=snapshot||jsonb_build_object('quotaEnforcementReady',true,'usage',private.learning_quota_usage(_owner),
  'trial',private.feature_trial_status(_owner,snapshot));
 return snapshot||jsonb_build_object('version','3:'||md5((snapshot-'serverTime'-'version')::text));
end;
$$;

create function private.process_membership_lifecycle(_batch integer default 100) returns jsonb language plpgsql security definer set search_path='' as $$
declare trial record; stage text; delivered integer:=0; processed integer:=0;
begin
 if _batch is null or _batch not between 1 and 500 then raise exception 'Choose a batch size from 1 to 500.' using errcode='22023'; end if;
 for trial in select t.* from private.membership_feature_trials t join public.profiles p on p.id=t.owner
  where t.revoked_at is null and p.role in ('student','tutor') and t.expires_at<=clock_timestamp()+interval '168 hours'
  and not exists(select 1 from private.billing_events e where e.owner=t.owner and e.kind in ('subscription','renewal')
   and e.status='succeeded' and e.amount_cents>0 and e.created_at>=t.starts_at)
  and not exists(select 1 from private.feature_trial_reminders r where r.owner=t.owner and r.stage=case
   when t.expires_at<=clock_timestamp() then 'expired' when t.expires_at<=clock_timestamp()+interval '24 hours' then 'one_day' else 'seven_days' end)
  order by t.expires_at,t.owner limit _batch for update of t skip locked loop
  stage:=case when trial.expires_at<=clock_timestamp() then 'expired'
   when trial.expires_at<=clock_timestamp()+interval '24 hours' then 'one_day' else 'seven_days' end;
  insert into private.feature_trial_reminders(owner,stage) values(trial.owner,stage) on conflict do nothing;
  if found then
   insert into public.notifications(user_id,kind,title,body,data) values(trial.owner,'system',
    case stage when 'expired' then 'Your Premium trial has ended' when 'one_day' then 'One day left in your Premium trial' else 'Seven days left in your Premium trial' end,
    case stage when 'expired' then 'You are back on Free. Learning history and accepted lessons are preserved. No trial charge was made.'
     else 'Your software trial ends on '||to_char(trial.expires_at at time zone 'Africa/Johannesburg','DD Mon YYYY HH24:MI')||' SAST. There is no automatic charge. Review your package and choose which learning records to keep active.' end,
    jsonb_build_object('tab','pricing','trialStage',stage,'trialEndsAt',trial.expires_at));
   delivered:=delivered+1;
  end if;
  perform private.reconcile_learning_capacity(trial.owner);processed:=processed+1;
 end loop;
 -- Paid expiry/downgrade also needs cleanup when the learner does not return.
 for trial in select s.owner from private.learning_capacity_state s join public.profiles p on p.id=s.owner
  where p.role='student' and s.signature is distinct from md5((private.feature_snapshot_base(s.owner)->'limits')::text)
  order by s.reconciled_at,s.owner limit _batch loop
  perform private.reconcile_learning_capacity(trial.owner);processed:=processed+1;
 end loop;
 return jsonb_build_object('processed',processed,'notifications',delivered);
end;
$$;
revoke all on function private.process_membership_lifecycle(integer) from public,anon,authenticated,service_role;
create function public.process_membership_lifecycle(_batch integer default 100) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.jwt()->>'role' is distinct from 'service_role' then raise exception 'Worker access required.' using errcode='42501'; end if;
 return private.process_membership_lifecycle(_batch);
end;
$$;
revoke all on function public.process_membership_lifecycle(integer) from public,anon,authenticated,service_role;
grant execute on function public.process_membership_lifecycle(integer) to service_role;
do $$begin
 if exists(select 1 from pg_extension where extname='pg_cron') then
  perform cron.schedule('aerogen-membership-lifecycle','*/15 * * * *','select private.process_membership_lifecycle(100)');
 end if;
end$$;
notify pgrst,'reload schema';
-- Keep the original financial resolver intact, with role-aware trial software
-- and a release switch. A role change never restarts or extends the clock.
CREATE OR REPLACE FUNCTION private.feature_snapshot_base(_owner uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare
 account public.profiles%rowtype; member private.memberships%rowtype;
 contract private.billing_plans%rowtype; financial private.billing_plans%rowtype; effective private.billing_plans%rowtype;
 trial private.membership_feature_trials%rowtype; trial_plan private.billing_plans%rowtype;
 checked timestamptz:=clock_timestamp(); boundary timestamptz; feature_end timestamptz;
 age_state text; approved boolean:=false; source text:='free'; limits jsonb; usage jsonb;
 catalogue_version integer; financial_version integer; readiness jsonb; result jsonb;
begin
 select * into account from public.profiles where id=_owner;
 if not found then raise exception 'Account not found.' using errcode='42501'; end if;
 if account.role in ('student','tutor') then
  select * into financial from private.billing_plans where id=private.current_free_plan(account.role);
  select * into member from private.memberships where owner=_owner;
  select * into contract from private.billing_plans where id=member.plan_id and audience=account.role;
  if contract.price_cents>0 and member.period_start<=checked and member.period_end>checked then
   financial:=contract; source:='subscription'; boundary:=member.period_end;
  elsif contract.price_cents=0 then
   -- Free follows the currently approved catalogue; legacy paid contracts stay immutable.
   source:='free';
  end if;
 end if;
 approved:=account.role='tutor' and private.learning_tutor_approved(_owner) and not account.identity_correction_required;
 if account.role='student' then age_state:=private.learning_age_state(_owner); end if;
 readiness:=jsonb_build_object('verifiedEmail',account.is_verified,'profileComplete',not account.profile_setup_pending,
  'tutorApproved',approved,'learningState',age_state);
 effective:=financial; feature_end:=boundary;
 select * into trial from private.membership_feature_trials where owner=_owner;
 select * into trial_plan from private.billing_plans where catalogue_id=(select catalogue_id from private.billing_plans where id=trial.plan_id) and audience=account.role and tier='premium';
 if coalesce((select trial_enabled from private.membership_release_controls where singleton),false) and financial.tier='free' and trial_plan.id is not null and trial.revoked_at is null
  and trial.starts_at<=checked and trial.expires_at>checked and account.is_verified and not account.profile_setup_pending
  and ((account.role='tutor' and approved) or (account.role='student' and age_state='enabled'))
  and not exists(select 1 from private.billing_events e where e.owner=_owner and e.kind in ('subscription','renewal')
    and e.status='succeeded' and e.amount_cents>0 and e.created_at>=trial.starts_at) then
  effective:=trial_plan; source:='trial'; feature_end:=trial.expires_at;
  boundary:=least(boundary,trial.expires_at);
 end if;
 if trial.revoked_at is null and trial.starts_at>checked then boundary:=least(boundary,trial.starts_at); end if;
 select version into catalogue_version from private.membership_catalogues where id=effective.catalogue_id;
 select version into financial_version from private.membership_catalogues where id=financial.catalogue_id;
 limits:=case when account.role='student' then jsonb_build_object(
  'activePlans',coalesce((effective.limits->>'activePlans')::integer,case effective.tier when 'premium' then 15 when 'pro' then 5 else 1 end),
  'activeGoals',coalesce((effective.limits->>'activeGoals')::integer,case effective.tier when 'premium' then 60 when 'pro' then 20 else 3 end))
  when account.role='tutor' then jsonb_build_object('templates',coalesce((effective.limits->>'templates')::integer,case effective.tier when 'premium' then 50 when 'pro' then 10 else 0 end)) else '{}'::jsonb end;
 -- Stored counts only. JOH-10 adds atomic active/paused/pending lifecycle and quotas.
 usage:=jsonb_build_object('storedPlans',(select count(*) from private.learning_plans where student_id=_owner),
  'storedGoals',(select count(*) from private.learning_goals g join private.learning_plans p on p.id=g.plan_id where p.student_id=_owner));
 result:=jsonb_build_object('ownerId',_owner,'audience',account.role,'policyVersion',1,'serverTime',checked,
  'nextChangeAt',boundary,'quotaEnforcementReady',false,'limits',limits,'usage',usage,'readiness',readiness,
  'financial',jsonb_build_object('tier',coalesce(financial.tier,'none'),'contractTier',contract.tier,
    'planId',financial.id,'contractPlanId',contract.id,'catalogueVersion',financial_version,
    'paidThrough',member.period_end,'commissionBps',coalesce(financial.fee_bps,0)),
  'features',jsonb_build_object('tier',coalesce(effective.tier,'free'),'source',source,'planId',effective.id,
    'catalogueVersion',catalogue_version,'validUntil',feature_end));
 return result || jsonb_build_object('version','1:'||md5((result-'serverTime')::text));
end;
$function$
;
