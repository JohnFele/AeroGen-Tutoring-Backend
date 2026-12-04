-- Public RPCs are invoker entry points; identity/owner checks remain in private implementations.
alter function public.my_guardian_authorisation() set schema private;
revoke all on function private.my_guardian_authorisation() from public,anon,authenticated,service_role;
grant execute on function private.my_guardian_authorisation() to authenticated;
create function public.my_guardian_authorisation() returns jsonb language sql security invoker set search_path='' as $$ select private.my_guardian_authorisation(); $$;
revoke all on function public.my_guardian_authorisation() from public,anon,authenticated,service_role;
grant execute on function public.my_guardian_authorisation() to authenticated;

alter function public.request_my_guardian(text,uuid) set schema private;
revoke all on function private.request_my_guardian(text,uuid) from public,anon,authenticated,service_role;
grant execute on function private.request_my_guardian(text,uuid) to authenticated;
create function public.request_my_guardian(_email text,_request uuid) returns jsonb language sql security invoker set search_path='' as $$ select private.request_my_guardian(_email,_request); $$;
revoke all on function public.request_my_guardian(text,uuid) from public,anon,authenticated,service_role;
grant execute on function public.request_my_guardian(text,uuid) to authenticated;

alter function public.cancel_my_guardian(uuid) set schema private;
revoke all on function private.cancel_my_guardian(uuid) from public,anon,authenticated,service_role;
grant execute on function private.cancel_my_guardian(uuid) to authenticated;
create function public.cancel_my_guardian(_id uuid) returns jsonb language sql security invoker set search_path='' as $$ select private.cancel_my_guardian(_id); $$;
revoke all on function public.cancel_my_guardian(uuid) from public,anon,authenticated,service_role;
grant execute on function public.cancel_my_guardian(uuid) to authenticated;

alter function public.admin_guardian_requests(text,integer) set schema private;
revoke all on function private.admin_guardian_requests(text,integer) from public,anon,authenticated,service_role;
grant execute on function private.admin_guardian_requests(text,integer) to authenticated;
create function public.admin_guardian_requests(_status text default 'submitted',_page integer default 1) returns jsonb language sql security invoker set search_path='' as $$ select private.admin_guardian_requests(_status,_page); $$;
revoke all on function public.admin_guardian_requests(text,integer) from public,anon,authenticated,service_role;
grant execute on function public.admin_guardian_requests(text,integer) to authenticated;

alter function public.review_guardian_request(uuid,text,integer,text,text,boolean,boolean) set schema private;
revoke all on function private.review_guardian_request(uuid,text,integer,text,text,boolean,boolean) from public,anon,authenticated,service_role;
grant execute on function private.review_guardian_request(uuid,text,integer,text,text,boolean,boolean) to authenticated;
create function public.review_guardian_request(_id uuid,_decision text,_version integer,_method text,_reference text,_identity_checked boolean,_authority_checked boolean) returns jsonb language sql security invoker set search_path='' as $$ select private.review_guardian_request(_id,_decision,_version,_method,_reference,_identity_checked,_authority_checked); $$;
revoke all on function public.review_guardian_request(uuid,text,integer,text,text,boolean,boolean) from public,anon,authenticated,service_role;
grant execute on function public.review_guardian_request(uuid,text,integer,text,text,boolean,boolean) to authenticated;

alter function public.admin_guardian_policy() set schema private;
revoke all on function private.admin_guardian_policy() from public,anon,authenticated,service_role;
grant execute on function private.admin_guardian_policy() to authenticated;
create function public.admin_guardian_policy() returns jsonb language sql security invoker set search_path='' as $$ select private.admin_guardian_policy(); $$;
revoke all on function public.admin_guardian_policy() from public,anon,authenticated,service_role;
grant execute on function public.admin_guardian_policy() to authenticated;

alter function public.save_guardian_policy(boolean,text,text,integer,integer,integer) set schema private;
revoke all on function private.save_guardian_policy(boolean,text,text,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function private.save_guardian_policy(boolean,text,text,integer,integer,integer) to authenticated;
create function public.save_guardian_policy(_enabled boolean,_procedure text,_retention text,_validity_days integer,_retention_days integer,_version integer) returns jsonb language sql security invoker set search_path='' as $$ select private.save_guardian_policy(_enabled,_procedure,_retention,_validity_days,_retention_days,_version); $$;
revoke all on function public.save_guardian_policy(boolean,text,text,integer,integer,integer) from public,anon,authenticated,service_role;
grant execute on function public.save_guardian_policy(boolean,text,text,integer,integer,integer) to authenticated;
notify pgrst,'reload schema';

