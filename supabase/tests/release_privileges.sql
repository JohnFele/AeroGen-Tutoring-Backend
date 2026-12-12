-- Read-only hosted verification. Never inserts fixtures or starts a worker.
begin read only;
do $$
declare
  actor text;
  relation_name text;
  function_name text;
begin
  foreach actor in array array['anon','authenticated'] loop
    foreach relation_name in array array[
      'public.payments','public.bookings','private.memberships',
      'private.lesson_funds','private.lesson_credit_lots','private.tutor_pack_units'
    ] loop
      if to_regclass(relation_name) is null then
        raise exception 'Required relation missing: %', relation_name;
      end if;
      if has_table_privilege(actor,relation_name,'insert,update,delete') then
        raise exception 'Unexpected direct financial/booking mutation: % %',actor,relation_name;
      end if;
    end loop;
    foreach function_name in array array[
      'public.apply_legacy_transition(text,uuid)',
      'public.feature_access_for_job(uuid,text,uuid)',
      'public.legacy_transition_audit()',
      'public.process_featured_selections(integer)',
      'public.process_lesson_refunds(integer)',
      'public.process_subscription_renewals(integer)'
    ] loop
      if to_regprocedure(function_name) is null then
        raise exception 'Required worker function missing: %',function_name;
      end if;
      if has_function_privilege(actor,function_name,'execute') then
        raise exception 'Unexpected worker execution privilege: % %',actor,function_name;
      end if;
    end loop;
  end loop;
  if not exists(select 1 from storage.buckets where id='tutor-library-assets' and not public) then
    raise exception 'Protected library bucket missing or public';
  end if;
end $$;
select jsonb_build_object(
  'ticket','JOH-41',
  'direct_mutation_checks',12,
  'worker_execution_checks',12,
  'library_bucket_private',true,
  'writes_performed',0,
  'passed',true
) as release_privilege_evidence;
rollback;
