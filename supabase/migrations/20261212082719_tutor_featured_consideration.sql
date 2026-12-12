-- JOH-33. Tutor requests are free and never grant editorial status themselves.
create table private.featured_consideration_requests(
 id uuid primary key,owner uuid not null references public.profiles(id),selection_id uuid not null unique references private.featured_selections(id),
 motivation text not null check(length(btrim(motivation)) between 20 and 2000),
 suggested_reason text not null check(suggested_reason in('subject_demonstration','curriculum_support','local_availability','underserved_support')),
 reconsideration_of uuid references private.featured_selections(id),version integer not null default 1,
 created_at timestamptz not null default clock_timestamp(),updated_at timestamptz not null default clock_timestamp()
);
create index featured_requests_owner on private.featured_consideration_requests(owner,created_at desc,id);
create index featured_requests_reconsideration on private.featured_consideration_requests(reconsideration_of);
alter table private.featured_consideration_requests enable row level security;
revoke all on private.featured_consideration_requests from public,anon,authenticated,service_role;
alter table private.featured_selections add column tutor_feedback_code text check(tutor_feedback_code in('selected','profile_evidence','training_updates','availability','selection_capacity','eligibility_review','contact_support','period_ended'));

create function private.featured_feedback_default() returns trigger language plpgsql set search_path='' as $$
begin
 if tg_op='INSERT' or new.state is distinct from old.state then
  new.tutor_feedback_code:=case new.state when 'active' then 'selected' when 'expired' then 'period_ended' when 'suspended' then 'eligibility_review' when 'revoked' then 'contact_support' when 'declined' then 'selection_capacity' else null end;
 end if;return new;
end;$$;
create trigger featured_feedback_default before insert or update of state on private.featured_selections for each row execute function private.featured_feedback_default();

create function private.featured_tutor_account() returns uuid language plpgsql stable security definer set search_path='' as $$
declare actor uuid:=private.billing_account();
begin
 if not exists(select 1 from public.profiles p join public.tutor_profiles t on t.user_id=p.id where p.id=actor and p.role='tutor') then raise exception 'Use your own tutor account.' using errcode='42501';end if;
 return actor;
end;$$;
create function private.my_featured_status() returns jsonb language plpgsql stable security definer set search_path='' as $$
declare actor uuid:=private.featured_tutor_account();ready jsonb:=private.featured_eligibility(actor);s private.featured_selections;r private.featured_consideration_requests;
 decision record;cooldown timestamptz;pending boolean;active boolean;
