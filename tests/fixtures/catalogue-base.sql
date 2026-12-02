create role anon; create role authenticated;
create schema auth; create schema private;
grant usage on schema auth,private to anon,authenticated;
create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
create function auth.jwt() returns jsonb language sql stable as $$select coalesce(nullif(current_setting('request.jwt.claims',true),''),'{}')::jsonb$$;
create table auth.users(id uuid primary key,email text);
create table public.profiles(id uuid primary key,first_name text,last_name text,role text);
create function private.is_platform_admin() returns boolean language sql stable security definer set search_path='' as $$select coalesce(auth.jwt()->>'aal'='aal2',false) and exists(select 1 from public.profiles where id=auth.uid() and role in ('admin','superUser'))$$;
create table public.notifications(id uuid primary key default gen_random_uuid(),user_id uuid,kind text,title text,body text,data jsonb);
create table private.billing_plans(id text primary key,audience text,name text,price_cents integer,lesson_credits integer default 0,fee_bps integer default 0);
insert into private.billing_plans values('payg','student','Pay Per Session',0,0,0),('learning','student','Learning Package',179900,8,0),('premium','student','Premium Success',349900,16,0),('basic','tutor','Basic Tutor',0,0,1500),('pro','tutor','Pro Tutor',19900,0,1000),('elite','tutor','Elite Tutor',39900,0,500);
create table private.memberships(owner uuid primary key,plan_id text references private.billing_plans(id),next_plan_id text references private.billing_plans(id),period_start timestamptz,period_end timestamptz,credits_used integer default 0,renewal_succeeds boolean default true);
create table private.billing_events(id uuid primary key default gen_random_uuid(),owner uuid,request_id uuid,kind text,target text,amount_cents integer,status text,created_at timestamptz default now(),subscription_details jsonb,lesson_credits_awarded integer default 0,unique(owner,request_id));
create table public.bookings(id uuid primary key,student_id uuid,tutor_id uuid,subject_id uuid,starts_at timestamptz,duration_minutes integer,status text,total_amount numeric);
create table public.subjects(id uuid primary key,name text);
create table public.payments(id uuid primary key,booking_id uuid,payer_id uuid,payee_id uuid,amount numeric,platform_fee numeric,status text,provider text,provider_reference text,paid_at timestamptz);
create table private.lesson_funds(booking_id uuid,payment_id uuid,source text,credit_period timestamptz,state text,top_up_cents integer default 0);
create function private.billing_account() returns uuid language plpgsql stable set search_path='' as $$
declare actor uuid:=auth.uid();begin
 if actor is null or not exists(select 1 from public.profiles where id=actor and role in ('student','tutor')) then
  raise exception 'Use your own student or tutor account for billing.' using errcode='42501';end if;
 return actor;
end$$;
create function private.billing_lock(uuid) returns void language sql as $$select pg_advisory_xact_lock(839)$$;
create function private.assert_platform_available() returns void language plpgsql as $$begin end$$;
create function private.bump_workspace(uuid) returns void language plpgsql as $$begin end$$;
create function private.lock_booking_participants(uuid,uuid) returns void language plpgsql as $$begin end$$;
create function private.mock_billing_result(boolean) returns text language sql as $$select case when $1 then 'succeeded' else 'failed' end$$;
create function private.billing_notice(uuid,text,text,text) returns void language plpgsql as $$begin end$$;
create function private.billing_replay(uuid,uuid,text,text) returns jsonb language sql as $$select null::jsonb$$;
create function private.record_mock_billing(uuid,uuid,text,text,integer,text) returns jsonb language plpgsql as $$
declare result private.billing_events;
begin insert into private.billing_events(owner,request_id,kind,target,amount_cents,status) values($1,$2,$3,$4,$5,$6) returning * into result; return to_jsonb(result); end$$;
create function private.lesson_credit_balance(uuid) returns jsonb language sql as $$select '{"available":0}'::jsonb$$;
create function private.lesson_credit_allowance_cents() returns integer language sql as $$select 23000$$;
create function private.tutor_billing_performance(uuid) returns jsonb language sql as $$select '{}'::jsonb$$;
create function private.payout_balance(uuid) returns bigint language sql as $$select 0::bigint$$;
