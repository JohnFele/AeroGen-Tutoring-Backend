-- Subscription software lifecycle. The provider remains server-owned sandbox;
-- live charge creation stays disabled by the environment guards.
create table private.subscription_renewals (
 id uuid primary key default gen_random_uuid(),owner uuid not null references public.profiles(id) on delete restrict,
 previous_plan_id text not null references private.billing_plans(id),target_plan_id text not null references private.billing_plans(id),
 period_start timestamptz not null,due_at timestamptz not null,grace_ends_at timestamptz not null,
 state text not null default 'pending' check(state in ('pending','failed','succeeded','cancelled','expired')),
 attempts integer not null default 0 check(attempts>=0),next_attempt_at timestamptz,
 environment text not null check(environment in ('sandbox','live')),created_at timestamptz not null default clock_timestamp(),
 unique(owner,due_at),check(due_at>period_start),check(grace_ends_at=due_at+interval '168 hours')
);
create index subscription_renewals_due on private.subscription_renewals(next_attempt_at,owner) where state in ('pending','failed');
alter table private.memberships add column version bigint not null default 1 check(version>0),
 add column past_due_cycle_id uuid references private.subscription_renewals(id) on delete restrict;
create index memberships_past_due_cycle on private.memberships(past_due_cycle_id) where past_due_cycle_id is not null;
create table private.subscription_charge_receipts (
 id uuid primary key default gen_random_uuid(),owner uuid not null references public.profiles(id) on delete restrict,
 subject_id uuid not null,subject_kind text not null check(subject_kind in ('renewal','quote')),attempt integer not null check(attempt>0),
 amount_cents integer not null check(amount_cents>=0),currency text not null default 'ZAR' check(currency='ZAR'),
 outcome text not null check(outcome in ('succeeded','failed')),provider_reference text not null unique,
 environment text not null default 'sandbox' check(environment='sandbox'),created_at timestamptz not null default clock_timestamp(),
 unique(subject_kind,subject_id,attempt)
);
create index subscription_receipts_owner on private.subscription_charge_receipts(owner,created_at desc);
create table private.subscription_notice_log (
 cycle_id uuid not null references private.subscription_renewals(id) on delete restrict,
 stage text not null check(stage in ('past_due','renewed','expired')),created_at timestamptz not null default clock_timestamp(),primary key(cycle_id,stage)
);
alter table private.subscription_renewals enable row level security;
alter table private.subscription_charge_receipts enable row level security;
alter table private.subscription_notice_log enable row level security;
revoke all on private.subscription_renewals,private.subscription_charge_receipts,private.subscription_notice_log from public,anon,authenticated,service_role;

create function private.process_subscription_renewals(_batch integer default 100) returns jsonb language plpgsql security definer set search_path='' as $$
declare item record; cycle private.subscription_renewals; processed integer:=0; failed integer:=0; checked timestamptz:=clock_timestamp();
begin
 perform private.assert_platform_available();
 if _batch is null or _batch not between 1 and 500 then raise exception 'Choose a valid batch size.' using errcode='22023';end if;
 for item in select m.owner from private.memberships m join private.billing_plans p on p.id=m.plan_id
  join public.profiles account on account.id=m.owner and account.role in ('student','tutor')
  left join private.subscription_renewals c on c.id=m.past_due_cycle_id
  where (m.period_end<=checked and p.price_cents>0 and m.past_due_cycle_id is null)
   or (c.state in ('pending','failed') and (c.grace_ends_at<=checked or coalesce(c.next_attempt_at,c.due_at)<=checked))
  order by m.owner limit _batch loop
  if not pg_try_advisory_xact_lock(hashtextextended(item.owner::text,839)) then continue;end if;
  begin
   perform private.sync_membership(item.owner);
   select c.* into cycle from private.subscription_renewals c join private.memberships m on m.past_due_cycle_id=c.id where m.owner=item.owner;
   if cycle.state in ('pending','failed') and (cycle.grace_ends_at<=checked or coalesce(cycle.next_attempt_at,cycle.due_at)<=checked) then
    perform private.attempt_subscription_renewal(cycle.id);
   end if;
   processed:=processed+1;
  exception when others then
   raise warning 'Subscription renewal for % needs reconciliation (SQLSTATE %)',item.owner,sqlstate;failed:=failed+1;
  end;
 end loop;
 return jsonb_build_object('processed',processed,'errors',failed);
end;
$$;
CREATE OR REPLACE FUNCTION private.process_billing_queue()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare lesson public.bookings%rowtype;
begin
  if not private.platform_runtime_allowed() then return; end if;
  perform private.process_subscription_renewals(100);
  -- Expire accepted bookings that reached their start time without secured payment.
  for lesson in select b.* from public.bookings b
    where b.status='confirmed' and b.payment_required and b.starts_at<=now()
      and not private.lesson_payment_secured(b.id)
    order by b.starts_at,b.id limit 250 for update of b skip locked loop
    if not private.lesson_payment_secured(lesson.id) then
      update public.bookings set status='cancelled' where id=lesson.id;
    end if;
  end loop;
  for lesson in select b.* from public.bookings b join private.lesson_funds f on f.booking_id=b.id
    where b.status='confirmed' and b.ends_at<=now()-interval '72 hours' and f.state='held'
    order by b.ends_at limit 250 for update of b skip locked loop
    perform private.open_lesson_dispute(lesson,'Both participants did not confirm this funded lesson within 72 hours.');
  end loop;
