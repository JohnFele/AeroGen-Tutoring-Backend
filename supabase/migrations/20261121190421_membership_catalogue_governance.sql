-- Versioned catalogue; existing paid contracts always keep their immutable plan IDs.
create table private.membership_catalogues (
 id uuid primary key default gen_random_uuid(), version bigint generated always as identity unique,
 revision integer not null default 1 check(revision>0),
 base_id uuid references private.membership_catalogues(id),
 proposer uuid references public.profiles(id), request_id uuid, payload jsonb not null, unique(proposer,request_id),
 status text not null default 'draft' check(status in ('draft','pending','published','superseded','rejected')),
 created_at timestamptz not null default now(), updated_at timestamptz not null default now(), published_at timestamptz
);
create table private.membership_catalogue_current (
 singleton boolean primary key default true check(singleton),
 catalogue_id uuid not null references private.membership_catalogues(id)
);
create table private.membership_catalogue_votes (
 catalogue_id uuid not null references private.membership_catalogues(id), revision integer not null,
 actor uuid not null references public.profiles(id), decision text not null check(decision in ('approve','reject')),
 reason text not null check(char_length(btrim(reason)) between 10 and 2000),
 created_at timestamptz not null default now(), primary key(catalogue_id,revision,actor)
);
create table private.membership_catalogue_audit (
 id bigint generated always as identity primary key, catalogue_id uuid not null references private.membership_catalogues(id),
 actor uuid references public.profiles(id), action text not null, revision integer not null,
 snapshot jsonb not null, created_at timestamptz not null default now()
);
create index membership_catalogue_base_idx on private.membership_catalogues(base_id);
create index membership_catalogue_proposer_idx on private.membership_catalogues(proposer);
create index membership_catalogue_audit_idx on private.membership_catalogue_audit(catalogue_id,id);
create index membership_catalogue_votes_actor_idx on private.membership_catalogue_votes(actor);
alter table private.membership_catalogues enable row level security;
alter table private.membership_catalogue_current enable row level security;
alter table private.membership_catalogue_votes enable row level security;
alter table private.membership_catalogue_audit enable row level security;
revoke all on private.membership_catalogues,private.membership_catalogue_current,private.membership_catalogue_votes,private.membership_catalogue_audit from public,anon,authenticated;

alter table private.billing_plans add column catalogue_id uuid references private.membership_catalogues(id),
 add column package_key text, add column tier text, add column description text not null default '',
 add column features jsonb not null default '[]', add column limits jsonb not null default '{}';
create index billing_plans_catalogue_idx on private.billing_plans(catalogue_id);

