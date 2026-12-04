-- Use the same participant-first lock order for the retained staff withdrawal endpoint.
create or replace function public.manage_learning_clearance(_student uuid,_action text,_reference text default null) returns jsonb
language plpgsql security definer set search_path='' as $$
declare result jsonb; guardian uuid;
begin
 if not private.is_platform_admin() or not exists(select 1 from public.profiles where id=auth.uid() and role='superUser') then
  raise exception 'Verified superuser access required.' using errcode='42501'; end if;
 perform 1 from public.profiles where id=_student for update;
 if _action='approve' and not exists(select 1 from private.learner_age_profiles where student_id=_student and private.learning_adult(birth_date)) then
  raise exception 'Review a verified guardian request; a reference alone cannot authorise a minor.' using errcode='42501'; end if;
 result:=public.manage_learning_clearance_before_guardian(_student,_action,_reference);
 if _action='revoke' then
  select guardian_request_id into guardian from private.learning_clearances where student_id=_student;
  if guardian is not null then perform private.withdraw_guardian(guardian,'revoked',auth.uid()); end if;
 end if;
 return result;
end;
$$;

-- The age check uses South African calendar dates. Its exact expiry must use local midnight too.
do $migration$
declare definition text; corrected text;
begin
 definition:=pg_get_functiondef('private.review_guardian_request(uuid,text,integer,text,text,boolean,boolean)'::regprocedure);
 corrected:=replace(definition,'(birthday+interval ''18 years'')::timestamptz','((birthday+interval ''18 years'') at time zone ''Africa/Johannesburg'')');
 if corrected=definition then raise exception 'Guardian approval boundary was not found'; end if;
 execute corrected;
 definition:=pg_get_functiondef('private.feature_snapshot_base(uuid)'::regprocedure);
 corrected:=replace(definition,'(r.birth_date+interval ''18 years'')::timestamptz','((r.birth_date+interval ''18 years'') at time zone ''Africa/Johannesburg'')');
 if corrected=definition then raise exception 'Guardian entitlement boundary was not found'; end if;
 execute corrected;
end;
$migration$;
notify pgrst,'reload schema';
