-- Hosted smoke test. Nothing generated here survives ROLLBACK; no emails or
-- payment providers are called. Prefer an eligible approved Free tutor.
begin;
do $$
declare actor uuid;
begin
 select p.id into actor from public.profiles p where p.role='tutor'
  and (private.feature_trial_status(p.id)->>'canStart')::boolean order by p.id limit 1;
 if actor is null then raise exception 'No eligible tutor is available for the rollback-only smoke test.'; end if;
 perform set_config('request.jwt.claim.sub',actor::text,true);
 perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal2"}',true);
end$$;
set local role authenticated;
do $$
declare before jsonb; activated jsonb; retried jsonb; library jsonb; item jsonb; request uuid:=gen_random_uuid();
begin
 before:=public.my_feature_entitlements();activated:=public.start_my_feature_trial(request);
 if activated#>>'{features,source}'<>'trial' or activated#>>'{features,tier}'<>'premium'
  or activated->'financial' is distinct from before->'financial' then raise exception 'Trial financial or software scope is incorrect.'; end if;
 if ((activated#>>'{trial,expiresAt}')::timestamptz-(activated#>>'{trial,startsAt}')::timestamptz)<>interval '720 hours' then
  raise exception 'Trial duration is incorrect.'; end if;
 retried:=public.start_my_feature_trial(gen_random_uuid());
 if retried->'trial' is distinct from activated->'trial' then raise exception 'A repeated start changed the trial.'; end if;
 if (public.check_my_feature_access('booking.recurring.daily',null)->>'allowed')::boolean is not true then raise exception 'Trial capability was not resolved.'; end if;
 if has_function_privilege('authenticated','public.process_membership_lifecycle(integer)','EXECUTE') then raise exception 'Client can invoke the worker.'; end if;
 library:=public.my_tutor_resource_library();
 for item in select value from jsonb_array_elements(library->'resources') loop
  if (item->>'locked')::boolean and item->'sections'<>'[]'::jsonb then raise exception 'Locked resource leaked a body.'; end if;
 end loop;
 perform public.my_learning_progress(null);
end$$;
rollback;
