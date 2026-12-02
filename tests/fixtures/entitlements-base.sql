create role service_role;
grant usage on schema public,auth to service_role;
alter table public.profiles add column is_verified boolean not null default true,
 add column profile_setup_pending boolean not null default false,
 add column identity_correction_required boolean not null default false;
create table public.tutor_profiles(user_id uuid primary key references public.profiles(id),is_approved boolean not null default false);
create table private.learner_age_profiles(student_id uuid primary key references public.profiles(id),birth_date date);
create table private.learning_clearances(student_id uuid primary key references public.profiles(id),basis text,needs_profile_age boolean default false,revoked_at timestamptz);
create table private.learning_plans(id uuid primary key default gen_random_uuid(),student_id uuid references public.profiles(id));
create table private.learning_goals(id uuid primary key default gen_random_uuid(),plan_id uuid references private.learning_plans(id),status text,achieved_at timestamptz);
create table private.learning_access(plan_id uuid references private.learning_plans(id),tutor_id uuid references public.profiles(id),status text,expires_at timestamptz);
create table private.recurring_booking_requests(id uuid primary key default gen_random_uuid(),owner uuid references public.profiles(id),request_id uuid,payload jsonb,unique(owner,request_id));
create function private.learning_tutor_approved(_tutor uuid) returns boolean language sql stable set search_path='' as $$select exists(select 1 from public.tutor_profiles where user_id=_tutor and is_approved)$$;
create function private.learning_age_state(_student uuid) returns text language plpgsql stable set search_path='' as $$
declare birth date; cleared private.learning_clearances;
begin
 select birth_date into birth from private.learner_age_profiles where student_id=_student;
 select * into cleared from private.learning_clearances where student_id=_student;
 if cleared.revoked_at is not null then return 'restricted'; end if;
 if cleared.student_id is not null and cleared.basis='documented_authorisation' then return 'enabled'; end if;
 if birth is null then return 'missing_birth_date'; end if;
 if birth>(current_date-interval '18 years')::date then return 'guardian_required'; end if;
 return 'enabled';
end;$$;
create function private.my_learning_progress(uuid) returns jsonb language sql as $$select '{"plans":[],"candidates":[],"enabled":true}'::jsonb$$;
create function private.apply_learning_action(text,uuid,integer,uuid,jsonb) returns jsonb language sql as $$select '{"saved":true}'::jsonb$$;
create table private.learning_tutorial_views(user_id uuid,seen_at timestamptz);
