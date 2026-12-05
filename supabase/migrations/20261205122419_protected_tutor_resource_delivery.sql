-- JOH-26: authenticated, current-entitlement content and attachment delivery.
alter table private.tutor_library_items add column mandatory_free boolean not null default false;
update private.tutor_library_items set mandatory_free=true where id in('lesson-planning','session-agreement','platform-practice','goal-design-guide','goal-setting-lab');
alter table private.tutor_library_items add constraint mandatory_library_training_free check(not mandatory_free or minimum_tier='free');
create function private.guard_mandatory_library_training() returns trigger language plpgsql set search_path='' as $$
begin
 if new.id in('lesson-planning','session-agreement','platform-practice','goal-design-guide','goal-setting-lab','safeguarding-basics') or (tg_op='UPDATE' and old.mandatory_free) then new.mandatory_free:=true;end if;
 if new.mandatory_free and new.minimum_tier<>'free' then raise exception 'Essential platform, safeguarding and goal-setting training must remain Free.' using errcode='22023';end if;
 if new.source_url is not null and (new.source_url !~ '^https://[^/@?#[:space:]]+([/?#]|$)' or new.source_url ~* '(/storage/v1/|[?&](token|signature|access_token)=)') then raise exception 'Use a public HTTPS reference without credentials; upload private files as protected attachments.' using errcode='22023';end if;
 return new;
end;$$;
create trigger mandatory_library_training before insert or update on private.tutor_library_items for each row execute function private.guard_mandatory_library_training();
insert into private.tutor_library_items(id,kind,title,description,category,format,minutes,sections,status,minimum_tier,mandatory_free)
values('safeguarding-basics','resource','Safeguarding and safe tutoring','Essential guidance for respectful boundaries, privacy and reporting concerns.','Safeguarding','Guide',8,
'[{"heading":"Keep learners safe","body":"Use appropriate professional boundaries, the platform’s booking and communication rules, and age-appropriate materials. Do not request unnecessary personal information or private off-platform contact with children."},{"heading":"Respond to concerns","body":"Use Safety & quality or Contact support to report conduct, safeguarding or privacy concerns. Include factual information and preserve relevant platform records. If someone is in immediate danger, contact local emergency services; a platform ticket is not an emergency service."},{"heading":"Protect learning information","body":"Share learning records only with authorised participants. Never put a learner’s identity, results or personal circumstances in reusable templates or public resources."}]','published','free',true);

create table private.tutor_library_assets(
 id uuid primary key default gen_random_uuid(),item_id text not null references private.tutor_library_items(id) on delete cascade,
 storage_path text not null unique,filename text not null check(filename~'^[a-zA-Z0-9][a-zA-Z0-9._ -]{0,115}\.(pdf|txt|md)$'),
 mime_type text not null check(mime_type in('application/pdf','text/plain','text/markdown')),byte_size integer not null check(byte_size between 1 and 5242880),
 ready boolean not null default false,created_by uuid not null references public.profiles(id),created_at timestamptz not null default now()
);
create index tutor_library_assets_item on private.tutor_library_assets(item_id,ready);
create index tutor_library_assets_creator on private.tutor_library_assets(created_by);
alter table private.tutor_library_assets enable row level security;
revoke all on private.tutor_library_assets from public,anon,authenticated,service_role;
insert into storage.buckets(id,name,public,file_size_limit,allowed_mime_types) values('tutor-library-assets','tutor-library-assets',false,5242880,array['application/pdf','text/plain','text/markdown']);

create function private.library_asset_allowed(_path text,_write boolean default false) returns boolean language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();asset private.tutor_library_assets;
begin
 if actor is null or not private.platform_runtime_allowed() then return false;end if;
 select * into asset from private.tutor_library_assets where storage_path=_path;
 if not found then return false;end if;
 if private.is_platform_admin() then return true;end if;
 if _write or not asset.ready then return false;end if;
 perform private.tutor_library_account();perform private.assert_library_feature(actor,asset.item_id);return true;