end;
$function$
;
-- A successful zero-value control action can cancel/schedule a subscription even
-- while payments are paused. It cannot mint paid access or lesson credits.
create or replace function private.guard_financial_environment() returns trigger language plpgsql set search_path='' as $$
begin
 if tg_op='UPDATE' and new.financial_environment is distinct from old.financial_environment then
  raise exception 'A financial record cannot be moved between test and live money.' using errcode='42501';end if;
 if tg_op='INSERT' then
  if tg_table_schema='private' and tg_table_name='billing_events' then
   if new.kind='subscription' and new.status='scheduled' and new.amount_cents=0 and coalesce(new.lesson_credits_awarded,0)=0 then
    if new.financial_environment is distinct from (select data_environment from private.deployment_data_binding where singleton) then
     raise exception 'Subscription control environment does not match.' using errcode='42501';end if;
    return new;
   end if;
  end if;
  perform private.assert_sandbox_finance();
  if new.financial_environment<>'sandbox' then raise exception 'A verified live provider has not been configured.' using errcode='42501';end if;
 end if;
 return new;
end;
$$;
CREATE OR REPLACE FUNCTION public.my_account_billing()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare actor uuid := private.billing_account(); item private.memberships%rowtype; account_role text; performance jsonb; renewal jsonb;
begin
  perform private.assert_platform_available();
  item := private.sync_membership(actor);
  renewal := private.subscription_renewal_state(actor);
  select role into account_role from public.profiles where id=actor;
  performance := case when account_role='tutor' then private.tutor_billing_performance(actor) else '{}'::jsonb end;
  return performance || jsonb_build_object(
    'membership',(to_jsonb(item)-'owner'-'renewal_succeeds')||jsonb_build_object('display_plan_id',coalesce(renewal->>'gracePlanId',item.plan_id),'billing_state',renewal->>'status','renewal_plan_id',renewal->>'renewalPlanId'),
    'renewal',renewal,
    'financial_environment',(select data_environment from private.deployment_data_binding where singleton),
    'financial_mode',(select mode from private.financial_runtime where singleton),
    'live_payments_ready',false,
    'payout_summary',case when account_role='tutor' then private.payout_summary(actor) end,
    'payouts',case when account_role='tutor' then private.payout_response(actor)->'payouts' else '[]'::jsonb end,
    'lesson_credit_allowance_cents',case when account_role='student' then private.lesson_credit_allowance_cents() end,
    'lesson_credits',case when account_role='student' then private.lesson_credit_balance(actor) end,
    'credit_purchases',case when account_role='student' then coalesce((
      select jsonb_agg(to_jsonb(purchase) order by created_at desc,id desc) from (
        select e.id,e.created_at,e.amount_cents,e.lesson_credits_awarded as credits,p.name as plan_name
        from private.billing_events e join private.billing_plans p on p.id=e.target
        where e.owner=actor and e.lesson_credits_awarded>0 order by e.created_at desc,e.id desc limit 20
      ) purchase
    ),'[]'::jsonb) end,
    'plans',(select jsonb_agg(to_jsonb(p)||jsonb_build_object('offered',p.catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)) order by price_cents) from private.billing_plans p where p.audience=account_role and (p.catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton) or p.id in (item.plan_id,item.next_plan_id,renewal->>'gracePlanId',renewal->>'renewalPlanId'))),
    'payout_balance_cents',case when account_role='tutor' then private.payout_balance(actor) else 0 end,
    'events',coalesce((select jsonb_agg(to_jsonb(e)-'owner'-'request_id' order by created_at desc,id desc) from
      (select * from private.billing_events where owner=actor order by created_at desc,id desc limit 50) e),'[]'::jsonb),
    'lessons',coalesce((select jsonb_agg(to_jsonb(l) order by starts_at desc) from (
      select b.id,b.starts_at,s.name as subject,b.status,f.state,p.amount,p.platform_fee,f.source,
        case when actor=b.student_id then f.top_up_cents end as top_up_cents,p.paid_at
      from public.bookings b left join public.subjects s on s.id=b.subject_id
      join private.lesson_funds f on f.booking_id=b.id join public.payments p on p.id=f.payment_id
      where actor=b.student_id or (actor=b.tutor_id and (f.top_up_cents=0 or p.paid_at is not null))
      order by b.starts_at desc,b.id limit 50
    ) l),'[]'::jsonb)
  );
end;
$function$
;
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
 catalogue_version integer; financial_version integer; readiness jsonb; result jsonb; renewal jsonb;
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
 renewal:=private.subscription_renewal_state(_owner,checked);
 if renewal->>'graceActive'='true' then
  select * into effective from private.billing_plans where id=renewal->>'gracePlanId' and audience=account.role;
  source:='grace';feature_end:=(renewal->>'graceEndsAt')::timestamptz;boundary:=feature_end;
 end if;
 select * into trial from private.membership_feature_trials where owner=_owner;
 select * into trial_plan from private.billing_plans where catalogue_id=(select catalogue_id from private.billing_plans where id=trial.plan_id) and audience=account.role and tier='premium';
 if coalesce((select trial_enabled from private.membership_release_controls where singleton),false) and financial.tier='free' and source<>'grace' and trial_plan.id is not null and trial.revoked_at is null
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
  'renewal',renewal,'nextChangeAt',boundary,'quotaEnforcementReady',false,'limits',limits,'usage',usage,'readiness',readiness,
  'financial',jsonb_build_object('tier',coalesce(financial.tier,'none'),'contractTier',contract.tier,
    'planId',financial.id,'contractPlanId',contract.id,'catalogueVersion',financial_version,
    'paidThrough',member.period_end,'commissionBps',coalesce(financial.fee_bps,0)),
  'features',jsonb_build_object('tier',coalesce(effective.tier,'free'),'source',source,'planId',effective.id,
    'catalogueVersion',catalogue_version,'validUntil',feature_end));
 return result || jsonb_build_object('version','1:'||md5((result-'serverTime')::text));
