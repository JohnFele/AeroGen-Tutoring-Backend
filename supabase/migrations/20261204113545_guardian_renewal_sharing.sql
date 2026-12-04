-- Reauthorisation must not revive sharing merely because the expiry job has not run yet.
create function private.reset_sharing_on_guardian_replacement() returns trigger
language plpgsql set search_path='' as $$
declare recipient record;
begin
 for recipient in update private.learning_access a set status='revoked',updated_at=now() from private.learning_plans p
  where p.id=a.plan_id and p.student_id=new.student_id and a.status in ('pending','active') returning a.tutor_id
 loop perform private.bump_workspace(recipient.tutor_id); end loop;
 return new;
end;
$$;
revoke all on function private.reset_sharing_on_guardian_replacement() from public,anon,authenticated,service_role;
create trigger guardian_replacement_resets_sharing before update of guardian_request_id on private.learning_clearances
for each row when (old.guardian_request_id is not null and new.guardian_request_id is not null
 and old.guardian_request_id is distinct from new.guardian_request_id)
execute function private.reset_sharing_on_guardian_replacement();
notify pgrst,'reload schema';