exception when sqlstate '42501' or sqlstate 'PT404' or sqlstate 'PT503' then return false;
end;$$;
create policy library_asset_read on storage.objects for select to authenticated using(bucket_id='tutor-library-assets' and storage.allow_only_operation('storage.object.get_authenticated') and private.library_asset_allowed(name,false));
create policy library_asset_upload on storage.objects for insert to authenticated with check(bucket_id='tutor-library-assets' and storage.allow_only_operation('storage.object.upload') and private.library_asset_allowed(name,true));
create policy library_asset_delete on storage.objects for delete to authenticated using(bucket_id='tutor-library-assets' and storage.allow_any_operation(array['storage.object.delete','storage.object.delete_many']) and private.library_asset_allowed(name,true));
-- Remains restrictive even if another broad permissive policy is introduced later.
create policy library_asset_isolation on storage.objects as restrictive for all to anon,authenticated
 using(bucket_id<>'tutor-library-assets' or (storage.allow_only_operation('storage.object.get_authenticated') and private.library_asset_allowed(name,false)) or (storage.allow_any_operation(array['storage.object.upload','storage.object.delete','storage.object.delete_many']) and private.library_asset_allowed(name,true)))
 with check(bucket_id<>'tutor-library-assets' or (storage.allow_only_operation('storage.object.upload') and private.library_asset_allowed(name,true)));

create function private.library_asset_metadata(_id text) returns jsonb language sql stable set search_path='' as $$
 select coalesce(jsonb_agg(jsonb_build_object('id',id,'filename',filename,'mimeType',mime_type,'bytes',byte_size) order by created_at,id),'[]') from private.tutor_library_assets where item_id=_id and ready;
$$;
alter function public.my_tutor_resource_library() rename to my_tutor_resource_library_before_delivery;
create function private.my_tutor_resource_library() returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.tutor_library_account();result jsonb;key text;rows jsonb;
begin
 result:=public.my_tutor_resource_library_before_delivery()||jsonb_build_object('ownerId',actor);
 foreach key in array array['resources','courses'] loop
  select coalesce(jsonb_agg(entry||jsonb_build_object('version',i.version,'mandatoryFree',i.mandatory_free,'sourceType',case when i.source_url is null then 'platform' else 'public_external' end,
   'sourceUrl',i.source_url,'assets',case when (entry->>'locked')::boolean then '[]'::jsonb else private.library_asset_metadata(i.id) end) order by i.title),'[]') into rows
   from jsonb_array_elements(result->key) entry join private.tutor_library_items i on i.id=entry->>'id';
  result:=jsonb_set(result,array[key],rows);
 end loop;
 result:=jsonb_set(result,'{completedLessons}',coalesce((select jsonb_agg(progress.entry) from jsonb_array_elements_text(result->'completedLessons')progress(entry) where exists(select 1 from jsonb_array_elements(result->'courses')c where c->>'id'=split_part(progress.entry,':',1) and not(c->>'locked')::boolean)),'[]'));
 return result||jsonb_build_object('verifiedCompletedLessons',coalesce((select jsonb_agg(p.item_id||':'||p.content_version||':'||p.lesson_id) from private.tutor_course_progress p join private.tutor_library_items i on i.id=p.item_id and i.content_version=p.content_version where p.owner=actor and p.source='quiz' and i.status='published' and exists(select 1 from jsonb_array_elements(result->'courses')c where c->>'id'=i.id and not(c->>'locked')::boolean)),'[]'));
end;$$;
create function public.my_tutor_resource_library() returns jsonb language sql security invoker set search_path='' as $$select private.my_tutor_resource_library();$$;