create function private.validate_membership_catalogue(_payload jsonb) returns void
language plpgsql set search_path='' as $$
declare p jsonb; f jsonb; n text; v jsonb;
begin
 if jsonb_typeof(_payload) is distinct from 'object' or (select count(*) from jsonb_object_keys(_payload))<>5 or
   exists(select 1 from jsonb_object_keys(_payload) k where k not in ('name','reason','requiredApprovals','model','packages'))
   or jsonb_typeof(_payload->'name') is distinct from 'string' or jsonb_typeof(_payload->'reason') is distinct from 'string' or char_length(coalesce(btrim(_payload->>'name'),'')) not between 4 and 100
   or char_length(coalesce(btrim(_payload->>'reason'),'')) not between 10 and 2000
   or coalesce(_payload->>'requiredApprovals','') not in ('2','3') or jsonb_typeof(_payload->'requiredApprovals') is distinct from 'number'
   or coalesce(_payload->>'model','') not in ('legacy','software')
   or jsonb_typeof(_payload->'packages') is distinct from 'array'
 then raise exception 'Enter a release name, reason, membership model and two or three required approvals.' using errcode='22023'; end if;
 if jsonb_array_length(_payload->'packages') not between 2 and 20 then raise exception 'Include two to twenty packages.' using errcode='22023'; end if;
 for p in select value from jsonb_array_elements(_payload->'packages') loop
  if jsonb_typeof(p) is distinct from 'object' or (select count(*) from jsonb_object_keys(p))<>10 or
    exists(select 1 from jsonb_object_keys(p) k where k not in ('key','audience','tier','name','description','priceCents','lessonCredits','commissionBps','features','limits'))
    or coalesce(p->>'key','') !~ '^[a-z][a-z0-9-]{1,39}$'
    or coalesce(p->>'audience','') not in ('student','tutor') or coalesce(p->>'tier','') not in ('free','pro','premium')
    or jsonb_typeof(p->'name') is distinct from 'string' or jsonb_typeof(p->'description') is distinct from 'string'
    or char_length(coalesce(btrim(p->>'name'),'')) not between 2 and 80
    or char_length(coalesce(btrim(p->>'description'),'')) not between 5 and 400
  then raise exception 'Enter valid package keys, audiences, tiers, names and descriptions.' using errcode='22023'; end if;
  foreach n in array array['priceCents','lessonCredits','commissionBps'] loop
   if jsonb_typeof(p->n) is distinct from 'number' or coalesce(p->>n,'') !~ '^[0-9]{1,8}$'
    then raise exception 'Prices, credits and commissions must be nonnegative integers.' using errcode='22023'; end if;
  end loop;
  if (p->>'priceCents')::integer>10000000 or (p->>'lessonCredits')::integer>1000 or (p->>'commissionBps')::integer>3000
    or ((p->>'tier'='free') is distinct from ((p->>'priceCents')::integer=0))
    or (p->>'audience'='student' and (p->>'commissionBps')::integer<>0)
    or ((p->>'audience'='tutor' or p->>'tier'='free' or _payload->>'model'='software') and (p->>'lessonCredits')::integer<>0)
  then raise exception 'Check package price, credits and commission. Software plans cannot grant lesson credits.' using errcode='22023'; end if;
  if jsonb_typeof(p->'features') is distinct from 'array' or jsonb_typeof(p->'limits') is distinct from 'object'
   then raise exception 'Supply the benefits and supported limits.' using errcode='22023'; end if;
  if jsonb_array_length(p->'features')>20 then raise exception 'Use at most twenty benefits.' using errcode='22023'; end if;
  for f in select value from jsonb_array_elements(p->'features') loop
   if jsonb_typeof(f) is distinct from 'object' or jsonb_typeof(f->'text') is distinct from 'string' or char_length(coalesce(btrim(f->>'text'),'')) not between 2 and 180
     or jsonb_typeof(f->'included') is distinct from 'boolean' or exists(select 1 from jsonb_object_keys(f) k where k not in ('text','included'))
    then raise exception 'Each benefit needs text and an included flag.' using errcode='22023'; end if;
  end loop;
  for n,v in select key,value from jsonb_each(p->'limits') loop
   if n not in ('activePlans','activeGoals','templates') or jsonb_typeof(v) is distinct from 'number' or v::text !~ '^[0-9]{1,5}$' or v::text::integer>10000
    then raise exception 'Unsupported feature limit.' using errcode='22023'; end if;
  end loop;
 end loop;
 if (select count(*) from jsonb_array_elements(_payload->'packages')) <>
    (select count(distinct value->>'key') from jsonb_array_elements(_payload->'packages'))
  then raise exception 'Package keys must be unique.' using errcode='22023'; end if;
 foreach n in array array['student','tutor'] loop
  if (select count(*) from jsonb_array_elements(_payload->'packages') entry where entry->>'audience'=n and entry->>'tier'='free')<>1
   then raise exception 'Keep one free package for each audience.' using errcode='22023'; end if;
 end loop;
end $$;

create function private.current_free_plan(_audience text) returns text language sql stable set search_path='' as $$
 select p.id from private.billing_plans p join private.membership_catalogue_current c on c.catalogue_id=p.catalogue_id
 where p.audience=_audience and p.price_cents=0 limit 1;
$$;

create function private.membership_catalogue_snapshot(_id uuid) returns jsonb language sql stable set search_path='' as $$
 select to_jsonb(c) || jsonb_build_object(
 'proposerName',(select concat_ws(' ',p.first_name,p.last_name) from public.profiles p where p.id=c.proposer),
 'votes',coalesce((select jsonb_agg(jsonb_build_object('actor',v.actor,'name',concat_ws(' ',p.first_name,p.last_name),
  'decision',v.decision,'reason',v.reason,'createdAt',v.created_at,'eligible',p.role in ('admin','superUser'))
  order by v.created_at,v.actor) from private.membership_catalogue_votes v join public.profiles p on p.id=v.actor
  where v.catalogue_id=c.id and v.revision=c.revision),'[]'::jsonb))
 from private.membership_catalogues c where c.id=_id;
