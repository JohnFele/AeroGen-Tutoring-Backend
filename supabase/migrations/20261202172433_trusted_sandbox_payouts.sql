-- Real payout rules, with a server-owned sandbox gateway. No live provider is
-- registered here and no existing record can be promoted into real funds.
create table private.financial_runtime (
 singleton boolean primary key default true check(singleton),
 mode text not null default 'sandbox' check(mode in ('sandbox','disabled')),
 sandbox_charge_result text not null default 'succeeded' check(sandbox_charge_result in ('succeeded','failed')),
 sandbox_payout_result text not null default 'paid' check(sandbox_payout_result in ('paid','failed','processing','unknown_once'))
);
insert into private.financial_runtime(singleton) values(true);
alter table private.financial_runtime enable row level security;
revoke all on private.financial_runtime from public,anon,authenticated,service_role;

alter table public.payments add column financial_environment text;
update public.payments set financial_environment=case when provider in ('demo','mock','sandbox') then 'sandbox' else 'legacy_unverified' end;
alter table public.payments alter column financial_environment set default 'sandbox',alter column financial_environment set not null,
 add constraint payment_environment_valid check(financial_environment in ('sandbox','live','legacy_unverified'));
alter table private.billing_events add column financial_environment text not null default 'sandbox'
 check(financial_environment in ('sandbox','live','legacy_unverified'));
create function private.assert_sandbox_finance() returns void language plpgsql set search_path='' as $$
begin
 if (select mode from private.financial_runtime where singleton) is distinct from 'sandbox' then
  raise exception 'Payment processing is unavailable. No transfer has been submitted.' using errcode='PT503';
 end if;
end;
$$;
create function private.sandbox_charge_succeeds() returns boolean language plpgsql set search_path='' as $$
begin
 perform private.assert_sandbox_finance();
 return (select sandbox_charge_result='succeeded' from private.financial_runtime where singleton);
end;
$$;
create function private.guard_financial_environment() returns trigger language plpgsql set search_path='' as $$
begin
 if tg_op='UPDATE' and new.financial_environment is distinct from old.financial_environment then
  raise exception 'A financial record cannot be moved between test and live money.' using errcode='42501';
 end if;
 if tg_op='INSERT' then
  perform private.assert_sandbox_finance();
  if new.financial_environment<>'sandbox' then raise exception 'A verified live provider has not been configured.' using errcode='42501'; end if;
 end if;
 return new;
end;
$$;
create trigger payment_environment before insert or update on public.payments for each row execute function private.guard_financial_environment();
create trigger billing_event_environment before insert or update on private.billing_events for each row execute function private.guard_financial_environment();

create table private.payout_requests (
 id uuid primary key default gen_random_uuid(),owner uuid not null references public.profiles(id) on delete cascade,
 request_id uuid not null,amount_cents integer not null check(amount_cents>0),currency text not null default 'ZAR' check(currency='ZAR'),
 environment text not null default 'sandbox' check(environment='sandbox'),
 status text not null default 'queued' check(status in ('queued','processing','awaiting_confirmation','paid','failed')),
 provider_reference text,reason text,billing_event_id uuid unique references private.billing_events(id),
 created_at timestamptz not null default clock_timestamp(),updated_at timestamptz not null default clock_timestamp(),
 notified_at timestamptz,last_attempt_at timestamptz,next_attempt_at timestamptz,
 attempt_count integer not null default 0 check(attempt_count>=0),last_error_code text,unique(owner,request_id)
);
create index payouts_owner_time on private.payout_requests(owner,created_at desc,id);
create index payouts_pending on private.payout_requests(owner,created_at,id) where status in ('queued','processing','awaiting_confirmation');
create table private.payout_events (
 id uuid primary key default gen_random_uuid(),payout_id uuid not null references private.payout_requests(id) on delete cascade,
 state text not null check(state in ('queued','processing','awaiting_confirmation','paid','failed')),
 reason text not null,created_at timestamptz not null default clock_timestamp(),unique(payout_id,state)
);
-- Only the sandbox adapter can create these receipts. The unique payout key is
-- the provider idempotency key; a lost response never causes another transfer.
create table private.sandbox_payout_receipts (
 payout_id uuid primary key references private.payout_requests(id) on delete cascade,
 reference text not null unique,status text not null check(status in ('processing','paid','failed')),
 amount_cents integer not null,currency text not null check(currency='ZAR'),
 created_at timestamptz not null default clock_timestamp(),settle_after timestamptz
);
alter table private.payout_requests enable row level security;
alter table private.payout_events enable row level security;
alter table private.sandbox_payout_receipts enable row level security;
revoke all on private.payout_requests,private.payout_events,private.sandbox_payout_receipts from public,anon,authenticated,service_role;
-- Historical withdrawals remain historical sandbox withdrawals, deducted once.
insert into private.payout_requests(id,owner,request_id,amount_cents,status,billing_event_id,created_at,updated_at,notified_at,reason)
 select id,owner,request_id,amount_cents,case status when 'succeeded' then 'paid' when 'failed' then 'failed' else 'awaiting_confirmation' end,
 id,created_at,created_at,created_at,'legacy_sandbox_record' from private.billing_events where kind='payout' and amount_cents>0;
