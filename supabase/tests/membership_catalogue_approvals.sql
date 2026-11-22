begin;
select set_config('request.jwt.claims',jsonb_build_object('aal','aal2','amr',jsonb_build_array(jsonb_build_object('method','totp','timestamp',extract(epoch from now())::bigint)))::text,true);
do $test$
declare staff uuid[]; c jsonb; payload jsonb; initial uuid; result jsonb; prices jsonb;
begin
 select array_agg(id order by id) into staff from public.profiles where role in ('admin','superUser');
 if cardinality(staff)<3 then raise exception 'Three staff accounts are required for this verification.'; end if;
 select catalogue_id into initial from private.membership_catalogue_current where singleton;
 select jsonb_object_agg(id,price_cents) into prices from private.billing_plans;
 select source.payload into payload from private.membership_catalogues source where source.id=initial;
 payload:=payload||jsonb_build_object('name','Rollback verification release','reason','Verify independent approvals without changing published prices or accounts');
 perform set_config('request.jwt.claim.sub',staff[1]::text,true);
 c:=public.save_membership_catalogue(null,null,payload,gen_random_uuid());
 perform public.review_membership_catalogue((c->>'id')::uuid,1,'submit','');
 begin
  perform public.review_membership_catalogue((c->>'id')::uuid,1,'approve','Proposer must not be able to approve');
  raise exception 'Self approval was allowed';
 exception when insufficient_privilege then null; end;
 perform set_config('request.jwt.claim.sub',staff[2]::text,true);
 result:=public.review_membership_catalogue((c->>'id')::uuid,1,'approve','First independent exact-revision review');
 if result->>'status'<>'pending' then raise exception 'One reviewer published a release'; end if;
 perform set_config('request.jwt.claim.sub',staff[3]::text,true);
 result:=public.review_membership_catalogue((c->>'id')::uuid,1,'approve','Second independent exact-revision review');
 if result->>'status'<>'published' then raise exception 'Two reviewers failed to publish'; end if;
 if exists(select 1 from private.billing_plans p where prices ? p.id and (prices->>p.id)::integer<>p.price_cents) then raise exception 'Existing prices were rewritten'; end if;
 if not exists(select 1 from private.membership_catalogue_audit where catalogue_id=(c->>'id')::uuid and action='approve') then raise exception 'Approval audit missing'; end if;
end $test$;
rollback;
select jsonb_build_object('catalogues',(select count(*) from private.membership_catalogues),'activeVersion',(select c.version from private.membership_catalogue_current p join private.membership_catalogues c on c.id=p.catalogue_id)) verification_after_rollback;