$$;
create function private.admin_membership_catalogues(_page integer default 1) returns jsonb
language plpgsql security definer set search_path='' as $$
declare active uuid;
begin
 if not private.is_platform_admin() then raise exception 'Verified administrator access required.' using errcode='42501'; end if;
 if _page is null or _page not between 1 and 10000 then raise exception 'Choose a valid page.' using errcode='22023'; end if;
 select catalogue_id into active from private.membership_catalogue_current where singleton;
 return jsonb_build_object('active',private.membership_catalogue_snapshot(active),
  'versions',coalesce((select jsonb_agg(private.membership_catalogue_snapshot(id) order by version desc)
    from (select id,version from private.membership_catalogues order by version desc offset ((_page-1)*5) limit 5) q),'[]'::jsonb),
  'total',(select count(*) from private.membership_catalogues),'page',_page,'pageSize',5,
  'staffCount',(select count(*) from public.profiles where role in ('admin','superUser')),
  'softwareReady',false);
end $$;

create function private.save_membership_catalogue(_id uuid,_revision integer,_payload jsonb,_request uuid default null) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=(select auth.uid()); c private.membership_catalogues%rowtype; active uuid;
begin
 if not private.is_platform_admin() then raise exception 'Verified administrator access required.' using errcode='42501'; end if;
 perform private.validate_membership_catalogue(_payload);
 select catalogue_id into active from private.membership_catalogue_current where singleton for update;
 if _id is null then
  if _request is not null then
   select * into c from private.membership_catalogues v where v.proposer=actor and v.request_id=_request;
   if found then
    if c.payload is distinct from _payload then raise exception 'This request key belongs to a different draft.' using errcode='PT409'; end if;
    return private.membership_catalogue_snapshot(c.id);
   end if;
  end if;
  insert into private.membership_catalogues(base_id,proposer,payload,request_id) values(active,actor,_payload,_request) returning * into c;
 else
  select * into c from private.membership_catalogues where id=_id for update;
  if not found then raise exception 'Catalogue unavailable.' using errcode='PT404'; end if;
  if c.proposer is distinct from actor or c.status not in ('draft','pending') then raise exception 'Only the proposer can revise their unpublished draft.' using errcode='42501'; end if;
  if c.revision is distinct from _revision then raise exception 'This draft changed. Reload before saving.' using errcode='PT409'; end if;
  update private.membership_catalogues set payload=_payload,revision=revision+1,status='draft',updated_at=now(),base_id=active where id=_id returning * into c;
 end if;
 insert into private.membership_catalogue_audit(catalogue_id,actor,action,revision,snapshot) values(c.id,actor,'save',c.revision,to_jsonb(c));
 return private.membership_catalogue_snapshot(c.id);
end $$;

