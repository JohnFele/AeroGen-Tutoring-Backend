-- JOH-39: independently funded tutor-specific tuition; no membership awards.
create table private.tutor_pack_rules(
 tutor_id uuid not null references public.profiles(id),mode text not null check(mode in('online','in-person')),
 duration integer not null check(duration in(30,60,90,120)),quantity integer not null check(quantity in(4,8)),
 discount_bps integer not null default 0 check(discount_bps between 0 and 3000),enabled boolean not null default true,
 updated_at timestamptz not null default clock_timestamp(),primary key(tutor_id,mode,duration,quantity)
);
create table private.tutor_pack_quotes(
 id uuid primary key default gen_random_uuid(),owner uuid not null references public.profiles(id),tutor_id uuid not null references public.profiles(id),
 snapshot jsonb not null,created_at timestamptz not null default clock_timestamp(),expires_at timestamptz not null,
 result_event_id uuid references private.billing_events(id),check(expires_at>created_at)
);
create index tutor_pack_quotes_owner on private.tutor_pack_quotes(owner,created_at desc);
create index tutor_pack_quotes_tutor on private.tutor_pack_quotes(tutor_id);
create index tutor_pack_quotes_result on private.tutor_pack_quotes(result_event_id) where result_event_id is not null;
create table private.tutor_pack_receipts(
 id uuid primary key default gen_random_uuid(),owner uuid not null references public.profiles(id),subject_id uuid not null,
 kind text not null check(kind in('charge','refund')),amount_cents integer not null check(amount_cents>=0),
 outcome text not null check(outcome in('succeeded','failed')),environment text not null check(environment='sandbox'),
 reference text not null unique default ('sandbox-pack-'||gen_random_uuid()),created_at timestamptz not null default clock_timestamp(),unique(kind,subject_id)
);
create index tutor_pack_receipts_owner on private.tutor_pack_receipts(owner,created_at desc);
create table private.tutor_lesson_packs(
 id uuid primary key default gen_random_uuid(),owner uuid not null references public.profiles(id),tutor_id uuid not null references public.profiles(id),
 quote_id uuid not null unique references private.tutor_pack_quotes(id),purchase_event_id uuid not null unique references private.billing_events(id),
 receipt_id uuid not null unique references private.tutor_pack_receipts(id),tutor_name text not null,
 mode text not null check(mode in('online','in-person')),duration integer not null check(duration in(30,60,90,120)),quantity integer not null check(quantity in(4,8)),
 rate_cents integer not null check(rate_cents>0),unit_cents integer not null check(unit_cents>0),discount_bps integer not null check(discount_bps between 0 and 3000),
 commission_bps integer not null check(commission_bps between 0 and 10000),environment text not null check(environment in('sandbox','live')),
 created_at timestamptz not null default clock_timestamp(),check(owner<>tutor_id)
);
create index tutor_lesson_packs_owner on private.tutor_lesson_packs(owner,environment,created_at,id);
create index tutor_lesson_packs_tutor on private.tutor_lesson_packs(tutor_id,created_at,id);
create table private.tutor_pack_units(
 id uuid primary key default gen_random_uuid(),pack_id uuid not null references private.tutor_lesson_packs(id),ordinal integer not null check(ordinal between 1 and 8),
 refund_event_id uuid references private.billing_events(id),unique(pack_id,ordinal)
);
create index tutor_pack_units_refund on private.tutor_pack_units(refund_event_id) where refund_event_id is not null;
alter table private.lesson_funds add column pack_unit_id uuid references private.tutor_pack_units(id);
alter table private.lesson_funds drop constraint lesson_funds_source_check;
alter table private.lesson_funds add constraint lesson_funds_source_check check(source in('checkout','package','tutor_pack')),
 add constraint lesson_funds_pack_source check((source='tutor_pack')=(pack_unit_id is not null));
create unique index one_active_pack_unit_reservation on private.lesson_funds(pack_unit_id) where pack_unit_id is not null and state<>'refunded';
create index lesson_funds_pack_history on private.lesson_funds(pack_unit_id) where pack_unit_id is not null;
alter table private.billing_events drop constraint billing_events_kind_check;
alter table private.billing_events add constraint billing_events_kind_check check(kind in('subscription','renewal','lesson','payout','refund','pack_purchase','pack_refund'));

