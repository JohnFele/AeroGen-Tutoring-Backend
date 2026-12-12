-- JOH-40: additive, checked transition. Never reprice or mint financial value.
create table private.legacy_transition_runs(
 id uuid primary key default gen_random_uuid(),migration_key text not null unique,request_id uuid not null unique,
 before_report jsonb not null,after_report jsonb not null,created_at timestamptz not null default clock_timestamp()
);
create table private.legacy_transition_records(
 run_id uuid not null references private.legacy_transition_runs(id),kind text not null check(kind in('contract','credit','featured')),
 source_id uuid not null,payload jsonb not null,primary key(run_id,kind,source_id)
);
create index legacy_transition_source on private.legacy_transition_records(kind,source_id);
alter table private.legacy_transition_runs enable row level security;
alter table private.legacy_transition_records enable row level security;
revoke all on private.legacy_transition_runs,private.legacy_transition_records from public,anon,authenticated,service_role;
create trigger legacy_runs_immutable before update or delete on private.legacy_transition_runs for each row execute function private.immutable_lesson_record();
create trigger legacy_records_immutable before update or delete on private.legacy_transition_records for each row execute function private.immutable_lesson_record();

create function private.legacy_transition_report() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare name text;counts bigint;digest text;protected jsonb:='{}';flags jsonb;issues jsonb;report jsonb;begin
 foreach name in array array['private.billing_plans','private.memberships','private.billing_events','public.bookings','public.payments','private.lesson_funds','private.lesson_credit_lots','private.featured_selections','private.tutor_lesson_packs','private.tutor_pack_units','private.lesson_provider_receipts','private.tutor_pack_receipts'] loop
  if to_regclass(name) is not null then
   execute format('select count(*),md5(coalesce(string_agg(h,'''' order by h),'''')) from (select md5(to_jsonb(t)::text) h from %s t)s',name) into counts,digest;
   protected:=protected||jsonb_build_object(name,jsonb_build_object('rows',counts,'digest',digest));
  end if;
 end loop;
 select coalesce(jsonb_agg(jsonb_build_object('tutorId',t.user_id,'demo',t.demo_dataset is not null or p.demo_dataset is not null,'role',p.role) order by t.user_id),'[]') into flags
 from public.tutor_profiles t join public.profiles p on p.id=t.user_id where t.is_featured;
 select jsonb_build_object(
 'missingLots',(select count(*) from private.billing_events e where e.status='succeeded' and e.lesson_credits_awarded>0 and not exists(select 1 from private.lesson_credit_lots l where l.source_event_id=e.id)),
 'invalidLots',(select count(*) from private.lesson_credit_lots l left join private.billing_events e on e.id=l.source_event_id where e.id is null or e.status<>'succeeded' or l.owner is distinct from e.owner or l.units is distinct from e.lesson_credits_awarded or l.environment is distinct from e.financial_environment),
 'unallocatedDebits',(select count(*) from private.lesson_funds where source='package' and credit_lot_id is null and state<>'refunded'),
 'overdrawnLots',(select count(*) from private.lesson_credit_lots l where l.units<(select count(*) from private.lesson_funds f where f.credit_lot_id=l.id and f.state<>'refunded')),
 'mismatchedDebits',(select count(*) from private.lesson_funds f join private.lesson_credit_lots l on l.id=f.credit_lot_id join public.payments p on p.id=f.payment_id where l.owner<>p.payer_id or l.environment<>p.financial_environment or f.credit_value_cents>l.allowance_cents)
 ) into issues;
 report:=jsonb_build_object('schemaVersion',1,'environment',(select data_environment from private.deployment_data_binding where singleton),'protected',protected,'legacyFlags',flags,'issues',issues,
 'legacyContracts',(select count(*) from private.memberships m join private.billing_plans p on p.id=m.plan_id where p.catalogue_id is distinct from(select catalogue_id from private.membership_catalogue_current where singleton)),
 'creditUnits',(select coalesce(jsonb_object_agg(environment,units),'{}') from(select environment,sum(units) units from private.lesson_credit_lots group by environment)x));
 return report||jsonb_build_object('fingerprint',md5(report::text),'safeToApply',not exists(select 1 from jsonb_each_text(issues) i where i.value::bigint<>0));