create function private.review_membership_catalogue(_id uuid,_revision integer,_action text,_reason text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=(select auth.uid()); c private.membership_catalogues%rowtype; active uuid; approvals integer; p jsonb;
begin
 if not private.is_platform_admin() then raise exception 'Verified administrator access required.' using errcode='42501'; end if;
 select catalogue_id into active from private.membership_catalogue_current where singleton for update;
 select * into c from private.membership_catalogues where id=_id for update;
 if not found then raise exception 'Catalogue unavailable.' using errcode='PT404'; end if;
 if c.revision is distinct from _revision then raise exception 'This version changed. Review it again.' using errcode='PT409'; end if;
 if _action='submit' and c.proposer=actor and c.status='pending' then return private.membership_catalogue_snapshot(c.id); end if;
 if _action='submit' then
  if c.proposer is distinct from actor or c.status<>'draft' then raise exception 'Only the proposer can submit a draft.' using errcode='42501'; end if;
  perform private.validate_membership_catalogue(c.payload);
  if c.base_id is distinct from active then raise exception 'A newer catalogue is live. Revise this draft against it.' using errcode='PT409'; end if;
  update private.membership_catalogues set status='pending',updated_at=now() where id=c.id;
  insert into public.notifications(user_id,kind,title,body,data)
   select id,'system','Membership catalogue needs review',c.payload->>'name',jsonb_build_object('tab','settings','section','packages','catalogueId',c.id)
   from public.profiles where role in ('admin','superUser') and id<>actor;
 elsif _action in ('approve','reject') then
  if c.proposer is null or c.proposer=actor then raise exception 'The proposer cannot approve or reject their own release.' using errcode='42501'; end if;
  -- Qualify the PL/pgSQL variable to avoid ambiguous actor-column comparisons.
  if c.status in ('pending','published','rejected') and exists(select 1 from private.membership_catalogue_votes v where v.catalogue_id=c.id and v.revision=c.revision and v.actor=(select auth.uid()) and v.decision=_action) then return private.membership_catalogue_snapshot(c.id); end if;
  if c.status<>'pending' then raise exception 'Submit this draft before reviewing it.' using errcode='PT409'; end if;
  if char_length(coalesce(btrim(_reason),'')) not between 10 and 2000 then raise exception 'Enter review notes between 10 and 2,000 characters.' using errcode='22023'; end if;
  if c.base_id is distinct from active then raise exception 'Another release was published. Ask the proposer to revise this draft.' using errcode='PT409'; end if;
  if _action='approve' and (c.payload->>'model'='software' or exists(select 1 from jsonb_array_elements(c.payload->'packages') x where x->'limits'<>'{}'::jsonb))
   then raise exception 'Software memberships and feature limits are staged until the entitlement and billing rollout is implemented.' using errcode='PT409'; end if;
  insert into private.membership_catalogue_votes(catalogue_id,revision,actor,decision,reason)
   values(c.id,c.revision,actor,_action,btrim(_reason)) on conflict do nothing;
  if exists(select 1 from private.membership_catalogue_votes v where v.catalogue_id=c.id and v.revision=c.revision and v.actor=(select auth.uid()) and v.decision<>_action)
   then raise exception 'Your decision is already recorded for this revision.' using errcode='PT409'; end if;
  if _action='reject' then update private.membership_catalogues set status='rejected',updated_at=now() where id=c.id;
  else
   select count(*) into approvals from private.membership_catalogue_votes v join public.profiles u on u.id=v.actor
    where v.catalogue_id=c.id and v.revision=c.revision and v.decision='approve' and v.actor<>c.proposer and u.role in ('admin','superUser');
   if approvals >= (c.payload->>'requiredApprovals')::integer then
    update private.membership_catalogues set status='superseded' where id=active;
    update private.membership_catalogues set status='published',published_at=now(),updated_at=now() where id=c.id;
    for p in select value from jsonb_array_elements(c.payload->'packages') loop
     insert into private.billing_plans(id,audience,name,price_cents,lesson_credits,fee_bps,catalogue_id,package_key,tier,description,features,limits)
      values((p->>'key')||'-v'||c.version,p->>'audience',p->>'name',(p->>'priceCents')::integer,(p->>'lessonCredits')::integer,(p->>'commissionBps')::integer,c.id,p->>'key',p->>'tier',p->>'description',p->'features',p->'limits');
    end loop;
    update private.membership_catalogue_current set catalogue_id=c.id where singleton;
   end if;
  end if;
  insert into public.notifications(user_id,kind,title,body,data)
   values(c.proposer,'system','Membership catalogue review updated',c.payload->>'name',jsonb_build_object('tab','settings','section','packages','catalogueId',c.id));
 else raise exception 'Choose submit, approve or reject.' using errcode='22023'; end if;
 insert into private.membership_catalogue_audit(catalogue_id,actor,action,revision,snapshot)
  select c.id,actor,_action,c.revision,private.membership_catalogue_snapshot(c.id);
 return private.membership_catalogue_snapshot(c.id);
end $$;

create function private.public_membership_catalogue() returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('version',c.version,'publishedAt',c.published_at,'plans',
  (select jsonb_agg(to_jsonb(p) order by p.audience,p.price_cents,p.id) from private.billing_plans p where p.catalogue_id=c.id))
 from private.membership_catalogue_current a join private.membership_catalogues c on c.id=a.catalogue_id;
$$;
create function public.public_membership_catalogue() returns jsonb language sql stable security invoker set search_path='' as $$select private.public_membership_catalogue()$$;
create function public.admin_membership_catalogues(_page integer default 1) returns jsonb language sql security invoker set search_path='' as $$select private.admin_membership_catalogues(_page)$$;
create function public.save_membership_catalogue(_id uuid,_revision integer,_payload jsonb,_request uuid default null) returns jsonb language sql security invoker set search_path='' as $$select private.save_membership_catalogue(_id,_revision,_payload,_request)$$;
create function public.review_membership_catalogue(_id uuid,_revision integer,_action text,_reason text) returns jsonb language sql security invoker set search_path='' as $$select private.review_membership_catalogue(_id,_revision,_action,_reason)$$;
revoke all on function private.validate_membership_catalogue(jsonb),private.current_free_plan(text),private.membership_catalogue_snapshot(uuid),
 private.public_membership_catalogue(),public.public_membership_catalogue(),private.admin_membership_catalogues(integer),public.admin_membership_catalogues(integer),
 private.save_membership_catalogue(uuid,integer,jsonb,uuid),public.save_membership_catalogue(uuid,integer,jsonb,uuid),
 private.review_membership_catalogue(uuid,integer,text,text),public.review_membership_catalogue(uuid,integer,text,text) from public,anon,authenticated;
grant execute on function private.public_membership_catalogue(),public.public_membership_catalogue() to anon,authenticated;
grant execute on function private.admin_membership_catalogues(integer),public.admin_membership_catalogues(integer),
 private.save_membership_catalogue(uuid,integer,jsonb,uuid),public.save_membership_catalogue(uuid,integer,jsonb,uuid),
 private.review_membership_catalogue(uuid,integer,text,text),public.review_membership_catalogue(uuid,integer,text,text) to authenticated;
do $seed$
declare legacy uuid; proposed uuid; owner_id uuid; p jsonb;
begin
 insert into private.membership_catalogues(payload,status,published_at)
 values($legacy${"name":"Existing package terms","reason":"Import existing contracts without changing funded customer terms","requiredApprovals":2,"model":"legacy","packages":[{"key":"payg","audience":"student","tier":"free","name":"Pay Per Session","description":"Flexible lesson booking and account tools","priceCents":0,"lessonCredits":0,"commissionBps":0,"features":[{"text":"Pay for lessons separately","included":true},{"text":"Unused purchased lesson credits carry forward","included":true},{"text":"Account support and safety reporting","included":true}],"limits":{}},{"key":"learning","audience":"student","tier":"pro","name":"Learning Package","description":"Flexible lesson booking and account tools","priceCents":179900,"lessonCredits":8,"commissionBps":0,"features":[{"text":"Unused purchased lesson credits carry forward","included":true},{"text":"Account support and safety reporting","included":true}],"limits":{}},{"key":"premium","audience":"student","tier":"premium","name":"Premium Success","description":"Flexible lesson booking and account tools","priceCents":349900,"lessonCredits":16,"commissionBps":0,"features":[{"text":"Unused purchased lesson credits carry forward","included":true},{"text":"Account support and safety reporting","included":true}],"limits":{}},{"key":"basic","audience":"tutor","tier":"free","name":"Basic Tutor","description":"Manage lessons, availability and your students","priceCents":0,"lessonCredits":0,"commissionBps":1500,"features":[{"text":"Own rates, availability and booking tools","included":true},{"text":"Account support and safety reporting","included":true}],"limits":{}},{"key":"pro","audience":"tutor","tier":"pro","name":"Pro Tutor","description":"Manage lessons, availability and your students","priceCents":19900,"lessonCredits":0,"commissionBps":1000,"features":[{"text":"Own rates, availability and booking tools","included":true},{"text":"Account support and safety reporting","included":true}],"limits":{}},{"key":"elite","audience":"tutor","tier":"premium","name":"Elite Tutor","description":"Manage lessons, availability and your students","priceCents":39900,"lessonCredits":0,"commissionBps":500,"features":[{"text":"Own rates, availability and booking tools","included":true},{"text":"Account support and safety reporting","included":true}],"limits":{}}]}$legacy$::jsonb,'published',now()) returning id into legacy;
 insert into private.membership_catalogue_current(catalogue_id) values(legacy);
 for p in select value from jsonb_array_elements($legacy$[{"key":"payg","audience":"student","tier":"free","name":"Pay Per Session","description":"Flexible lesson booking and account tools","priceCents":0,"lessonCredits":0,"commissionBps":0,"features":[{"text":"Pay for lessons separately","included":true},{"text":"Unused purchased lesson credits carry forward","included":true},{"text":"Account support and safety reporting","included":true}],"limits":{}},{"key":"learning","audience":"student","tier":"pro","name":"Learning Package","description":"Flexible lesson booking and account tools","priceCents":179900,"lessonCredits":8,"commissionBps":0,"features":[{"text":"Unused purchased lesson credits carry forward","included":true},{"text":"Account support and safety reporting","included":true}],"limits":{}},{"key":"premium","audience":"student","tier":"premium","name":"Premium Success","description":"Flexible lesson booking and account tools","priceCents":349900,"lessonCredits":16,"commissionBps":0,"features":[{"text":"Unused purchased lesson credits carry forward","included":true},{"text":"Account support and safety reporting","included":true}],"limits":{}},{"key":"basic","audience":"tutor","tier":"free","name":"Basic Tutor","description":"Manage lessons, availability and your students","priceCents":0,"lessonCredits":0,"commissionBps":1500,"features":[{"text":"Own rates, availability and booking tools","included":true},{"text":"Account support and safety reporting","included":true}],"limits":{}},{"key":"pro","audience":"tutor","tier":"pro","name":"Pro Tutor","description":"Manage lessons, availability and your students","priceCents":19900,"lessonCredits":0,"commissionBps":1000,"features":[{"text":"Own rates, availability and booking tools","included":true},{"text":"Account support and safety reporting","included":true}],"limits":{}},{"key":"elite","audience":"tutor","tier":"premium","name":"Elite Tutor","description":"Manage lessons, availability and your students","priceCents":39900,"lessonCredits":0,"commissionBps":500,"features":[{"text":"Own rates, availability and booking tools","included":true},{"text":"Account support and safety reporting","included":true}],"limits":{}}]$legacy$::jsonb) loop
  update private.billing_plans set catalogue_id=legacy,package_key=p->>'key',tier=p->>'tier',description=p->>'description',features=p->'features' where id=p->>'key';
 end loop;
 select u.id into owner_id from auth.users u join public.profiles p on p.id=u.id where lower(u.email)='johnfele86@gmail.com' and p.role in ('admin','superUser') limit 1;
 insert into private.membership_catalogues(base_id,proposer,payload)
 values(legacy,owner_id,$proposal${"name":"JOH-5 approved software pricing","reason":"Owner-approved prices; staged until the software membership rollout is implemented","requiredApprovals":2,"model":"software","packages":[{"key":"student-free","audience":"student","tier":"free","name":"Free","description":"Software membership; lessons are purchased separately","priceCents":0,"lessonCredits":0,"commissionBps":0,"features":[{"text":"Software benefits pending the entitlement rollout","included":false},{"text":"No lesson credits included","included":true}],"limits":{}},{"key":"student-pro","audience":"student","tier":"pro","name":"Pro","description":"Software membership; lessons are purchased separately","priceCents":7900,"lessonCredits":0,"commissionBps":0,"features":[{"text":"Software benefits pending the entitlement rollout","included":false},{"text":"No lesson credits included","included":true}],"limits":{}},{"key":"student-premium","audience":"student","tier":"premium","name":"Premium","description":"Software membership; lessons are purchased separately","priceCents":14900,"lessonCredits":0,"commissionBps":0,"features":[{"text":"Software benefits pending the entitlement rollout","included":false},{"text":"No lesson credits included","included":true}],"limits":{}},{"key":"tutor-free","audience":"tutor","tier":"free","name":"Free","description":"Software membership; lessons are purchased separately","priceCents":0,"lessonCredits":0,"commissionBps":1500,"features":[{"text":"Software benefits pending the entitlement rollout","included":false},{"text":"No lesson credits included","included":true}],"limits":{}},{"key":"tutor-pro","audience":"tutor","tier":"pro","name":"Pro","description":"Software membership; lessons are purchased separately","priceCents":14900,"lessonCredits":0,"commissionBps":1200,"features":[{"text":"Software benefits pending the entitlement rollout","included":false},{"text":"No lesson credits included","included":true}],"limits":{}},{"key":"tutor-premium","audience":"tutor","tier":"premium","name":"Premium","description":"Software membership; lessons are purchased separately","priceCents":29900,"lessonCredits":0,"commissionBps":1000,"features":[{"text":"Software benefits pending the entitlement rollout","included":false},{"text":"No lesson credits included","included":true}],"limits":{}}]}$proposal$::jsonb) returning id into proposed;
 insert into private.membership_catalogue_audit(catalogue_id,actor,action,revision,snapshot)
  select id,null,'bootstrap',revision,to_jsonb(c) from private.membership_catalogues c;
end $seed$;
create function private.protect_billing_plan_version() returns trigger language plpgsql set search_path='' as $$
begin raise exception 'Published plan versions are immutable. Propose a new catalogue.' using errcode='42501'; end $$;
revoke all on function private.protect_billing_plan_version() from public,anon,authenticated;
create trigger immutable_billing_plan_version before update or delete on private.billing_plans for each row execute function private.protect_billing_plan_version();

CREATE OR REPLACE FUNCTION private.fund_accepted_booking(_booking uuid, _source text, _succeeds boolean, _request uuid, actor uuid, _accepting boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  lesson public.bookings%rowtype;
  item private.memberships%rowtype;
  payment public.payments%rowtype;
  funds private.lesson_funds%rowtype;
  bps integer;
  result jsonb;
  result_status text;
  charge uuid;
  top_up integer := 0;
  cash_due integer;
  reserve_only boolean;
  target text := _booking::text || ':' || _source;
begin
  perform private.assert_platform_available();
  select * into lesson from public.bookings where id=_booking and student_id=actor;
  if not found then raise exception 'Only the student on this booking can pay.' using errcode='42501'; end if;
  perform private.lock_booking_participants(lesson.student_id,lesson.tutor_id);
  select * into strict lesson from public.bookings where id=_booking for update;
  perform private.billing_lock(actor);
  result := private.billing_replay(actor,_request,'lesson',target);
  if result is not null then return result; end if;
  if _source is null or _source not in ('checkout','package') then raise exception 'Choose a payment method.' using errcode='22023'; end if;
  if lesson.status <> (case when _accepting then 'pending' else 'confirmed' end) or lesson.starts_at <= now() then
    raise exception 'Pay for a confirmed lesson before it starts.' using errcode='PT409';
  end if;

  select * into payment from public.payments where booking_id=lesson.id;
  if found then
    select * into funds from private.lesson_funds where booking_id=lesson.id;
    if payment.status <> 'pending' or funds.top_up_cents is null or funds.top_up_cents = 0 or funds.state <> 'held' then
      raise exception 'This lesson already has a payment.' using errcode='PT409';
    end if;
    if _source <> 'package' then
      raise exception 'A lesson credit is already reserved. Pay the remaining amount using package checkout.' using errcode='PT409';
    end if;
    result_status := private.mock_billing_result(_succeeds);
    result := private.record_mock_billing(actor,_request,'lesson',target,funds.top_up_cents,result_status);
    if result_status='failed' then return result; end if;
    update public.payments set status='paid', provider_reference='mock-' || (result->>'id'), paid_at=now() where id=payment.id;
  else
    cash_due := round(lesson.total_amount*100);
    if _source='package' then
      if lesson.duration_minutes > 60 then
        raise exception 'A credit covers up to R230 towards a lesson of 60 minutes or less.' using errcode='PT409';
      end if;
      item := private.sync_membership(actor);
      if (private.lesson_credit_balance(actor)->>'available')::bigint < 1 then
        raise exception 'You have no available lesson credits. Choose a separate payment or buy a package.' using errcode='PT409';
      end if;
      top_up := greatest(cash_due - private.lesson_credit_allowance_cents(),0);
      cash_due := top_up;
    end if;

    reserve_only := _accepting and top_up > 0;
    if not reserve_only then
      result_status := private.mock_billing_result(cash_due=0 or _succeeds);
      result := private.record_mock_billing(actor,_request,'lesson',target,cash_due,result_status);
      if result_status='failed' then return result; end if;
    end if;

    if _source='package' and item.period_start is not null then
      update private.memberships set credits_used=credits_used+1 where owner=actor;
    end if;
    select p.fee_bps into bps from private.billing_plans p where p.id=coalesce((
      select case when m.period_end <= now() and not m.renewal_succeeds then private.current_free_plan('tutor')
        when m.period_end <= now() then coalesce(m.next_plan_id,m.plan_id) else m.plan_id end
      from private.memberships m where m.owner=lesson.tutor_id
    ),private.current_free_plan('tutor')) and p.audience='tutor';
    insert into public.payments(booking_id,payer_id,payee_id,provider,provider_reference,status,amount,platform_fee,paid_at)
    values(lesson.id,actor,lesson.tutor_id,'demo','mock-' || (result->>'id'),
      case when reserve_only then 'pending' else 'paid' end,lesson.total_amount,
      round(lesson.total_amount*coalesce(bps,1500)/10000,2),case when not reserve_only then now() end)
    returning id into charge;
    insert into private.lesson_funds(booking_id,payment_id,source,credit_period,top_up_cents)
      values(lesson.id,charge,_source,item.period_start,top_up);
    if reserve_only then
      return jsonb_build_object('status','pending','amount_cents',top_up);
    end if;
  end if;

  perform private.bump_workspace(actor);
  return result;
end;
$function$
;

CREATE OR REPLACE FUNCTION private.sync_membership(_owner uuid)
 RETURNS private.memberships
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
declare item private.memberships%rowtype; tier private.billing_plans%rowtype; account_role text; starts timestamptz; renewal text;
begin
  perform private.billing_lock(_owner);
  select role into account_role from public.profiles where id=_owner;
  if account_role is null or account_role not in ('student','tutor') then return null; end if;
  insert into private.memberships(owner,plan_id)
    values(_owner,private.current_free_plan(account_role)) on conflict(owner) do nothing;
  select * into item from private.memberships where owner=_owner for update;
  if not exists(select 1 from private.billing_plans p where p.id=item.plan_id and p.audience=account_role) then
    update private.memberships set plan_id=private.current_free_plan(account_role),
      next_plan_id=null,period_start=null,period_end=null,credits_used=0 where owner=_owner returning * into item;
  end if;
  if item.period_end is null and (select price_cents=0 from private.billing_plans where id=item.plan_id) then
    update private.memberships set plan_id=private.current_free_plan(account_role) where owner=_owner returning * into item;
  end if;
  if item.period_end <= now() then
    select * into strict tier from private.billing_plans where id=coalesce(item.next_plan_id,item.plan_id);
    if tier.price_cents > 0 then
      renewal := private.mock_billing_result(item.renewal_succeeds);
      perform private.record_mock_billing(_owner,gen_random_uuid(),'renewal',tier.id,tier.price_cents,renewal);
      if renewal='failed' then
        select * into strict tier from private.billing_plans where id=private.current_free_plan(account_role);
      end if;
    end if;
    starts := case when tier.price_cents=0 then null when item.period_end + interval '30 days' <= now() then now() else item.period_end end;
    update private.memberships set plan_id=tier.id,next_plan_id=null,credits_used=0,
      period_start=starts,period_end=starts + interval '30 days' where owner=_owner returning * into item;
    perform private.billing_notice(_owner,case when renewal='failed' then 'Subscription renewal declined' else 'Subscription updated' end,
      'Your current plan is ' || tier.name || '.','pricing');
  end if;
  return item;
end;
$function$
;

CREATE OR REPLACE FUNCTION public.change_membership(_plan text, _succeeds boolean, _request uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare actor uuid := private.billing_account(); item private.memberships%rowtype; tier private.billing_plans%rowtype;
  result jsonb; result_status text;
begin
  perform private.assert_platform_available();
  perform private.billing_lock(actor);
  result := private.billing_replay(actor,_request,'subscription',_plan);
  if result is not null then return result; end if;
  select p.* into tier from private.billing_plans p join public.profiles u on u.role=p.audience where p.id=_plan and u.id=actor;
  if not found then raise exception 'Choose a plan for your account type.' using errcode='22023'; end if;
  item := private.sync_membership(actor);
  if tier.catalogue_id is distinct from (select catalogue_id from private.membership_catalogue_current where singleton) and tier.id<>item.plan_id then
    raise exception 'This package version is no longer offered. Review current plans.' using errcode='PT409';
  end if;
  if item.period_end is not null then
    update private.memberships set next_plan_id=case when item.plan_id=tier.id then null else tier.id end where owner=actor;
    return private.record_mock_billing(actor,_request,'subscription',tier.id,0,'scheduled');
  end if;
  if tier.price_cents=0 then raise exception 'This is already your plan.' using errcode='PT409'; end if;
  result_status := private.mock_billing_result(_succeeds);
  result := private.record_mock_billing(actor,_request,'subscription',tier.id,tier.price_cents,result_status);
  if result_status='succeeded' then
    update private.memberships set plan_id=tier.id,next_plan_id=null,period_start=now(),period_end=now()+interval '30 days',credits_used=0 where owner=actor;
    perform private.billing_notice(actor,'Subscription activated','Your ' || tier.name || ' plan is active.','pricing');
  end if;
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
    'membership',to_jsonb(item)-'owner',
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
