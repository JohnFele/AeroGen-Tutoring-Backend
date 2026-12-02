-- All attempted binding/control changes are rolled back, including on failure.
begin;
set local statement_timeout='10s';
do $$
declare before_state jsonb:=public.deployment_environment(); rejected boolean:=false;
begin
 assert before_state->>'dataEnvironment'='sandbox';
 assert exists(select 1 from public.profiles),'This hosted smoke expects the existing populated sandbox';
 assert not has_table_privilege('anon','private.deployment_data_binding','select');
 assert not has_function_privilege('authenticated','private.bind_live_environment()','execute');
 assert not has_function_privilege('service_role','private.bind_live_environment()','execute');
 begin perform private.bind_live_environment();
 exception when insufficient_privilege then rejected:=true;
 end;
 assert rejected,'A populated sandbox must not become live';
 assert public.deployment_environment()=before_state,'Failed bootstrap must preserve payment mode and binding';
end;
$$;
set local role anon;
select public.deployment_environment();
reset role;
rollback;
select jsonb_build_object('result','passed','anonymousMetadata','readable','populatedSandboxPromotion','rejected','bindingAndMode','unchanged','transaction','rolled back') as smoke_test;