begin
 select * into s from private.featured_selections where tutor_id=actor order by created_at desc,id desc limit 1;
 select * into r from private.featured_consideration_requests where owner=actor order by created_at desc,id desc limit 1;
 select h.action,h.created_at,h.snapshot->>'reason' reason,h.snapshot->>'tutor_feedback_code' feedback_code,h.snapshot->>'ends_at' ends_at,h.selection_id
  into decision from private.featured_history h join private.featured_selections f on f.id=h.selection_id
  where f.tutor_id=actor and h.actor_id is not null and h.actor_id<>actor and h.action in('active','declined','suspended','revoked') order by h.created_at desc,h.id desc limit 1;
 cooldown:=decision.created_at+interval '720 hours';pending:=coalesce(s.state='nominated',false);
 active:=coalesce(s.state='active' and s.ends_at>statement_timestamp(),false);
 return jsonb_build_object('ownerId',actor,'serverTime',statement_timestamp(),'eligibility',ready,
 'training',(select jsonb_agg(jsonb_build_object('id',required.id,'title',coalesce(i.title,required.id),'version',coalesce(i.content_version,0),'complete',coalesce(i.kind='course' and i.status='published' and i.audience='tutors' and i.minimum_tier='free' and i.mandatory_free and jsonb_array_length(i.lessons)>0 and not exists(select 1 from jsonb_array_elements(i.lessons) l where not exists(select 1 from private.tutor_course_progress p where p.owner=actor and p.item_id=i.id and p.content_version=i.content_version and p.lesson_id=l->>'id' and p.source='quiz')),false))) from(values('platform-practice'),('goal-setting-lab'),('safeguarding-practice')) required(id) left join private.tutor_library_items i on i.id=required.id),
 'selection',case when s.id is null then null else jsonb_build_object('state',case when s.state='active' and s.ends_at<=statement_timestamp() then 'expired' else s.state end,'reason',s.reason,'startsAt',s.starts_at,'endsAt',s.ends_at,'feedbackCode',s.tutor_feedback_code,'visible',private.featured_active(actor)) end,
 'latestDecision',case when decision.selection_id is null then null else jsonb_build_object('state',decision.action,'reason',decision.reason,'feedbackCode',decision.feedback_code,'decidedAt',decision.created_at,'endsAt',decision.ends_at) end,
 'request',case when r.id is null then null else jsonb_build_object('id',r.id,'version',r.version,'motivation',r.motivation,'reason',r.suggested_reason,'pending',exists(select 1 from private.featured_selections where id=r.selection_id and state='nominated'),'reconsideration',r.reconsideration_of is not null,'submittedAt',r.created_at,'updatedAt',r.updated_at) end,
 'pendingReview',pending,'activeTerm',active,'cooldownEndsAt',cooldown,
 'canSubmit',(ready->>'eligible')::boolean and not active and not pending and (cooldown is null or cooldown<=statement_timestamp()),
 'canAttach',(ready->>'eligible')::boolean and pending and not exists(select 1 from private.featured_consideration_requests where selection_id=s.id) and (cooldown is null or cooldown<=statement_timestamp()),
 'canEdit',coalesce(exists(select 1 from private.featured_selections where id=r.selection_id and state='nominated'),false),
 'reconsideration',coalesce(s.state in('declined','suspended','revoked'),false));
