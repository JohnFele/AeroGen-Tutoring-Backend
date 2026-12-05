-- A deleted duplicate must not report its surviving source as deleted on retry.
create or replace function private.change_my_tutor_template(_action text,_id uuid,_version integer,_request uuid,_data jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();saved private.tutor_templates;previous private.tutor_template_requests;intent jsonb;validated jsonb;stored integer;deleted uuid;
begin
 perform private.assert_platform_available();perform 1 from public.profiles where id=actor and role='tutor' for update;
 if not found then raise exception 'Use your own approved tutor account.' using errcode='42501';end if;
 perform private.assert_feature(actor,'tutor.templates');perform private.reconcile_tutor_templates(actor);
 if _request is null or _action is null or _action not in ('create','edit','duplicate','prioritize','delete') or jsonb_typeof(_data) is distinct from 'object' or octet_length(_data::text)>18000 then raise exception 'Check the template form.' using errcode='22023';end if;
 intent:=jsonb_build_array(_action,_id,_version,_data);select * into previous from private.tutor_template_requests where owner=actor and id=_request;
 if found then
  if previous.intent is distinct from intent then raise exception 'This request key has already been used.' using errcode='PT409';end if;
  return private.tutor_template_receipt(actor,previous.item_id,case when _action='delete' then _id end);
 end if;
 if (select count(*) from private.tutor_template_requests where owner=actor and created_at>clock_timestamp()-interval '1 minute')>=60 then raise exception 'Wait a minute before saving more templates.' using errcode='PT429';end if;
 if _action='create' then
  if _id is not null or _version is not null then raise exception 'A new template cannot replace another.' using errcode='22023';end if;
 else
  select * into saved from private.tutor_templates where id=_id and owner=actor for update;
  if not found then raise exception 'Template unavailable.' using errcode='PT404';end if;
  if saved.version is distinct from _version or _version>=2147483647 then raise exception 'This template changed. Refresh and retry.' using errcode='PT409';end if;
  if _action in ('edit','duplicate') and saved.status<>'active' then raise exception 'Make this template active within your current limit first.' using errcode='PT409';end if;
 end if;
 if _action in ('create','duplicate') then
  select count(*) into stored from private.tutor_templates where owner=actor;perform private.assert_feature_capacity(actor,'templates',stored,1);
 end if;
 if _action='duplicate' then
  if exists(select 1 from jsonb_object_keys(_data)k where k not in ('name','privacyReviewed')) then raise exception 'Duplicate only the generic structure.' using errcode='22023';end if;
  validated:=private.validate_tutor_template(private.tutor_template_json(saved)-'id'-'ownerId'-'status'-'version'-'createdAt'||_data);
 elsif _action in ('create','edit') then validated:=private.validate_tutor_template(_data);
 elsif _data<>'{}' then raise exception 'This action does not accept template content.' using errcode='22023';end if;
 if _action in ('create','duplicate') then
  insert into private.tutor_templates(owner,name,kind,focus,intended_context,blueprint,lesson_outline) values(actor,validated->>'name',validated->>'kind',validated->>'focus',validated->>'intendedContext',validated->'goal',validated->'lessonOutline') returning * into saved;
 elsif _action='edit' then
  update private.tutor_templates set name=validated->>'name',kind=validated->>'kind',focus=validated->>'focus',intended_context=validated->>'intendedContext',blueprint=validated->'goal',lesson_outline=validated->'lessonOutline',version=version+1,updated_at=clock_timestamp() where id=saved.id returning * into saved;
 elsif _action='prioritize' then
  update private.tutor_templates set priority=(select coalesce(max(priority),0)+1 from private.tutor_templates where owner=actor),version=version+1,updated_at=clock_timestamp() where id=saved.id returning * into saved;perform private.reconcile_tutor_templates(actor);
 elsif _action='delete' then deleted:=saved.id;delete from private.tutor_templates where id=saved.id;saved.id:=null;perform private.reconcile_tutor_templates(actor);
 end if;
 insert into private.tutor_template_requests(owner,id,intent,item_id) values(actor,_request,intent,saved.id);
 return private.tutor_template_receipt(actor,saved.id,deleted);
end;
$$;
notify pgrst,'reload schema';
