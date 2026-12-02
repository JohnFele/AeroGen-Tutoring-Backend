-- JOH-14: tuition is funded independently of software membership.
-- All provider operations remain sandbox-only; historical money is never repriced.
create table private.lesson_credit_lots(
 id uuid primary key default gen_random_uuid(),source_event_id uuid not null unique references private.billing_events(id) on delete restrict,
 owner uuid not null references public.profiles(id) on delete restrict,units integer not null check(units>0),
 allowance_cents integer not null check(allowance_cents>0),max_duration integer not null check(max_duration>0),
 environment text not null check(environment in ('sandbox','live','legacy_unverified')),created_at timestamptz not null
);
create index lesson_credit_lots_owner on private.lesson_credit_lots(owner,environment,created_at,id);
alter table private.lesson_funds add column credit_lot_id uuid references private.lesson_credit_lots(id) on delete restrict,
 add column credit_value_cents integer not null default 0 check(credit_value_cents>=0),
 add column funded_commission_bps integer check(funded_commission_bps between 0 and 10000),add column funded_at timestamptz;
create index lesson_funds_credit_lot on private.lesson_funds(credit_lot_id,state) where credit_lot_id is not null;
insert into private.lesson_credit_lots(source_event_id,owner,units,allowance_cents,max_duration,environment,created_at)
 select id,owner,lesson_credits_awarded,private.lesson_credit_allowance_cents(),60,financial_environment,created_at
 from private.billing_events where status='succeeded' and lesson_credits_awarded>0;
-- Associate existing outstanding debits without inventing missing purchases.
do $$declare debit record; lot uuid;begin
 for debit in select f.booking_id,p.payer_id,p.financial_environment from private.lesson_funds f join public.payments p on p.id=f.payment_id
  where f.source='package' and f.state<>'refunded' order by p.created_at,p.id loop
  select l.id into lot from private.lesson_credit_lots l where l.owner=debit.payer_id and l.environment=debit.financial_environment
   and l.units>(select count(*) from private.lesson_funds f where f.credit_lot_id=l.id and f.state<>'refunded') order by l.created_at,l.id limit 1;
  if lot is not null then update private.lesson_funds set credit_lot_id=lot where booking_id=debit.booking_id;end if;
 end loop;
end$$;
update private.lesson_funds f set credit_value_cents=case when f.source='package' then greatest(0,round(p.amount*100)::integer-f.top_up_cents) else 0 end,
 funded_commission_bps=case when p.paid_at is not null or p.status in ('paid','refunded','partially_refunded') then round(p.platform_fee/p.amount*10000)::integer end,funded_at=p.paid_at
 from public.payments p where p.id=f.payment_id;
create function private.record_lesson_credit_lot() returns trigger language plpgsql set search_path='' as $$begin
 if new.status='succeeded' and new.lesson_credits_awarded>0 then
  insert into private.lesson_credit_lots(source_event_id,owner,units,allowance_cents,max_duration,environment,created_at)
   values(new.id,new.owner,new.lesson_credits_awarded,private.lesson_credit_allowance_cents(),60,new.financial_environment,new.created_at);
 end if;return new;
end$$;
create trigger purchased_credit_contract after insert on private.billing_events for each row execute function private.record_lesson_credit_lot();
create function private.immutable_lesson_record() returns trigger language plpgsql set search_path='' as $$begin
 raise exception 'Financial attestations and purchased credit terms are immutable.' using errcode='42501';end$$;
create trigger lesson_credit_lot_immutable before update or delete on private.lesson_credit_lots for each row execute function private.immutable_lesson_record();
create or replace function private.lesson_credit_balance(_student uuid) returns jsonb language sql stable set search_path='' as $$
 with purchases as(select coalesce(sum(units),0) purchased from private.lesson_credit_lots where owner=_student
  and environment=(select data_environment from private.deployment_data_binding where singleton)),
 usage as(select count(*) filter(where f.state in ('held','disputed')) reserved,count(*) filter(where f.state='released') used,
  count(*) filter(where f.state='refunded') restored from private.lesson_funds f join public.payments p on p.id=f.payment_id
  where p.payer_id=_student and f.source='package' and p.financial_environment=(select data_environment from private.deployment_data_binding where singleton))
 select jsonb_build_object('purchased',purchased,'reserved',reserved,'used',used,'restored',restored,'available',greatest(purchased-reserved-used,0)) from purchases,usage;
$$;
create function private.available_lesson_credits(_owner uuid) returns table(id uuid,allowance_cents integer,max_duration integer,available bigint,created_at timestamptz)
 language sql stable set search_path='' as $$
 with remaining as(select l.id,l.allowance_cents,l.max_duration,greatest(0,l.units-count(f.booking_id)) raw_available,l.created_at from private.lesson_credit_lots l
 left join private.lesson_funds f on f.credit_lot_id=l.id and f.state<>'refunded'
 where l.owner=_owner and l.environment=(select data_environment from private.deployment_data_binding where singleton)
 group by l.id having l.units>count(f.booking_id)),unallocated as(
 select count(*) debt from private.lesson_funds f join public.payments p on p.id=f.payment_id
 where p.payer_id=_owner and f.source='package' and f.state<>'refunded' and f.credit_lot_id is null
 and p.financial_environment=(select data_environment from private.deployment_data_binding where singleton)),adjusted as(
 select remaining.*,greatest(0,raw_available-greatest(0,debt-coalesce(sum(raw_available) over(order by created_at,id rows between unbounded preceding and 1 preceding),0)))::bigint available
 from remaining,unallocated)
 select id,allowance_cents,max_duration,available,created_at from adjusted where available>0 and (private.lesson_credit_balance(_owner)->>'available')::bigint>0;
