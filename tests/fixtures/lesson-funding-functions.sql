CREATE OR REPLACE FUNCTION private.booking_day_hours(_owner uuid, _day date, _tutor boolean)
 RETURNS TABLE(start_minute smallint, end_minute smallint)
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  with specific as (
    select d.start_minute,d.end_minute from private.booking_day_overrides d where d.owner=_owner and d.day=_day
  )
  select start_minute,end_minute from specific where start_minute is not null
  union all
  select h.start_minute,h.end_minute from public.tutor_booking_hours h
  where _tutor and h.tutor_id=_owner and h.weekday=extract(isodow from _day) and not exists(select 1 from specific)
  union all
  select h.start_minute,h.end_minute from private.student_booking_hours h
  where not _tutor and h.student_id=_owner and h.weekday=extract(isodow from _day) and not exists(select 1 from specific);
$function$;

CREATE OR REPLACE FUNCTION private.booking_local_today()
 RETURNS date
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select (now() at time zone 'Africa/Johannesburg')::date;
$function$;

CREATE OR REPLACE FUNCTION private.has_open_booking_hours(_owner uuid, _tutor boolean)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select exists(select 1 from private.booking_day_overrides d where d.owner=_owner and d.day>=private.booking_local_today()
    and d.start_minute is not null)
    or case when _tutor then exists(select 1 from public.tutor_booking_hours where tutor_id=_owner)
      else exists(select 1 from private.student_booking_hours where student_id=_owner) end;
$function$;