insert into private.payout_events(payout_id,state,reason,created_at) select id,status,'legacy_sandbox_record',created_at from private.payout_requests;

create function private.guard_payout_record() returns trigger language plpgsql set search_path='' as $$
begin
 if row(new.owner,new.request_id,new.amount_cents,new.currency,new.environment,new.created_at)
  is distinct from row(old.owner,old.request_id,old.amount_cents,old.currency,old.environment,old.created_at) then
  raise exception 'Payout ownership, amount and environment are immutable.' using errcode='42501';
 end if;
 if new.status is distinct from old.status and (old.status in ('paid','failed')
  or new.status='queued' or (old.status='queued' and new.status not in ('processing','failed'))) then
  raise exception 'Invalid payout transition.' using errcode='42501';
 end if;
 if old.status in ('paid','failed') and row(new.provider_reference,new.billing_event_id,new.reason)
  is distinct from row(old.provider_reference,old.billing_event_id,old.reason) then
  raise exception 'A final payout receipt cannot be rewritten.' using errcode='42501';
 end if;
 new.updated_at:=clock_timestamp();return new;
end;
$$;
create trigger payout_record before update on private.payout_requests for each row execute function private.guard_payout_record();
create function private.guard_payout_event() returns trigger language plpgsql set search_path='' as $$
begin
 if tg_op='DELETE' and pg_trigger_depth()>1 then return old; end if;
 raise exception 'Payout history is append-only.' using errcode='42501';
end;
$$;
create trigger payout_event_immutable before update or delete on private.payout_events for each row execute function private.guard_payout_event();

create function private.payout_summary(_owner uuid) returns jsonb language sql set search_path='' as $$
 with earnings as (select coalesce(sum(round((p.amount-p.platform_fee)*100)::bigint),0) as released
  from private.lesson_funds f join public.payments p on p.id=f.payment_id
  where p.payee_id=_owner and p.status='paid' and p.financial_environment='sandbox' and f.state='released'),
 payouts as (select coalesce(sum(amount_cents) filter(where status='paid'),0) as paid,
  coalesce(sum(amount_cents) filter(where status in ('queued','processing','awaiting_confirmation')),0) as pending
  from private.payout_requests where owner=_owner and environment='sandbox')
 select jsonb_build_object('environment','sandbox','liveReady',false,'enabled',(select mode='sandbox' from private.financial_runtime where singleton),
  'minimumCents',10000,'releasedCents',released,'paidCents',paid,'pendingCents',pending,
  'availableCents',greatest(0,released-paid-pending),'deficitCents',greatest(0,paid+pending-released)) from earnings cross join payouts;
$$;
create or replace function private.payout_balance(_tutor uuid) returns bigint language sql volatile set search_path='' as $$
 select (private.payout_summary(_tutor)->>'availableCents')::bigint;