end;
$function$
;
create function private.guard_subscription_membership() returns trigger language plpgsql set search_path='' as $$
begin
 if new.version is distinct from old.version then raise exception 'Subscription versions are server-managed.' using errcode='42501';end if;
 if new.past_due_cycle_id is not null and not exists(select 1 from private.subscription_renewals where id=new.past_due_cycle_id and owner=new.owner) then
  raise exception 'Renewal ownership does not match.' using errcode='42501';end if;
 if row(new.plan_id,new.next_plan_id,new.period_start,new.period_end,new.past_due_cycle_id)
  is distinct from row(old.plan_id,old.next_plan_id,old.period_start,old.period_end,old.past_due_cycle_id) then new.version:=old.version+1;end if;
 return new;
end;
$$;
create trigger subscription_membership_version before update on private.memberships for each row execute function private.guard_subscription_membership();
create function private.guard_subscription_renewal() returns trigger language plpgsql set search_path='' as $$
begin
 if row(new.owner,new.previous_plan_id,new.target_plan_id,new.period_start,new.due_at,new.grace_ends_at,new.environment,new.created_at)
  is distinct from row(old.owner,old.previous_plan_id,old.target_plan_id,old.period_start,old.due_at,old.grace_ends_at,old.environment,old.created_at) then
  raise exception 'Renewal contract and deadline are immutable.' using errcode='42501';end if;
 if old.state in ('succeeded','cancelled','expired') and new.state<>old.state then raise exception 'This renewal is final.' using errcode='42501';end if;
 return new;
end;
$$;
create trigger subscription_renewal_immutable before update on private.subscription_renewals for each row execute function private.guard_subscription_renewal();
create function private.guard_subscription_receipt() returns trigger language plpgsql set search_path='' as $$
begin raise exception 'Provider receipts are immutable.' using errcode='42501';end;
$$;
create trigger subscription_receipt_immutable before update or delete on private.subscription_charge_receipts for each row execute function private.guard_subscription_receipt();

create function private.subscription_renewal_state(_owner uuid,_checked timestamptz default clock_timestamp()) returns jsonb language plpgsql set search_path='' as $$
declare member private.memberships; contract private.billing_plans; target private.billing_plans; cycle private.subscription_renewals;
 status text:='free'; grace_plan text; deadline timestamptz; due_at timestamptz; active_grace boolean:=false;
begin
 select * into member from private.memberships where owner=_owner;
 select * into contract from private.billing_plans where id=member.plan_id and audience=(select role from public.profiles where id=_owner);
 select * into cycle from private.subscription_renewals where id=member.past_due_cycle_id and owner=_owner;
 if contract.price_cents>0 and member.period_start<=_checked and member.period_end>_checked then status:='active';
 elsif cycle.state in ('pending','failed') then
  status:=case when _checked<cycle.grace_ends_at then 'past_due' else 'expired' end;
  due_at:=cycle.due_at;deadline:=cycle.grace_ends_at;grace_plan:=cycle.previous_plan_id;
  select * into target from private.billing_plans where id=cycle.target_plan_id;
 elsif contract.price_cents>0 and member.period_end<=_checked then
  select * into target from private.billing_plans where id=coalesce(member.next_plan_id,member.plan_id);
  if target.price_cents>0 then
   due_at:=member.period_end;deadline:=due_at+interval '168 hours';grace_plan:=member.plan_id;
   status:=case when _checked<deadline then 'past_due' else 'expired' end;
  end if;
 end if;
 active_grace:=status='past_due';
 return jsonb_build_object('status',status,'paidThrough',member.period_end,'dueAt',due_at,'graceEndsAt',deadline,
  'graceActive',active_grace,'gracePlanId',case when active_grace then grace_plan end,'renewalPlanId',target.id,
  'outstandingCents',case when active_grace then target.price_cents else 0 end,'cycleId',cycle.id,
  'cancelScheduled',coalesce((select price_cents=0 from private.billing_plans where id=member.next_plan_id),false));
end;
$$;
create function private.mock_subscription_charge(_owner uuid,_subject uuid,_kind text,_attempt integer,_cents integer)
 returns private.subscription_charge_receipts language plpgsql set search_path='' as $$
declare receipt private.subscription_charge_receipts; reference uuid:=gen_random_uuid();
begin
 perform private.assert_sandbox_finance();
 select * into receipt from private.subscription_charge_receipts where subject_kind=_kind and subject_id=_subject and attempt=_attempt;
 if found then
  if receipt.owner<>_owner or receipt.amount_cents<>_cents then raise exception 'Provider idempotency conflict.' using errcode='PT409';end if;
  return receipt;
 end if;
 insert into private.subscription_charge_receipts(id,owner,subject_id,subject_kind,attempt,amount_cents,outcome,provider_reference)
 values(reference,_owner,_subject,_kind,_attempt,_cents,case when private.sandbox_charge_succeeds() then 'succeeded' else 'failed' end,'sandbox-subscription-'||reference::text) returning * into receipt;
 return receipt;
