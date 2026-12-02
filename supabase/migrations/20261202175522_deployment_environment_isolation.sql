-- A project is a data boundary. The existing project remains sandbox; live
-- bootstrap is allowed only in a genuinely empty, separately provisioned project.
create table private.deployment_data_binding (
 singleton boolean primary key default true check(singleton),
 instance_id uuid not null unique default gen_random_uuid(),
 data_environment text not null default 'sandbox' check(data_environment in ('sandbox','live')),
 created_at timestamptz not null default now()
);
insert into private.deployment_data_binding(singleton) values(true);
alter table private.deployment_data_binding enable row level security;
revoke all on private.deployment_data_binding from public,anon,authenticated,service_role;

create function private.guard_data_binding() returns trigger language plpgsql set search_path='' as $$
begin
 if tg_op='DELETE' then raise exception 'A project environment binding cannot be deleted.' using errcode='42501';end if;
 if row(new.singleton,new.instance_id,new.created_at) is distinct from row(old.singleton,old.instance_id,old.created_at) then
  raise exception 'Project identity cannot be changed.' using errcode='42501';end if;
 if new.data_environment is not distinct from old.data_environment then return new;end if;
 if old.data_environment='live' then raise exception 'A live project cannot become a sandbox.' using errcode='42501';end if;
 -- Block concurrent signups/financial writes across the empty-project check.
 lock table auth.users,public.profiles,public.bookings,public.payments,private.memberships,private.billing_events,
  private.lesson_funds,private.membership_feature_trials,private.payout_requests in share row exclusive mode;
 if exists(select 1 from auth.users) or exists(select 1 from public.profiles) or exists(select 1 from public.bookings)
  or exists(select 1 from public.payments) or exists(select 1 from private.memberships) or exists(select 1 from private.billing_events)
  or exists(select 1 from private.lesson_funds) or exists(select 1 from private.membership_feature_trials) or exists(select 1 from private.payout_requests) then
  raise exception 'Live data requires a separate empty project. Existing sandbox data cannot be promoted.' using errcode='42501';end if;
 if (select mode from private.financial_runtime where singleton) is distinct from 'disabled' then
  raise exception 'Live bootstrap requires payments to be disabled.' using errcode='42501';end if;
 return new;
end;
$$;
create trigger deployment_binding_immutable before update or delete on private.deployment_data_binding for each row execute function private.guard_data_binding();
create function private.bind_live_environment() returns void language plpgsql security definer set search_path='' as $$
begin
 perform pg_advisory_xact_lock(hashtextextended('aerogen:environment-bootstrap',839));
 update private.financial_runtime set mode='disabled' where singleton;
 update private.deployment_data_binding set data_environment='live' where singleton;
end;
$$;
create function private.guard_financial_runtime_environment() returns trigger language plpgsql set search_path='' as $$
begin
 if new.mode='sandbox' and (select data_environment from private.deployment_data_binding where singleton) is distinct from 'sandbox' then
  raise exception 'A live project cannot enable the sandbox provider.' using errcode='42501';end if;
 return new;
end;
$$;
create trigger financial_runtime_environment before insert or update on private.financial_runtime for each row execute function private.guard_financial_runtime_environment();
create or replace function private.assert_sandbox_finance() returns void language plpgsql set search_path='' as $$
begin
 if (select data_environment from private.deployment_data_binding where singleton) is distinct from 'sandbox' then
  raise exception 'Payments are not enabled in this environment. A verified live provider is required.' using errcode='PT503';end if;
 if (select mode from private.financial_runtime where singleton) is distinct from 'sandbox' then
  raise exception 'Payment processing is unavailable. No transfer has been submitted.' using errcode='PT503';end if;
end;
$$;
create function private.assert_demo_environment() returns void language plpgsql set search_path='' as $$
begin
 if (select data_environment from private.deployment_data_binding where singleton) is distinct from 'sandbox' then
  raise exception 'Demo data is permitted only in a sandbox project.' using errcode='42501';end if;