$$;
create function private.lesson_credit_terms(_owner uuid) returns jsonb language sql stable set search_path='' as $$
 select coalesce(jsonb_agg(to_jsonb(terms) order by allowance_cents desc,max_duration desc),'[]'::jsonb)
 from(select allowance_cents,max_duration,sum(available)::bigint available from private.available_lesson_credits(_owner) group by allowance_cents,max_duration) terms;
$$;
create function private.lock_lesson_funding(_booking uuid) returns public.bookings language plpgsql set search_path='' as $$
 declare lesson public.bookings;begin
 select * into lesson from public.bookings where id=_booking;if lesson.id is null then raise exception 'This lesson is unavailable.' using errcode='PT404';end if;
 perform private.lock_booking_participants(lesson.student_id,lesson.tutor_id);
 select * into strict lesson from public.bookings where id=_booking for update;
 perform private.billing_lock(least(lesson.student_id,lesson.tutor_id));perform private.billing_lock(greatest(lesson.student_id,lesson.tutor_id));return lesson;
end$$;
create table private.lesson_checkout_quotes(
 id uuid primary key default gen_random_uuid(),owner uuid not null references public.profiles(id) on delete restrict,
 booking_id uuid not null references public.bookings(id) on delete restrict,source text not null check(source in ('checkout','package')),
 price_cents integer not null check(price_cents>0),credit_cents integer not null check(credit_cents>=0),cash_cents integer not null check(cash_cents>=0),
 commission_bps integer not null check(commission_bps between 0 and 10000),credit_lot_id uuid references private.lesson_credit_lots(id),
 existing_payment_id uuid references public.payments(id),snapshot jsonb not null,environment text not null check(environment in ('sandbox','live')),
 created_at timestamptz not null default clock_timestamp(),expires_at timestamptz not null,
 state text not null default 'open' check(state in ('open','consumed')),result_event_id uuid references private.billing_events(id),
 check(price_cents=credit_cents+cash_cents),check(expires_at>created_at)
);
create index lesson_quotes_owner on private.lesson_checkout_quotes(owner,created_at desc);
create index lesson_quotes_open on private.lesson_checkout_quotes(booking_id,owner,source,expires_at desc) where state='open';
create table private.lesson_provider_receipts(
 id uuid primary key default gen_random_uuid(),subject_id uuid not null,booking_id uuid not null references public.bookings(id),
 owner uuid not null references public.profiles(id),kind text not null check(kind in ('charge','refund','credit')),attempt integer not null check(attempt>0),
 amount_cents integer not null check(amount_cents>=0),currency text not null default 'ZAR' check(currency='ZAR'),
 environment text not null default 'sandbox' check(environment='sandbox'),outcome text not null check(outcome in ('succeeded','failed')),
 provider_reference text not null unique,created_at timestamptz not null default clock_timestamp(),unique(kind,subject_id,attempt)
);
create unique index one_verified_lesson_charge on private.lesson_provider_receipts(booking_id) where kind in ('charge','credit') and outcome='succeeded';
create unique index one_verified_lesson_refund on private.lesson_provider_receipts(booking_id) where kind='refund' and outcome='succeeded';
create index lesson_receipts_owner on private.lesson_provider_receipts(owner,created_at desc);
create index lesson_receipts_booking on private.lesson_provider_receipts(booking_id,created_at desc);
create trigger lesson_provider_receipt_immutable before update or delete on private.lesson_provider_receipts for each row execute function private.immutable_lesson_record();
create function private.guard_lesson_quote() returns trigger language plpgsql set search_path='' as $$begin
 if to_jsonb(new)-'state'-'result_event_id' is distinct from to_jsonb(old)-'state'-'result_event_id'
  or old.state='consumed' and new is distinct from old then raise exception 'Reviewed lesson quotes are immutable.' using errcode='42501';end if;return new;end$$;
create trigger lesson_quote_immutable before update on private.lesson_checkout_quotes for each row execute function private.guard_lesson_quote();
create function private.lesson_quote_projection(q private.lesson_checkout_quotes) returns jsonb language sql set search_path='' as $$
 select jsonb_build_object('id',q.id,'bookingId',q.booking_id,'source',q.source,'priceCents',q.price_cents,'creditCents',q.credit_cents,
 'cashDueCents',q.cash_cents,'commissionBps',q.commission_bps,'expiresAt',q.expires_at,'state',q.state,'receiptId',q.result_event_id,
 'rateCents',q.snapshot->'rateCents','duration',q.snapshot->'duration','teachingMode',q.snapshot->'teachingMode','reservedCredit',q.existing_payment_id is not null);
