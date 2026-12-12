-- JOH-32: staff review queues, bounded history and atomic, fresh-review renewals.
alter table private.featured_selections add column renewed_from uuid references private.featured_selections(id);
create index featured_renewal_origin on private.featured_selections(renewed_from);

create function private.admin_featured_queue(_state text default 'nominated',_query text default '',_page integer default 1) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
 if not private.is_platform_admin() then raise exception 'Administrator MFA required.' using errcode='42501';end if;
 if _state is null or _state not in('all','nominated','active','expiring','expired','suspended','revoked','declined','unselected') or _query is null or length(_query)>120 or _page is null or _page not between 1 and 10000 then raise exception 'Choose a valid review queue, search and page.' using errcode='22023';end if;
 with candidates as materialized (
  select t.user_id as "tutorId",t.public_name as name,p.email,t.city,s.id as "selectionId",s.state,s.reason,s.starts_at as "startsAt",s.ends_at as "endsAt",s.version,s.created_at as "nominatedAt",
   case when s.state='active' and s.ends_at>statement_timestamp() then private.featured_eligibility(t.user_id) else '{}'::jsonb end as eligibility
  from public.tutor_profiles t join public.profiles p on p.id=t.user_id
  left join lateral(select * from private.featured_selections f where f.tutor_id=t.user_id order by f.created_at desc,f.id desc limit 1)s on true
  where t.demo_dataset is null and p.demo_dataset is null and p.role='tutor' and (_query='' or strpos(lower(concat_ws(' ',t.public_name,p.email,t.city)),lower(btrim(_query)))>0)
 ), classified as materialized (
  select c.*,case when state is null then 'unselected' when state='active' and "endsAt"<=statement_timestamp() then 'expired'
   when state='active' and not ((eligibility->'checks')-'availability' @> '{"approval":true,"identity":true,"profile":true,"training":true,"safeguarding":true}') then 'suspended'
   when state='active' and "endsAt"<=statement_timestamp()+interval '7 days' then 'expiring' else state end as "effectiveState",
   coalesce(state='active' and "endsAt">statement_timestamp() and (eligibility->>'eligible')::boolean,false) as "publicVisible"
  from candidates c
 ), selected as materialized (
  select * from classified where _state='all' or "effectiveState"=_state
 ), page_rows as (
  select * from selected order by case when "effectiveState"='nominated' then 0 when "effectiveState"='expiring' then 1 else 2 end,"endsAt" nulls last,"nominatedAt" nulls first,"tutorId" limit 20 offset (_page-1)*20
 )
 select jsonb_build_object('serverTime',statement_timestamp(),'state',_state,'query',btrim(_query),'page',_page,'pageSize',20,'total',(select count(*) from selected),
 'counts',coalesce((select jsonb_object_agg(status,total) from(select "effectiveState" status,count(*) total from classified group by "effectiveState") counts),'{}'::jsonb),
 'items',coalesce((select jsonb_agg(to_jsonb(r)-'eligibility' order by case when "effectiveState"='nominated' then 0 when "effectiveState"='expiring' then 1 else 2 end,"endsAt" nulls last,"nominatedAt" nulls first,"tutorId") from page_rows r),'[]'::jsonb)) into result;
 return result;
end;$$;

create function private.admin_featured_review(_tutor uuid,_before bigint default null) returns jsonb
language plpgsql stable security definer set search_path='' as $$
declare result jsonb;history jsonb;next_cursor text;actors jsonb;
begin
 if not private.is_platform_admin() then raise exception 'Administrator MFA required.' using errcode='42501';end if;
 if _before is not null and _before<1 then raise exception 'Choose a valid history cursor.' using errcode='22023';end if;
 result:=private.admin_featured_selection(_tutor,'read');
 with entries as materialized(select h.* from private.featured_history h join private.featured_selections s on s.id=h.selection_id where s.tutor_id=_tutor and (_before is null or h.id<_before) order by h.id desc limit 31),
 page_rows as(select * from entries order by id desc limit 30)
 select coalesce((select jsonb_agg(to_jsonb(h)||jsonb_build_object('id',h.id::text) order by id desc) from page_rows h),'[]'),case when (select count(*) from entries)>30 then (select min(id)::text from page_rows) else null end into history,next_cursor;
 select coalesce(jsonb_object_agg(p.id::text,concat_ws(' ',p.first_name,p.last_name)),'{}') into actors from public.profiles p where p.id in(
  select (h->>'actor_id')::uuid from jsonb_array_elements(history) h where h->>'actor_id' is not null
  union select (s->>'reviewer_id')::uuid from jsonb_array_elements(result->'selections') s where s->>'reviewer_id' is not null
  union select (s->>'nominated_by')::uuid from jsonb_array_elements(result->'selections') s);
 return result||jsonb_build_object('history',history,'nextHistoryCursor',next_cursor,'actors',actors,'serverTime',statement_timestamp(),
 'publicVisible',private.featured_active(_tutor),'tutor',(select jsonb_build_object('user_id',t.user_id,'public_name',t.public_name,'email',p.email,'bio',t.bio,'qualification',t.qualification,'city',t.city,'teaching_modes',t.teaching_modes,'online_hourly_rate',t.online_hourly_rate,'in_person_hourly_rate',t.in_person_hourly_rate,'curriculum_codes',p.curriculum_codes,'teaching_level_codes',p.teaching_level_codes,
 'subjects',coalesce((select jsonb_agg(s.name order by s.name) from public.tutor_subjects ts join public.subjects s on s.id=ts.subject_id where ts.tutor_id=_tutor),'[]')) from public.tutor_profiles t join public.profiles p on p.id=t.user_id where t.user_id=_tutor));