end;
$$;
create function private.guard_demo_environment() returns trigger language plpgsql security definer set search_path='' as $$
begin
 -- Read only trusted app metadata, never user-editable identity/role claims.
 if nullif(to_jsonb(new)->>'demo_dataset','') is not null
  or nullif(to_jsonb(new)->'raw_app_meta_data'->>'demo_dataset','') is not null then
  perform private.assert_demo_environment();
 end if;
 return new;
end;
$$;
create trigger profiles_demo_environment before insert or update on public.profiles for each row execute function private.guard_demo_environment();
create trigger tutor_profiles_demo_environment before insert or update on public.tutor_profiles for each row execute function private.guard_demo_environment();
create trigger auth_users_demo_environment before insert or update on auth.users for each row execute function private.guard_demo_environment();

create function private.deployment_environment() returns jsonb language sql security definer set search_path='' as $$
 select jsonb_build_object('schemaVersion',1,'instanceId',b.instance_id,'dataEnvironment',b.data_environment,
  'billingMode',f.mode,'paymentsEnabled',b.data_environment='sandbox' and f.mode='sandbox','livePaymentsReady',false)
 from private.deployment_data_binding b cross join private.financial_runtime f where b.singleton and f.singleton;
$$;
revoke all on function private.guard_data_binding(),private.bind_live_environment(),private.guard_financial_runtime_environment(),
 private.assert_demo_environment(),private.guard_demo_environment(),private.deployment_environment() from public,anon,authenticated,service_role;
-- Read-only project identity contains no users, credentials, balances or PII.
grant execute on function private.deployment_environment() to anon,authenticated,service_role;
create function public.deployment_environment() returns jsonb language sql security invoker set search_path='' as $$select private.deployment_environment()$$;
revoke all on function public.deployment_environment() from public,anon,authenticated,service_role;
grant execute on function public.deployment_environment() to anon,authenticated,service_role;
notify pgrst,'reload schema';
CREATE OR REPLACE FUNCTION private.payout_summary(_owner uuid)
 RETURNS jsonb
 LANGUAGE sql
 SET search_path TO ''
AS $function$
 with earnings as (select coalesce(sum(round((p.amount-p.platform_fee)*100)::bigint),0) as released
  from private.lesson_funds f join public.payments p on p.id=f.payment_id
  where p.payee_id=_owner and p.status='paid' and p.financial_environment='sandbox' and f.state='released'),
 payouts as (select coalesce(sum(amount_cents) filter(where status='paid'),0) as paid,
  coalesce(sum(amount_cents) filter(where status in ('queued','processing','awaiting_confirmation')),0) as pending
  from private.payout_requests where owner=_owner and environment='sandbox')
 select jsonb_build_object('environment',(select data_environment from private.deployment_data_binding where singleton),'liveReady',false,'enabled',(select mode='sandbox' from private.financial_runtime where singleton),
  'minimumCents',10000,'releasedCents',released,'paidCents',paid,'pendingCents',pending,
  'availableCents',greatest(0,released-paid-pending),'deficitCents',greatest(0,paid+pending-released)) from earnings cross join payouts;
$function$
;
CREATE OR REPLACE FUNCTION public.my_tutor_earnings_statement(_from date, _to date)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  actor uuid := private.billing_account();
  issued timestamptz := statement_timestamp();
  period_start timestamptz;
  period_end timestamptz;
  result jsonb;