$$;
create function private.build_lesson_quote(_booking uuid,_source text,_owner uuid,_accepting boolean default false) returns private.lesson_checkout_quotes
 language plpgsql set search_path='' as $$
 declare lesson public.bookings;payment public.payments;funds private.lesson_funds;lot record;quote private.lesson_checkout_quotes;
 credit integer:=0;price integer;fee integer;checked timestamptz;available_lot uuid;
 begin
 perform private.assert_platform_available();lesson:=private.lock_lesson_funding(_booking);checked:=clock_timestamp();
 if lesson.student_id<>_owner then raise exception 'Only the student on this lesson can pay.' using errcode='42501';end if;
 if _source is null or _source not in ('checkout','package') then raise exception 'Choose a lesson payment method.' using errcode='22023';end if;
 if lesson.status<>(case when _accepting then 'pending' else 'confirmed' end) or lesson.starts_at<=checked then
  raise exception 'Fund an accepted lesson before it starts.' using errcode='PT409';end if;
 perform private.assert_subscription_ready(_owner);
 if private.feature_snapshot_base(lesson.tutor_id)#>>'{readiness,tutorApproved}'<>'true' then raise exception 'This tutor must be approved before a lesson can be funded.' using errcode='42501';end if;
 price:=round(lesson.total_amount*100)::integer;fee:=(private.feature_snapshot_base(lesson.tutor_id)#>>'{financial,commissionBps}')::integer;
 if price is null or price<=0 or lesson.hourly_rate is null or lesson.hourly_rate<=0 or lesson.currency<>'ZAR' then
  raise exception 'This lesson has no valid agreed price. Ask the tutor for a new request.' using errcode='PT409';end if;
 select * into payment from public.payments where booking_id=lesson.id;
 if payment.id is not null then
  select * into funds from private.lesson_funds where booking_id=lesson.id;
  if payment.status<>'pending' or funds.state<>'held' or funds.source<>'package' or funds.top_up_cents<=0 then
   raise exception 'This lesson already has a funding result.' using errcode='PT409';end if;
  if _source<>'package' then raise exception 'A credit is already reserved. Review the remaining balance.' using errcode='PT409';end if;
  credit:=price-funds.top_up_cents;available_lot:=funds.credit_lot_id;
 elsif _source='package' then
  select * into lot from private.available_lesson_credits(_owner) where max_duration>=lesson.duration_minutes order by allowance_cents desc,created_at,id limit 1;
  if lot.id is null then raise exception 'No purchased credit covers this duration. You can pay the full lesson price.' using errcode='PT409';end if;
  credit:=least(price,lot.allowance_cents);available_lot:=lot.id;
 end if;
 select * into quote from private.lesson_checkout_quotes q where q.owner=_owner and q.booking_id=_booking and q.source=_source
  and q.price_cents=price and q.credit_cents=credit and q.commission_bps=fee and q.existing_payment_id is not distinct from payment.id
  and q.credit_lot_id is not distinct from available_lot and q.state='open' and q.expires_at>checked order by q.created_at desc limit 1;
 if quote.id is not null then return quote;end if;
 if(select count(*) from private.lesson_checkout_quotes where owner=_owner and created_at>checked-interval '15 minutes')>=40 then raise exception 'Too many checkout reviews. Please wait before trying again.' using errcode='PT429';end if;
 insert into private.lesson_checkout_quotes(owner,booking_id,source,price_cents,credit_cents,cash_cents,commission_bps,credit_lot_id,existing_payment_id,snapshot,environment,expires_at)
 values(_owner,_booking,_source,price,credit,price-credit,fee,available_lot,payment.id,
 jsonb_build_object('rateCents',round(lesson.hourly_rate*100)::integer,'duration',lesson.duration_minutes,'teachingMode',lesson.teaching_mode),
 (select data_environment from private.deployment_data_binding where singleton),least(checked+interval '15 minutes',lesson.starts_at)) returning * into quote;
 return quote;
end$$;
create function private.quote_lesson_checkout(_booking uuid,_source text) returns jsonb language plpgsql security definer set search_path='' as $$
 declare actor uuid:=private.billing_account();quote private.lesson_checkout_quotes;begin
 if not exists(select 1 from public.bookings where id=_booking and student_id=actor) then raise exception 'This lesson is unavailable.' using errcode='PT404';end if;
 quote:=private.build_lesson_quote(_booking,_source,actor);return jsonb_build_object('ownerId',actor,'serverTime',clock_timestamp(),'quote',private.lesson_quote_projection(quote));end$$;
create function private.sandbox_lesson_receipt(_subject uuid,_booking uuid,_owner uuid,_kind text,_attempt integer,_cents integer)
 returns private.lesson_provider_receipts language plpgsql set search_path='' as $$
 declare receipt private.lesson_provider_receipts;outcome text;begin
 perform private.assert_sandbox_finance();select * into receipt from private.lesson_provider_receipts where subject_id=_subject and kind=_kind and attempt=_attempt;
 if receipt.id is not null then
  if row(receipt.booking_id,receipt.owner,receipt.amount_cents) is distinct from row(_booking,_owner,_cents) then raise exception 'Provider idempotency conflict.' using errcode='PT409';end if;return receipt;end if;
 outcome:=case when _kind='credit' or _cents=0 then 'succeeded' when _kind='refund' then (select sandbox_refund_result from private.financial_runtime where singleton)
  else case when private.sandbox_charge_succeeds() then 'succeeded' else 'failed' end end;
 insert into private.lesson_provider_receipts(subject_id,booking_id,owner,kind,attempt,amount_cents,outcome,provider_reference)
 values(_subject,_booking,_owner,_kind,_attempt,_cents,outcome,'sandbox-lesson-'||gen_random_uuid()::text) returning * into receipt;return receipt;
end$$;
alter table private.financial_runtime add column sandbox_refund_result text not null default 'succeeded' check(sandbox_refund_result in ('succeeded','failed'));
create function private.lesson_booking_projection(_booking uuid,_actor uuid) returns jsonb language sql stable set search_path='' as $$
 select to_jsonb(b)||private.lesson_billing_summary(b.id,_actor) from public.bookings b where b.id=_booking and _actor in (b.student_id,b.tutor_id);
$$;
create function private.lesson_funding_result(_owner uuid,_event uuid) returns jsonb language sql set search_path='' as $$
 select jsonb_build_object('ownerId',_owner,'id',e.id,'status',e.status,'amount_cents',e.amount_cents,
 'booking',private.lesson_booking_projection(split_part(e.target,':',1)::uuid,_owner),
 'payment',(select to_jsonb(p) from public.payments p where p.booking_id=split_part(e.target,':',1)::uuid),
 'billing',public.my_account_billing()) from private.billing_events e where e.id=_event and e.owner=_owner;
$$;
create function private.confirm_lesson_quote(_booking uuid,_id uuid,_request uuid) returns jsonb language plpgsql security definer set search_path='' as $$
 declare actor uuid:=private.billing_account();quote private.lesson_checkout_quotes;lesson public.bookings;payment public.payments;funds private.lesson_funds;
 receipt private.lesson_provider_receipts;existing private.billing_events;event_id uuid;fee integer;checked timestamptz;
 begin
 select booking_id into lesson.id from private.lesson_checkout_quotes where id=_id and owner=actor and booking_id=_booking;
 if lesson.id is null then raise exception 'This lesson quote is unavailable.' using errcode='PT404';end if;
 lesson:=private.lock_lesson_funding(lesson.id);select * into strict quote from private.lesson_checkout_quotes where id=_id and owner=actor for update;
 if _request is null then raise exception 'A request key is required.' using errcode='22023';end if;
 select * into existing from private.billing_events where owner=actor and request_id=_request;
 if existing.id is not null and existing.id is distinct from quote.result_event_id then raise exception 'This request key belongs to a different action.' using errcode='PT409';end if;
 if quote.result_event_id is not null then return private.lesson_funding_result(actor,quote.result_event_id);end if;
 checked:=clock_timestamp();
 if quote.expires_at<=checked or lesson.starts_at<=checked or lesson.status<>'confirmed' then raise exception 'This checkout expired or the lesson changed. Review it again.' using errcode='PT409';end if;
 perform private.assert_subscription_ready(actor);
 if private.feature_snapshot_base(lesson.tutor_id)#>>'{readiness,tutorApproved}'<>'true' then raise exception 'The tutor must be approved before payment.' using errcode='42501';end if;
 fee:=(private.feature_snapshot_base(lesson.tutor_id)#>>'{financial,commissionBps}')::integer;
 if fee<>quote.commission_bps or round(lesson.total_amount*100)::integer<>quote.price_cents then raise exception 'The funding terms changed. Review a fresh quote.' using errcode='PT409';end if;
 select * into payment from public.payments where booking_id=lesson.id;
 if payment.id is distinct from quote.existing_payment_id then raise exception 'The funding method changed. Review the lesson again.' using errcode='PT409';end if;
 if payment.id is not null then
  select * into funds from private.lesson_funds where booking_id=lesson.id;
  if payment.status<>'pending' or funds.state<>'held' or funds.top_up_cents<>quote.cash_cents then raise exception 'This lesson already has a payment result.' using errcode='PT409';end if;
 elsif quote.source='package' and not exists(select 1 from private.available_lesson_credits(actor) where id=quote.credit_lot_id and max_duration>=lesson.duration_minutes) then
  raise exception 'That credit was used by another lesson. Review the available payment options.' using errcode='PT409';
 end if;
 receipt:=private.sandbox_lesson_receipt(quote.id,lesson.id,actor,case when quote.cash_cents=0 then 'credit' else 'charge' end,1,quote.cash_cents);
 if receipt.created_at>=quote.expires_at then raise exception 'The quote expired before payment was confirmed.' using errcode='PT409';end if;
 insert into private.billing_events(owner,request_id,kind,target,amount_cents,status,financial_environment)
 values(actor,_request,'lesson',lesson.id::text||':'||quote.source,quote.cash_cents,receipt.outcome,quote.environment) returning id into event_id;
 if receipt.outcome='succeeded' then
  if payment.id is null then
   insert into public.payments(booking_id,payer_id,payee_id,provider,provider_reference,status,amount,platform_fee,paid_at)
   values(lesson.id,actor,lesson.tutor_id,'demo',receipt.provider_reference,'paid',quote.price_cents/100.0,round(quote.price_cents*fee/10000.0)/100,receipt.created_at) returning * into payment;
   insert into private.lesson_funds(booking_id,payment_id,source,credit_lot_id,credit_value_cents,top_up_cents,funded_commission_bps,funded_at)
   values(lesson.id,payment.id,quote.source,quote.credit_lot_id,quote.credit_cents,case when quote.source='package' then quote.cash_cents else 0 end,fee,receipt.created_at);
  else
   update public.payments set status='paid',provider_reference=receipt.provider_reference,paid_at=receipt.created_at,platform_fee=round(quote.price_cents*fee/10000.0)/100 where id=payment.id;
   update private.lesson_funds set funded_commission_bps=fee,funded_at=receipt.created_at where booking_id=lesson.id;
  end if;
  perform private.bump_workspace(actor);perform private.bump_workspace(lesson.tutor_id);
 end if;
 update private.lesson_checkout_quotes set state='consumed',result_event_id=event_id where id=quote.id;
 return private.lesson_funding_result(actor,event_id);
end$$;
create function public.quote_my_lesson_checkout(_booking uuid,_source text) returns jsonb language sql security invoker set search_path='' as $$select private.quote_lesson_checkout(_booking,_source)$$;
create function public.confirm_lesson_checkout(_booking uuid,_quote uuid,_request uuid) returns jsonb language sql security invoker set search_path='' as $$select private.confirm_lesson_quote(_booking,_quote,_request)$$;
-- Block older clients that submit an unreviewed source/outcome combination.
create or replace function public.checkout_booking(_booking uuid,_source text,_succeeds boolean,_request uuid) returns jsonb language plpgsql set search_path='' as $$begin
 raise exception 'Review a server-issued lesson quote before confirming payment.' using errcode='PT409';end$$;
create or replace function public.respond_to_tutoring_booking(_booking uuid,_action text) returns text language plpgsql security definer set search_path='' as $$
 declare actor uuid:=auth.uid();lesson public.bookings;lot record;quote private.lesson_checkout_quotes;payment_id uuid;receipt private.lesson_provider_receipts;event_id uuid;begin
 if actor is null then raise exception 'Sign-in required.' using errcode='42501';end if;
 lesson:=private.lock_lesson_funding(_booking);
 if actor not in (lesson.student_id,lesson.tutor_id) then raise exception 'This booking is unavailable.' using errcode='42501';end if;
 if _action='complete' then return public.confirm_lesson_outcome(_booking,true,'');end if;
 if _action='cancel' and lesson.status='confirmed' and lesson.starts_at<clock_timestamp()+interval '2 hours' then raise exception 'Online cancellation closes two hours before the lesson. Contact support if you need help.' using errcode='PT409';end if;
 if _action='accept' and lesson.status='pending' then
  if actor=coalesce(lesson.proposed_by,lesson.student_id) then raise exception 'The other participant must respond.' using errcode='42501';end if;
  if not private.booking_tutor_visible(lesson.tutor_id,actor) or not private.booking_pair_allowed(lesson.tutor_id,lesson.student_id)
   or not private.booking_time_open(lesson.tutor_id,lesson.student_id,lesson.starts_at,lesson.duration_minutes) then raise exception 'This time no longer matches both schedules.' using errcode='PT409';end if;
  select * into lot from private.available_lesson_credits(lesson.student_id) where max_duration>=lesson.duration_minutes order by allowance_cents desc,created_at,id limit 1;
  if lot.id is not null then
   quote:=private.build_lesson_quote(lesson.id,'package',lesson.student_id,true);
   perform private.assert_sandbox_finance();
   if quote.cash_cents=0 then
    receipt:=private.sandbox_lesson_receipt(quote.id,lesson.id,lesson.student_id,'credit',1,0);
    insert into private.billing_events(owner,request_id,kind,target,amount_cents,status,financial_environment)
    values(lesson.student_id,quote.id,'lesson',lesson.id::text||':package',0,'succeeded',quote.environment) returning id into event_id;
   end if;
   insert into public.payments(booking_id,payer_id,payee_id,provider,provider_reference,status,amount,platform_fee,paid_at)
   values(lesson.id,lesson.student_id,lesson.tutor_id,'demo',coalesce(receipt.provider_reference,'reserved-credit-'||quote.id),
    case when quote.cash_cents=0 then 'paid' else 'pending' end,quote.price_cents/100.0,
    case when quote.cash_cents=0 then round(quote.price_cents*quote.commission_bps/10000.0)/100 else 0 end,receipt.created_at) returning id into payment_id;
   insert into private.lesson_funds(booking_id,payment_id,source,credit_lot_id,credit_value_cents,top_up_cents,funded_commission_bps,funded_at)
   values(lesson.id,payment_id,'package',quote.credit_lot_id,quote.credit_cents,quote.cash_cents,case when quote.cash_cents=0 then quote.commission_bps end,receipt.created_at);
   update private.lesson_checkout_quotes set state='consumed',result_event_id=event_id where id=quote.id;
  end if;
 end if;
 return public.respond_to_booking_legacy(_booking,_action);
end$$;
create table private.lesson_refunds(
 id uuid primary key default gen_random_uuid(),booking_id uuid not null unique references public.bookings(id),
 payment_id uuid not null unique references public.payments(id),owner uuid not null references public.profiles(id),
 amount_cents integer not null check(amount_cents>=0),environment text not null check(environment in ('sandbox','live','legacy_unverified')),
 state text not null default 'pending' check(state in ('pending','succeeded')),attempts integer not null default 0,
 next_attempt_at timestamptz default clock_timestamp(),last_error text,created_at timestamptz not null default clock_timestamp(),settled_at timestamptz
);
create index lesson_refunds_due on private.lesson_refunds(next_attempt_at,booking_id) where state='pending';
create index lesson_refunds_owner on private.lesson_refunds(owner,created_at desc);
create function private.guard_lesson_refund() returns trigger language plpgsql set search_path='' as $$begin
 if to_jsonb(new)-'state'-'attempts'-'next_attempt_at'-'last_error'-'settled_at' is distinct from to_jsonb(old)-'state'-'attempts'-'next_attempt_at'-'last_error'-'settled_at'
  or old.state='succeeded' and new is distinct from old then raise exception 'The original refund amount and final result are immutable.' using errcode='42501';end if;return new;end$$;
create trigger lesson_refund_immutable before update on private.lesson_refunds for each row execute function private.guard_lesson_refund();
create function private.attempt_lesson_refund(_id uuid) returns void language plpgsql set search_path='' as $$
 declare refund private.lesson_refunds;lesson public.bookings;funds private.lesson_funds;payment public.payments;receipt private.lesson_provider_receipts;begin
 select * into refund from private.lesson_refunds where id=_id;if refund.id is null then return;end if;
 lesson:=private.lock_lesson_funding(refund.booking_id);select * into strict refund from private.lesson_refunds where id=_id for update;
 if refund.state='succeeded' then return;end if;
 if refund.environment<>'sandbox' then update private.lesson_refunds set next_attempt_at=null,last_error='LEGACY_OR_LIVE_PROVIDER_REVIEW_REQUIRED' where id=_id;return;end if;
 if (select mode from private.financial_runtime where singleton)<>'sandbox' then update private.lesson_refunds set next_attempt_at=clock_timestamp()+interval '1 minute',last_error='PAYMENTS_PAUSED' where id=_id;return;end if;
 select * into strict funds from private.lesson_funds where booking_id=refund.booking_id for update;
 select * into strict payment from public.payments where id=refund.payment_id for update;
 if funds.state not in ('held','disputed') then raise exception 'This lesson has a different final settlement.' using errcode='PT409';end if;
 receipt:=private.sandbox_lesson_receipt(refund.id,refund.booking_id,refund.owner,'refund',refund.attempts+1,refund.amount_cents);
 if receipt.outcome<>'succeeded' then
  update private.lesson_refunds set attempts=attempts+1,next_attempt_at=clock_timestamp()+interval '1 minute',last_error='PROVIDER_DECLINED' where id=_id;return;
 end if;
 update private.lesson_funds set state='refunded',settled_at=receipt.created_at where booking_id=refund.booking_id;
 update public.payments set status='refunded' where id=payment.id;
 insert into private.billing_events(owner,request_id,kind,target,amount_cents,status,financial_environment)
 values(refund.owner,refund.id,'refund',refund.booking_id::text,refund.amount_cents,'succeeded',refund.environment);
 update private.lesson_refunds set state='succeeded',attempts=attempts+1,next_attempt_at=null,last_error=null,settled_at=receipt.created_at where id=_id;
 perform private.bump_workspace(lesson.student_id);perform private.bump_workspace(lesson.tutor_id);
 insert into public.notifications(user_id,kind,title,body,data) values(refund.owner,'payment','Your lesson refund is confirmed',
  case when funds.source='package' then 'Your original lesson credit was returned. Any paid top-up was refunded to the original test payment method.'
  else 'The original lesson payment was refunded to the original test payment method.' end,
  jsonb_build_object('tab','payments','paymentId',payment.id,'event','lesson_refund'));
end$$;
create or replace function private.settle_lesson(_booking uuid,_release boolean) returns void language plpgsql set search_path='' as $$
 declare lesson public.bookings;funds private.lesson_funds;payment public.payments;refund private.lesson_refunds;amount integer;begin
 lesson:=private.lock_lesson_funding(_booking);
 select * into funds from private.lesson_funds where booking_id=_booking for update;
 if funds.booking_id is null then return;end if;
 if funds.state in ('released','refunded') then
  if (funds.state='released') is not distinct from _release then return;end if;
  raise exception 'This lesson already has a different final settlement. A separate reviewed adjustment is required.' using errcode='PT409';
 end if;
 select * into strict payment from public.payments where id=funds.payment_id for update;
 select * into refund from private.lesson_refunds where booking_id=_booking;
 if _release then
  if refund.id is not null then raise exception 'A refund is already being reconciled. It cannot also be released.' using errcode='PT409';end if;
  if payment.status<>'paid' then raise exception 'Payment must be secured before releasing tutor earnings.' using errcode='PT409';end if;
  update private.lesson_funds set state='released',settled_at=clock_timestamp() where booking_id=_booking;
  perform private.bump_workspace(payment.payee_id);
  insert into public.notifications(user_id,kind,title,body,data) values(payment.payee_id,'payment','Lesson earnings released','The lesson was settled. Your original net earnings are available for withdrawal.',jsonb_build_object('tab','earnings','paymentId',payment.id));
 else
  amount:=case when payment.status<>'paid' then 0 when funds.source='package' then funds.top_up_cents else round(payment.amount*100)::integer end;
  insert into private.lesson_refunds(booking_id,payment_id,owner,amount_cents,environment)
   values(_booking,payment.id,payment.payer_id,amount,payment.financial_environment) on conflict(booking_id) do nothing;
  select * into strict refund from private.lesson_refunds where booking_id=_booking;
  update private.lesson_funds set state='disputed' where booking_id=_booking;
  perform private.attempt_lesson_refund(refund.id);
 end if;
end$$;
create function private.process_lesson_refunds(_batch integer default 100) returns jsonb language plpgsql security definer set search_path='' as $$
 declare item record;processed integer:=0;errors integer:=0;begin
 if _batch is null or _batch not between 1 and 500 then raise exception 'Choose a valid batch size.' using errcode='22023';end if;
 for item in select r.id,b.student_id,b.tutor_id from private.lesson_refunds r join public.bookings b on b.id=r.booking_id
  where r.state='pending' and r.next_attempt_at<=clock_timestamp() order by r.next_attempt_at,r.id limit _batch loop
  if not pg_try_advisory_xact_lock(hashtextextended(least(item.student_id,item.tutor_id)::text,367)) then continue;end if;
  if not pg_try_advisory_xact_lock(hashtextextended(greatest(item.student_id,item.tutor_id)::text,367)) then continue;end if;
  begin perform private.attempt_lesson_refund(item.id);processed:=processed+1;
  exception when others then
   update private.lesson_refunds set last_error=sqlstate,next_attempt_at=clock_timestamp()+interval '5 minutes' where id=item.id;
   raise warning 'Lesson refund % needs reconciliation (SQLSTATE %)',item.id,sqlstate;errors:=errors+1;
  end;
 end loop;return jsonb_build_object('processed',processed,'errors',errors);
end$$;
create function public.process_lesson_refunds(_batch integer default 100) returns jsonb language plpgsql security definer set search_path='' as $$begin
 if auth.jwt()->>'role' is distinct from 'service_role' then raise exception 'Worker access required.' using errcode='42501';end if;
 return private.process_lesson_refunds(_batch);end$$;
create function private.guard_funded_payment() returns trigger language plpgsql set search_path='' as $$begin
 if (old.paid_at is not null or old.status in ('paid','refunded','partially_refunded')) and row(new.booking_id,new.payer_id,new.payee_id,new.amount,new.platform_fee,new.currency,new.provider,new.provider_reference,new.paid_at)
  is distinct from row(old.booking_id,old.payer_id,old.payee_id,old.amount,old.platform_fee,old.currency,old.provider,old.provider_reference,old.paid_at) then
  raise exception 'Funded lesson prices, parties and commission are immutable.' using errcode='42501';end if;
 if old.status='refunded' and new.status<>'refunded' then raise exception 'A refunded payment cannot be reused.' using errcode='42501';end if;return new;end$$;
create trigger funded_payment_terms before update on public.payments for each row execute function private.guard_funded_payment();
create function private.guard_lesson_funds() returns trigger language plpgsql set search_path='' as $$begin
 if tg_op='UPDATE' then
  if row(new.booking_id,new.payment_id,new.source,new.credit_lot_id,new.credit_value_cents,new.top_up_cents)
   is distinct from row(old.booking_id,old.payment_id,old.source,old.credit_lot_id,old.credit_value_cents,old.top_up_cents)
   or (old.funded_at is not null or old.funded_commission_bps is not null) and row(new.funded_at,new.funded_commission_bps) is distinct from row(old.funded_at,old.funded_commission_bps)
   or old.state in ('released','refunded') and new.state<>old.state then
   raise exception 'Original lesson funding and final settlement cannot be rewritten.' using errcode='42501';end if;
 else
  if new.source='package' and not exists(select 1 from private.lesson_credit_lots l join public.payments p on p.payer_id=l.owner
    where p.id=new.payment_id and l.id=new.credit_lot_id and l.environment=p.financial_environment and new.credit_value_cents<=l.allowance_cents) then
   raise exception 'A verified purchased credit is required.' using errcode='42501';end if;
  if new.source='checkout' and (new.credit_lot_id is not null or new.credit_value_cents<>0) then raise exception 'Cash checkout cannot mint a lesson credit.' using errcode='42501';end if;
 end if;return new;end$$;
create trigger original_lesson_funding before insert or update on private.lesson_funds for each row execute function private.guard_lesson_funds();
create function private.guard_agreed_lesson_price() returns trigger language plpgsql set search_path='' as $$begin
 if row(new.student_id,new.tutor_id,new.hourly_rate,new.duration_minutes,new.total_amount,new.currency,new.teaching_mode)
  is distinct from row(old.student_id,old.tutor_id,old.hourly_rate,old.duration_minutes,old.total_amount,old.currency,old.teaching_mode) then
  raise exception 'Request a new lesson to change an agreed price, duration or format.' using errcode='42501';end if;return new;end$$;
create trigger agreed_lesson_price before update on public.bookings for each row execute function private.guard_agreed_lesson_price();
-- Direct money writes cannot bypass these owner-checked RPCs and receipts.
revoke insert,update,delete,truncate,references,trigger on public.bookings,public.payments from anon,authenticated;
revoke all on function public.respond_to_booking_legacy(uuid,text),private.settle_lesson(uuid,boolean),private.fund_accepted_booking(uuid,text,boolean,uuid,uuid,boolean) from public,anon,authenticated,service_role;
create or replace function private.fund_accepted_booking(_booking uuid,_source text,_succeeds boolean,_request uuid,actor uuid,_accepting boolean) returns jsonb language plpgsql security definer set search_path='' as $$begin
 raise exception 'Review a server-issued lesson quote before confirming payment.' using errcode='PT409';end$$;
alter table private.lesson_credit_lots enable row level security;
alter table private.lesson_checkout_quotes enable row level security;
alter table private.lesson_provider_receipts enable row level security;
alter table private.lesson_refunds enable row level security;
revoke all on private.lesson_credit_lots,private.lesson_checkout_quotes,private.lesson_provider_receipts,private.lesson_refunds from public,anon,authenticated,service_role;
revoke all on function private.record_lesson_credit_lot(),private.immutable_lesson_record(),private.available_lesson_credits(uuid),private.lesson_credit_terms(uuid),
 private.lock_lesson_funding(uuid),private.guard_lesson_quote(),private.lesson_quote_projection(private.lesson_checkout_quotes),private.build_lesson_quote(uuid,text,uuid,boolean),
 private.quote_lesson_checkout(uuid,text),private.sandbox_lesson_receipt(uuid,uuid,uuid,text,integer,integer),private.lesson_funding_result(uuid,uuid),private.confirm_lesson_quote(uuid,uuid,uuid),
 private.guard_lesson_refund(),private.attempt_lesson_refund(uuid),private.process_lesson_refunds(integer),private.guard_funded_payment(),private.guard_lesson_funds(),private.guard_agreed_lesson_price()
 from public,anon,authenticated,service_role;
grant execute on function private.quote_lesson_checkout(uuid,text),private.confirm_lesson_quote(uuid,uuid,uuid) to authenticated;
revoke all on function public.quote_my_lesson_checkout(uuid,text),public.confirm_lesson_checkout(uuid,uuid,uuid),public.process_lesson_refunds(integer) from public,anon,authenticated,service_role;
grant execute on function public.quote_my_lesson_checkout(uuid,text),public.confirm_lesson_checkout(uuid,uuid,uuid) to authenticated;
grant execute on function public.process_lesson_refunds(integer) to service_role;
create function private.respond_lesson_booking(_booking uuid,_action text) returns jsonb language plpgsql security definer set search_path='' as $$
 declare actor uuid:=private.billing_account();status text;begin
 status:=public.respond_to_tutoring_booking(_booking,_action);
 return jsonb_build_object('ownerId',actor,'status',status,'booking',private.lesson_booking_projection(_booking,actor),
 'payment',(select to_jsonb(p) from public.payments p where booking_id=_booking and actor in (payer_id,payee_id)),
 'billing',public.my_account_billing());end$$;
create function public.respond_to_lesson_booking(_booking uuid,_action text) returns jsonb language sql security invoker set search_path='' as $$select private.respond_lesson_booking(_booking,_action)$$;
revoke all on function private.lesson_booking_projection(uuid,uuid),private.respond_lesson_booking(uuid,text),public.respond_to_lesson_booking(uuid,text) from public,anon,authenticated,service_role;
grant execute on function private.respond_lesson_booking(uuid,text),public.respond_to_lesson_booking(uuid,text) to authenticated;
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
    'serverTime',clock_timestamp(),
    'membership',(to_jsonb(item)-'owner'-'renewal_succeeds')||jsonb_build_object('display_plan_id',coalesce(renewal->>'gracePlanId',item.plan_id),'billing_state',renewal->>'status','renewal_plan_id',renewal->>'renewalPlanId'),
    'renewal',renewal,
    'financial_environment',(select data_environment from private.deployment_data_binding where singleton),
    'financial_mode',(select mode from private.financial_runtime where singleton),
    'live_payments_ready',false,
    'payout_summary',case when account_role='tutor' then private.payout_summary(actor) end,
    'payouts',case when account_role='tutor' then private.payout_response(actor)->'payouts' else '[]'::jsonb end,
    'lesson_credit_allowance_cents',case when account_role='student' then (select max(allowance_cents) from private.available_lesson_credits(actor)) end,
    'lesson_credit_terms',case when account_role='student' then private.lesson_credit_terms(actor) else '[]'::jsonb end,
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
        case when actor=b.student_id then f.top_up_cents end as top_up_cents,p.paid_at,r.state as refund_status,r.amount_cents as refund_due_cents
      from public.bookings b left join public.subjects s on s.id=b.subject_id
      join private.lesson_funds f on f.booking_id=b.id join public.payments p on p.id=f.payment_id left join private.lesson_refunds r on r.booking_id=b.id
      where actor=b.student_id or (actor=b.tutor_id and (f.top_up_cents=0 or p.paid_at is not null))
      order by b.starts_at desc,b.id limit 50
    ) l),'[]'::jsonb)
  );
