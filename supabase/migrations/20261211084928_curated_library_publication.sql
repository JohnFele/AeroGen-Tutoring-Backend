-- JOH-27: staff-controlled publication, audience and revision history.
alter table private.tutor_library_items add column audience text not null default 'tutors' check(audience in ('tutors','staff'));
alter table private.tutor_library_items add constraint essential_library_audience check(not mandatory_free or audience='tutors');
create table private.tutor_library_history(
 item_id text not null references private.tutor_library_items(id),version integer not null,
 actor uuid references public.profiles(id) on delete set null,recorded_at timestamptz not null default now(),
 snapshot jsonb not null,primary key(item_id,version)
);
alter table private.tutor_library_history enable row level security;
revoke all on private.tutor_library_history from public,anon,authenticated,service_role;
insert into private.tutor_library_history(item_id,version,actor,recorded_at,snapshot) select id,version,updated_by,updated_at,to_jsonb(i) from private.tutor_library_items i;
create function private.record_library_revision() returns trigger language plpgsql security definer set search_path='' as $$
begin insert into private.tutor_library_history(item_id,version,actor,snapshot) values(new.id,new.version,new.updated_by,to_jsonb(new));return new;end;$$;
revoke all on function private.record_library_revision() from public,anon,authenticated,service_role;
create trigger tutor_library_revision after insert or update on private.tutor_library_items for each row execute function private.record_library_revision();
create or replace function private.assert_library_feature(_owner uuid,_id text) returns void language plpgsql set search_path='' as $$
declare tier text;
begin
 select minimum_tier into tier from private.tutor_library_items where id=_id and status='published' and audience='tutors';
 if tier is null then raise exception 'This library item is unavailable.' using errcode='PT404';end if;
 perform private.assert_feature(_owner,'tutor.resources.'||tier);
end;$$;

