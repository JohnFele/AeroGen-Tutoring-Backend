-- Rollback-only curation check. No users, resources or history survive.
begin;
do $$
declare actor uuid:=gen_random_uuid();payload jsonb;item jsonb;history jsonb;denied boolean;key text:='curation-check-'||gen_random_uuid();
begin
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data,raw_app_meta_data)
 values(actor,'curation-check-'||actor||'@example.invalid',now(),'{"role":"student","firstName":"Curation","lastName":"Validation"}','{"provider":"email"}');
 -- Fixture-only staff role and simulated signed-claim shape; this does not exercise an Auth MFA login. Transaction rolls back immediately.
 update public.profiles set role='admin' where id=actor;
 perform set_config('request.jwt.claim.sub',actor::text,true);perform set_config('request.jwt.claims',jsonb_build_object('role','authenticated','aal','aal2','amr',jsonb_build_array(jsonb_build_object('method','totp','timestamp',extract(epoch from now())::bigint)))::text,true);
 execute 'set local role authenticated';
 payload:=jsonb_build_object('id',key,'kind','resource','title','Curation verification guide','description','Reviewed resource used only in a rollback test.','category','Teaching practice','format','Guide','minutes',5,'status','draft','minimum_tier','pro','audience','tutors','sections','[{"heading":"Check","body":"Review independent evidence."}]'::jsonb,'lessons','[]'::jsonb);
 item:=public.admin_save_tutor_library_item(payload,null);
 denied:=false;begin perform public.admin_save_tutor_library_item(payload||'{"status":"published"}',(item->>'version')::integer);exception when sqlstate '22023' then denied:=true;end;
 if not denied then raise exception 'Publication did not require review.';end if;
 item:=public.admin_save_tutor_library_item(payload||'{"status":"published","publication_reviewed":true}',(item->>'version')::integer);
 if item->>'minimum_tier'<>'pro' then raise exception 'Package selection was lost.';end if;
 item:=public.admin_save_tutor_library_item(payload||'{"status":"published","audience":"staff","publication_reviewed":true}',(item->>'version')::integer);
 denied:=false;begin perform public.read_tutor_library_item(key);exception when sqlstate 'PT404' or sqlstate '42501' then denied:=true;end;
 if not denied then raise exception 'Staff-only body reached tutor delivery.';end if;
 item:=public.admin_archive_tutor_library_item(key,(item->>'version')::integer);
 history:=public.admin_tutor_library_history(key,null);
 if jsonb_array_length(history->'items')<>4 or history#>>'{items,0,snapshot,status}'<>'archived' then raise exception 'Revision history did not retain all changes.';end if;
 denied:=false;begin perform public.admin_save_tutor_library_item(payload,1);exception when sqlstate 'PT409' then denied:=true;end;
 if not denied then raise exception 'Stale writer overwrote content.';end if;
 perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal1"}',true);
 denied:=false;begin perform public.admin_tutor_library_history(key,null);exception when sqlstate '42501' then denied:=true;end;
 if not denied then raise exception 'History did not require staff MFA.';end if;
 execute 'reset role';
end;
$$;
rollback;
select 'Draft, reviewed publication, tier, audience, archive history, stale-write and MFA checks passed; all fixtures rolled back.' as verification;
