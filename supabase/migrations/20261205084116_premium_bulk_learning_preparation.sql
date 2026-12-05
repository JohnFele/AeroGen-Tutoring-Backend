-- JOH-25: bounded orchestration over the canonical single-learner proposal action.
alter function private.feature_policy(text) rename to feature_policy_before_bulk_templates;
create function private.feature_policy(_feature text) returns jsonb language sql immutable set search_path='' as $$
 select private.feature_policy_before_bulk_templates(_feature)||case when _feature='tutor.templates.bulk' then '{"ready":true}'::jsonb else '{}'::jsonb end;
$$;

create function private.bulk_template_plans(_items jsonb,_applying boolean) returns uuid[] language plpgsql set search_path='' as $$
declare plans uuid[];requests uuid[];item jsonb;
begin
 if jsonb_typeof(_items) is distinct from 'array' or jsonb_array_length(_items) not between 1 and 20 or octet_length(_items::text)>400000 then raise exception 'Choose between 1 and 20 distinct learner plans.' using errcode='22023';end if;
 if not _applying then return private.learning_uuid_list(_items,20);end if;
 for item in select value from jsonb_array_elements(_items) loop
  if jsonb_typeof(item) is distinct from 'object' or exists(select 1 from jsonb_object_keys(item) k where k not in ('planId','planVersion','requestId','data'))
   or coalesce(item->>'planVersion','')!~'^[1-9][0-9]{0,9}$' or (item->>'planVersion')::bigint>=2147483647
   or jsonb_typeof(item->'data') is distinct from 'object' or octet_length((item->'data')::text)>18000 then raise exception 'Check each learner’s plan version, request and adaptation.' using errcode='22023';end if;
 end loop;
 select private.learning_uuid_list(jsonb_agg(value->'planId'),20),private.learning_uuid_list(jsonb_agg(value->'requestId'),20) into plans,requests from jsonb_array_elements(_items);
 return plans;
end;
$$;
create function private.lock_bulk_template_learners(_plans uuid[]) returns void language plpgsql set search_path='' as $$
begin
 -- Match the canonical learner-first lock order; sort all learners before the tutor lock.
 perform 1 from public.profiles p where p.id in(select l.student_id from private.learning_plans l where l.id=any(_plans) and auth.uid()=private.learning_current_tutor(l.id)) order by p.id for update;
 perform 1 from public.profiles where id=auth.uid() for update;
end;
$$;
create function private.preview_my_bulk_templates(_id uuid,_plans jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();plans uuid[];plan uuid;items jsonb:='[]';context jsonb;code text;message text;
begin
 perform private.assert_platform_available();perform private.assert_feature(actor,'tutor.templates.bulk');
 plans:=private.bulk_template_plans(_plans,false);perform private.lock_bulk_template_learners(plans);perform private.assert_feature(actor,'tutor.templates.bulk');
 if not exists(select 1 from private.tutor_templates where id=_id and owner=actor) then raise exception 'Template unavailable.' using errcode='PT404';end if;
 foreach plan in array plans loop
  begin
   context:=private.tutor_template_target(_id,plan);
   items:=items||jsonb_build_array(jsonb_build_object('planId',plan,'status','ready','preview',context));
  exception when serialization_failure or deadlock_detected then raise;
   when others then
    get stacked diagnostics code=returned_sqlstate,message=message_text;
    if code not in ('42501','22023','PT404','PT409','PT429','PT503') then raise log '%',jsonb_build_object('event','bulk_template_preview_failed','sqlState',code);code:='UNAVAILABLE';message:='This learner’s preparation could not be checked. Retry the preview.';end if;
    items:=items||jsonb_build_array(jsonb_build_object('planId',plan,'status','failed','code',code,'message',message));
  end;
 end loop;
 return jsonb_build_object('ownerId',actor,'items',items,'maxPlans',20);
end;
$$;
create function private.apply_my_bulk_templates(_id uuid,_template_version integer,_items jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();plans uuid[];item jsonb;items jsonb:='[]';receipt jsonb;code text;message text;already boolean;
begin
 perform private.assert_platform_available();perform private.assert_feature(actor,'tutor.templates.bulk');
 plans:=private.bulk_template_plans(_items,true);
 if _id is null or _template_version is null or _template_version not between 1 and 2147483646 then raise exception 'Review the selected template version.' using errcode='22023';end if;
 perform private.lock_bulk_template_learners(plans);perform private.assert_feature(actor,'tutor.templates.bulk');
 for item in select value from jsonb_array_elements(_items) loop
  begin
   already:=exists(select 1 from private.tutor_template_applications where owner=actor and id=(item->>'requestId')::uuid);
   receipt:=private.apply_my_tutor_template(_id,_template_version,(item->>'planId')::uuid,(item->>'planVersion')::integer,(item->>'requestId')::uuid,item->'data');
   items:=items||jsonb_build_array(jsonb_build_object('planId',item->'planId','requestId',item->'requestId','status',case when already then 'already_sent' else 'proposed' end,'receipt',receipt));
  exception when serialization_failure or deadlock_detected then raise;
   when others then
    -- Each subtransaction rolls back only this failed proposal. Never return its private record.
    get stacked diagnostics code=returned_sqlstate,message=message_text;
    if code='42501' and not exists(select 1 from private.learning_plans p where p.id=(item->>'planId')::uuid and p.status='active' and actor=private.learning_current_tutor(p.id) and private.learning_age_state(p.student_id)='enabled') then code:='ACCESS_REVOKED';message:='Access to this learner plan has ended. Earlier proposals are preserved; current details cannot be shown.';end if;
    if code not in ('42501','22023','PT404','PT409','PT429','PT503','ACCESS_REVOKED') then raise log '%',jsonb_build_object('event','bulk_template_proposal_failed','sqlState',code,'requestId',item->>'requestId');code:='UNAVAILABLE';message:='This proposal could not be sent. Retry safely with the same request.';end if;
    items:=items||jsonb_build_array(jsonb_build_object('planId',item->'planId','requestId',item->'requestId','status','failed','code',code,'message',message));
  end;
 end loop;
 return jsonb_build_object('ownerId',actor,'items',items);
end;
$$;
create function public.preview_my_bulk_templates(_id uuid,_plans jsonb) returns jsonb language sql security invoker set search_path='' as $$select private.preview_my_bulk_templates(_id,_plans);$$;
create function public.apply_my_bulk_templates(_id uuid,_template_version integer,_items jsonb) returns jsonb language sql security invoker set search_path='' as $$select private.apply_my_bulk_templates(_id,_template_version,_items);$$;
revoke all on function private.feature_policy(text),private.bulk_template_plans(jsonb,boolean),private.lock_bulk_template_learners(uuid[]),
 private.preview_my_bulk_templates(uuid,jsonb),private.apply_my_bulk_templates(uuid,integer,jsonb),public.preview_my_bulk_templates(uuid,jsonb),public.apply_my_bulk_templates(uuid,integer,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.preview_my_bulk_templates(uuid,jsonb),private.apply_my_bulk_templates(uuid,integer,jsonb),public.preview_my_bulk_templates(uuid,jsonb),public.apply_my_bulk_templates(uuid,integer,jsonb) to authenticated;
notify pgrst,'reload schema';