begin
  if (select data_environment from private.deployment_data_binding where singleton)<>'sandbox' then
    raise exception 'Income statements become available when verified live payments are enabled.' using errcode='PT503';
  end if;
  perform private.assert_platform_available();
  if not exists(select 1 from public.profiles where id=actor and role='tutor') then
    raise exception 'Use your own tutor account to download an earnings statement.' using errcode='42501';
  end if;
  if _from is null or _to is null or not isfinite(_from) or not isfinite(_to)
    or _from > _to or _to > (issued at time zone 'Africa/Johannesburg')::date
    or date_trunc('month',_to::timestamp) >= date_trunc('month',_from::timestamp) + interval '12 months' then
    raise exception 'Choose a valid statement period of up to 12 calendar months ending today or earlier.' using errcode='22023';
  end if;
  period_start := _from::timestamp at time zone 'Africa/Johannesburg';
  period_end := least((_to+1)::timestamp at time zone 'Africa/Johannesburg', issued);

  with ledger as materialized (
    select coalesce(f.settled_at,p.paid_at,p.created_at) as recorded_at,
      round(p.amount*100)::bigint as gross_cents,
      round(p.platform_fee*100)::bigint as fee_cents,
      round((p.amount-p.platform_fee)*100)::bigint as net_cents,
      0::bigint as payout_cents, f.settled_at is null as estimated_date
    from public.payments p join private.lesson_funds f on f.payment_id=p.id
    where p.payee_id=actor and p.status='paid' and p.currency='ZAR' and f.state='released'
      and coalesce(f.settled_at,p.paid_at,p.created_at) < period_end
    union all
    select created_at,0,0,0,amount_cents,false from private.billing_events
    where owner=actor and kind='payout' and status='succeeded' and created_at<period_end
  ), summary as (
    select
      coalesce(sum(net_cents-payout_cents) filter(where recorded_at<period_start),0) as opening_cents,
      coalesce(sum(gross_cents) filter(where recorded_at>=period_start),0) as gross_cents,
      coalesce(sum(fee_cents) filter(where recorded_at>=period_start),0) as fee_cents,
      coalesce(sum(net_cents) filter(where recorded_at>=period_start),0) as net_cents,
      coalesce(sum(payout_cents) filter(where recorded_at>=period_start),0) as payout_cents,
      coalesce(sum(net_cents-payout_cents),0) as closing_cents,
      count(*) filter(where estimated_date) as estimated_release_dates
    from ledger
  ), months as (
    select generate_series(date_trunc('month',_from::timestamp),date_trunc('month',_to::timestamp),interval '1 month') as month
  ), monthly as (
    select m.month,
      coalesce(sum(l.gross_cents),0) as gross_cents,
      coalesce(sum(l.fee_cents),0) as fee_cents,
      coalesce(sum(l.net_cents),0) as net_cents,
      coalesce(sum(l.payout_cents),0) as payout_cents
    from months m left join ledger l on l.recorded_at>=greatest(period_start,m.month at time zone 'Africa/Johannesburg')
      and l.recorded_at<least(period_end,(m.month+interval '1 month') at time zone 'Africa/Johannesburg')
    group by m.month
  ), balances as (
    select monthly.*, summary.opening_cents+sum(monthly.net_cents-monthly.payout_cents) over(order by month) as closing_cents
    from monthly cross join summary
  )
  select jsonb_build_object(
    'reference','AGS-'||to_char(issued at time zone 'Africa/Johannesburg','YYYYMMDDHH24MISS')||'-'||upper(substr(md5(actor::text||_from::text||_to::text||issued::text),1,8)),
    'issued_at',issued,'from',_from,'to',_to,'currency','ZAR','simulation',true,
    'holder',(select jsonb_build_object('account_id',id,'name',nullif(btrim(concat_ws(' ',first_name,last_name)),''),
      'email',email,'location',nullif(btrim(location),''),'member_since',created_at)
      from public.profiles where id=actor),
    'issuer',(select jsonb_build_object('operator',operator_name,'email',email,'phone',phone,
      'address',nullif(btrim(business_address),''),'registration',nullif(btrim(registration_number),''))
      from public.site_contact_settings where id),
    'summary',to_jsonb(summary),
    'months',(select jsonb_agg(jsonb_build_object('month',month::date,'gross_cents',gross_cents,'fee_cents',fee_cents,
      'net_cents',net_cents,'payout_cents',payout_cents,'closing_cents',closing_cents) order by month) from balances)
  ) into result from summary;
  return result;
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