$$;
create function private.payout_projection(_payout private.payout_requests) returns jsonb language sql set search_path='' as $$
 select jsonb_build_object('id',_payout.id,'billingEventId',_payout.billing_event_id,'reference','PO-'||upper(substr(replace(_payout.id::text,'-',''),1,12)),
  'amountCents',_payout.amount_cents,'currency',_payout.currency,'status',_payout.status,'environment',_payout.environment,
  'createdAt',_payout.created_at,'updatedAt',_payout.updated_at,'reason',_payout.reason);
$$;
create function private.payout_response(_owner uuid,_id uuid default null) returns jsonb language sql set search_path='' as $$
 select jsonb_build_object('ownerId',_owner,'summary',private.payout_summary(_owner),
  'payout',case when _id is not null then (select private.payout_projection(p) from private.payout_requests p where p.id=_id and p.owner=_owner) end,
  'payouts',coalesce((select jsonb_agg(private.payout_projection(p) order by p.created_at desc,p.id desc) from
   (select * from private.payout_requests where owner=_owner order by created_at desc,id desc limit 25) p),'[]'::jsonb));
$$;
create function private.require_payout_owner() returns uuid language plpgsql set search_path='' as $$
declare actor uuid:=private.billing_account();
begin
 perform private.assert_platform_available();
 if not exists(select 1 from public.profiles p join public.tutor_profiles t on t.user_id=p.id join auth.users u on u.id=p.id where p.id=actor and p.role='tutor'
  and p.is_verified and u.email_confirmed_at is not null and not p.profile_setup_pending and not p.identity_correction_required and t.is_approved) then
  raise exception 'Use your own approved tutor account to manage payouts.' using errcode='42501'; end if;
 return actor;