CREATE OR REPLACE FUNCTION private.booking_pair_allowed(_tutor uuid, _student uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select exists(select 1 from public.profiles s join public.tutor_profiles t on t.user_id=_tutor
    where s.id=_student and s.role='student' and s.demo_dataset is not distinct from t.demo_dataset);
$function$;

CREATE OR REPLACE FUNCTION private.booking_tutor_visible(_tutor uuid, _viewer uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
 select exists(select 1 from public.tutor_profiles t join public.profiles p on p.id=t.user_id
  where t.user_id=_tutor and p.role='tutor' and not p.identity_correction_required and t.is_approved and t.is_accepting_students
   and (t.demo_dataset is null or t.demo_dataset=(select demo_dataset from public.profiles where id=_viewer)));
$function$;

CREATE OR REPLACE FUNCTION private.booking_time_open(_tutor uuid, _student uuid, _starts timestamp with time zone, _duration integer)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  with local_time as (
    select _starts at time zone 'Africa/Johannesburg' as starts,_starts+make_interval(mins=>_duration) as ends
  ), slot as (
    select starts::date as day,extract(hour from starts)::integer*60+extract(minute from starts)::integer as minute,ends
    from local_time where _duration in (30,60,90,120) and _starts>=now()+interval '2 hours'
      and starts::date<=private.booking_local_today()+365 and extract(second from starts)=0 and extract(minute from starts) in (0,30)
  )
  select exists(select 1 from slot s
    where exists(select 1 from private.booking_day_hours(_tutor,s.day,true) h
      where h.start_minute<=s.minute and h.end_minute>=s.minute+_duration)
    and (_student is null or (
      not exists(select 1 from private.student_booking_preferences where student_id=_student)
      and not private.has_open_booking_hours(_student,false)
      and not exists(select 1 from private.booking_day_overrides d where d.owner=_student and d.day=s.day)
    ) or exists(select 1 from private.booking_day_hours(_student,s.day,false) h
      where h.start_minute<=s.minute and h.end_minute>=s.minute+_duration))
    and not exists(select 1 from public.bookings b where b.status='confirmed' and b.tutor_id=_tutor and b.starts_at<s.ends and b.ends_at>_starts)
    and not exists(select 1 from public.bookings b where b.status='confirmed' and b.student_id=_student and b.starts_at<s.ends and b.ends_at>_starts));
$function$;

CREATE OR REPLACE FUNCTION private.lock_booking_participants(_student uuid, _tutor uuid)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  perform pg_advisory_xact_lock(hashtextextended(least(_student, _tutor)::text, 367));
  perform pg_advisory_xact_lock(hashtextextended(greatest(_student, _tutor)::text, 367));
end;
$function$;

CREATE OR REPLACE FUNCTION private.lesson_payment_secured(_booking uuid)
 RETURNS boolean
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select exists (select 1 from public.payments where booking_id = _booking and status = 'paid');
$function$;

CREATE OR REPLACE FUNCTION private.lesson_credit_balance(_student uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  with purchases as (
    select coalesce(sum(lesson_credits_awarded),0) as purchased from private.billing_events
    where owner = _student and lesson_credits_awarded > 0
  ), usage as (
    select count(*) filter (where f.state in ('held','disputed')) as reserved,
      count(*) filter (where f.state = 'released') as used,
      count(*) filter (where f.state = 'refunded') as restored
    from public.payments p join private.lesson_funds f on f.payment_id = p.id
    where p.payer_id = _student and f.source = 'package'
  )
  select jsonb_build_object('purchased',p.purchased,'reserved',u.reserved,'used',u.used,'restored',u.restored,
    'available',greatest(p.purchased - u.reserved - u.used,0))
  from purchases p cross join usage u;
$function$;

CREATE OR REPLACE FUNCTION public.request_tutoring_booking(_tutor uuid, _student uuid, _subject bigint, _starts_at timestamp with time zone, _duration integer, _mode text, _type text, _notes text, _curriculum text)
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  caller uuid := (select auth.uid());
  rate numeric;
  modes text[];
  capacity text;
  booking_id uuid;
  finish timestamptz;
begin
  perform private.assert_platform_available();
  if caller is null or _tutor is null or _student is null or _student = _tutor or caller not in (_student, _tutor) then
    raise exception 'Only the student or tutor can make this request.' using errcode = '42501';
  end if;
  if not exists (select 1 from public.profiles where id = _student and role = 'student') then
    raise exception 'Select a student account.' using errcode = '42501';
  end if;
  perform private.lock_booking_participants(_student, _tutor);
  select case _mode when 'online' then online_hourly_rate when 'in-person' then in_person_hourly_rate end, teaching_modes, students_per_session into rate, modes, capacity
  from public.tutor_profiles where user_id = _tutor and is_approved and is_accepting_students
    and exists (select 1 from public.profiles where id = _tutor and role = 'tutor')
  for share;
  if not private.booking_pair_allowed(_tutor,_student) then raise exception 'This student is unavailable.' using errcode='PT404'; end if;
  if caller=_tutor and not private.has_open_booking_hours(_student,false) then
    raise exception 'The student needs to set their availability before receiving a request.' using errcode='PT409';
  end if;
  if rate is null or rate <= 0 then raise exception 'This tutor is not taking booking requests.' using errcode = 'PT409'; end if;
  if _duration is null or _duration not in (30,60,90,120) or _starts_at is null
    or _mode is null or not (_mode = any(modes))
    or _type is null or _type not in ('individual','small-group','medium-group')
    or (_type = 'small-group' and coalesce(capacity,'1') = '1')
    or (_type = 'medium-group' and coalesce(capacity,'1') not in ('5-8','9+'))
    or char_length(coalesce(_notes,'')) > 2000
    or not exists (
      select 1 from public.tutor_subjects ts
      join public.profiles p on p.id=ts.tutor_id
      join public.subjects s on s.id=ts.subject_id and s.is_active
      where ts.tutor_id=_tutor and ts.subject_id=_subject
        and (cardinality(ts.curriculum_codes)>0 or cardinality(p.curriculum_codes)=0)
        and (_curriculum is null or _curriculum=any(ts.curriculum_codes))
    )
  then raise exception 'Choose an offered subject, teaching format and duration.' using errcode = '22023'; end if;

  finish := _starts_at + make_interval(mins => _duration);
  select id into booking_id from public.bookings
  where student_id = _student and tutor_id = _tutor and proposed_by = caller and status in ('pending','confirmed')
    and starts_at = _starts_at and ends_at = finish and subject_id = _subject and curriculum_code is not distinct from _curriculum
    and teaching_mode = _mode and session_type = _type and coalesce(special_requests,'') = btrim(coalesce(_notes,''));
  if found then return booking_id; end if;
  if not private.booking_time_open(_tutor,_student,_starts_at,_duration)
  then raise exception 'That time is no longer available. Choose another time.' using errcode = 'PT409'; end if;
  if exists (select 1 from public.bookings where tutor_id = _tutor and student_id = _student and status = 'pending'
    and starts_at < finish and ends_at > _starts_at)
  then raise exception 'There is already a pending request for this time.' using errcode = 'PT409'; end if;
  insert into public.bookings(student_id,tutor_id,subject_id,starts_at,ends_at,teaching_mode,session_type,duration_minutes,
    hourly_rate,total_amount,special_requests,proposed_by,curriculum_code)
  values (_student,_tutor,_subject,_starts_at,finish,_mode,_type,_duration,rate,round(rate * _duration / 60,2),nullif(btrim(_notes),''),caller,_curriculum)
  returning id into booking_id;
  return booking_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.respond_to_booking_legacy(_booking uuid, _action text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare caller uuid := (select auth.uid()); item public.bookings%rowtype; next_status text;
begin
  perform private.assert_platform_available();
  select * into item from public.bookings where id = _booking;
  if not found or caller is null or caller not in (item.student_id,item.tutor_id) then
    raise exception 'This booking is unavailable.' using errcode = '42501';
  end if;
  perform private.lock_booking_participants(item.student_id,item.tutor_id);
  select * into strict item from public.bookings where id = _booking for update;

  if _action in ('accept','decline') then
    if caller = coalesce(item.proposed_by,item.student_id) then
      raise exception 'The other participant must respond to this request.' using errcode = '42501';
    end if;
    next_status := case when _action = 'accept' then 'confirmed' else 'declined' end;
    if item.status = next_status then return next_status; end if;
    if item.status <> 'pending' then raise exception 'This request has already been decided.' using errcode = 'PT409'; end if;
    if _action = 'accept' and (item.starts_at <= now() or exists (
      select 1 from public.bookings b where b.status = 'confirmed'
        and (b.tutor_id = item.tutor_id or b.student_id = item.student_id)
        and b.starts_at < item.ends_at and b.ends_at > item.starts_at
    )) then raise exception 'That time is no longer available. Decline and arrange a different time.' using errcode = 'PT409'; end if;
  elsif _action = 'cancel' then
    next_status := 'cancelled';
    if item.status = next_status then return next_status; end if;
    if item.starts_at <= now() or not (item.status = 'confirmed' or
      (item.status = 'pending' and caller = coalesce(item.proposed_by,item.student_id))) then
      raise exception 'This booking cannot be cancelled.' using errcode = 'PT409';
    end if;
  elsif _action = 'complete' then
    next_status := 'completed';
    if caller <> item.tutor_id then raise exception 'Only the tutor can mark a session complete.' using errcode = '42501'; end if;
    if item.status = next_status then return next_status; end if;
    if item.status <> 'confirmed' or item.ends_at > now() then
      raise exception 'Only a confirmed session that has ended can be completed.' using errcode = 'PT409';
    end if;
  else raise exception 'Choose a booking action.' using errcode = '22023';
  end if;

  update public.bookings set status = next_status,
    confirmed_at = case when next_status = 'confirmed' then clock_timestamp() else item.confirmed_at end
  where id = item.id;
  return next_status;
end;
$function$;

CREATE OR REPLACE FUNCTION public.respond_to_tutoring_booking(_booking uuid, _action text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare actor uuid := (select auth.uid()); item public.bookings%rowtype; membership private.memberships%rowtype;
  paid_package boolean; eligible boolean; credits bigint;
begin
  if _action = 'complete' then return public.confirm_lesson_outcome(_booking,true,''); end if;
  if _action not in ('accept','cancel') then return public.respond_to_booking_legacy(_booking,_action); end if;
  perform private.assert_platform_available();
  select * into item from public.bookings where id=_booking and actor in (student_id,tutor_id);
  if not found then raise exception 'This booking is unavailable.' using errcode='42501'; end if;
  perform private.lock_booking_participants(item.student_id,item.tutor_id);
  select * into strict item from public.bookings where id=_booking for update;
  if _action='cancel' and item.status='confirmed' and item.starts_at < now()+interval '2 hours' then
    raise exception 'Online cancellation closes two hours before the lesson. Contact support if you need help.' using errcode='PT409';
  end if;
  if _action='accept' and item.status='pending' then
    if actor=coalesce(item.proposed_by,item.student_id) then
      raise exception 'The other participant must respond to this request.' using errcode='42501';
    end if;
    if not private.booking_tutor_visible(item.tutor_id,actor) or not private.booking_pair_allowed(item.tutor_id,item.student_id)
      or not private.booking_time_open(item.tutor_id,item.student_id,item.starts_at,item.duration_minutes) then
      raise exception 'This time no longer matches both schedules. Ask for another time at least two hours ahead.' using errcode='PT409';
    end if;
    membership := private.sync_membership(item.student_id);
    select p.lesson_credits>0 into paid_package from private.billing_plans p where p.id=membership.plan_id;
    credits := (private.lesson_credit_balance(item.student_id)->>'available')::bigint;
    eligible := item.duration_minutes<=60;
    if paid_package and (not eligible or credits<1) then
      raise exception '%',case when not eligible then 'Package bookings must be 60 minutes or less.'
        else 'The student has no available package credits. No booking was accepted.' end using errcode='PT409';
    end if;
    if eligible and credits>0 then
      perform private.fund_accepted_booking(item.id,'package',true,gen_random_uuid(),item.student_id,true);
    end if;
  end if;
  return public.respond_to_booking_legacy(_booking,_action);
end;
$function$;

CREATE OR REPLACE FUNCTION private.settle_lesson(_booking uuid, _release boolean)
 RETURNS void
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare funds private.lesson_funds%rowtype; charge public.payments%rowtype; refund_cents integer;
begin
  select * into funds from private.lesson_funds where booking_id=_booking and state in ('held','disputed') for update;
  if not found then return; end if;
  select * into strict charge from public.payments where id=funds.payment_id;
  if _release and charge.status <> 'paid' then
    raise exception 'Lesson payment must be secured before releasing earnings.' using errcode='PT409';
  end if;
  update private.lesson_funds set state=case when _release then 'released' else 'refunded' end, settled_at=now()
    where booking_id=_booking;
  if _release then
    perform private.bump_workspace(charge.payee_id);
    insert into public.notifications(user_id,kind,title,body,data)
    values(charge.payee_id,'payment','Lesson earnings released',
      'The lesson has been settled. Your earnings are available for withdrawal.',
      jsonb_build_object('tab','earnings','paymentId',charge.id));
  else
    refund_cents := case when charge.status <> 'paid' then 0 when funds.source='package' then funds.top_up_cents
      else round(charge.amount*100)::integer end;
    update public.payments set status='refunded' where id=charge.id;
    if funds.source='package' then
      perform private.billing_lock(charge.payer_id);
      update private.memberships set credits_used=greatest(credits_used-1,0)
        where owner=charge.payer_id and period_start=funds.credit_period and period_end>now();
    end if;
    perform private.record_mock_billing(charge.payer_id,gen_random_uuid(),'refund',_booking::text,refund_cents,private.mock_billing_result(true));
    insert into public.notifications(user_id,kind,title,body,data)
    values(charge.payer_id,'payment',
      case when funds.source='package' and refund_cents=0 then 'Your lesson credit was returned'
           else 'Your lesson refund was recorded' end,
      case when funds.source='checkout' then 'The simulated refund was returned to the original payment method.'
           when refund_cents > 0 then 'One lesson credit was returned and the simulated top-up was refunded.'
           else 'One lesson credit was returned to your balance.' end,jsonb_build_object('tab','payments','paymentId',charge.id));
  end if;
end;
$function$;

CREATE OR REPLACE FUNCTION private.lesson_billing_summary(_booking uuid, _actor uuid)
 RETURNS jsonb
 LANGUAGE sql
 STABLE
 SET search_path TO ''
AS $function$
  select jsonb_build_object(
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

CREATE OR REPLACE FUNCTION private.refund_cancelled_lesson()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
  if old.status is distinct from new.status and new.status='cancelled' then
    perform private.settle_lesson(new.id,false);
  end if;
  return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.confirm_lesson_outcome(_booking uuid, _happened boolean, _reason text)
 RETURNS text
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare actor uuid := private.billing_account(); lesson public.bookings%rowtype;
  previous private.lesson_outcomes%rowtype; responses integer; confirmed integer; result text; names record;
begin
  perform private.assert_platform_available();
  select * into lesson from public.bookings where id=_booking and actor in (student_id,tutor_id);
  if not found then raise exception 'This lesson is unavailable.' using errcode='42501'; end if;
  perform private.lock_booking_participants(lesson.student_id,lesson.tutor_id);
  select * into strict lesson from public.bookings where id=_booking for update;
  select * into previous from private.lesson_outcomes where booking_id=_booking and participant=actor;
  if found then
    if previous.happened is not distinct from _happened and coalesce(previous.reason,'')=btrim(coalesce(_reason,'')) then
      return 'recorded';
    end if;
    raise exception 'Your response was already recorded. Use the ticket if it needs review.' using errcode='PT409';
  end if;
  if lesson.status <> 'confirmed' or lesson.ends_at > now() then
    raise exception 'Respond after the scheduled end of a confirmed lesson.' using errcode='PT409';
  end if;
  if lesson.payment_required and not private.lesson_payment_secured(_booking) then
    raise exception 'This lesson needs a payment or package credit before its outcome can be recorded.' using errcode='PT409';
  end if;
  if _happened is null or char_length(coalesce(_reason,''))>2000
    or (not _happened and char_length(btrim(coalesce(_reason,'')))<10) then
    raise exception 'Give a reason of 10 to 2,000 characters if the lesson did not happen.' using errcode='22023';
  end if;
  insert into private.lesson_outcomes values(_booking,actor,_happened,nullif(btrim(_reason),''),now());
  perform private.bump_workspace(least(lesson.student_id,lesson.tutor_id));
  perform private.bump_workspace(greatest(lesson.student_id,lesson.tutor_id));
  select count(*),count(*) filter(where happened) into responses,confirmed from private.lesson_outcomes where booking_id=_booking;
  if exists(select 1 from public.booking_safety_cases where booking_id=_booking and dispute) then return 'disputed'; end if;
  if responses=2 then
    if confirmed=1 then
      perform private.open_lesson_dispute(lesson,'The student and tutor gave different answers about whether this lesson happened.');
      return 'disputed';
    end if;
    result := case when confirmed=2 then 'completed' else 'no_show' end;
    perform private.settle_lesson(_booking,confirmed=2);
    update public.bookings set status=result where id=_booking;
    return result;
  end if;
  select * into names from private.lesson_notification_names(lesson.student_id,lesson.tutor_id);
  insert into public.notifications(user_id,kind,title,body,data)
  values(case when actor=lesson.student_id then lesson.tutor_id else lesson.student_id end,'booking',
    case when actor=lesson.student_id then 'Confirm the lesson you taught' else 'Confirm your lesson' end,
    format('A response from %s is ready. Open Calendar to confirm whether the lesson took place.',
      case when actor=lesson.student_id then names.student_name else names.tutor_name end),
    jsonb_build_object('tab','calendar','bookingId',_booking));
  return 'recorded';
end;
$function$;