end;
$$;
create function private.subscription_notice(_cycle uuid,_stage text,_send boolean default true) returns void language plpgsql set search_path='' as $$
declare cycle private.subscription_renewals; inserted integer; plan_name text;
begin
 insert into private.subscription_notice_log(cycle_id,stage) values(_cycle,_stage) on conflict do nothing;get diagnostics inserted=row_count;
 if inserted=0 or not _send then return;end if;
 select * into strict cycle from private.subscription_renewals where id=_cycle;
 select name into plan_name from private.billing_plans where id=cycle.target_plan_id;
 insert into public.notifications(user_id,kind,title,body,data) values(cycle.owner,'payment',
  case _stage when 'past_due' then 'Your subscription renewal needs attention' when 'renewed' then 'Your subscription renewed' else 'Your subscription grace period ended' end,
  case _stage when 'past_due' then 'Payment for '||plan_name||' was not confirmed. Your previous software features continue until '||to_char(cycle.grace_ends_at at time zone 'Africa/Johannesburg','DD Mon YYYY HH24:MI')||' SAST. Review your renewal in Pricing. No unpaid lesson credits were added.'
   when 'renewed' then 'Your '||plan_name||' renewal is confirmed. Your original billing schedule is unchanged.'
   else 'The seven-day renewal buffer ended without payment. Your account is on Free; learning history and purchased lesson credits are preserved.' end,
  jsonb_build_object('tab','pricing','event','subscription_renewal','cycleId',cycle.id));
end;
$$;
create function private.attempt_subscription_renewal(_cycle uuid,_notify boolean default true) returns void language plpgsql set search_path='' as $$
declare cycle private.subscription_renewals; member private.memberships; target private.billing_plans; receipt private.subscription_charge_receipts;
 owner_id uuid; checked timestamptz:=clock_timestamp(); event jsonb;
begin
 select owner into owner_id from private.subscription_renewals where id=_cycle;if owner_id is null then return;end if;
 perform private.billing_lock(owner_id);
 select * into strict cycle from private.subscription_renewals where id=_cycle for update;
 if cycle.state in ('succeeded','cancelled','expired') then return;end if;
 select * into strict member from private.memberships where owner=owner_id for update;
 if member.past_due_cycle_id is distinct from cycle.id then update private.subscription_renewals set state='cancelled' where id=cycle.id;return;end if;
 if checked>=cycle.grace_ends_at then
  update private.subscription_renewals set state='expired',next_attempt_at=null where id=cycle.id;
  update private.memberships set plan_id=private.current_free_plan((select role from public.profiles where id=owner_id)),next_plan_id=null,
   period_start=null,period_end=null,past_due_cycle_id=null where owner=owner_id;
  perform private.reconcile_learning_capacity(owner_id);perform private.subscription_notice(cycle.id,'expired',_notify);return;
 end if;
 select * into strict target from private.billing_plans where id=cycle.target_plan_id;
 if (select mode from private.financial_runtime where singleton)='sandbox'
  and (select data_environment from private.deployment_data_binding where singleton)='sandbox' then
  receipt:=private.mock_subscription_charge(owner_id,cycle.id,'renewal',cycle.attempts+1,target.price_cents);
  if receipt.created_at>=cycle.grace_ends_at then raise exception 'The renewal grace deadline passed. Review your current plan.' using errcode='PT409';end if;
  event:=private.record_mock_billing(owner_id,receipt.id,'renewal',target.id,target.price_cents,receipt.outcome);
  update private.billing_events set subscription_details=jsonb_build_object('action','renewal','plan_id',target.id,'plan_name',target.name,
   'previous_plan_name',(select name from private.billing_plans where id=cycle.previous_plan_id),'effective_at',cycle.due_at,
   'renewal_at',cycle.due_at+interval '720 hours','renewal_cents',target.price_cents,'cycle_id',cycle.id,'provider_reference',receipt.provider_reference)
   where id=(event->>'id')::uuid;
 end if;
 if receipt.outcome='succeeded' then
  update private.subscription_renewals set state='succeeded',attempts=attempts+1,next_attempt_at=null where id=cycle.id;
  update private.memberships set plan_id=target.id,next_plan_id=null,period_start=cycle.due_at,period_end=cycle.due_at+interval '720 hours',credits_used=0,past_due_cycle_id=null where owner=owner_id;
  perform private.reconcile_learning_capacity(owner_id);perform private.subscription_notice(cycle.id,'renewed',_notify);
 else
  update private.subscription_renewals set state='failed',attempts=attempts+case when receipt.id is null then 0 else 1 end,
   next_attempt_at=least(checked+interval '24 hours',grace_ends_at) where id=cycle.id;
  update private.memberships set plan_id=private.current_free_plan((select role from public.profiles where id=owner_id)),next_plan_id=null where owner=owner_id;
  perform private.subscription_notice(cycle.id,'past_due',_notify);
 end if;
end;
$$;
create or replace function private.sync_membership(_owner uuid) returns private.memberships language plpgsql set search_path='' as $$
declare item private.memberships; plan private.billing_plans; account_role text; cycle private.subscription_renewals; checked timestamptz:=clock_timestamp();
begin
 perform private.billing_lock(_owner);select role into account_role from public.profiles where id=_owner;
 if account_role not in ('student','tutor') or account_role is null then return null;end if;
 insert into private.memberships(owner,plan_id) values(_owner,private.current_free_plan(account_role)) on conflict do nothing;
 select * into strict item from private.memberships where owner=_owner for update;
 if not exists(select 1 from private.billing_plans where id=item.plan_id and audience=account_role) then
  if item.past_due_cycle_id is not null then update private.subscription_renewals set state='cancelled',next_attempt_at=null where id=item.past_due_cycle_id and state in ('pending','failed');end if;
  update private.memberships set plan_id=private.current_free_plan(account_role),next_plan_id=null,period_start=null,period_end=null,past_due_cycle_id=null where owner=_owner returning * into item;
 end if;
 if item.past_due_cycle_id is not null then
  select * into cycle from private.subscription_renewals where id=item.past_due_cycle_id;
  if cycle.grace_ends_at<=checked then perform private.attempt_subscription_renewal(cycle.id);end if;
 elsif item.period_end<=checked then
  select * into strict plan from private.billing_plans where id=coalesce(item.next_plan_id,item.plan_id);
  if plan.price_cents=0 then
   update private.memberships set plan_id=private.current_free_plan(account_role),next_plan_id=null,period_start=null,period_end=null,past_due_cycle_id=null where owner=_owner;
   perform private.reconcile_learning_capacity(_owner);
  else
   insert into private.subscription_renewals(owner,previous_plan_id,target_plan_id,period_start,due_at,grace_ends_at,environment)
    values(_owner,item.plan_id,plan.id,item.period_start,item.period_end,item.period_end+interval '168 hours',(select data_environment from private.deployment_data_binding where singleton))
    on conflict(owner,due_at) do nothing;
   select * into strict cycle from private.subscription_renewals where owner=_owner and due_at=item.period_end;
   update private.memberships set past_due_cycle_id=cycle.id where owner=_owner;
   perform private.attempt_subscription_renewal(cycle.id);
  end if;
 elsif item.period_end is null then
  update private.memberships set plan_id=private.current_free_plan(account_role) where owner=_owner and plan_id<>private.current_free_plan(account_role);
 end if;
 select * into strict item from private.memberships where owner=_owner;return item;