end;$$;
create function private.apply_legacy_transition(_expected text,_request uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare before_state jsonb;after_state jsonb;run uuid;item record;begin
 perform pg_advisory_xact_lock(hashtextextended('aerogen:legacy-transition-v1',0));
 select id into run from private.legacy_transition_runs where migration_key='joh-40-v1';
 if run is not null then return jsonb_build_object('runId',run,'alreadyApplied',true);end if;
 if _request is null or _expected is null or _expected!~'^[a-f0-9]{32}$' then raise exception 'Review a dry-run fingerprint and supply a request key.' using errcode='22023';end if;
 -- Lock in a fixed order; no participant/billing locks are taken after these.
 lock table public.bookings,public.payments,public.profiles,public.tutor_profiles,private.billing_plans,private.memberships,private.billing_events,private.lesson_funds,private.lesson_credit_lots,private.featured_selections in share row exclusive mode;
 before_state:=private.legacy_transition_report();
 if before_state->>'fingerprint'<>_expected then raise exception 'Source data changed. Run reconciliation again before applying.' using errcode='PT409';end if;
 if not (before_state->>'safeToApply')::boolean then raise exception 'Legacy financial reconciliation failed. No transition was applied.' using errcode='PT409';end if;
 run:=gen_random_uuid();
 -- The immutable run is inserted only after all before/after checks.
 -- Defer its FK until the final successful insert in this transaction.
 insert into private.legacy_transition_records(run_id,kind,source_id,payload)
 select run,'contract',m.owner,jsonb_build_object('contract',to_jsonb(m),'plan',to_jsonb(p),'action','preserve_original_terms') from private.memberships m join private.billing_plans p on p.id=m.plan_id;
 insert into private.legacy_transition_records(run_id,kind,source_id,payload)
 select run,'credit',l.id,jsonb_build_object('lot',to_jsonb(l),'action',case when l.environment='legacy_unverified' then 'retain_unverified_no_conversion' else 'preserve_funded_units' end) from private.lesson_credit_lots l;
 insert into private.legacy_transition_records(run_id,kind,source_id,payload)
 select run,'featured',(f->>'tutorId')::uuid,jsonb_build_object('originalFlag',true,'demo',(f->>'demo')::boolean,'reviewStatus',case when (f->>'demo')::boolean or f->>'role'<>'tutor' then 'excluded' else 'needs_fresh_review' end,'evidence',null,'reviewer',null,'awardGranted',false)
 from jsonb_array_elements(before_state->'legacyFlags') f;
 update public.tutor_profiles set is_featured=false where is_featured;
 after_state:=private.legacy_transition_report();
 if after_state->'protected' is distinct from before_state->'protected' or not (after_state->>'safeToApply')::boolean or after_state->'creditUnits' is distinct from before_state->'creditUnits' or jsonb_array_length(after_state->'legacyFlags')<>0 then raise exception 'Transition changed protected records. Transaction rolled back.' using errcode='PT409';end if;
 insert into private.legacy_transition_runs(id,migration_key,request_id,before_report,after_report) values(run,'joh-40-v1',_request,before_state,after_state);
 for item in select distinct r.source_id owner from private.legacy_transition_records r join public.profiles p on p.id=r.source_id where r.run_id=run and r.kind='featured' and r.payload->>'reviewStatus'='needs_fresh_review' and p.demo_dataset is null loop
  insert into public.notifications(user_id,kind,title,body,data) values(item.owner,'system','Featured now requires a fresh review','Your earlier profile flag was retained as a legacy record. It is not an approved award. Staff must review current evidence and eligibility before a time-limited Featured badge can be shown.',jsonb_build_object('tab','settings','section','profile','event','legacy_featured_transition','runId',run));
 end loop;
 for item in select m.owner,p.audience from private.memberships m join private.billing_plans p on p.id=m.plan_id join public.profiles account on account.id=m.owner where p.catalogue_id is distinct from(select catalogue_id from private.membership_catalogue_current where singleton) and account.demo_dataset is null loop
  insert into public.notifications(user_id,kind,title,body,data) values(item.owner,'payment','Your existing package terms are preserved','Your earlier package price, purchased lesson credits and funded bookings are preserved. New memberships pay for software tools separately from tuition. Review any future change before confirming it.',jsonb_build_object('tab','pricing','event','legacy_contract_preserved','runId',run));
 end loop;
 return jsonb_build_object('runId',run,'alreadyApplied',false,'financialRecordsUnchanged',true,'flagsArchived',jsonb_array_length(before_state->'legacyFlags'));
end;$$;
alter table private.legacy_transition_records alter constraint legacy_transition_records_run_id_fkey deferrable initially deferred;
create function public.legacy_transition_audit() returns jsonb language plpgsql security definer set search_path='' as $$begin
 if auth.jwt()->>'role' is distinct from 'service_role' then raise exception 'Service worker access required.' using errcode='42501';end if;return private.legacy_transition_report();end;$$;
create function public.apply_legacy_transition(_expected text,_request uuid) returns jsonb language plpgsql security definer set search_path='' as $$begin
 if auth.jwt()->>'role' is distinct from 'service_role' then raise exception 'Service worker access required.' using errcode='42501';end if;return private.apply_legacy_transition(_expected,_request);end;$$;
revoke all on function private.legacy_transition_report(),private.apply_legacy_transition(text,uuid),public.legacy_transition_audit(),public.apply_legacy_transition(text,uuid) from public,anon,authenticated,service_role;
grant execute on function public.legacy_transition_audit(),public.apply_legacy_transition(text,uuid) to service_role;
-- Preserve existing staff MFA, independent-review, evidence and expiry checks.
do $$declare definition text;begin
 select pg_get_functiondef('private.admin_featured_selection(uuid,text,jsonb,uuid,integer)'::regprocedure) into definition;
 if position('return jsonb_build_object(''eligibility''' in definition)>0 then
  definition:=replace(definition,'return jsonb_build_object(''eligibility''',
   'return jsonb_build_object(''legacyTransition'',(select payload from private.legacy_transition_records where kind=''featured'' and source_id=_tutor order by run_id limit 1),''eligibility''');execute definition;
 else raise exception 'Review the current staff Featured response before adding legacy provenance.';end if;
end;$$;
notify pgrst,'reload schema';
