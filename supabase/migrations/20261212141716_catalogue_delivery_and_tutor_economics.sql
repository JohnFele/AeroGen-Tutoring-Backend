-- JOH-37/38. Read projections only: no price publication, charge or contract rewrite.
create function private.membership_delivery_manifest() returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('features',coalesce((select jsonb_object_agg(key,coalesce((private.feature_policy(key)->>'ready')::boolean,false)) from unnest(array[
 'booking.recurring.weekly','booking.recurring.daily','booking.recurring.monthly','learning.analysis.subject','learning.analysis.comparison',
 'learning.checklist','learning.examPlanner','learning.report.monthly','learning.report.flexible','learning.report.scheduled',
 'tutor.templates','tutor.templates.bulk','tutor.analytics.monthly','tutor.analytics.comparison','tutor.report.individual','tutor.report.scheduled']) key),'{}'),
 'library',coalesce((select jsonb_object_agg(tier,exists(select 1 from private.tutor_library_items i where i.minimum_tier=tier and i.status='published' and i.audience='tutors')) from unnest(array['free','pro','premium']) tier),'{}'));
$$;
revoke all on function private.membership_delivery_manifest() from public,anon,authenticated,service_role;
create or replace function private.public_membership_catalogue() returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('version',c.version,'publishedAt',c.published_at,'model',c.payload->>'model',
 'checkoutMode',a.software_checkout_mode,'approvedBaseline',null,'delivery',private.membership_delivery_manifest(),
 'plans',(select jsonb_agg(to_jsonb(p) order by p.audience,p.price_cents,p.id) from private.billing_plans p where p.catalogue_id=c.id))
 from private.membership_catalogue_current a join private.membership_catalogues c on c.id=a.catalogue_id;
$$;

create function private.my_tutor_commission_economics() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare actor uuid:=private.billing_account();checked timestamptz:=statement_timestamp();environment text;terms jsonb;result jsonb;
begin
 perform private.assert_platform_available();
 if not exists(select 1 from public.profiles where id=actor and role='tutor') then raise exception 'Use your own tutor account to view commission and income records.' using errcode='42501';end if;
 select data_environment into environment from private.deployment_data_binding where singleton;
 terms:=private.feature_snapshot_base(actor);
 with ledger as materialized (
  select p.id,b.id booking_id,b.starts_at,f.state,p.status,b.status booking_status,
  coalesce(f.funded_at,p.paid_at,p.created_at) funded_at,
  round(p.amount*100)::bigint gross_cents,round(p.platform_fee*100)::bigint fee_cents,
  round((p.amount-p.platform_fee)*100)::bigint net_cents,f.funded_commission_bps,
  date_trunc('month',b.starts_at at time zone 'Africa/Johannesburg')=date_trunc('month',checked at time zone 'Africa/Johannesburg') in_month
  from public.payments p join private.lesson_funds f on f.payment_id=p.id join public.bookings b on b.id=f.booking_id
  where p.payee_id=actor and b.tutor_id=actor and p.currency='ZAR' and p.financial_environment=environment
 ), valid as materialized (
  select * from ledger where status='paid' and state in('held','released','disputed') and booking_status not in('cancelled','declined')
 ), qualifying as materialized (
  select * from valid where state='released' and funded_at>=checked-interval '30 days' and funded_at<=checked
 ), totals as (
  select coalesce(sum(net_cents) filter(where state='held'),0) held,
   coalesce(sum(net_cents) filter(where state='released'),0) released,
   coalesce(sum(net_cents) filter(where state='disputed'),0) disputed,
   coalesce(sum(net_cents) filter(where state='held' and in_month),0) month_held,
   coalesce(sum(net_cents) filter(where state='released' and in_month),0) month_released
  from valid
 ), period as (
  select count(*) count,coalesce(sum(gross_cents),0) gross,coalesce(sum(fee_cents),0) fees from qualifying
 ), subscriptions as (
  select coalesce(sum(amount_cents),0) paid from private.billing_events where owner=actor and financial_environment=environment
  and kind in('subscription','renewal') and status='succeeded' and created_at>=checked-interval '30 days' and created_at<=checked
 ), offers as (
  select p.*,coalesce((select sum(round(q.gross_cents::numeric*p.fee_bps/10000)) from qualifying q),0)::bigint commission
  from private.billing_plans p where p.audience='tutor' and p.catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)
 ), comparisons as (
  select jsonb_agg(jsonb_build_object('id',o.id,'name',o.name,'tier',o.tier,'commissionBps',o.fee_bps,'subscriptionFeeCents',o.price_cents,
   'grossCents',period.gross,'commissionCents',o.commission,'netAfterFeeCents',period.gross-o.commission-o.price_cents,
   'differenceVsFreeCents',coalesce((select commission+price_cents from offers where tier='free' limit 1),0)-o.commission-o.price_cents) order by o.price_cents,o.id) rows
  from offers o cross join period where period.count>0
 )
 select jsonb_build_object('ownerId',actor,'serverTime',checked,'environment',environment,'financialMode',(select mode from private.financial_runtime where singleton),
  'financial',terms->'financial','software',terms->'features',
  'totals',jsonb_build_object('heldCents',totals.held,'releasedCents',totals.released,'disputedCents',totals.disputed,'monthlyHeldCents',totals.month_held,'monthlyReleasedCents',totals.month_released),
  'period',jsonb_build_object('from',checked-interval '30 days','to',checked,'qualifyingCount',period.count,'grossCents',period.gross,
   'historicalCommissionCents',period.fees,'subscriptionFeesPaidCents',subscriptions.paid,'netAfterPaidFeesCents',period.gross-period.fees-subscriptions.paid),
  'comparisons',coalesce(comparisons.rows,'[]'::jsonb),'historyCount',(select count(*) from ledger),
  'history',coalesce((select jsonb_agg(to_jsonb(h) order by funded_at desc,id desc) from (select id,booking_id,funded_at,state,status,gross_cents,fee_cents,net_cents,funded_commission_bps from ledger order by funded_at desc,id desc limit 50)h),'[]'::jsonb))
 into result from totals cross join period cross join subscriptions cross join comparisons;
 return result;
end;$$;
create function public.my_tutor_commission_economics() returns jsonb language sql security invoker set search_path='' as $$select private.my_tutor_commission_economics();$$;
revoke all on function private.my_tutor_commission_economics(),public.my_tutor_commission_economics() from public,anon,authenticated,service_role;
grant execute on function private.my_tutor_commission_economics(),public.my_tutor_commission_economics() to authenticated;
-- Existing income statements remain Free; isolate read-only historical rows too.
do $$declare definition text;begin
 if to_regprocedure('public.my_tutor_earnings_statement(date,date)') is not null then
  select pg_get_functiondef('public.my_tutor_earnings_statement(date,date)'::regprocedure) into definition;
  if position('p.financial_environment' in definition)=0 then
   if position('where p.payee_id=actor' in definition)=0 then raise exception 'Review current statement ledger before adding environment scope.';end if;
   definition:=replace(definition,'where p.payee_id=actor','where p.financial_environment=(select data_environment from private.deployment_data_binding where singleton) and p.payee_id=actor');
   definition:=replace(definition,'where owner=actor and kind=''payout''','where financial_environment=(select data_environment from private.deployment_data_binding where singleton) and owner=actor and kind=''payout''');
   execute definition;
  end if;
 end if;
end;$$;
notify pgrst,'reload schema';