end;
$$;

create table private.subscription_quotes (
 id uuid primary key default gen_random_uuid(),owner uuid not null references public.profiles(id) on delete restrict,
 action text not null check(action in ('purchase','upgrade','change','cancel','keep','recover')),
 target_plan_id text not null references private.billing_plans(id),source_plan_id text not null references private.billing_plans(id),
 expected_version bigint not null,amount_due_cents integer not null check(amount_due_cents>=0),renewal_cents integer not null check(renewal_cents>=0),
 quoted_at timestamptz not null,expires_at timestamptz not null,effective_at timestamptz,renewal_at timestamptz,
 period_start timestamptz,period_end timestamptz,snapshot jsonb not null,environment text not null check(environment in ('sandbox','live')),
 state text not null default 'open' check(state in ('open','consumed')),confirmed_request uuid,
 result_event_id uuid references private.billing_events(id) on delete restrict,
 check(expires_at>quoted_at),unique(owner,confirmed_request)
);
create index subscription_quotes_owner on private.subscription_quotes(owner,quoted_at desc);
create index subscription_quotes_open on private.subscription_quotes(owner,target_plan_id,expected_version,expires_at) where state='open';
alter table private.subscription_quotes enable row level security;
revoke all on private.subscription_quotes from public,anon,authenticated,service_role;
create function private.guard_subscription_quote() returns trigger language plpgsql set search_path='' as $$
begin
 if (to_jsonb(new)-'state'-'confirmed_request'-'result_event_id') is distinct from (to_jsonb(old)-'state'-'confirmed_request'-'result_event_id')
  or (old.state='consumed' and new is distinct from old) then raise exception 'Reviewed subscription quotes are immutable.' using errcode='42501';end if;
 return new;
end;
$$;
create trigger subscription_quote_immutable before update on private.subscription_quotes for each row execute function private.guard_subscription_quote();
create function private.assert_subscription_ready(_owner uuid) returns void language plpgsql set search_path='' as $$
begin
 if not exists(select 1 from public.profiles p join auth.users u on u.id=p.id where p.id=_owner and p.is_verified and u.email_confirmed_at is not null
  and not p.profile_setup_pending and not p.identity_correction_required and (p.role='student' or (p.role='tutor' and private.learning_tutor_approved(p.id)))) then
  raise exception 'Complete and verify your own profile before purchasing paid access.' using errcode='42501';end if;
end;
$$;
create function private.subscription_quote_projection(_quote private.subscription_quotes) returns jsonb language sql set search_path='' as $$
 select jsonb_build_object('id',_quote.id,'action',_quote.action,'amountDueCents',_quote.amount_due_cents,'renewalCents',_quote.renewal_cents,
  'quotedAt',_quote.quoted_at,'expiresAt',_quote.expires_at,'effectiveAt',_quote.effective_at,'renewalAt',_quote.renewal_at,
  'paymentRequired',_quote.action in ('purchase','upgrade','recover'),'state',_quote.state,'receiptId',_quote.result_event_id,
  'environment',_quote.environment,'currentPlan',_quote.snapshot->'currentPlan','targetPlan',_quote.snapshot->'targetPlan',
  'impact',_quote.snapshot->'impact','proration',_quote.snapshot->'proration','renewal',_quote.snapshot->'renewal');
$$;
create function private.quote_subscription_change(_plan text default null) returns jsonb language plpgsql security definer set search_path='' as $$
<<review>>
declare actor uuid:=private.billing_account(); member private.memberships; current_plan private.billing_plans; target private.billing_plans;
 renewal jsonb; quote private.subscription_quotes; checked timestamptz:=clock_timestamp(); role_name text; action text; amount integer:=0;
 effective timestamptz; renew_at timestamptz; expires timestamptz; usage jsonb; limits jsonb; snapshot jsonb; remaining numeric; total numeric;