create or replace function private.admin_save_tutor_library_item(_item jsonb,_expected integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare old_item private.tutor_library_items; edited private.tutor_library_items; section jsonb; lesson jsonb; option jsonb;
begin
  if not private.is_platform_admin() then raise exception 'Administrator access required.' using errcode='42501'; end if;
  perform private.assert_platform_available();
  if jsonb_typeof(_item) is distinct from 'object' or octet_length(_item::text)>180000
    or exists(select 1 from jsonb_object_keys(_item) field where field not in
      ('id','kind','title','description','category','format','minutes','sections','lessons','supporting_resource_id','source_url','status','minimum_tier','audience','publication_reviewed')) then
    raise exception 'Enter valid library content up to 180 KB.' using errcode='22023';
  end if;
  perform pg_advisory_xact_lock(hashtextextended('tutor-library:'||coalesce(_item->>'id',''),0));
  select * into old_item from private.tutor_library_items where id=_item->>'id' for update;
  if found then
    if _expected is distinct from old_item.version then raise exception 'This item changed. Reload before saving.' using errcode='PT409'; end if;
    if _item->>'kind' is distinct from old_item.kind then raise exception 'The library item type cannot change.' using errcode='22023'; end if;
  elsif _expected is not null then raise exception 'This item is unavailable. Reload the library.' using errcode='PT409'; end if;
  edited:=jsonb_populate_record(old_item,_item);
  edited.minimum_tier:=coalesce(edited.minimum_tier,'free');
  edited.audience:=coalesce(edited.audience,'tutors');
  if edited.audience not in ('tutors','staff') then raise exception 'Choose approved tutors or staff-only reference material.' using errcode='22023';end if;
  if edited.status='published' and (_item->'publication_reviewed') is distinct from 'true'::jsonb then raise exception 'Review the content and confirm it is ready before publishing.' using errcode='22023';end if;
  if edited.minimum_tier not in ('free','pro','premium') or (edited.id in ('lesson-planning','goal-design-guide','goal-setting-lab','session-agreement','platform-practice') and edited.minimum_tier<>'free') then
    raise exception 'Choose Free, Pro or Premium. Essential training must remain Free.' using errcode='22023';
  end if;
  edited.sections:=coalesce(edited.sections,'[]'::jsonb); edited.lessons:=coalesce(edited.lessons,'[]'::jsonb);
  if edited.id is null or edited.id !~ '^[a-z0-9][a-z0-9-]{2,79}$' or edited.kind is null or edited.kind not in ('resource','course')
    or char_length(btrim(coalesce(edited.title,''))) not between 2 and 160
    or char_length(btrim(coalesce(edited.description,''))) not between 10 and 2000
    or char_length(btrim(coalesce(edited.category,''))) not between 2 and 80
    or char_length(btrim(coalesce(edited.format,''))) not between 2 and 50
    or edited.minutes is null or edited.minutes not between 1 and 1440
    or edited.status is null or edited.status not in ('draft','published','archived')
    or (edited.source_url is not null and (char_length(edited.source_url)>2048 or edited.source_url !~ '^https://[^[:space:]]+$'))
    or jsonb_typeof(edited.sections)<>'array' or jsonb_typeof(edited.lessons)<>'array' then
    raise exception 'Complete the title, description, category, format, reading time and status.' using errcode='22023';
  end if;
  if edited.kind='resource' then
    if jsonb_array_length(edited.sections) not between 1 and 20 or jsonb_array_length(edited.lessons)<>0 then
      raise exception 'Add between 1 and 20 resource sections.' using errcode='22023';
    end if;
    for section in select value from jsonb_array_elements(edited.sections) loop
      if jsonb_typeof(section)<>'object' or exists(select 1 from jsonb_object_keys(section) key where key not in ('heading','body')) or jsonb_typeof(section->'heading') is distinct from 'string' or jsonb_typeof(section->'body') is distinct from 'string' or char_length(btrim(coalesce(section->>'heading',''))) not between 1 and 160
        or char_length(btrim(coalesce(section->>'body',''))) not between 1 and 12000 then
        raise exception 'Every section needs a heading and content.' using errcode='22023';
      end if;
    end loop;
  else
    if jsonb_array_length(edited.lessons) not between 1 and 20 or jsonb_array_length(edited.sections)<>0 then
      raise exception 'Add between 1 and 20 course lessons.' using errcode='22023';
    end if;
    if (select count(distinct value->>'id') from jsonb_array_elements(edited.lessons))<>jsonb_array_length(edited.lessons) then
      raise exception 'Each course lesson needs its own identifier.' using errcode='22023';
    end if;
    for lesson in select value from jsonb_array_elements(edited.lessons) loop
      if jsonb_typeof(lesson)<>'object' or exists(select 1 from jsonb_object_keys(lesson) key where key not in ('id','title','body','question','options','answer','explanation')) or jsonb_typeof(lesson->'title') is distinct from 'string' or jsonb_typeof(lesson->'body') is distinct from 'string' or jsonb_typeof(lesson->'question') is distinct from 'string' or jsonb_typeof(lesson->'explanation') is distinct from 'string' or jsonb_typeof(lesson->'answer') is distinct from 'number' or coalesce(lesson->>'id','') !~ '^[a-z0-9][a-z0-9-]{2,79}$'
        or char_length(btrim(coalesce(lesson->>'title',''))) not between 1 and 160
        or char_length(btrim(coalesce(lesson->>'body',''))) not between 1 and 12000
        or char_length(btrim(coalesce(lesson->>'question',''))) not between 1 and 500
        or char_length(btrim(coalesce(lesson->>'explanation',''))) not between 1 and 2000
        or jsonb_typeof(lesson->'options') is distinct from 'array'
        or jsonb_array_length(lesson->'options') not between 2 and 6
        or coalesce(lesson->>'answer','') !~ '^[0-5]$'
        or (lesson->>'answer')::integer>=jsonb_array_length(lesson->'options') then
        raise exception 'Complete each lesson, question, 2 to 6 answers, correct answer and explanation.' using errcode='22023';
      end if;
      if (select count(distinct btrim(value#>>'{}')) from jsonb_array_elements(lesson->'options'))<>jsonb_array_length(lesson->'options') then raise exception 'Use a different answer for each option.' using errcode='22023'; end if;
      for option in select value from jsonb_array_elements(lesson->'options') loop
        if jsonb_typeof(option)<>'string' or char_length(btrim(option#>>'{}')) not between 1 and 300 then
          raise exception 'Every answer must contain 1 to 300 characters.' using errcode='22023';
        end if;
      end loop;
    end loop;
  end if;
  if edited.supporting_resource_id is not null and (edited.kind<>'course' or not exists(
    select 1 from private.tutor_library_items where id=edited.supporting_resource_id and kind='resource' and status='published')) then
    raise exception 'Choose a published supporting resource.' using errcode='22023';
  end if;
  edited.version:=coalesce(old_item.version,0)+1;
  edited.content_version:=coalesce(old_item.content_version,1)+case when old_item.id is not null and old_item.lessons is distinct from edited.lessons then 1 else 0 end;
  insert into private.tutor_library_items(id,kind,title,description,category,format,minutes,sections,lessons,supporting_resource_id,source_url,status,minimum_tier,audience,version,content_version,updated_by)
  values(edited.id,edited.kind,btrim(edited.title),btrim(edited.description),btrim(edited.category),btrim(edited.format),edited.minutes,
    edited.sections,edited.lessons,edited.supporting_resource_id,edited.source_url,edited.status,edited.minimum_tier,edited.audience,edited.version,edited.content_version,(select auth.uid()))
  on conflict(id) do update set title=excluded.title,description=excluded.description,category=excluded.category,format=excluded.format,
    minutes=excluded.minutes,sections=excluded.sections,lessons=excluded.lessons,supporting_resource_id=excluded.supporting_resource_id,
    source_url=excluded.source_url,status=excluded.status,minimum_tier=excluded.minimum_tier,audience=excluded.audience,version=excluded.version,content_version=excluded.content_version,
    updated_by=excluded.updated_by,updated_at=now()
  returning * into edited;
  return to_jsonb(edited)||jsonb_build_object('assets',private.library_asset_metadata(edited.id));
exception when data_exception or check_violation then
  if sqlstate='22023' then raise; end if;
  raise exception 'Check the library fields and content sizes.' using errcode='22023';
end; $$;
create or replace function private.my_tutor_resource_library() returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.tutor_library_account();result jsonb;key text;rows jsonb;
begin
 result:=public.my_tutor_resource_library_before_delivery()||jsonb_build_object('ownerId',actor);
 foreach key in array array['resources','courses'] loop
  select coalesce(jsonb_agg(entry||jsonb_build_object('version',i.version,'mandatoryFree',i.mandatory_free,'audience',i.audience,'sourceType',case when i.source_url is null then 'platform' else 'public_external' end,
   'sourceUrl',i.source_url,'assets',case when (entry->>'locked')::boolean then '[]'::jsonb else private.library_asset_metadata(i.id) end) order by i.title),'[]') into rows
   from jsonb_array_elements(result->key) entry join private.tutor_library_items i on i.id=entry->>'id' where i.audience='tutors';
  result:=jsonb_set(result,array[key],rows);
 end loop;
 result:=jsonb_set(result,'{completedLessons}',coalesce((select jsonb_agg(progress.entry) from jsonb_array_elements_text(result->'completedLessons')progress(entry) where exists(select 1 from jsonb_array_elements(result->'courses')c where c->>'id'=split_part(progress.entry,':',1) and not(c->>'locked')::boolean)),'[]'));
 return result||jsonb_build_object('verifiedCompletedLessons',coalesce((select jsonb_agg(p.item_id||':'||p.content_version||':'||p.lesson_id) from private.tutor_course_progress p join private.tutor_library_items i on i.id=p.item_id and i.content_version=p.content_version where p.owner=actor and p.source='quiz' and i.status='published' and exists(select 1 from jsonb_array_elements(result->'courses')c where c->>'id'=i.id and not(c->>'locked')::boolean)),'[]'));
end;$$;

create or replace function public.admin_save_tutor_library_item(_item jsonb,_expected integer) returns jsonb language sql security invoker set search_path='' as $$select private.admin_save_tutor_library_item(_item,_expected);$$;
create function private.admin_tutor_library() returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if not private.is_platform_admin() then raise exception 'Administrator access required.' using errcode='42501';end if;
 return coalesce((select jsonb_agg(to_jsonb(i)||jsonb_build_object('assets',private.library_asset_metadata(i.id)) order by kind,title) from private.tutor_library_items i),'[]');
end;$$;
create or replace function public.admin_tutor_library() returns jsonb language sql security invoker set search_path='' as $$select private.admin_tutor_library();$$;
create function private.admin_tutor_library_history(_id text,_before integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare rows jsonb;
begin
 if not private.is_platform_admin() then raise exception 'Administrator access required.' using errcode='42501';end if;
 if _before is not null and _before<1 then raise exception 'Choose a valid history page.' using errcode='22023';end if;
 select coalesce(jsonb_agg(to_jsonb(h) order by version desc),'[]') into rows from
  (select h.version,h.recorded_at,h.actor,concat_ws(' ',p.first_name,p.last_name) as actor_name,h.snapshot
   from private.tutor_library_history h left join public.profiles p on p.id=h.actor
   where h.item_id=_id and (_before is null or h.version<_before) order by h.version desc limit 20)h;
 return jsonb_build_object('items',rows,'nextBeforeVersion',case when jsonb_array_length(rows)=20 then rows->19->'version' end);
end;$$;
create function public.admin_tutor_library_history(_id text,_before integer default null) returns jsonb language sql security invoker set search_path='' as $$select private.admin_tutor_library_history(_id,_before);$$;
revoke all on function private.admin_save_tutor_library_item(jsonb,integer),public.admin_save_tutor_library_item(jsonb,integer),private.admin_tutor_library(),public.admin_tutor_library(),private.admin_tutor_library_history(text,integer),public.admin_tutor_library_history(text,integer) from public,anon,authenticated,service_role;
grant execute on function private.admin_save_tutor_library_item(jsonb,integer),public.admin_save_tutor_library_item(jsonb,integer),private.admin_tutor_library(),public.admin_tutor_library(),private.admin_tutor_library_history(text,integer),public.admin_tutor_library_history(text,integer) to authenticated;
notify pgrst,'reload schema';
