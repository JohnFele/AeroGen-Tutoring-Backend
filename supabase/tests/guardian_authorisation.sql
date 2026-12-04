-- Hosted-schema smoke test. All fixture accounts, policy changes and messages roll back.
begin;
do $test$
declare student uuid:=gen_random_uuid(); request uuid; state jsonb; decision jsonb;
 token text:=repeat('a',64);
begin
 if has_function_privilege('anon','public.guardian_link_action(text,text,jsonb)','EXECUTE')
  or has_function_privilege('authenticated','public.issue_guardian_link(uuid,text,text)','EXECUTE') then
  raise exception 'Guardian link RPC privilege regression'; end if;
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data)
 values(student,'guardian-check-'||student::text||'@example.invalid',now(),'{"first_name":"Guardian check","last_name":"Fixture"}');
 update public.profiles set first_name='Guardian check',last_name='Fixture',is_verified=true,phone='+27829999999',location='Johannesburg, Gauteng',profile_setup_pending=false where id=student;
 insert into private.learner_age_profiles(student_id,birth_date) values(student,current_date-interval '14 years');
 update private.guardian_policy set enabled=true,version=1,procedure='Transaction-only verification procedure for hosted SQL smoke test; no release approval is recorded.',
  retention='Transaction-only retention text for smoke testing. All fixtures roll back.' where singleton;
 perform set_config('request.jwt.claim.sub',student::text,true);
 perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','aal','aal1')::text,true);
 state:=public.request_my_guardian('guardian@example.invalid',gen_random_uuid());
 request:=(state#>>'{request,id}')::uuid;
 if state->>'ageState'<>'guardian_required' then raise exception 'Minor request unexpectedly enabled access'; end if;
 if public.issue_guardian_link(request,'guardian@example.invalid',token) is null then raise exception 'Guardian link was not issued'; end if;
 decision:=public.guardian_link_action('view',token,'{}');
 if decision?'plans' or decision?'birthDate' or decision?'email' then raise exception 'Guardian page exposed private records'; end if;
 decision:=public.guardian_link_action('consent',token,jsonb_build_object('name','Fixture Adult','birthDate','1980-01-01',
  'relationship','parent','authority','I am the parent legally responsible for this learner.','consent',true,'sharing',true,'policyVersion',1));
 if decision->>'status'<>'submitted' or private.learning_age_state(student)<>'guardian_required' then raise exception 'Consent bypassed staff review'; end if;
 begin
  perform public.guardian_link_action('consent',token,'{}');
  raise exception 'A used token was accepted';
 exception when sqlstate 'PT410' then null; end;
 begin
  perform public.review_guardian_request(request,'approve',2,'False identity verification','FAKE-REF',true,true);
  raise exception 'An unverified learner approved guardian authority';
 exception when insufficient_privilege then null; end;
 state:=public.cancel_my_guardian(request);
 if state#>>'{request,status}'<>'cancelled' then raise exception 'Owner cancellation failed'; end if;
 if exists(select 1 from private.learning_clearances where student_id=student and revoked_at is null) then raise exception 'Pending request created a clearance'; end if;
end;
$test$;
rollback;
