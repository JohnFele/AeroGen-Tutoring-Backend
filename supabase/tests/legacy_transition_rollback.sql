-- Runs against the current real schema, preserving all existing data.
begin;
set local statement_timeout='30s';
do $$declare before_state jsonb;after_state jsonb;result jsonb;again jsonb;begin
 before_state:=private.legacy_transition_report();
 if not (before_state->>'safeToApply')::boolean then raise exception 'Reconciliation is not safe; inspect issues first.';end if;
 result:=private.apply_legacy_transition(before_state->>'fingerprint',gen_random_uuid());
 again:=private.apply_legacy_transition(before_state->>'fingerprint',gen_random_uuid());
 if not(again->>'alreadyApplied')::boolean then raise exception 'Transition replay failed.';end if;
 after_state:=private.legacy_transition_report();
 if before_state->'protected' is distinct from after_state->'protected' or before_state->'creditUnits' is distinct from after_state->'creditUnits' then raise exception 'Protected records changed.';end if;
 if jsonb_array_length(after_state->'legacyFlags')<>0 then raise exception 'Raw flags remain.';end if;
 if has_function_privilege('authenticated','public.apply_legacy_transition(text,uuid)','execute') or has_table_privilege('authenticated','private.legacy_transition_records','insert') then raise exception 'Unexpected migration permission.';end if;
end;$$;
rollback;
select 'Legacy before/after digests, original credit units, flag archive, replay and access checks passed; all changes rolled back.' verification;