begin
 perform private.assert_platform_available();perform private.billing_lock(actor);member:=private.sync_membership(actor);
 checked:=clock_timestamp();select role into role_name from public.profiles where id=actor;
 renewal:=private.subscription_renewal_state(actor,checked);
 select * into strict current_plan from private.billing_plans where id=coalesce(renewal->>'gracePlanId',member.plan_id);
 if _plan is null then
  if renewal->>'graceActive'<>'true' then raise exception 'There is no overdue renewal to recover.' using errcode='PT409';end if;
  _plan:=renewal->>'renewalPlanId';
 end if;
 select * into target from private.billing_plans where id=_plan and audience=role_name;
 if target.id is null then raise exception 'Choose a package for your own account type.' using errcode='22023';end if;
 if renewal->>'graceActive'='true' then
  if target.price_cents=0 then action:='cancel';effective:=checked;
  elsif target.id=renewal->>'renewalPlanId' then action:='recover';amount:=target.price_cents;renew_at:=(renewal->>'dueAt')::timestamptz+interval '720 hours';
  else raise exception 'Recover or cancel the overdue renewal before choosing another package.' using errcode='PT409';end if;
 elsif member.period_end is null then
  if target.price_cents=0 then raise exception 'This free package is already active.' using errcode='PT409';end if;
  action:='purchase';amount:=target.price_cents;
 elsif target.id=member.plan_id then
  if member.next_plan_id is null then raise exception 'This package is already active.' using errcode='PT409';end if;
  action:='keep';effective:=member.period_end;renew_at:=member.period_end;
 elsif target.price_cents=0 then action:='cancel';effective:=member.period_end;
 elsif (case target.tier when 'premium' then 2 when 'pro' then 1 else 0 end)>(case current_plan.tier when 'premium' then 2 when 'pro' then 1 else 0 end) then
  action:='upgrade';remaining:=extract(epoch from member.period_end-checked);total:=extract(epoch from member.period_end-member.period_start);
  amount:=greatest(0,round(greatest(0,target.price_cents-current_plan.price_cents)*remaining/total))::integer;renew_at:=member.period_end;
 else action:='change';effective:=member.period_end;renew_at:=member.period_end;
 end if;
 if action not in ('keep','recover') and target.catalogue_id is distinct from (select catalogue_id from private.membership_catalogue_current where singleton) then
  raise exception 'This package revision is no longer offered. Review current prices.' using errcode='PT409';end if;
 if action in ('purchase','upgrade','recover') then perform private.assert_subscription_ready(actor);perform private.assert_sandbox_finance();end if;
 select q.* into quote from private.subscription_quotes q where q.owner=actor and q.target_plan_id=target.id and q.expected_version=member.version
  and q.action=review.action and q.state='open' and q.expires_at>checked order by q.quoted_at desc limit 1;
 if quote.id is not null then return jsonb_build_object('ownerId',actor,'serverTime',clock_timestamp(),'quote',private.subscription_quote_projection(quote));end if;
 if (select count(*) from private.subscription_quotes where owner=actor and quoted_at>checked-interval '15 minutes')>=30 then
  raise exception 'Too many package reviews. Please wait before trying again.' using errcode='PT429';end if;
 expires:=checked+interval '15 minutes';
 if action<>'purchase' then expires:=least(expires,case when renewal->>'graceActive'='true' then (renewal->>'graceEndsAt')::timestamptz else member.period_end end);end if;
 usage:=private.learning_quota_usage(actor);
 limits:=jsonb_build_object('activePlans',coalesce((target.limits->>'activePlans')::integer,case target.tier when 'premium' then 15 when 'pro' then 5 else 1 end),
  'activeGoals',coalesce((target.limits->>'activeGoals')::integer,case target.tier when 'premium' then 60 when 'pro' then 20 else 3 end));
 snapshot:=jsonb_build_object('currentPlan',to_jsonb(current_plan),'targetPlan',to_jsonb(target),'renewal',renewal,
  'impact',jsonb_build_object('limits',limits,'usage',usage,'plansToArchive',greatest(0,(usage->>'activePlans')::integer-(limits->>'activePlans')::integer),
   'goalsToArchive',greatest(0,(usage->>'activeGoals')::integer-(limits->>'activeGoals')::integer)),
  'proration',case when action='upgrade' then jsonb_build_object('differenceCents',greatest(0,target.price_cents-current_plan.price_cents),'remainingSeconds',remaining,'totalSeconds',total) end);
 insert into private.subscription_quotes(owner,action,target_plan_id,source_plan_id,expected_version,amount_due_cents,renewal_cents,quoted_at,expires_at,effective_at,renewal_at,period_start,period_end,snapshot,environment)
 values(actor,action,target.id,current_plan.id,member.version,amount,case when action='cancel' then 0 else target.price_cents end,checked,expires,effective,renew_at,member.period_start,member.period_end,snapshot,
  (select data_environment from private.deployment_data_binding where singleton)) returning * into quote;
 return jsonb_build_object('ownerId',actor,'serverTime',clock_timestamp(),'quote',private.subscription_quote_projection(quote));
