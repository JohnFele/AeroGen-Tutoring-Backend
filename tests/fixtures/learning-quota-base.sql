do $$begin create role service_role;exception when duplicate_object then null;end$$;
grant usage on schema public,auth to service_role;
alter table public.profiles add column is_verified boolean not null default true,
 add column profile_setup_pending boolean not null default false,
 add column identity_correction_required boolean not null default false,
 add column study_grade smallint,add column study_level_code text,add column email text,add column phone text;
alter table auth.users add column email_confirmed_at timestamptz,add column phone text,add column phone_confirmed_at timestamptz;
create table public.education_levels(code text primary key,name text);
create table public.tutor_profiles(user_id uuid primary key references public.profiles(id),is_approved boolean not null default false);
create table private.recurring_booking_requests(id uuid primary key default gen_random_uuid(),owner uuid references public.profiles(id),request_id uuid,payload jsonb,unique(owner,request_id));
create table private.tutor_identity_claims(identity_key text primary key,owner uuid references public.profiles(id));
