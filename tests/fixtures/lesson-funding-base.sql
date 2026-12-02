-- Minimal production-shaped scheduling/settlement tables for the real functions.
alter table public.profiles add column curriculum_codes text[] not null default '{}',add column demo_dataset text;
alter table public.subjects add column is_active boolean not null default true;
alter table public.tutor_profiles add column public_name text,add column is_accepting_students boolean not null default true,
 add column online_hourly_rate numeric default 400,add column in_person_hourly_rate numeric default 500,
 add column teaching_modes text[] not null default array['online','in-person'],add column students_per_session text default '1',add column demo_dataset text;
create table public.tutor_subjects(tutor_id uuid,subject_id bigint,curriculum_codes text[] not null default '{}');
alter table public.bookings alter column id set default gen_random_uuid(),alter column status set default 'pending';
alter table public.bookings add column ends_at timestamptz,add column payment_required boolean not null default true,add column hourly_rate numeric,add column teaching_mode text,add column session_type text default 'individual',
 add column proposed_by uuid,add column confirmed_at timestamptz,add column special_requests text,add column curriculum_code text,
 add column currency text not null default 'ZAR',add column created_at timestamptz not null default now(),add column updated_at timestamptz not null default now();
alter table public.payments alter column id set default gen_random_uuid();
alter table public.payments add column currency text not null default 'ZAR',add column created_at timestamptz not null default now(),add column updated_at timestamptz not null default now();
create unique index one_lesson_payment on public.payments(booking_id);
alter table private.lesson_funds add column settled_at timestamptz;
alter table private.lesson_funds alter column state set default 'held';
create unique index one_lesson_fund on private.lesson_funds(booking_id);
create table public.tutor_booking_hours(tutor_id uuid,weekday smallint,start_minute smallint,end_minute smallint);
create table private.student_booking_hours(student_id uuid,weekday smallint,start_minute smallint,end_minute smallint);
create table private.student_booking_preferences(student_id uuid primary key);
create table private.booking_day_overrides(owner uuid,day date,start_minute smallint,end_minute smallint,primary key(owner,day));
create table private.lesson_outcomes(booking_id uuid,participant uuid,happened boolean,reason text,created_at timestamptz,primary key(booking_id,participant));
create table public.booking_safety_cases(id uuid primary key default gen_random_uuid(),booking_id uuid,reporter_id uuid,dispute boolean default false,
 reference text,category_reference text,case_reference text,status text default 'new');
create function private.lesson_notification_names(uuid,uuid) returns table(student_name text,tutor_name text) language sql as $$select 'Student'::text,'Tutor'::text$$;
create function private.open_lesson_dispute(_lesson public.bookings,_reason text) returns void language plpgsql as $$begin
 insert into public.booking_safety_cases(booking_id,dispute) values(_lesson.id,true);update private.lesson_funds set state='disputed' where booking_id=_lesson.id and state='held';end$$;
CREATE OR REPLACE FUNCTION private.award_lesson_credits()
 RETURNS trigger
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
begin
  if new.kind in ('subscription','renewal') and new.status = 'succeeded' then
    new.lesson_credits_awarded := coalesce((select lesson_credits from private.billing_plans where id = new.target and audience = 'student'),0);
  end if;
  return new;
end;
$function$;
create trigger package_charge_credits before insert on private.billing_events for each row execute function private.award_lesson_credits();
