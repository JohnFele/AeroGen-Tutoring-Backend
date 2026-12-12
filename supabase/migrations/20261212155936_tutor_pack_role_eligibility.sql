-- A tutor profile may outlive a role change. New offers require the current
-- database role; existing funded packs and refunds retain their original terms.
do $$declare definition text;begin
 select pg_get_functiondef('private.pack_offer(uuid,text,integer,integer)'::regprocedure) into definition;
 if position('where user_id=_tutor and is_approved and is_accepting_students' in definition)=0 then raise exception 'Review current pack-offer eligibility before changing it.';end if;
 definition:=replace(definition,'where user_id=_tutor and is_approved and is_accepting_students',
 'where user_id=_tutor and is_approved and is_accepting_students and exists(select 1 from public.profiles account where account.id=_tutor and account.role=''tutor'')');
 execute definition;
end;$$;
notify pgrst,'reload schema';
