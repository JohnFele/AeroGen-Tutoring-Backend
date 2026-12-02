-- Read-only hosted smoke check using an existing eligible tutor. No auth users,
-- bookings, learning records or financial rows are created or changed.
begin;
select set_config('request.jwt.claim.sub',coalesce((select p.id::text from public.profiles p
 join public.tutor_profiles t on t.user_id=p.id where p.role='tutor' and t.is_approved
 and p.is_verified and not p.profile_setup_pending and not p.identity_correction_required order by p.id limit 1),''),true);
select set_config('request.jwt.claims','{"role":"authenticated","aal":"aal2"}',true);
set local role authenticated;
do $$
declare snapshot jsonb; library jsonb; item jsonb;
begin
 if auth.uid() is null then raise exception 'No eligible tutor is available for this smoke test.'; end if;
 snapshot:=public.my_feature_entitlements();
 if snapshot->>'ownerId' is distinct from auth.uid()::text or snapshot->'financial' is null
  or snapshot->'capabilities' is null then raise exception 'Invalid owner snapshot.'; end if;
 library:=public.my_tutor_resource_library();
 for item in select value from jsonb_array_elements(library->'resources') loop
  if (item->>'locked')::boolean and (item->'sections'<>'[]'::jsonb or item->>'sourceUrl' is not null) then
   raise exception 'Locked resource leaked content.';
  end if;
 end loop;
 for item in select value from jsonb_array_elements(library->'courses') loop
  if (item->>'locked')::boolean and item->'lessons'<>'[]'::jsonb then raise exception 'Locked course leaked content.'; end if;
 end loop;
 perform public.my_learning_progress(null);
end $$;
rollback;
