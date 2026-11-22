-- Display the owner-approved baseline without publishing billable software plans.
-- Read the bootstrap audit snapshot, never an editable/unapproved draft.
-- Only public commercial fields are projected; reviewer identities/notes stay private.
create or replace function private.public_membership_catalogue() returns jsonb
language sql stable security definer set search_path='' as $$
 select jsonb_build_object(
  'version',c.version,'publishedAt',c.published_at,'model',c.payload->>'model',
  'plans',(select jsonb_agg(to_jsonb(p) order by p.audience,p.price_cents,p.id)
           from private.billing_plans p where p.catalogue_id=c.id),
  'approvedBaseline',case when c.payload->>'model'='legacy' then (
   select jsonb_build_object('version',a.snapshot->'version','packages',(
    select jsonb_agg(jsonb_build_object(
     'key',p->>'key','audience',p->>'audience','tier',p->>'tier','name',p->>'name',
     'priceCents',p->'priceCents','commissionBps',p->'commissionBps'
    ) order by p->>'audience',(p->>'priceCents')::integer,p->>'key')
    from jsonb_array_elements(a.snapshot->'payload'->'packages') p
   ))
   from private.membership_catalogue_audit a
   where a.actor is null and a.action='bootstrap'
    and a.snapshot->'payload'->>'model'='software'
   order by a.id limit 1
  ) end
 )
 from private.membership_catalogue_current current_release
 join private.membership_catalogues c on c.id=current_release.catalogue_id;
$$;

-- Preserve the existing invoker wrapper and least-privilege execute grants.
revoke all on function private.public_membership_catalogue() from public;
grant execute on function private.public_membership_catalogue() to anon,authenticated;
