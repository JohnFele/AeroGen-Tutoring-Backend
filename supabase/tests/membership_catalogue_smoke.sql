-- Read-only hosted verification; all changes to session/role state are local.
begin;
do $$
declare live jsonb := public.public_membership_catalogue(); staged jsonb;
begin
 if jsonb_array_length(live->'plans')<>6 then raise exception 'Expected six imported current packages'; end if;
 select payload into staged from private.membership_catalogues where payload->>'model'='software' and status='draft' order by version limit 1;
 if staged is null or (select count(*) from jsonb_array_elements(staged->'packages') p where (p->>'lessonCredits')::integer=0)<>6 then raise exception 'Software baseline is missing or grants tuition'; end if;
 if not exists(select 1 from jsonb_array_elements(staged->'packages') p where p->>'key'='student-pro' and p->>'priceCents'='7900')
  or not exists(select 1 from jsonb_array_elements(staged->'packages') p where p->>'key'='tutor-premium' and p->>'priceCents'='29900') then raise exception 'Approved prices were not staged'; end if;
 if exists(select 1 from private.billing_plans where (id='learning' and price_cents<>179900) or (id='premium' and price_cents<>349900) or (id='pro' and price_cents<>19900) or (id='elite' and price_cents<>39900)) then raise exception 'Imported paid prices changed'; end if;
end $$;
set local role anon;
select (public.public_membership_catalogue()->>'version')::integer as published_version;
do $$ begin
 begin perform public.admin_membership_catalogues(1);raise exception 'Anonymous caller read private catalogue';exception when insufficient_privilege then null;end;
 begin perform public.save_membership_catalogue(null,null,'{}'::jsonb);raise exception 'Anonymous caller saved a catalogue';exception when insufficient_privilege then null;end;
end $$;
reset role;
rollback;