end;
$function$;
CREATE OR REPLACE FUNCTION private.process_billing_queue()
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare lesson public.bookings%rowtype;
begin
  if not private.platform_runtime_allowed() then return; end if;
  perform private.process_subscription_renewals(100);
  perform private.process_lesson_refunds(100);
  -- Expire accepted bookings that reached their start time without secured payment.
  for lesson in select b.* from public.bookings b
    where b.status='confirmed' and b.payment_required and b.starts_at<=now()
      and not private.lesson_payment_secured(b.id)
    order by b.starts_at,b.id limit 250 loop
    if not pg_try_advisory_xact_lock(hashtextextended(least(lesson.student_id,lesson.tutor_id)::text,367)) then continue;end if;
    if not pg_try_advisory_xact_lock(hashtextextended(greatest(lesson.student_id,lesson.tutor_id)::text,367)) then continue;end if;
    perform private.lock_lesson_funding(lesson.id);
    if exists(select 1 from public.bookings where id=lesson.id and status='confirmed' and starts_at<=now()) and not private.lesson_payment_secured(lesson.id) then
      update public.bookings set status='cancelled' where id=lesson.id;
    end if;
  end loop;
  for lesson in select b.* from public.bookings b join private.lesson_funds f on f.booking_id=b.id
    where b.status='confirmed' and b.ends_at<=now()-interval '72 hours' and f.state='held'
    order by b.ends_at limit 250 loop
    if not pg_try_advisory_xact_lock(hashtextextended(least(lesson.student_id,lesson.tutor_id)::text,367)) then continue;end if;
    if not pg_try_advisory_xact_lock(hashtextextended(greatest(lesson.student_id,lesson.tutor_id)::text,367)) then continue;end if;
    perform private.lock_lesson_funding(lesson.id);
    if exists(select 1 from private.lesson_funds where booking_id=lesson.id and state='held') then
    perform private.open_lesson_dispute(lesson,'Both participants did not confirm this funded lesson within 72 hours.');end if;
  end loop;
