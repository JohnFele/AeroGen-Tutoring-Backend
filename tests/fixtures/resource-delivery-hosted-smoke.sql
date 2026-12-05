-- Rollback-only: temporary identity, subscription and course progress never survive.
begin;
do $$
declare actor uuid:=gen_random_uuid();payload jsonb;course jsonb;answer integer;denied boolean;
begin
 insert into auth.users(id,email,email_confirmed_at,raw_user_meta_data,raw_app_meta_data)
 values(actor,'resource-check-'||actor||'@example.invalid',now(),'{"role":"tutor","firstName":"Resource","lastName":"Validation"}','{"provider":"email"}');
 update public.profiles set phone='+27820000001',location='Verification fixture',profile_setup_pending=false where id=actor;
 insert into public.tutor_profiles(user_id,is_approved) values(actor,true) on conflict(user_id) do update set is_approved=true;
 insert into private.memberships(owner,plan_id,period_start,period_end) select actor,id,now(),now()+interval '30 days' from private.billing_plans
 where audience='tutor' and tier='free' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton);
 perform set_config('request.jwt.claim.sub',actor::text,true);perform set_config('request.jwt.claims','{"role":"authenticated","aal":"aal2"}',true);
 execute 'set local role authenticated';
 payload:=public.my_tutor_resource_library();
 if payload->>'ownerId'<>actor::text then raise exception 'Wrong resource owner.';end if;
 if exists(select 1 from jsonb_array_elements(payload->'resources')r where (r->>'locked')::boolean and (r->'sections'<>'[]'::jsonb or r->'assets'<>'[]'::jsonb)) then raise exception 'Locked resource body leaked.';end if;
 if exists(select 1 from jsonb_array_elements(payload->'courses')r where (r->>'locked')::boolean and r->'lessons'<>'[]'::jsonb) then raise exception 'Locked lessons leaked.';end if;
 denied:=false;begin perform public.read_tutor_library_item('marketing-kit');exception when sqlstate '42501' then denied:=true;end;
 if not denied then raise exception 'Free guessed paid body.';end if;
 denied:=false;begin perform public.my_tutor_resource_library_before_delivery();exception when insufficient_privilege then denied:=true;end;
 if not denied then raise exception 'Legacy RPC is accessible.';end if;
 if jsonb_array_length(public.read_tutor_library_item('safeguarding-basics')#>'{item,sections}')=0 then raise exception 'Essential Free guidance missing.';end if;
 execute 'reset role';
 update private.memberships set plan_id=(select id from private.billing_plans where audience='tutor' and tier='pro' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)) where owner=actor;
 execute 'set local role authenticated';
 perform public.read_tutor_library_item('assessment-pack');
 denied:=false;begin perform public.read_tutor_library_item('marketing-kit');exception when sqlstate '42501' then denied:=true;end;
 if not denied then raise exception 'Pro accessed Premium body.';end if;
 execute 'reset role';
 update private.memberships set plan_id=(select id from private.billing_plans where audience='tutor' and tier='premium' and catalogue_id=(select catalogue_id from private.membership_catalogue_current where singleton)) where owner=actor;
 select lessons->0 into course from private.tutor_library_items where id='effective-lessons';answer:=(course->>'answer')::integer;
 execute 'set local role authenticated';
 perform public.read_tutor_library_item('marketing-kit');payload:=public.my_tutor_resource_library();
 if exists(select 1 from jsonb_array_elements(payload->'courses')c cross join lateral jsonb_array_elements(c->'lessons')l where l ? 'answer' or l ? 'explanation') then raise exception 'Quiz solution leaked.';end if;
 perform public.import_tutor_library_progress('{}',array[course->>'id']);
 if jsonb_array_length(public.my_tutor_resource_library()->'verifiedCompletedLessons')<>0 then raise exception 'Import became trusted training.';end if;
 perform public.answer_tutor_course_lesson('effective-lessons',course->>'id',answer,(select (c->>'contentVersion')::integer from jsonb_array_elements(payload->'courses')c where c->>'id'='effective-lessons'));
 if jsonb_array_length(public.my_tutor_resource_library()->'verifiedCompletedLessons')<>1 then raise exception 'Checked quiz provenance missing.';end if;
 execute 'reset role';
 update public.tutor_profiles set is_approved=false where user_id=actor;
 execute 'set local role authenticated';
 denied:=false;begin perform public.my_tutor_resource_library();exception when sqlstate '42501' then denied:=true;end;
 if not denied then raise exception 'Unapproved tutor retained library access.';end if;
 execute 'reset role';
end;
$$;
rollback;
select 'Free/Pro/Premium bodies, owner scope, guessed RPCs, essential guidance, hidden answers, import provenance and approval checks passed; fixtures rolled back.' as verification;