end;$$;
create function private.admin_featured_decision(_tutor uuid,_action text,_data jsonb default '{}',_selection uuid default null,_version integer default null) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if not private.is_platform_admin() then raise exception 'Administrator MFA required.' using errcode='42501';end if;
 if _action='renew' then return private.admin_renew_featured_selection(_tutor,_selection,_version,_data);end if;
 perform private.admin_featured_selection(_tutor,_action,_data,_selection,_version);
 return private.admin_featured_review(_tutor);
end;$$;

create function private.admin_renew_featured_selection(_tutor uuid,_selection uuid,_version integer,_data jsonb) returns jsonb
language plpgsql security definer set search_path='' as $$
declare previous private.featured_selections;fresh private.featured_selections;ignored jsonb;
begin
 if not private.is_platform_admin() then raise exception 'Administrator MFA required.' using errcode='42501';end if;
 perform pg_advisory_xact_lock(hashtextextended('featured:'||_tutor::text,0));
 select * into previous from private.featured_selections where id=_selection and tutor_id=_tutor for update;
 if not found then raise exception 'Selection not found.' using errcode='PT404';end if;
 if _version is distinct from previous.version then raise exception 'This selection changed. Reload before deciding.' using errcode='PT409';end if;
 if previous.starts_at is null or previous.state not in('active','expired','suspended','revoked') or exists(select 1 from private.featured_selections where tutor_id=_tutor and (created_at,id)>(previous.created_at,previous.id)) then raise exception 'Review the latest award before renewing.' using errcode='PT409';end if;
 -- All calls share this transaction: failed eligibility, conflicts or dates leave the previous award intact.
 if previous.state in('active','suspended') then ignored:=private.admin_featured_selection(_tutor,'revoke',jsonb_build_object('notes',_data->>'notes'),previous.id,previous.version);end if;
 ignored:=private.admin_featured_selection(_tutor,'nominate',jsonb_build_object('reason',_data->>'reason','notes',_data->>'notes'));
 select * into strict fresh from private.featured_selections where tutor_id=_tutor and state='nominated' for update;
 update private.featured_selections set renewed_from=previous.id,version=version+1,updated_at=clock_timestamp() where id=fresh.id returning * into fresh;
 ignored:=private.admin_featured_selection(_tutor,'approve',_data,fresh.id,fresh.version);
 return private.admin_featured_review(_tutor);
end;$$;
create function public.admin_featured_queue(_state text default 'nominated',_query text default '',_page integer default 1) returns jsonb language sql security invoker set search_path='' as $$select private.admin_featured_queue(_state,_query,_page);$$;
create function public.admin_featured_review(_tutor uuid,_before bigint default null) returns jsonb language sql security invoker set search_path='' as $$select private.admin_featured_review(_tutor,_before);$$;
create function public.admin_renew_featured_selection(_tutor uuid,_selection uuid,_version integer,_data jsonb) returns jsonb language sql security invoker set search_path='' as $$select private.admin_renew_featured_selection(_tutor,_selection,_version,_data);$$;
create function public.admin_featured_decision(_tutor uuid,_action text,_data jsonb default '{}',_selection uuid default null,_version integer default null) returns jsonb language sql security invoker set search_path='' as $$select private.admin_featured_decision(_tutor,_action,_data,_selection,_version);$$;
revoke all on function private.admin_featured_queue(text,text,integer),public.admin_featured_queue(text,text,integer),private.admin_featured_review(uuid,bigint),public.admin_featured_review(uuid,bigint),private.admin_renew_featured_selection(uuid,uuid,integer,jsonb),public.admin_renew_featured_selection(uuid,uuid,integer,jsonb) from public,anon,authenticated,service_role;
grant execute on function private.admin_featured_queue(text,text,integer),public.admin_featured_queue(text,text,integer),private.admin_featured_review(uuid,bigint),public.admin_featured_review(uuid,bigint),private.admin_renew_featured_selection(uuid,uuid,integer,jsonb),public.admin_renew_featured_selection(uuid,uuid,integer,jsonb) to authenticated;
revoke all on function private.admin_featured_decision(uuid,text,jsonb,uuid,integer),public.admin_featured_decision(uuid,text,jsonb,uuid,integer) from public,anon,authenticated,service_role;
grant execute on function private.admin_featured_decision(uuid,text,jsonb,uuid,integer),public.admin_featured_decision(uuid,text,jsonb,uuid,integer) to authenticated;
notify pgrst,'reload schema';