create function private.read_tutor_library_item(_id text,_version integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.tutor_library_account();result jsonb;item private.tutor_library_items;
begin
 select * into item from private.tutor_library_items where id=_id and status='published' for share;
 if not found then raise exception 'This library item is unavailable.' using errcode='PT404';end if;
 perform private.assert_library_feature(actor,_id);
 if _version is not null and _version is distinct from item.version then raise exception 'This library item changed. Reload it before downloading.' using errcode='PT409';end if;
 result:=jsonb_build_object('id',item.id,'kind',item.kind,'title',item.title,'description',item.description,'version',item.version,'minimumTier',item.minimum_tier,'sourceUrl',item.source_url,
  'sourceType',case when item.source_url is null then 'platform' else 'public_external' end,'assets',private.library_asset_metadata(_id),'sections',case when item.kind='resource' then item.sections else '[]'::jsonb end,
  'lessons',case when item.kind='course' then (select coalesce(jsonb_agg(lesson-'answer'-'explanation' order by n),'[]') from jsonb_array_elements(item.lessons) with ordinality a(lesson,n)) else '[]'::jsonb end);
 return jsonb_build_object('ownerId',actor,'item',result);
end;$$;
create function public.read_tutor_library_item(_id text,_version integer default null) returns jsonb language sql security invoker set search_path='' as $$select private.read_tutor_library_item(_id,_version);$$;

create function private.read_tutor_library_asset(_item text,_asset uuid,_admin boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare asset private.tutor_library_assets;
begin
 if _admin then if not private.is_platform_admin() then raise exception 'Administrator access required.' using errcode='42501';end if;perform private.assert_platform_available();
 else perform private.read_tutor_library_item(_item,null);end if;
 select * into asset from private.tutor_library_assets where id=_asset and item_id=_item and (ready or coalesce(_admin,false));
 if not found then raise exception 'This attachment is unavailable.' using errcode='PT404';end if;
 return jsonb_build_object('bucket','tutor-library-assets','path',asset.storage_path,'filename',asset.filename,'mimeType',asset.mime_type,'bytes',asset.byte_size);
end;$$;
create function public.read_tutor_library_asset(_item text,_asset uuid,_admin boolean default false) returns jsonb language sql security invoker set search_path='' as $$select private.read_tutor_library_asset(_item,_asset,_admin);$$;

create function private.admin_prepare_library_asset(_item text,_filename text,_mime text,_bytes integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare asset private.tutor_library_assets;
begin
 if not private.is_platform_admin() then raise exception 'Administrator access required.' using errcode='42501';end if;perform private.assert_platform_available();
 perform pg_advisory_xact_lock(hashtextextended('library-assets:'||coalesce(_item,''),0));
 if not exists(select 1 from private.tutor_library_items where id=_item and status<>'archived') then raise exception 'Choose an available library item.' using errcode='PT404';end if;
 if (select count(*) from private.tutor_library_assets where item_id=_item)>=10 then raise exception 'An item can have up to 10 attachments. Remove an unwanted attachment first.' using errcode='22023';end if;
 if _filename is null or _filename!~'^[a-zA-Z0-9][a-zA-Z0-9._ -]{0,115}\.(pdf|txt|md)$' or _bytes is null or _bytes not between 1 and 5242880
  or _mime is distinct from (case when _filename like '%.pdf' then 'application/pdf' when _filename like '%.md' then 'text/markdown' else 'text/plain' end) then raise exception 'Upload a PDF, TXT or Markdown attachment up to 5 MB.' using errcode='22023';end if;
 asset.id:=gen_random_uuid();insert into private.tutor_library_assets(id,item_id,storage_path,filename,mime_type,byte_size,created_by) values(asset.id,_item,_item||'/'||asset.id||'/'||_filename,_filename,_mime,_bytes,auth.uid()) returning * into asset;
 return jsonb_build_object('id',asset.id,'bucket','tutor-library-assets','path',asset.storage_path);
end;$$;
create function private.admin_finish_library_asset(_asset uuid,_remove boolean) returns jsonb language plpgsql security definer set search_path='' as $$
declare asset private.tutor_library_assets;
begin
 if not private.is_platform_admin() then raise exception 'Administrator access required.' using errcode='42501';end if;perform private.assert_platform_available();
 select * into asset from private.tutor_library_assets where id=_asset for update;
 if not found then raise exception 'This upload is unavailable.' using errcode='PT404';end if;
 if _remove then
  if not exists(select 1 from storage.objects where bucket_id='tutor-library-assets' and name=asset.storage_path) then delete from private.tutor_library_assets where id=_asset;
  else update private.tutor_library_assets set ready=false where id=_asset;end if;
 else
  if not exists(select 1 from storage.objects where bucket_id='tutor-library-assets' and name=asset.storage_path and (metadata->>'size')::bigint=asset.byte_size and metadata->>'mimetype'=asset.mime_type) then raise exception 'The attachment upload is incomplete or does not match the declared file.' using errcode='PT409';end if;
  update private.tutor_library_assets set ready=true where id=_asset;
 end if;
 return jsonb_build_object('id',asset.id,'bucket','tutor-library-assets','path',asset.storage_path,'filename',asset.filename,'mimeType',asset.mime_type,'bytes',asset.byte_size);
end;$$;
create function public.admin_prepare_library_asset(_item text,_filename text,_mime text,_bytes integer) returns jsonb language sql security invoker set search_path='' as $$select private.admin_prepare_library_asset(_item,_filename,_mime,_bytes);$$;
create function public.admin_finish_library_asset(_asset uuid,_remove boolean default false) returns jsonb language sql security invoker set search_path='' as $$select private.admin_finish_library_asset(_asset,_remove);$$;

-- Lock the content revision before checking its tier; publication/tier edits cannot race quiz delivery.
create function private.answer_tutor_course_lesson(_id text,_lesson text,_answer integer,_version integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.tutor_library_account();course private.tutor_library_items;lesson jsonb;correct boolean;
begin
 select * into course from private.tutor_library_items where id=_id and kind='course' and status='published' for share;
 if not found then raise exception 'This course is unavailable.' using errcode='PT404';end if;
 perform private.assert_library_feature(actor,_id);
 if _version is distinct from course.content_version then raise exception 'This course was updated. Reload the library to continue.' using errcode='PT409';end if;
 select value into lesson from jsonb_array_elements(course.lessons) where value->>'id'=_lesson;
 if lesson is null or _answer is null or _answer<0 or _answer>=jsonb_array_length(lesson->'options') then raise exception 'Choose an answer for this lesson.' using errcode='22023';end if;
 correct:=_answer=(lesson->>'answer')::integer;
 if correct then insert into private.tutor_course_progress(owner,item_id,content_version,lesson_id) values(actor,_id,course.content_version,_lesson)
  on conflict(owner,item_id,content_version,lesson_id) do update set source='quiz',completed_at=excluded.completed_at;end if;
 return jsonb_build_object('correct',correct,'explanation',case when correct then lesson->>'explanation' else 'Review the lesson and try another answer.' end);
end;$$;
create or replace function public.answer_tutor_course_lesson(_id text,_lesson text,_answer integer,_version integer) returns jsonb language sql security invoker set search_path='' as $$select private.answer_tutor_course_lesson(_id,_lesson,_answer,_version);$$;

revoke all on function public.my_tutor_resource_library_before_delivery(),private.guard_mandatory_library_training(),private.answer_tutor_course_lesson(text,text,integer,integer),public.answer_tutor_course_lesson(text,text,integer,integer),private.library_asset_allowed(text,boolean),private.library_asset_metadata(text),
 private.my_tutor_resource_library(),private.read_tutor_library_item(text,integer),private.read_tutor_library_asset(text,uuid,boolean),private.admin_prepare_library_asset(text,text,text,integer),private.admin_finish_library_asset(uuid,boolean),
 public.my_tutor_resource_library(),public.read_tutor_library_item(text,integer),public.read_tutor_library_asset(text,uuid,boolean),public.admin_prepare_library_asset(text,text,text,integer),public.admin_finish_library_asset(uuid,boolean) from public,anon,authenticated,service_role;
grant execute on function private.answer_tutor_course_lesson(text,text,integer,integer),public.answer_tutor_course_lesson(text,text,integer,integer),private.library_asset_allowed(text,boolean),private.my_tutor_resource_library(),private.read_tutor_library_item(text,integer),private.read_tutor_library_asset(text,uuid,boolean),private.admin_prepare_library_asset(text,text,text,integer),private.admin_finish_library_asset(uuid,boolean),
 public.my_tutor_resource_library(),public.read_tutor_library_item(text,integer),public.read_tutor_library_asset(text,uuid,boolean),public.admin_prepare_library_asset(text,text,text,integer),public.admin_finish_library_asset(uuid,boolean) to authenticated;
notify pgrst,'reload schema';