end;
$$;
create function private.request_payout(_cents integer,_request uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.require_payout_owner(); payout private.payout_requests;
begin
 perform private.assert_sandbox_finance();perform private.billing_lock(actor);
 if _request is null or _cents is null or _cents<10000 then raise exception 'Request at least R100 and no more than your released balance.' using errcode='22023'; end if;
 select * into payout from private.payout_requests where owner=actor and request_id=_request;
 if found then
  if payout.amount_cents<>_cents then raise exception 'This request key belongs to a different payout amount.' using errcode='PT409'; end if;
  return private.payout_response(actor,payout.id);
 end if;
 if exists(select 1 from private.billing_events where owner=actor and request_id=_request) then raise exception 'This request key belongs to a different financial action.' using errcode='PT409'; end if;
 if _cents>private.payout_balance(actor) then raise exception 'Request no more than your released balance. Pending payouts have already reserved their funds.' using errcode='22023'; end if;
 if (select count(*) from private.payout_requests where owner=actor and created_at>clock_timestamp()-interval '15 minutes')>=20 then
  raise exception 'Too many payout requests. Please wait before retrying.' using errcode='PT429'; end if;
 insert into private.payout_requests(owner,request_id,amount_cents) values(actor,_request,_cents) returning * into payout;
 insert into private.payout_events(payout_id,state,reason) values(payout.id,'queued','balance_reserved');
 return private.payout_response(actor,payout.id);
end;
$$;

-- Provider adapter contract: submit/lookup using the immutable payout ID, exact
-- amount and currency. No web-client field supplies a provider result.
create function private.sandbox_payout_adapter(_payout private.payout_requests) returns jsonb language plpgsql set search_path='' as $$
declare receipt private.sandbox_payout_receipts; outcome text;
begin
 perform private.assert_sandbox_finance();
 select * into receipt from private.sandbox_payout_receipts where payout_id=_payout.id;
 if not found then
  select sandbox_payout_result into outcome from private.financial_runtime where singleton;
  insert into private.sandbox_payout_receipts(payout_id,reference,status,amount_cents,currency,settle_after)
   values(_payout.id,'sandbox-transfer-'||_payout.id::text,case when outcome='failed' then 'failed' when outcome='processing' then 'processing' else 'paid' end,
   _payout.amount_cents,_payout.currency,case when outcome='processing' then clock_timestamp()+interval '5 seconds' end) returning * into receipt;
  if outcome='unknown_once' then return jsonb_build_object('status','awaiting_confirmation'); end if;
 elsif receipt.status='processing' and receipt.settle_after<=clock_timestamp() then
  update private.sandbox_payout_receipts set status='paid' where payout_id=_payout.id returning * into receipt;
 end if;
 if receipt.amount_cents<>_payout.amount_cents or receipt.currency<>_payout.currency then
  raise exception 'Provider receipt does not match the reserved payout.' using errcode='PT409'; end if;
 return jsonb_build_object('status',receipt.status,'reference',receipt.reference);
end;
$$;
create function private.process_one_payout(_id uuid) returns void language plpgsql set search_path='' as $$
declare payout private.payout_requests; owner_id uuid; receipt jsonb; next_state text; event_id uuid;
begin
 perform private.assert_sandbox_finance();
 select owner into owner_id from private.payout_requests where id=_id;
 if owner_id is null then return; end if;
 -- Same owner lock order as request/replay, before taking a payout row lock.
 perform private.billing_lock(owner_id);
 select * into payout from private.payout_requests where id=_id for update;
 if payout.status in ('paid','failed') then return; end if;
 if payout.reason='legacy_sandbox_record' then
  raise exception 'This historical request needs manual reconciliation before processing.' using errcode='PT409'; end if;
 update private.payout_requests set last_attempt_at=clock_timestamp(),attempt_count=attempt_count+1,last_error_code=null,next_attempt_at=null where id=_id;
 if payout.status='queued' then
  update private.payout_requests set status='processing',reason='provider_submission' where id=_id returning * into payout;
  insert into private.payout_events(payout_id,state,reason) values(_id,'processing','provider_submission') on conflict do nothing;
 end if;
 receipt:=private.sandbox_payout_adapter(payout);next_state:=receipt->>'status';
 if next_state not in ('processing','awaiting_confirmation','paid','failed') or next_state is null then raise exception 'Invalid provider response.' using errcode='PT409'; end if;
 if next_state in ('paid','failed') and nullif(receipt->>'reference','') is null then raise exception 'A confirmed provider receipt is required.' using errcode='PT409'; end if;
 if next_state in ('paid','failed') then
  insert into private.billing_events(owner,request_id,kind,target,amount_cents,status,financial_environment)
   values(payout.owner,payout.request_id,'payout',payout.amount_cents::text,payout.amount_cents,
   case when next_state='paid' then 'succeeded' else 'failed' end,'sandbox') returning id into event_id;
 end if;
 update private.payout_requests set status=next_state,provider_reference=receipt->>'reference',
  reason=case next_state when 'paid' then 'provider_confirmed' when 'failed' then 'provider_declined' when 'awaiting_confirmation' then 'provider_response_uncertain' else 'provider_processing' end,
  billing_event_id=coalesce(event_id,billing_event_id) where id=_id;
 insert into private.payout_events(payout_id,state,reason) values(_id,next_state,
  case next_state when 'paid' then 'provider_confirmed' when 'failed' then 'provider_declined' else 'confirmation_pending' end) on conflict do nothing;
end;
$$;
create function private.my_payouts() returns jsonb language plpgsql security definer set search_path='' as $$
begin return private.payout_response(private.require_payout_owner());end;
$$;
create function private.refresh_payout(_id uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.require_payout_owner();
begin
 if not exists(select 1 from private.payout_requests where id=_id and owner=actor) then raise exception 'Payout not found.' using errcode='PT404'; end if;
 perform private.process_one_payout(_id);return private.payout_response(actor,_id);
end;
$$;
create function private.process_payout_queue(_batch integer default 100) returns jsonb language plpgsql security definer set search_path='' as $$
declare item record; processed integer:=0; errors integer:=0;
begin
 if _batch is null or _batch not between 1 and 500 then raise exception 'Choose a valid batch size.' using errcode='22023'; end if;
 if (select mode from private.financial_runtime where singleton)<>'sandbox' then return jsonb_build_object('processed',0); end if;
 for item in select id from private.payout_requests where status in ('queued','processing','awaiting_confirmation')
  and reason is distinct from 'legacy_sandbox_record' and (next_attempt_at is null or next_attempt_at<=clock_timestamp()) order by owner,id limit _batch loop
  begin
   perform private.process_one_payout(item.id);processed:=processed+1;
  exception when others then
   -- A provider error cannot release funds or stop unrelated owners' payouts.
   update private.payout_requests set last_attempt_at=clock_timestamp(),attempt_count=attempt_count+1,
    last_error_code=sqlstate,next_attempt_at=clock_timestamp()+interval '1 minute' where id=item.id;
   raise warning 'Payout % awaits reconciliation (SQLSTATE %)',item.id,sqlstate;
   errors:=errors+1;
  end;
 end loop;
 for item in select * from private.payout_requests where status in ('paid','failed') and notified_at is null order by owner,id limit _batch for update skip locked loop
  perform private.billing_notice(item.owner,case when item.status='paid' then 'Payout confirmed — test funds' else 'Payout declined — test funds' end,
   case when item.status='paid' then 'The sandbox provider confirmed your payout. No real money was transferred.' else 'The provider declined your payout. The reserved test funds are available again.' end,'earnings');
  update private.payout_requests set notified_at=clock_timestamp() where id=item.id;
 end loop;
 return jsonb_build_object('processed',processed,'errors',errors);
end;
$$;
revoke all on function private.assert_sandbox_finance(),private.sandbox_charge_succeeds(),private.guard_financial_environment(),
 private.guard_payout_record(),private.guard_payout_event(),private.payout_summary(uuid),private.payout_projection(private.payout_requests),
 private.payout_response(uuid,uuid),private.require_payout_owner(),private.sandbox_payout_adapter(private.payout_requests),private.process_one_payout(uuid),
 private.process_payout_queue(integer),private.my_payouts(),private.request_payout(integer,uuid),private.refresh_payout(uuid),private.payout_balance(uuid) from public,anon,authenticated,service_role;
grant execute on function private.my_payouts(),private.request_payout(integer,uuid),private.refresh_payout(uuid) to authenticated;
create function public.my_payouts() returns jsonb language sql security invoker set search_path='' as $$select private.my_payouts()$$;
create function public.request_payout(_cents integer,_request uuid) returns jsonb language sql security invoker set search_path='' as $$select private.request_payout(_cents,_request)$$;
create function public.refresh_payout(_id uuid) returns jsonb language sql security invoker set search_path='' as $$select private.refresh_payout(_id)$$;
revoke all on function public.my_payouts(),public.request_payout(integer,uuid),public.refresh_payout(uuid) from public,anon,authenticated,service_role;
grant execute on function public.my_payouts(),public.request_payout(integer,uuid),public.refresh_payout(uuid) to authenticated;
create function public.process_payout_queue(_batch integer default 100) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.jwt()->>'role' is distinct from 'service_role' then raise exception 'Worker access required.' using errcode='42501'; end if;
 return private.process_payout_queue(_batch);
end;
$$;
revoke all on function public.process_payout_queue(integer) from public,anon,authenticated,service_role;
grant execute on function public.process_payout_queue(integer) to service_role;
-- Retire outcome-selecting legacy entry points. No caller chooses paid/failed.
create or replace function public.request_tutor_payout(_cents integer,_succeeds boolean,_request uuid) returns jsonb language plpgsql security definer set search_path='' as $$
begin raise exception 'Refresh the app to use the verified payout request flow.' using errcode='PT409';end;
$$;
create or replace function public.set_mock_renewal_result(_succeeds boolean) returns void language plpgsql security definer set search_path='' as $$
begin raise exception 'Renewal outcomes are controlled by the payment provider.' using errcode='42501';end;
$$;
revoke all on function public.request_tutor_payout(integer,boolean,uuid),public.set_mock_renewal_result(boolean) from public,anon,authenticated,service_role;
do $$begin
 if exists(select 1 from pg_extension where extname='pg_cron') then
  perform cron.schedule('aerogen-payout-queue','* * * * *','select private.process_payout_queue(100)');
 end if;
end$$;
notify pgrst,'reload schema';

-- Provider decisions are server-owned even when legacy callers send a boolean.
CREATE OR REPLACE FUNCTION public.change_membership(_plan text, _succeeds boolean, _request uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare actor uuid := private.billing_account(); item private.memberships%rowtype; tier private.billing_plans%rowtype;
  result jsonb; result_status text;
begin
  _succeeds := private.sandbox_charge_succeeds();
  perform private.assert_platform_available();
  perform private.billing_lock(actor);
  result := private.billing_replay(actor,_request,'subscription',_plan);
  if result is not null then return result; end if;
  select p.* into tier from private.billing_plans p join public.profiles u on u.role=p.audience where p.id=_plan and u.id=actor;
  if not found then raise exception 'Choose a plan for your account type.' using errcode='22023'; end if;
  if exists(select 1 from private.membership_catalogues c where c.id=tier.catalogue_id and c.payload->>'model'='software')
    and (select software_checkout_mode from private.membership_catalogue_current where singleton)<>'sandbox' then
    raise exception 'Software subscriptions require simulated checkout.' using errcode='PT409';
  end if;
  item := private.sync_membership(actor);
  if tier.catalogue_id is distinct from (select catalogue_id from private.membership_catalogue_current where singleton) and tier.id<>item.plan_id then
    raise exception 'This package version is no longer offered. Review current plans.' using errcode='PT409';
  end if;
  if item.period_end is not null then
    update private.memberships set next_plan_id=case when item.plan_id=tier.id then null else tier.id end where owner=actor;
    return private.record_mock_billing(actor,_request,'subscription',tier.id,0,'scheduled');
  end if;
  if tier.price_cents=0 then raise exception 'This is already your plan.' using errcode='PT409'; end if;
  result_status := private.mock_billing_result(_succeeds);
  result := private.record_mock_billing(actor,_request,'subscription',tier.id,tier.price_cents,result_status);
  if result_status='succeeded' then
    update private.memberships set plan_id=tier.id,next_plan_id=null,period_start=now(),period_end=now()+interval '30 days',credits_used=0 where owner=actor;
    perform private.billing_notice(actor,'Subscription activated','Your ' || tier.name || ' plan is active.','pricing');
  end if;
  return result;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.confirm_membership_change(_plan text, _succeeds boolean, _request uuid, _expected_owner uuid, _expected_plan text, _expected_next_plan text, _expected_period_end timestamp with time zone, _expected_due_cents integer, _expected_renewal_cents integer)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor uuid := private.billing_account();
  membership private.memberships%rowtype;
  target private.billing_plans%rowtype;
  current_name text;
  amount_due integer;
  result jsonb;
  action text;
  effective_at timestamptz;
  renewal_at timestamptz;
begin
  _succeeds := private.sandbox_charge_succeeds();
  if actor is distinct from _expected_owner then
    raise exception 'Sign in to the account that reviewed this subscription.' using errcode = '42501';
  end if;
  perform private.assert_platform_available();
  perform private.billing_lock(actor);
  result := private.billing_replay(actor, _request, 'subscription', _plan);
  if result is not null then
    if not exists (
      select 1 from private.billing_events
      where owner = actor and request_id = _request and subscription_details is not null
    ) then
      raise exception 'This request key belongs to an earlier plan change.' using errcode = 'PT409';
    end if;
    return result;
  end if;

  select p.* into target
  from private.billing_plans p
  join public.profiles u on u.role = p.audience
  where p.id = _plan and u.id = actor
  for share of p;
  if not found or _succeeds is null then
    raise exception 'Choose a plan and payment option for your account.' using errcode = '22023';
  end if;

  membership := private.sync_membership(actor);
  amount_due := case when membership.period_end is null then target.price_cents else 0 end;
  if row(membership.plan_id, membership.next_plan_id, membership.period_end, amount_due, target.price_cents)
      is distinct from row(_expected_plan, _expected_next_plan, _expected_period_end, _expected_due_cents, _expected_renewal_cents) then
    raise exception 'Your plan or price changed. Review the updated details before confirming.' using errcode = 'PT409';
  end if;
  if (membership.plan_id = target.id and membership.next_plan_id is null) or membership.next_plan_id = target.id then
    raise exception 'This plan is already active or scheduled.' using errcode = 'PT409';
  end if;

  select name into current_name from private.billing_plans where id = membership.plan_id;
  action := case
    when membership.period_end is null then 'purchase'
    when target.price_cents = 0 then 'cancel'
    when target.id = membership.plan_id then 'keep'
    else 'change'
  end;

  result := public.change_membership(_plan, _succeeds, _request);
  if result->>'status' = 'succeeded' then
    effective_at := now();
    renewal_at := now() + interval '30 days';
  elsif result->>'status' = 'scheduled' then
    effective_at := membership.period_end;
    if target.price_cents > 0 then renewal_at := membership.period_end; end if;
  end if;

  update private.billing_events
  set subscription_details = jsonb_build_object(
    'action', action, 'plan_id', target.id, 'plan_name', target.name, 'previous_plan_name', current_name,
    'effective_at', effective_at, 'renewal_at', renewal_at, 'renewal_cents', target.price_cents
  )
  where owner = actor and id = (result->>'id')::uuid;

  return result;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.checkout_booking(_booking uuid, _source text, _succeeds boolean, _request uuid)
 RETURNS jsonb
 LANGUAGE sql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select private.fund_accepted_booking(_booking,_source,private.sandbox_charge_succeeds(),_request,private.billing_account(),false);
$function$
;
CREATE OR REPLACE FUNCTION private.sync_membership(_owner uuid)
 RETURNS private.memberships
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare item private.memberships%rowtype; tier private.billing_plans%rowtype; account_role text; starts timestamptz; renewal text;
begin
  perform private.billing_lock(_owner);
  select role into account_role from public.profiles where id=_owner;
  if account_role is null or account_role not in ('student','tutor') then return null; end if;
  insert into private.memberships(owner,plan_id)
    values(_owner,private.current_free_plan(account_role)) on conflict(owner) do nothing;
  select * into item from private.memberships where owner=_owner for update;
  if not exists(select 1 from private.billing_plans p where p.id=item.plan_id and p.audience=account_role) then
    update private.memberships set plan_id=private.current_free_plan(account_role),
      next_plan_id=null,period_start=null,period_end=null,credits_used=0 where owner=_owner returning * into item;
  end if;
  if item.period_end is null and (select price_cents=0 from private.billing_plans where id=item.plan_id) then
    update private.memberships set plan_id=private.current_free_plan(account_role) where owner=_owner returning * into item;
  end if;
  if item.period_end <= now() then
    select * into strict tier from private.billing_plans where id=coalesce(item.next_plan_id,item.plan_id);
    if tier.price_cents > 0 then
      renewal := private.mock_billing_result(private.sandbox_charge_succeeds());
      perform private.record_mock_billing(_owner,gen_random_uuid(),'renewal',tier.id,tier.price_cents,renewal);
      if renewal='failed' then
        select * into strict tier from private.billing_plans where id=private.current_free_plan(account_role);
      end if;
    end if;
    starts := case when tier.price_cents=0 then null when item.period_end + interval '30 days' <= now() then now() else item.period_end end;
    update private.memberships set plan_id=tier.id,next_plan_id=null,credits_used=0,
      period_start=starts,period_end=starts + interval '30 days' where owner=_owner returning * into item;
    perform private.billing_notice(_owner,case when renewal='failed' then 'Subscription renewal declined' else 'Subscription updated' end,
      'Your current plan is ' || tier.name || '.','pricing');
  end if;
  return item;
end;
$function$
;
CREATE OR REPLACE FUNCTION public.my_account_billing()
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare actor uuid := private.billing_account(); item private.memberships%rowtype; account_role text; performance jsonb;
begin
  perform private.assert_platform_available();
  item := private.sync_membership(actor);
  select role into account_role from public.profiles where id=actor;
  performance := case when account_role='tutor' then private.tutor_billing_performance(actor) else '{}'::jsonb end;
  return performance || jsonb_build_object(
    'membership',to_jsonb(item)-'owner'-'renewal_succeeds',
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
    'plans',(select jsonb_agg(to_jsonb(p)||jsonb_build_object('offered',p.catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)) order by price_cents) from private.billing_plans p where p.audience=account_role and (p.catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton) or p.id in (item.plan_id,item.next_plan_id))),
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
notify pgrst,'reload schema';
