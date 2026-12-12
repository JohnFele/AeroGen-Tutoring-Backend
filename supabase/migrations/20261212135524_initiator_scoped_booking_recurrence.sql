-- JOH-36. Preview permissions use the creator, not the recipient's membership.
-- The existing recurring_request_feature insert trigger remains the write gate.
create function private.recurring_booking_options(_tutor uuid,_student uuid,_starts timestamptz,_duration integer,_frequency text,_count integer)
returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=(select auth.uid());result jsonb;
begin
 perform private.assert_platform_available();
 if actor is null or _tutor is null or _student is null or actor not in(_tutor,_student) or not private.booking_pair_allowed(_tutor,_student) then
  raise exception 'Choose a valid tutor and student.' using errcode='42501';
 end if;
 if _frequency is null or _frequency not in('daily','weekly','monthly') or _count is null or _count not between 2 and 12
 or _duration is null or _duration not in(30,60,90,120) or _starts is null or not isfinite(_starts) then
  raise exception 'Choose a valid start, duration and 2 to 12 daily, weekly or monthly lessons.' using errcode='22023';
 end if;
 perform private.assert_feature(actor,'booking.recurring.'||_frequency);
 select jsonb_agg(jsonb_build_object('starts_at',r.starts_at,'available',
  private.booking_time_open(_tutor,_student,r.starts_at,_duration)
  and not exists(select 1 from public.bookings b where b.tutor_id=_tutor and b.student_id=_student and b.status='pending'
   and b.starts_at<r.starts_at+make_interval(mins=>_duration) and b.ends_at>r.starts_at)) order by r.occurrence)
 into result from private.recurring_lesson_dates(_starts,_frequency,_count) r;
 return result;
end;$$;
create or replace function public.recurring_booking_options(_tutor uuid,_student uuid,_starts timestamptz,_duration integer,_frequency text,_count integer)
returns jsonb language sql security invoker set search_path='' as $$select private.recurring_booking_options(_tutor,_student,_starts,_duration,_frequency,_count);$$;
revoke all on function private.recurring_booking_options(uuid,uuid,timestamptz,integer,text,integer),public.recurring_booking_options(uuid,uuid,timestamptz,integer,text,integer) from public,anon,authenticated,service_role;
grant execute on function private.recurring_booking_options(uuid,uuid,timestamptz,integer,text,integer),public.recurring_booking_options(uuid,uuid,timestamptz,integer,text,integer) to authenticated;
revoke all on private.recurring_booking_requests from public,anon,authenticated,service_role;
-- No new tables/jobs and no rewrite of bookings, payment contracts or funding.
notify pgrst,'reload schema';
