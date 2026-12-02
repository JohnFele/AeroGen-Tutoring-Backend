-- Hosted smoke test. Every financial write is rolled back; no transfer or notice remains.
begin;
set local statement_timeout='15s';
do $$
declare actor uuid; request_key uuid:=gen_random_uuid(); first_result jsonb; confirmed jsonb; before_balance bigint;
begin
 assert (select mode='sandbox' and sandbox_payout_result='paid' from private.financial_runtime where singleton),'Sandbox defaults are required for this smoke test';
 assert not has_function_privilege('anon','public.request_payout(integer,uuid)','execute');
 assert has_function_privilege('authenticated','public.request_payout(integer,uuid)','execute');
 assert not has_function_privilege('authenticated','private.process_one_payout(uuid)','execute');
 assert not has_function_privilege('authenticated','public.process_payout_queue(integer)','execute');
 assert not has_function_privilege('authenticated','public.request_tutor_payout(integer,boolean,uuid)','execute');
 assert not has_table_privilege('authenticated','private.financial_runtime','select');
 assert not has_table_privilege('authenticated','private.payout_requests','update');
 select p.id into actor from public.profiles p join public.tutor_profiles t on t.user_id=p.id join auth.users u on u.id=p.id
  where p.role='tutor' and p.is_verified and not p.profile_setup_pending and not p.identity_correction_required
   and t.is_approved and u.email_confirmed_at is not null and private.payout_balance(p.id)>=10000 order by p.id limit 1;
 assert actor is not null,'No eligible tutor has R100 released sandbox earnings; use isolated fixtures instead';
 perform set_config('request.jwt.claim.sub',actor::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',actor,'role','authenticated','aal','aal1')::text,true);
 before_balance:=private.payout_balance(actor);
 first_result:=public.request_payout(10000,request_key);
 assert first_result#>>'{payout,status}'='queued';
 assert (first_result#>>'{summary,availableCents}')::bigint=before_balance-10000;
 assert (public.request_payout(10000,request_key)#>>'{payout,id}')=first_result#>>'{payout,id}';
 confirmed:=public.refresh_payout((first_result#>>'{payout,id}')::uuid);
 assert confirmed#>>'{payout,status}'='paid';
 assert (confirmed#>>'{summary,availableCents}')::bigint=before_balance-10000;
 perform public.refresh_payout((first_result#>>'{payout,id}')::uuid);
 assert (select count(*) from private.sandbox_payout_receipts where payout_id=(first_result#>>'{payout,id}')::uuid)=1;
 assert (select count(*) from private.billing_events where owner=actor and request_id=request_key and kind='payout')=1;
end;
$$;
rollback;
select jsonb_build_object('result','passed','financialWrites','rolled back','reservationAndProviderConfirmation',true,'replayCreatedOneReceiptAndDebit',true,'clientAndWorkerPrivileges','verified') as smoke_test;