end;
$function$;
CREATE OR REPLACE FUNCTION private.lesson_billing_summary(_booking uuid, _actor uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select jsonb_build_object(
    'funding_updated_at',(select greatest(b.updated_at,b.created_at,p.updated_at,p.created_at,p.paid_at,f.funded_at,f.settled_at,r.created_at,r.settled_at,
      (select max(o.created_at) from private.lesson_outcomes o where o.booking_id=b.id))
      from public.bookings b left join public.payments p on p.booking_id=b.id left join private.lesson_funds f on f.booking_id=b.id
      left join private.lesson_refunds r on r.booking_id=b.id where b.id=_booking),
    'refund_status',(select state from private.lesson_refunds where booking_id=_booking),
    'refund_due_cents',(select amount_cents from private.lesson_refunds where booking_id=_booking),
    'payment_required',(select payment_required from public.bookings where id=_booking),
    'payment_secured',private.lesson_payment_secured(_booking),
    'top_up_due_cents',(select f.top_up_cents from private.lesson_funds f join public.payments p on p.id=f.payment_id
      where f.booking_id=_booking and p.payer_id=_actor and p.status='pending' and f.top_up_cents>0),
    'payment_source',(select source from private.lesson_funds where booking_id=_booking),
    'payment_state',coalesce((select state from private.lesson_funds where booking_id=_booking),
      (select status from public.payments where booking_id=_booking)),
    'outcome_submitted',exists(select 1 from private.lesson_outcomes where booking_id=_booking and participant=_actor),
    'ticket_reference',(select reference from public.booking_safety_cases where booking_id=_booking and dispute),
    'ticket_category_reference',(select category_reference from public.booking_safety_cases where booking_id=_booking and dispute),
    'ticket_case_reference',(select case_reference from public.booking_safety_cases where booking_id=_booking and dispute)
  );
$function$;
notify pgrst,'reload schema';
