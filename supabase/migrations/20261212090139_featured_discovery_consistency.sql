-- JOH-34. Publish an allowlisted explanation, never the editorial record itself.
create function private.public_featured_selection(_tutor uuid) returns jsonb
language sql stable security definer set search_path='' as $$
 select jsonb_build_object('reason',s.reason,'reviewedAt',s.starts_at,'startsAt',s.starts_at,'endsAt',s.ends_at)
 from private.featured_selections s
 where s.tutor_id=_tutor and s.state='active' and s.starts_at<=statement_timestamp()
 and s.ends_at>statement_timestamp() and private.featured_active(_tutor)
 order by s.starts_at desc,s.id limit 1;
$$;
revoke all on function private.public_featured_selection(uuid) from public,anon,authenticated,service_role;
grant execute on function private.public_featured_selection(uuid) to anon,authenticated;

-- Keep every existing column, RLS boundary, price, identity check and subject rule.
do $$declare definition text;
begin
 select pg_get_viewdef('public.tutor_directory'::regclass,true) into definition;
 execute 'create or replace view public.tutor_directory with(security_invoker=true,security_barrier=true) as select directory.*,private.public_featured_selection(directory.id) as featured_selection,statement_timestamp() as discovery_checked_at,statement_timestamp()+interval ''30 seconds'' as discovery_valid_until from ('||rtrim(definition,'; '||chr(10))||') directory';
end;$$;

-- A public invalidation channel contains only identities already published and
-- their current public state. Never subscribe browsers to bookings or private tables.
create table public.tutor_discovery_revisions (
 tutor_id uuid primary key references public.profiles(id) on delete cascade,
 revision bigint not null default 1,
 is_featured boolean not null,
 is_published boolean not null,
 updated_at timestamptz not null default clock_timestamp()
);
alter table public.tutor_discovery_revisions enable row level security;
revoke all on public.tutor_discovery_revisions from public,anon,authenticated,service_role;
grant select on public.tutor_discovery_revisions to anon,authenticated;
create policy "Public discovery revisions only" on public.tutor_discovery_revisions for select to anon,authenticated using(true);

create function private.touch_tutor_discovery(_tutor uuid,_force boolean default false) returns void
language plpgsql security definer set search_path='' as $$
declare published boolean;featured boolean;
begin
 if _tutor is null then return;end if;
 select coalesce(t.is_approved and t.is_accepting_students and t.demo_dataset is null and private.tutor_identity_is_clear(t.user_id),false)
 into published from public.tutor_profiles t where t.user_id=_tutor;
 published:=coalesce(published,false);
 -- Do not reveal an unpublished applicant or a learner through a revision row.
 if not published and not exists(select 1 from public.tutor_discovery_revisions where tutor_id=_tutor) then return;end if;
 featured:=published and private.featured_active(_tutor);
 insert into public.tutor_discovery_revisions(tutor_id,is_featured,is_published) values(_tutor,featured,published)
 on conflict(tutor_id) do update set revision=public.tutor_discovery_revisions.revision+1,
 is_featured=excluded.is_featured,is_published=excluded.is_published,updated_at=clock_timestamp()
 where _force or public.tutor_discovery_revisions.is_featured is distinct from excluded.is_featured
 or public.tutor_discovery_revisions.is_published is distinct from excluded.is_published;
end;$$;

create function private.discovery_tutor_changed() returns trigger language plpgsql security definer set search_path='' as $$
declare previous uuid;current_id uuid;
begin
 if tg_op<>'INSERT' then previous:=(to_jsonb(old)->>tg_argv[0])::uuid;end if;
 if tg_op<>'DELETE' then current_id:=(to_jsonb(new)->>tg_argv[0])::uuid;end if;
 perform private.touch_tutor_discovery(coalesce(current_id,previous),tg_argv[1]='public');
 if previous is distinct from current_id and previous is not null and current_id is not null then perform private.touch_tutor_discovery(previous,true);end if;
 return null;
end;$$;
create trigger discovery_profile after insert or update or delete on public.tutor_profiles for each row execute function private.discovery_tutor_changed('user_id','public');
create trigger discovery_identity after update of role,is_verified,profile_setup_pending,identity_correction_required,curriculum_codes,teaching_level_codes on public.profiles for each row execute function private.discovery_tutor_changed('id','public');
create trigger discovery_subjects after insert or update or delete on public.tutor_subjects for each row execute function private.discovery_tutor_changed('tutor_id','public');
create trigger discovery_selection after insert or update or delete on private.featured_selections for each row execute function private.discovery_tutor_changed('tutor_id','eligibility');
create trigger discovery_safety after insert or update or delete on private.featured_safety_restrictions for each row execute function private.discovery_tutor_changed('tutor_id','eligibility');
create trigger discovery_training after insert or update or delete on private.tutor_course_progress for each row execute function private.discovery_tutor_changed('owner','eligibility');
create trigger discovery_weekly_hours after insert or update or delete on public.tutor_booking_hours for each row execute function private.discovery_tutor_changed('tutor_id','public');
create trigger discovery_day_hours after insert or update or delete on private.booking_day_overrides for each row execute function private.discovery_tutor_changed('owner','public');
-- Booking events only emit a signal if a public Featured status actually changes.
create trigger discovery_booking after insert or update or delete on public.bookings for each row execute function private.discovery_tutor_changed('tutor_id','eligibility');

create function private.discovery_content_changed() returns trigger language plpgsql security definer set search_path='' as $$
declare tutor uuid;
begin
 if tg_table_name='subjects' then
  for tutor in select distinct ts.tutor_id from public.tutor_subjects ts where ts.subject_id=coalesce(new.id,old.id) order by ts.tutor_id loop
   perform private.touch_tutor_discovery(tutor,true);
  end loop;
 else
  for tutor in select distinct s.tutor_id from private.featured_selections s where s.state='active' order by s.tutor_id loop
   perform private.touch_tutor_discovery(tutor);
  end loop;
 end if;
 return null;
end;$$;
create trigger discovery_subject_catalogue after update of is_active,name,aliases on public.subjects for each row execute function private.discovery_content_changed();
create trigger discovery_required_course after update of content_version,status,minimum_tier,mandatory_free,audience or delete on private.tutor_library_items for each row execute function private.discovery_content_changed();

insert into public.tutor_discovery_revisions(tutor_id,is_featured,is_published)
select d.id,d.is_featured,true from public.tutor_directory d;
revoke all on function private.touch_tutor_discovery(uuid,boolean),private.discovery_tutor_changed(),private.discovery_content_changed() from public,anon,authenticated,service_role;
do $$begin
 if exists(select 1 from pg_publication where pubname='supabase_realtime') then alter publication supabase_realtime add table public.tutor_discovery_revisions;end if;
end;$$;
notify pgrst,'reload schema';