end;
$$;
create function private.read_subscription_quote(_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.billing_account(); quote private.subscription_quotes;
begin
 select * into quote from private.subscription_quotes where id=_id and owner=actor;
 if quote.id is null then raise exception 'This subscription quote is unavailable.' using errcode='PT404';end if;
 if quote.state='open' and quote.expires_at<=clock_timestamp() then raise exception 'This quote expired. Review the current price before confirming.' using errcode='PT409';end if;
 return jsonb_build_object('ownerId',actor,'serverTime',clock_timestamp(),'quote',private.subscription_quote_projection(quote));
end;
$$;
create function private.subscription_result(_owner uuid,_event uuid) returns jsonb language sql set search_path='' as $$
 select jsonb_build_object('ownerId',_owner,'id',e.id,'status',e.status,'amount_cents',e.amount_cents,
  'billing',public.my_account_billing(),'entitlements',public.my_feature_entitlements()) from private.billing_events e where e.id=_event and e.owner=_owner;
$$;
create function private.confirm_subscription_quote(_id uuid,_request uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.billing_account(); quote private.subscription_quotes; member private.memberships; target private.billing_plans;
 receipt private.subscription_charge_receipts; existing private.billing_events; event_id uuid; status text; checked timestamptz; cycle private.subscription_renewals;
begin
 perform private.assert_platform_available();perform private.billing_lock(actor);
 if _request is null then raise exception 'A request key is required.' using errcode='22023';end if;
 select * into quote from private.subscription_quotes where id=_id and owner=actor for update;
 if quote.id is null then raise exception 'This subscription quote is unavailable.' using errcode='PT404';end if;
 select * into existing from private.billing_events where owner=actor and request_id=_request;
 if existing.id is not null and existing.id is distinct from quote.result_event_id then raise exception 'This request key belongs to another financial action.' using errcode='PT409';end if;
 if quote.result_event_id is not null then return private.subscription_result(actor,quote.result_event_id);end if;
 if (select count(*) from private.billing_events where owner=actor and kind in ('subscription','renewal') and created_at>clock_timestamp()-interval '15 minutes')>=20 then
  raise exception 'Too many subscription attempts. Please wait before trying again.' using errcode='PT429';end if;
 checked:=clock_timestamp();if quote.expires_at<=checked then raise exception 'This quote expired. Review the current price before confirming.' using errcode='PT409';end if;
 select * into strict member from private.memberships where owner=actor for update;
 if member.version<>quote.expected_version then raise exception 'Your subscription changed. Review a fresh quote before confirming.' using errcode='PT409';end if;
 select p.* into target from private.billing_plans p join public.profiles u on u.role=p.audience where p.id=quote.target_plan_id and u.id=actor;
 if target.id is null then raise exception 'This package is not available for your account.' using errcode='42501';end if;
 if quote.action not in ('keep','recover') and target.catalogue_id is distinct from (select catalogue_id from private.membership_catalogue_current where singleton) then
  raise exception 'The offered catalogue changed. Review the new price before confirming.' using errcode='PT409';end if;
 if quote.action in ('purchase','upgrade','recover') then
  perform private.assert_subscription_ready(actor);
  if quote.action='recover' then
   select * into cycle from private.subscription_renewals where id=member.past_due_cycle_id and owner=actor for update;
   if cycle.state not in ('pending','failed') or cycle.id is null or cycle.target_plan_id<>target.id or cycle.grace_ends_at<=checked then
    raise exception 'This overdue renewal is no longer recoverable. Review your current package.' using errcode='PT409';end if;
  end if;
  receipt:=private.mock_subscription_charge(actor,quote.id,'quote',1,quote.amount_due_cents);
  if receipt.created_at>=quote.expires_at then raise exception 'This quote expired before payment could be confirmed.' using errcode='PT409';end if;
  status:=receipt.outcome;
 else status:='scheduled';end if;
 insert into private.billing_events(owner,request_id,kind,target,amount_cents,status,financial_environment,subscription_details)
 values(actor,_request,'subscription',target.id,quote.amount_due_cents,status,quote.environment,jsonb_build_object(
  'action',quote.action,'quote_id',quote.id,'plan_id',target.id,'plan_name',target.name,'previous_plan_name',quote.snapshot#>>'{currentPlan,name}',
  'effective_at',case when status='succeeded' then checked else quote.effective_at end,
  'renewal_at',case when quote.action='purchase' and status='succeeded' then checked+interval '720 hours' else quote.renewal_at end,
  'renewal_cents',quote.renewal_cents,'immediate',quote.action='cancel' and member.past_due_cycle_id is not null,
  'proration',quote.snapshot->'proration','provider_reference',receipt.provider_reference)) returning id into event_id;
 if status='succeeded' then
  if quote.action='purchase' then
   update private.memberships set plan_id=target.id,next_plan_id=null,period_start=checked,period_end=checked+interval '720 hours',past_due_cycle_id=null,credits_used=0 where owner=actor;
  elsif quote.action='upgrade' then update private.memberships set plan_id=target.id,next_plan_id=null where owner=actor;
  else
   update private.subscription_renewals set state='succeeded',next_attempt_at=null where id=cycle.id;
   update private.memberships set plan_id=target.id,next_plan_id=null,period_start=cycle.due_at,period_end=cycle.due_at+interval '720 hours',past_due_cycle_id=null,credits_used=0 where owner=actor;
   perform private.subscription_notice(cycle.id,'renewed',false);
  end if;
 elsif status='scheduled' then
  if quote.action='cancel' and member.past_due_cycle_id is not null then
   update private.subscription_renewals set state='cancelled',next_attempt_at=null where id=member.past_due_cycle_id and state in ('pending','failed');
   update private.memberships set plan_id=private.current_free_plan((select role from public.profiles where id=actor)),next_plan_id=null,period_start=null,period_end=null,past_due_cycle_id=null where owner=actor;
  else update private.memberships set next_plan_id=case when quote.action='keep' then null else target.id end where owner=actor;end if;
 end if;
 update private.subscription_quotes set state='consumed',confirmed_request=_request,result_event_id=event_id where id=quote.id;
 perform private.reconcile_learning_capacity(actor);
 return private.subscription_result(actor,event_id);
end;
$$;
create function public.quote_my_subscription_change(_plan text default null) returns jsonb language sql security invoker set search_path='' as $$select private.quote_subscription_change(_plan)$$;
create function public.my_subscription_quote(_id uuid) returns jsonb language sql security invoker set search_path='' as $$select private.read_subscription_quote(_id)$$;
create function public.confirm_subscription_quote(_quote uuid,_request uuid) returns jsonb language sql security invoker set search_path='' as $$select private.confirm_subscription_quote(_quote,_request)$$;
CREATE OR REPLACE FUNCTION private.feature_trial_status(_owner uuid, _snapshot jsonb DEFAULT NULL::jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
 elsif snapshot#>>'{features,source}'='grace' or snapshot#>>'{financial,tier}'<>'free' then reason:='TRIAL_PAID_MEMBERSHIP'; end if;
 return jsonb_build_object('status','not_started','canStart',reason is null,'reason',reason,'startsAt',null,'expiresAt',null);
end;
$function$
;
CREATE OR REPLACE FUNCTION public.my_subscription_receipt(_receipt uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor uuid := private.billing_account();
  entry private.billing_events%rowtype;
begin
  select * into entry from private.billing_events
  where id = _receipt and owner = actor and kind in ('subscription','renewal') and subscription_details is not null;
  if not found then
    raise exception 'This subscription receipt is unavailable.' using errcode = 'PT404';
  end if;
  return jsonb_build_object(
    'id', entry.id, 'status', entry.status, 'amount_cents', entry.amount_cents,
    'created_at', entry.created_at, 'details', entry.subscription_details
  );
end;
$function$
;
CREATE OR REPLACE FUNCTION private.learning_retention_state(_target text DEFAULT NULL::text)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare actor uuid:=auth.uid(); target private.billing_plans; preference private.learning_retention_preferences; snapshot jsonb; limits jsonb;
begin
 perform private.assert_platform_available();perform private.assert_feature(actor,'learning.core');
 perform private.reconcile_learning_capacity(actor);snapshot:=private.feature_snapshot_base(actor);
 select * into target from private.billing_plans where id=coalesce(_target,private.current_free_plan('student')) and audience='student'
  and (catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)
   or id=(select next_plan_id from private.memberships where owner=actor)
   or id=(select c.target_plan_id from private.subscription_renewals c join private.memberships m on m.past_due_cycle_id=c.id where m.owner=actor));
 if target.id is null then raise exception 'Choose an available student package.' using errcode='22023'; end if;
 limits:=jsonb_build_object('activePlans',coalesce((target.limits->>'activePlans')::integer,case target.tier when 'premium' then 15 when 'pro' then 5 else 1 end),
  'activeGoals',coalesce((target.limits->>'activeGoals')::integer,case target.tier when 'premium' then 60 when 'pro' then 20 else 3 end));
 select * into preference from private.learning_retention_preferences where owner=actor;
 return jsonb_build_object('target',jsonb_build_object('id',target.id,'name',target.name,'tier',target.tier,'limits',limits),
  'currentLimits',snapshot->'limits','effectiveAt',snapshot#>'{features,validUntil}','version',coalesce(preference.version,0),
  'planIds',case when preference.target_plan_id=target.id then to_jsonb(preference.plan_ids) else '[]'::jsonb end,
  'goalIds',case when preference.target_plan_id=target.id then to_jsonb(preference.goal_ids) else '[]'::jsonb end,
  'plans',coalesce((select jsonb_agg(jsonb_build_object('id',id,'title',title,'status',status) order by last_activity_at desc,created_at desc,id desc)
   from private.learning_plans where student_id=actor and status in ('active','paused')),'[]'::jsonb),
  'goals',coalesce((select jsonb_agg(jsonb_build_object('id',g.id,'planId',p.id,'title',v.config->>'title','status',g.status)
    order by g.last_activity_at desc,g.created_at desc,g.id desc) from private.learning_goals g join private.learning_plans p on p.id=g.plan_id
    join private.learning_goal_versions v on v.goal_id=g.id and v.version=g.active_revision where p.student_id=actor
    and p.status in ('active','paused') and g.status in ('active','paused') and g.achieved_at is null),'[]'::jsonb));
end;
$function$
;
create or replace function public.change_membership(_plan text,_succeeds boolean,_request uuid) returns jsonb language plpgsql set search_path='' as $$
begin raise exception 'Review a server-issued subscription quote before confirming this change.' using errcode='PT409';end;
$$;
create or replace function public.confirm_membership_change(_plan text,_succeeds boolean,_request uuid,_expected_owner uuid,_expected_plan text,_expected_next_plan text,_expected_period_end timestamptz,_expected_due_cents integer,_expected_renewal_cents integer) returns jsonb language plpgsql set search_path='' as $$
begin raise exception 'Review a server-issued subscription quote before confirming this change.' using errcode='PT409';end;
$$;
revoke all on function private.guard_subscription_membership(),private.guard_subscription_renewal(),private.guard_subscription_receipt(),
 private.subscription_renewal_state(uuid,timestamptz),private.mock_subscription_charge(uuid,uuid,text,integer,integer),
 private.subscription_notice(uuid,text,boolean),private.attempt_subscription_renewal(uuid,boolean),private.process_subscription_renewals(integer),
 private.guard_subscription_quote(),private.assert_subscription_ready(uuid),private.subscription_quote_projection(private.subscription_quotes),
 private.quote_subscription_change(text),private.read_subscription_quote(uuid),private.subscription_result(uuid,uuid),private.confirm_subscription_quote(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function private.quote_subscription_change(text),private.read_subscription_quote(uuid),private.confirm_subscription_quote(uuid,uuid) to authenticated;
revoke all on function public.quote_my_subscription_change(text),public.my_subscription_quote(uuid),public.confirm_subscription_quote(uuid,uuid) from public,anon,authenticated,service_role;
grant execute on function public.quote_my_subscription_change(text),public.my_subscription_quote(uuid),public.confirm_subscription_quote(uuid,uuid) to authenticated;
create function public.process_subscription_renewals(_batch integer default 100) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.jwt()->>'role' is distinct from 'service_role' then raise exception 'Worker access required.' using errcode='42501';end if;
 return private.process_subscription_renewals(_batch);
end;
$$;
revoke all on function public.process_subscription_renewals(integer) from public,anon,authenticated,service_role;
grant execute on function public.process_subscription_renewals(integer) to service_role;
notify pgrst,'reload schema';