end;$$;
create function private.save_my_featured_request(_request uuid,_version integer,_data jsonb) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.featured_tutor_account();existing private.featured_consideration_requests;selection private.featured_selections;status jsonb;previous_id uuid;
begin
 perform private.assert_platform_available();
 if _request is null or jsonb_typeof(_data) is distinct from 'object' or _data-array['motivation','reason']<>'{}' or jsonb_typeof(_data->'motivation') is distinct from 'string' or length(btrim(_data->>'motivation')) not between 20 and 2000 or _data->>'reason' is null or _data->>'reason' not in('subject_demonstration','curriculum_support','local_availability','underserved_support') or (_version is not null and _version<1) then raise exception 'Choose a selection focus and explain your request in 20–2000 characters.' using errcode='22023';end if;
 perform pg_advisory_xact_lock(hashtextextended('featured:'||actor::text,0));
 select * into existing from private.featured_consideration_requests where id=_request for update;
 if existing.id is not null then
  if existing.owner<>actor then raise exception 'Request unavailable.' using errcode='42501';end if;
  -- Exact retries return the saved result, including a decision that happened after a lost response.
  if existing.motivation=btrim(_data->>'motivation') and existing.suggested_reason=_data->>'reason' then return private.my_featured_status();end if;
  if _version is distinct from existing.version then raise exception 'This request changed. Reload it before saving.' using errcode='PT409';end if;
  if not exists(select 1 from private.featured_selections where id=existing.selection_id and state='nominated') then raise exception 'This request has already been reviewed. Reload the outcome.' using errcode='PT409';end if;
  update private.featured_consideration_requests set motivation=btrim(_data->>'motivation'),suggested_reason=_data->>'reason',version=version+1,updated_at=clock_timestamp() where id=existing.id;
  update private.featured_selections set version=version+1,updated_at=clock_timestamp(),evidence=evidence||jsonb_build_object('requestId',existing.id,'requestVersion',existing.version+1,'requestMotivation',btrim(_data->>'motivation'),'suggestedReason',_data->>'reason') where id=existing.selection_id and state='nominated';
  return private.my_featured_status();
 end if;
 if _version is not null then raise exception 'Request unavailable. Reload before editing.' using errcode='PT409';end if;
 status:=private.my_featured_status();
 if not(status#>>'{eligibility,eligible}')::boolean then raise exception 'Complete the readiness checks before requesting consideration.' using errcode='22023';end if;
 if status->>'activeTerm'='true' then raise exception 'Your selection is still within its current term.' using errcode='PT409';end if;
 if (status->>'cooldownEndsAt')::timestamptz>statement_timestamp() then raise exception 'A new request is available 30 days after the latest review decision.' using errcode='PT409';end if;
 if exists(select 1 from private.featured_consideration_requests r join private.featured_selections s on s.id=r.selection_id where r.owner=actor and s.state='nominated') then raise exception 'You already have an open request. Edit that request instead.' using errcode='PT409';end if;
 select * into selection from private.featured_selections where tutor_id=actor order by created_at desc,id desc limit 1 for update;
 if selection.state in('declined','suspended','revoked') then previous_id:=selection.id;end if;
 update private.featured_selections set state='expired',notes='Selection reached its effective end; a fresh review is required.',version=version+1,updated_at=clock_timestamp() where tutor_id=actor and state='active' and ends_at<=statement_timestamp();
 if selection.state is distinct from 'nominated' then
  insert into private.featured_selections(tutor_id,reason,nominated_by,notes) values(actor,_data->>'reason',actor,'Tutor request awaiting independent editorial review.') returning * into selection;
 end if;
 insert into private.featured_consideration_requests(id,owner,selection_id,motivation,suggested_reason,reconsideration_of) values(_request,actor,selection.id,btrim(_data->>'motivation'),_data->>'reason',previous_id);
 update private.featured_selections set version=version+1,updated_at=clock_timestamp(),evidence=evidence||jsonb_build_object('requestId',_request,'requestVersion',1,'requestMotivation',btrim(_data->>'motivation'),'suggestedReason',_data->>'reason') where id=selection.id and state='nominated';
 return private.my_featured_status();
end;$$;

-- Reconsideration cannot be decided by the author of the preceding decision, including through the older staff RPC.
create function private.guard_featured_reconsideration() returns trigger language plpgsql security definer set search_path='' as $$
declare prior uuid;reviewer uuid;
begin
 if new.state in('active','declined') and new.state is distinct from old.state then
  select reconsideration_of into prior from private.featured_consideration_requests where selection_id=new.id;
  if prior is not null then
   select actor_id into reviewer from private.featured_history where selection_id=prior and actor_id is not null and actor_id<>new.tutor_id and action in('active','declined','suspended','revoked') order by created_at desc,id desc limit 1;
   if reviewer=(select auth.uid()) then raise exception 'An independent reviewer must decide this reconsideration.' using errcode='42501';end if;
  end if;
 end if;return new;
end;$$;
create trigger guard_featured_reconsideration before update of state on private.featured_selections for each row execute function private.guard_featured_reconsideration();

alter function private.admin_featured_review(uuid,bigint) rename to admin_featured_review_before_requests;
create function private.admin_featured_review(_tutor uuid,_before bigint default null) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
 result:=private.admin_featured_review_before_requests(_tutor,_before);
 return result||jsonb_build_object('considerationRequest',(select jsonb_build_object('id',r.id,'motivation',r.motivation,'suggestedReason',r.suggested_reason,'reconsideration',r.reconsideration_of is not null,'requiresDifferentReviewer',coalesce(r.selection_id=(result#>>'{selections,0,id}')::uuid and r.reconsideration_of is not null and (select actor_id from private.featured_history where selection_id=r.reconsideration_of and actor_id is not null and actor_id<>_tutor and action in('active','declined','suspended','revoked') order by created_at desc,id desc limit 1)=(select auth.uid()),false),'submittedAt',r.created_at,'updatedAt',r.updated_at) from private.featured_consideration_requests r where r.owner=_tutor order by r.created_at desc,r.id desc limit 1));
end;$$;
create or replace function private.admin_featured_decision(_tutor uuid,_action text,_data jsonb default '{}',_selection uuid default null,_version integer default null) returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb;target uuid;feedback text:=_data->>'feedbackCode';
begin
 if not private.is_platform_admin() then raise exception 'Administrator MFA required.' using errcode='42501';end if;
 if feedback is not null and feedback not in('selected','profile_evidence','training_updates','availability','selection_capacity','eligibility_review','contact_support','period_ended') then raise exception 'Choose a safe tutor feedback option.' using errcode='22023';end if;
 if _action in('approve','renew') and feedback is not null and feedback<>'selected' then raise exception 'Approval feedback must reflect a selected award.' using errcode='22023';end if;
 if _action not in('approve','renew') and feedback='selected' then raise exception 'Only an approved award can use selected feedback.' using errcode='22023';end if;
 if feedback='period_ended' then raise exception 'Term expiry is determined by the server, not an editorial feedback option.' using errcode='22023';end if;
 if _action='renew' then result:=private.admin_renew_featured_selection(_tutor,_selection,_version,_data-'feedbackCode');target:=(result#>>'{selections,0,id}')::uuid;
 else perform private.admin_featured_selection(_tutor,_action,_data-'feedbackCode',_selection,_version);target:=_selection;end if;
 if feedback is not null and target is not null then update private.featured_selections set tutor_feedback_code=feedback,version=version+1,updated_at=clock_timestamp() where id=target and tutor_id=_tutor and tutor_feedback_code is distinct from feedback;end if;
 return private.admin_featured_review(_tutor);
end;$$;
create function public.my_featured_status() returns jsonb language sql security invoker set search_path='' as $$select private.my_featured_status();$$;
create function public.save_my_featured_request(_request uuid,_version integer,_data jsonb) returns jsonb language sql security invoker set search_path='' as $$select private.save_my_featured_request(_request,_version,_data);$$;
-- Notify only final third-party/system outcomes. Internal renewal revocation is not a separate user event.
create function private.featured_outcome_notification() returns trigger language plpgsql security definer set search_path='' as $$
declare current_award private.featured_selections;event_key text;
begin
 if tg_op='INSERT' or new.state=old.state or new.state='nominated' or (select auth.uid())=new.tutor_id then return null;end if;
 select * into current_award from private.featured_selections where id=new.id;
 if current_award.state<>new.state or (new.state='revoked' and exists(select 1 from private.featured_selections where renewed_from=new.id and state='active')) then return null;end if;
 event_key:=new.id::text||':'||current_award.version::text||':'||new.state;
 insert into public.notifications(user_id,kind,title,body,data)
 select new.tutor_id,'account','Featured review update',case new.state when 'active' then 'Your Featured selection was approved. View the reason and expiry in profile settings.' when 'declined' then 'Your Featured consideration has an outcome. View the feedback and next review date in profile settings.' when 'expired' then 'Your Featured selection has ended. You can check readiness for another review in profile settings.' else 'Your Featured eligibility or selection has changed. View the current outcome in profile settings.' end,
 jsonb_build_object('path','/tutor/dashboard?tab=settings&section=profile&focus=featured','featuredEvent',event_key)
 where not exists(select 1 from public.notifications n where n.user_id=new.tutor_id and n.data->>'featuredEvent'=event_key);
 return null;
end;$$;
create constraint trigger featured_outcome_notification after insert or update on private.featured_selections deferrable initially deferred for each row execute function private.featured_outcome_notification();
revoke all on function private.featured_outcome_notification() from public,anon,authenticated,service_role;
revoke all on function private.featured_feedback_default(),private.featured_tutor_account(),private.my_featured_status(),private.save_my_featured_request(uuid,integer,jsonb),public.my_featured_status(),public.save_my_featured_request(uuid,integer,jsonb),private.guard_featured_reconsideration(),private.admin_featured_review_before_requests(uuid,bigint),private.admin_featured_review(uuid,bigint) from public,anon,authenticated,service_role;
grant execute on function private.my_featured_status(),private.save_my_featured_request(uuid,integer,jsonb),public.my_featured_status(),public.save_my_featured_request(uuid,integer,jsonb),private.admin_featured_review(uuid,bigint) to authenticated;
notify pgrst,'reload schema';