create function private.pack_lock(_student uuid,_tutor uuid) returns void language plpgsql set search_path='' as $$begin
 perform private.lock_booking_participants(_student,_tutor);
 perform private.billing_lock(least(_student,_tutor));perform private.billing_lock(greatest(_student,_tutor));
end;$$;
create function private.pack_offer(_tutor uuid,_mode text,_duration integer,_quantity integer) returns jsonb language plpgsql stable set search_path='' as $$
declare tutor public.tutor_profiles;rule private.tutor_pack_rules;rate integer;unit integer;fee integer;begin
 if _mode is null or _mode not in('online','in-person') or _duration is null or _duration not in(30,60,90,120) or _quantity is null or _quantity not in(4,8) then raise exception 'Choose four or eight individual lessons, a supported format and duration.' using errcode='22023';end if;
 select * into tutor from public.tutor_profiles where user_id=_tutor and is_approved and is_accepting_students;
 if tutor.user_id is null or not (_mode=any(tutor.teaching_modes)) then raise exception 'This tutor is not offering this lesson format.' using errcode='PT409';end if;
 select * into rule from private.tutor_pack_rules where tutor_id=_tutor and mode=_mode and duration=_duration and quantity=_quantity;
 if rule.enabled=false then raise exception 'This pack is not offered by the tutor.' using errcode='PT409';end if;
 rate:=round((case when _mode='online' then tutor.online_hourly_rate else tutor.in_person_hourly_rate end)*100)::integer;
 if rate is null or rate<=0 or rate>10000000 then raise exception 'This tutor has no valid rate for this format.' using errcode='PT409';end if;
 unit:=round(rate::numeric*_duration/60*(10000-coalesce(rule.discount_bps,0))/10000)::integer;
 fee:=(private.feature_snapshot_base(_tutor)#>>'{financial,commissionBps}')::integer;
 return jsonb_build_object('tutorId',_tutor,'tutorName',coalesce(nullif(tutor.public_name,''),'Tutor'),'mode',_mode,'duration',_duration,'quantity',_quantity,
 'rateCents',rate,'unitCents',unit,'totalCents',unit*_quantity,'discountBps',coalesce(rule.discount_bps,0),'commissionBps',fee,'currency','ZAR','environment',(select data_environment from private.deployment_data_binding where singleton));
end;$$;
create function private.my_pack_projection(_actor uuid) returns jsonb language sql stable set search_path='' as $$
 select jsonb_build_object('ownerId',_actor,'serverTime',statement_timestamp(),'packs',coalesce((select jsonb_agg(to_jsonb(item) order by created_at desc,id desc) from(
 select p.*,p.unit_cents*p.quantity total_cents,
 count(u.id) filter(where u.refund_event_id is null and not exists(select 1 from private.lesson_funds f where f.pack_unit_id=u.id and f.state<>'refunded')) available,
 count(u.id) filter(where exists(select 1 from private.lesson_funds f where f.pack_unit_id=u.id and f.state in('held','disputed'))) reserved,
 count(u.id) filter(where exists(select 1 from private.lesson_funds f where f.pack_unit_id=u.id and f.state='released')) used,
 count(u.id) filter(where u.refund_event_id is not null) refunded
 from private.tutor_lesson_packs p join private.tutor_pack_units u on u.pack_id=p.id
 where p.owner=_actor and p.environment=(select data_environment from private.deployment_data_binding where singleton) group by p.id
 )item),'[]'::jsonb));
$$;
create function private.my_lesson_packs() returns jsonb language plpgsql security definer set search_path='' as $$declare actor uuid:=private.billing_account();begin
 perform private.assert_platform_available();
 if not exists(select 1 from public.profiles where id=actor and role='student') then raise exception 'Use your own student account.' using errcode='42501';end if;
 return private.my_pack_projection(actor);
end;$$;
create function private.my_pack_rules() returns jsonb language plpgsql security definer set search_path='' as $$declare actor uuid:=private.billing_account();begin
 if not exists(select 1 from public.profiles where id=actor and role='tutor') then raise exception 'Use your own tutor account.' using errcode='42501';end if;
 return jsonb_build_object('ownerId',actor,'rules',coalesce((select jsonb_agg(to_jsonb(r)-'tutor_id' order by mode,duration,quantity) from private.tutor_pack_rules r where tutor_id=actor),'[]'::jsonb));
end;$$;
create function private.save_pack_rule(_mode text,_duration integer,_quantity integer,_discount integer,_enabled boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.billing_account();begin
 perform private.assert_platform_available();perform private.assert_subscription_ready(actor);
 if not exists(select 1 from public.profiles where id=actor and role='tutor') then raise exception 'Use your own tutor account.' using errcode='42501';end if;
 if _mode is null or _mode not in('online','in-person') or _duration is null or _duration not in(30,60,90,120) or _quantity is null or _quantity not in(4,8) or _discount is null or _discount not between 0 and 3000 or _enabled is null then raise exception 'Choose a valid pack and a discount between 0 and 30 percent.' using errcode='22023';end if;
 perform private.billing_lock(actor);
 insert into private.tutor_pack_rules(tutor_id,mode,duration,quantity,discount_bps,enabled) values(actor,_mode,_duration,_quantity,_discount,_enabled)
 on conflict(tutor_id,mode,duration,quantity) do update set discount_bps=excluded.discount_bps,enabled=excluded.enabled,updated_at=clock_timestamp();
 return private.my_pack_rules();
end;$$;
create function private.quote_lesson_pack(_tutor uuid,_mode text,_duration integer,_quantity integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.billing_account();offer jsonb;q private.tutor_pack_quotes;begin
 perform private.assert_platform_available();perform private.assert_subscription_ready(actor);perform private.assert_sandbox_finance();
 if not exists(select 1 from public.profiles where id=actor and role='student') then raise exception 'Only students can purchase tuition packs.' using errcode='42501';end if;
 if not private.booking_pair_allowed(_tutor,actor) then raise exception 'This student and tutor cannot arrange lessons.' using errcode='42501';end if;
 perform private.pack_lock(actor,_tutor);offer:=private.pack_offer(_tutor,_mode,_duration,_quantity);
 if (select count(*) from private.tutor_pack_quotes where owner=actor and created_at>clock_timestamp()-interval '15 minutes')>=40 then raise exception 'Please wait before reviewing another pack.' using errcode='PT429';end if;
 insert into private.tutor_pack_quotes(owner,tutor_id,snapshot,expires_at) values(actor,_tutor,offer,clock_timestamp()+interval '15 minutes') returning * into q;
 return jsonb_build_object('ownerId',actor,'serverTime',clock_timestamp(),'quote',offer||jsonb_build_object('id',q.id,'expiresAt',q.expires_at));
end;$$;
create function private.pack_gateway(_owner uuid,_subject uuid,_kind text,_amount integer) returns private.tutor_pack_receipts language plpgsql set search_path='' as $$
declare receipt private.tutor_pack_receipts;success boolean;begin
 perform private.assert_sandbox_finance();
 select * into receipt from private.tutor_pack_receipts where subject_id=_subject and kind=_kind;
 if receipt.id is not null then
  if row(receipt.owner,receipt.amount_cents) is distinct from row(_owner,_amount) then raise exception 'Payment receipt conflict.' using errcode='PT409';end if;return receipt;
 end if;
 success:=case when _kind='refund' then (select sandbox_refund_result='succeeded' from private.financial_runtime where singleton) else private.sandbox_charge_succeeds() end;
 insert into private.tutor_pack_receipts(owner,subject_id,kind,amount_cents,outcome,environment) values(_owner,_subject,_kind,_amount,case when success then 'succeeded' else 'failed' end,'sandbox') returning * into receipt;return receipt;
end;$$;
create function private.pack_result(_actor uuid,_event uuid) returns jsonb language sql stable set search_path='' as $$
 select private.my_pack_projection(_actor)||jsonb_build_object('receipt',to_jsonb(e)-'owner'-'request_id') from private.billing_events e where id=_event and owner=_actor and kind in('pack_purchase','pack_refund');
$$;
create function private.confirm_lesson_pack(_quote uuid,_request uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.billing_account();q private.tutor_pack_quotes;e private.billing_events;receipt private.tutor_pack_receipts;offer jsonb;pack uuid;begin
 select * into q from private.tutor_pack_quotes where id=_quote and owner=actor;if q.id is null then raise exception 'This quote is unavailable.' using errcode='PT404';end if;
 perform private.pack_lock(actor,q.tutor_id);select * into strict q from private.tutor_pack_quotes where id=_quote for update;
 if _request is null then raise exception 'A request key is required.' using errcode='22023';end if;
 select * into e from private.billing_events where owner=actor and request_id=_request;
 if e.id is not null and e.id is distinct from q.result_event_id then raise exception 'This request key belongs to another action.' using errcode='PT409';end if;
 if q.result_event_id is not null then return private.pack_result(actor,q.result_event_id);end if;
 perform private.assert_platform_available();perform private.assert_subscription_ready(actor);perform private.assert_sandbox_finance();
 if q.expires_at<=clock_timestamp() then raise exception 'This quote expired. Review a new pack price.' using errcode='PT409';end if;
 if not private.booking_pair_allowed(q.tutor_id,actor) then raise exception 'This tutor is unavailable to this student.' using errcode='42501';end if;
 offer:=private.pack_offer(q.tutor_id,q.snapshot->>'mode',(q.snapshot->>'duration')::integer,(q.snapshot->>'quantity')::integer);
 if offer is distinct from q.snapshot then raise exception 'The tutor rate or terms changed. Review a new quote.' using errcode='PT409';end if;
 receipt:=private.pack_gateway(actor,q.id,'charge',(offer->>'totalCents')::integer);
 insert into private.billing_events(owner,request_id,kind,target,amount_cents,status,financial_environment) values(actor,_request,'pack_purchase',q.id::text,receipt.amount_cents,receipt.outcome,'sandbox') returning * into e;
 if receipt.outcome='succeeded' then
  insert into private.tutor_lesson_packs(owner,tutor_id,quote_id,purchase_event_id,receipt_id,tutor_name,mode,duration,quantity,rate_cents,unit_cents,discount_bps,commission_bps,environment)
  values(actor,q.tutor_id,q.id,e.id,receipt.id,offer->>'tutorName',offer->>'mode',(offer->>'duration')::integer,(offer->>'quantity')::integer,(offer->>'rateCents')::integer,(offer->>'unitCents')::integer,(offer->>'discountBps')::integer,(offer->>'commissionBps')::integer,'sandbox') returning id into pack;
  insert into private.tutor_pack_units(pack_id,ordinal) select pack,n from generate_series(1,(offer->>'quantity')::integer)n;
  insert into public.notifications(user_id,kind,title,body,data) values(q.tutor_id,'payment','A learner purchased a lesson pack',
   (offer->>'quantity')||' prepaid '||(offer->>'duration')||'-minute lessons were purchased. Times still need to be booked and accepted. Earnings release only after normal lesson settlement.',jsonb_build_object('tab','earnings','packId',pack));
 end if;
 update private.tutor_pack_quotes set result_event_id=e.id where id=q.id;
 return private.pack_result(actor,e.id);
end;$$;
create function private.refund_lesson_pack(_pack uuid,_request uuid,_expected_units integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.billing_account();p private.tutor_lesson_packs;units uuid[];receipt private.tutor_pack_receipts;e private.billing_events;begin
 select * into p from private.tutor_lesson_packs where id=_pack and owner=actor;if p.id is null then raise exception 'This pack is unavailable.' using errcode='PT404';end if;
 perform private.pack_lock(actor,p.tutor_id);perform 1 from private.tutor_lesson_packs where id=p.id for update;
 if _request is null then raise exception 'A request key is required.' using errcode='22023';end if;
 select * into e from private.billing_events where owner=actor and request_id=_request;
 if e.id is not null then
  if e.kind<>'pack_refund' or e.target<>p.id::text then raise exception 'Request key conflict.' using errcode='PT409';end if;return private.pack_result(actor,e.id);
 end if;
 perform private.assert_platform_available();perform private.assert_sandbox_finance();
 if p.environment<>(select data_environment from private.deployment_data_binding where singleton) then raise exception 'Use the original payment environment.' using errcode='42501';end if;
 select array_agg(u.id order by u.ordinal) into units from private.tutor_pack_units u where u.pack_id=p.id and u.refund_event_id is null and not exists(select 1 from private.lesson_funds f where f.pack_unit_id=u.id and f.state<>'refunded');
 if cardinality(units) is null or cardinality(units)<>_expected_units or _expected_units is null then raise exception 'Your unused balance changed. Review it before refunding.' using errcode='PT409';end if;
 receipt:=private.pack_gateway(actor,_request,'refund',cardinality(units)*p.unit_cents);
 insert into private.billing_events(owner,request_id,kind,target,amount_cents,status,financial_environment) values(actor,_request,'pack_refund',p.id::text,receipt.amount_cents,receipt.outcome,p.environment) returning * into e;
 if receipt.outcome='succeeded' then
  update private.tutor_pack_units set refund_event_id=e.id where id=any(units);
  insert into public.notifications(user_id,kind,title,body,data) values(p.tutor_id,'payment','Unused lesson-pack units refunded',cardinality(units)||' unused units were refunded at their original value. Existing reserved and completed lessons are unchanged.',jsonb_build_object('tab','earnings','packId',p.id));
 end if;
 return private.pack_result(actor,e.id);
end;$$;
create function private.reserve_tutor_pack(_booking uuid,_expected_pack uuid default null) returns boolean language plpgsql set search_path='' as $$
declare b public.bookings;unit record;receipt private.lesson_provider_receipts;payment uuid;begin
 b:=private.lock_lesson_funding(_booking);
 if b.status not in('pending','confirmed') or b.starts_at<=clock_timestamp() or b.session_type<>'individual' or exists(select 1 from public.payments where booking_id=b.id) then return false;end if;
 select u.id unit_id,p.* into unit from private.tutor_pack_units u join private.tutor_lesson_packs p on p.id=u.pack_id
 where p.owner=b.student_id and p.tutor_id=b.tutor_id and p.mode=b.teaching_mode and p.duration=b.duration_minutes and u.refund_event_id is null
 and (_expected_pack is null or p.id=_expected_pack)
 and p.environment=(select data_environment from private.deployment_data_binding where singleton)
 and not exists(select 1 from private.lesson_funds f where f.pack_unit_id=u.id and f.state<>'refunded')
 order by p.created_at,p.id,u.ordinal limit 1 for update of p,u;
 if unit.unit_id is null then return false;end if;
 perform private.assert_sandbox_finance();
 receipt:=private.sandbox_lesson_receipt(b.id,b.id,b.student_id,'credit',1,0);
 insert into public.payments(booking_id,payer_id,payee_id,provider,provider_reference,status,amount,platform_fee,paid_at)
 values(b.id,b.student_id,b.tutor_id,'demo',receipt.provider_reference,'paid',unit.unit_cents/100.0,round(unit.unit_cents::numeric*unit.commission_bps/10000)/100,receipt.created_at) returning id into payment;
 insert into private.lesson_funds(booking_id,payment_id,source,pack_unit_id,credit_value_cents,top_up_cents,funded_commission_bps,funded_at)
 values(b.id,payment,'tutor_pack',unit.unit_id,unit.unit_cents,0,unit.commission_bps,receipt.created_at);
 insert into private.billing_events(owner,request_id,kind,target,amount_cents,status,financial_environment) values(b.student_id,b.id,'lesson',b.id::text||':tutor_pack',0,'succeeded',unit.environment);
 return true;
end;$$;
create function private.apply_lesson_pack(_booking uuid,_pack uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.billing_account();b public.bookings;e uuid;begin
 if _pack is null or not exists(select 1 from public.bookings where id=_booking and student_id=actor) then raise exception 'This lesson is unavailable.' using errcode='PT404';end if;
 b:=private.lock_lesson_funding(_booking);
 if exists(select 1 from private.lesson_funds f join private.tutor_pack_units u on u.id=f.pack_unit_id where f.booking_id=b.id and u.pack_id=_pack) then
  select id into e from private.billing_events where owner=actor and request_id=b.id and kind='lesson';return private.lesson_funding_result(actor,e);
 end if;
 perform private.assert_platform_available();perform private.assert_subscription_ready(actor);perform private.assert_sandbox_finance();
 if b.status<>'confirmed' or not private.booking_pair_allowed(b.tutor_id,actor) or private.feature_snapshot_base(b.tutor_id)#>>'{readiness,tutorApproved}'<>'true' then raise exception 'Accept an approved tutor lesson before applying this pack.' using errcode='PT409';end if;
 if not private.reserve_tutor_pack(b.id,_pack) then raise exception 'No unused matching unit is available, or this lesson already has funding.' using errcode='PT409';end if;
 select id into e from private.billing_events where owner=actor and request_id=b.id and kind='lesson';return private.lesson_funding_result(actor,e);
end;$$;
-- Extend the current acceptance/refund path without replacing its availability,
-- two-party, cancellation deadline or reviewed attendance safeguards.
do $$declare definition text;begin
 select pg_get_functiondef('public.respond_to_tutoring_booking(uuid,text)'::regprocedure) into definition;
 if position('select * into lot from private.available_lesson_credits' in definition)=0 or position('if lot.id is not null then' in definition)=0 then raise exception 'Review current acceptance implementation before adding pack reservation.';end if;
 definition:=replace(definition,'select * into lot from private.available_lesson_credits','perform private.reserve_tutor_pack(lesson.id); select * into lot from private.available_lesson_credits');
 definition:=replace(definition,'if lot.id is not null then','if lot.id is not null and not exists(select 1 from public.payments where booking_id=lesson.id) then');execute definition;
 select pg_get_functiondef('private.settle_lesson(uuid,boolean)'::regprocedure) into definition;
 if position('when funds.source=''package'' then funds.top_up_cents' in definition)=0 then raise exception 'Review current refund calculation before adding packs.';end if;
 definition:=replace(definition,'when funds.source=''package'' then funds.top_up_cents','when funds.source in (''package'',''tutor_pack'') then funds.top_up_cents');execute definition;
 select pg_get_functiondef('private.attempt_lesson_refund(uuid)'::regprocedure) into definition;
 definition:=replace(definition,'when funds.source=''package'' then','when funds.source=''tutor_pack'' then ''Your original tutor-pack lesson unit was restored. No additional cash refund was created.'' when funds.source=''package'' then');execute definition;
 select pg_get_functiondef('private.guard_lesson_funds()'::regprocedure) into definition;
 definition:=replace(definition,'if tg_op=''UPDATE'' then','if tg_op=''UPDATE'' then if new.pack_unit_id is distinct from old.pack_unit_id then raise exception ''Original pack units are immutable.'' using errcode=''42501'';end if;');execute definition;
end;$$;
create function private.guard_pack_funding() returns trigger language plpgsql set search_path='' as $$begin
 if new.source='tutor_pack' and not exists(
 select 1 from private.tutor_pack_units u join private.tutor_lesson_packs p on p.id=u.pack_id join private.tutor_pack_receipts r on r.id=p.receipt_id
 join public.payments pay on pay.id=new.payment_id join public.bookings b on b.id=new.booking_id
 where u.id=new.pack_unit_id and u.refund_event_id is null and r.outcome='succeeded' and r.amount_cents=p.unit_cents*p.quantity and r.environment=p.environment
 and pay.payer_id=p.owner and pay.payee_id=p.tutor_id and pay.financial_environment=p.environment and pay.status='paid' and round(pay.amount*100)=p.unit_cents
 and round(pay.platform_fee*100)=round(p.unit_cents::numeric*p.commission_bps/10000) and b.student_id=p.owner and b.tutor_id=p.tutor_id
 and b.duration_minutes=p.duration and b.teaching_mode=p.mode and b.session_type='individual' and new.credit_lot_id is null and new.credit_value_cents=p.unit_cents and new.top_up_cents=0 and new.funded_commission_bps=p.commission_bps
 ) then raise exception 'A matching, verified funded pack unit is required.' using errcode='42501';end if;return new;
end;$$;
create trigger verified_pack_funding before insert on private.lesson_funds for each row execute function private.guard_pack_funding();
create function private.guard_pack_unit() returns trigger language plpgsql set search_path='' as $$begin
 if tg_op='UPDATE' then
  if to_jsonb(new)-'refund_event_id' is distinct from to_jsonb(old)-'refund_event_id' or old.refund_event_id is not null then raise exception 'Pack unit terms are immutable.' using errcode='42501';end if;
  if not exists(select 1 from private.billing_events e join private.tutor_lesson_packs p on p.id=new.pack_id where e.id=new.refund_event_id and e.kind='pack_refund' and e.status='succeeded' and e.owner=p.owner and e.target=p.id::text) then raise exception 'A verified original-value refund is required.' using errcode='42501';end if;
 elsif not exists(select 1 from private.tutor_lesson_packs p where p.id=new.pack_id and new.ordinal<=p.quantity) then raise exception 'Invalid pack quantity.' using errcode='22023';end if;return new;
end;$$;
create trigger pack_unit_terms before insert or update on private.tutor_pack_units for each row execute function private.guard_pack_unit();
create function private.guard_pack_quote() returns trigger language plpgsql set search_path='' as $$begin
 if to_jsonb(new)-'result_event_id' is distinct from to_jsonb(old)-'result_event_id' or old.result_event_id is not null then raise exception 'Reviewed pack quotes are immutable.' using errcode='42501';end if;return new;end;$$;
create trigger pack_quote_terms before update on private.tutor_pack_quotes for each row execute function private.guard_pack_quote();
create trigger pack_purchase_terms before update or delete on private.tutor_lesson_packs for each row execute function private.immutable_lesson_record();
create trigger pack_receipt_terms before update or delete on private.tutor_pack_receipts for each row execute function private.immutable_lesson_record();
create trigger pack_unit_no_delete before delete on private.tutor_pack_units for each row execute function private.immutable_lesson_record();

create function public.my_lesson_packs() returns jsonb language sql security invoker set search_path='' as $$select private.my_lesson_packs();$$;
create function public.my_tutor_pack_rules() returns jsonb language sql security invoker set search_path='' as $$select private.my_pack_rules();$$;
create function public.save_tutor_pack_rule(_mode text,_duration integer,_quantity integer,_discount integer,_enabled boolean) returns jsonb language sql security invoker set search_path='' as $$select private.save_pack_rule(_mode,_duration,_quantity,_discount,_enabled);$$;
create function public.quote_tutor_lesson_pack(_tutor uuid,_mode text,_duration integer,_quantity integer) returns jsonb language sql security invoker set search_path='' as $$select private.quote_lesson_pack(_tutor,_mode,_duration,_quantity);$$;
create function public.confirm_tutor_lesson_pack(_quote uuid,_request uuid) returns jsonb language sql security invoker set search_path='' as $$select private.confirm_lesson_pack(_quote,_request);$$;
create function public.refund_tutor_lesson_pack(_pack uuid,_request uuid,_expected_units integer) returns jsonb language sql security invoker set search_path='' as $$select private.refund_lesson_pack(_pack,_request,_expected_units);$$;
create function public.apply_tutor_lesson_pack(_booking uuid,_pack uuid) returns jsonb language sql security invoker set search_path='' as $$select private.apply_lesson_pack(_booking,_pack);$$;
do $$declare t text;f record;begin
 foreach t in array array['tutor_pack_rules','tutor_pack_quotes','tutor_pack_receipts','tutor_lesson_packs','tutor_pack_units'] loop
  execute format('alter table private.%I enable row level security',t);execute format('revoke all on private.%I from public,anon,authenticated,service_role',t);
 end loop;
 for f in select p.oid::regprocedure signature from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in('private','public') and p.proname in('pack_lock','pack_offer','my_pack_projection','my_lesson_packs','my_pack_rules','save_pack_rule','quote_lesson_pack','pack_gateway','pack_result','confirm_lesson_pack','refund_lesson_pack','reserve_tutor_pack','guard_pack_funding','guard_pack_unit','guard_pack_quote','my_tutor_pack_rules','save_tutor_pack_rule','quote_tutor_lesson_pack','confirm_tutor_lesson_pack','refund_tutor_lesson_pack','apply_tutor_lesson_pack','apply_lesson_pack') loop
  execute format('revoke all on function %s from public,anon,authenticated,service_role',f.signature);
 end loop;
 for f in select p.oid::regprocedure signature from pg_proc p join pg_namespace n on n.oid=p.pronamespace where n.nspname in('private','public') and p.proname in('my_lesson_packs','my_pack_rules','save_pack_rule','quote_lesson_pack','confirm_lesson_pack','refund_lesson_pack','my_tutor_pack_rules','save_tutor_pack_rule','quote_tutor_lesson_pack','confirm_tutor_lesson_pack','refund_tutor_lesson_pack','apply_tutor_lesson_pack','apply_lesson_pack') loop
  execute format('grant execute on function %s to authenticated',f.signature);
 end loop;
end;$$;
notify pgrst,'reload schema';
