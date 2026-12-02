-- JOH-9. Read-only feature decisions; never renew, charge or award tuition here.
-- JOH-11 owns activation. No client or admin activation RPC is added by this migration.
create table private.membership_feature_trials (
 owner uuid primary key references public.profiles(id) on delete cascade,
 plan_id text not null references private.billing_plans(id),
 starts_at timestamptz not null,
 expires_at timestamptz not null,
 revoked_at timestamptz,
 created_at timestamptz not null default now(),
 constraint feature_trial_exact_duration check (isfinite(starts_at) and isfinite(expires_at) and expires_at=starts_at+interval '720 hours')
);
alter table private.membership_feature_trials enable row level security;
revoke all on private.membership_feature_trials from public,anon,authenticated,service_role;

create function private.feature_rank(_tier text) returns integer language sql immutable set search_path='' as $$
 select case _tier when 'premium' then 2 when 'pro' then 1 when 'free' then 0 else -1 end;
$$;

-- Stable machine keys, not editable marketing text. Planned tools fail closed.
create function private.feature_policy(_feature text) returns jsonb language sql immutable set search_path='' as $$
 select jsonb_build_object('key',key,'minimumTier',tier,'scope',scope,'learning',learning,'ready',ready)
 from (values
  ('booking.single','free','account',false,true),
  ('booking.recurring.weekly','pro','account',false,true),
  ('booking.recurring.daily','premium','account',false,true),
  ('booking.recurring.monthly','premium','account',false,true),
  ('learning.core','free','learner',true,true),
  ('learning.analysis.subject','pro','learner',true,false),
  ('learning.analysis.comparison','premium','learner',true,false),
  ('learning.checklist','pro','learner',true,false),
  ('learning.examPlanner','premium','learner',true,false),
  ('learning.report.monthly','pro','learner',true,false),
  ('learning.report.flexible','premium','learner',true,false),
  ('learning.report.scheduled','premium','learner',true,false),
  ('tutor.resources.free','free','tutor',false,true),
  ('tutor.resources.pro','pro','tutor',false,true),
  ('tutor.resources.premium','premium','tutor',false,true),
  ('tutor.templates','pro','tutor',false,false),
  ('tutor.templates.bulk','premium','tutor',false,false),
  ('tutor.analytics.monthly','pro','tutor',false,false),
  ('tutor.analytics.comparison','premium','tutor',false,false),
  ('tutor.report.individual','pro','tutor',false,false),
  ('tutor.report.scheduled','premium','tutor',false,false),
  ('tutor.incomeStatement','free','tutor',false,true),
  ('account.support','free','account',false,true),
  ('account.receipts','free','account',false,true)
 ) policy(key,tier,scope,learning,ready) where key=_feature;
$$;

create function private.feature_snapshot(_owner uuid) returns jsonb language plpgsql set search_path='' as $$
declare
 account public.profiles%rowtype; member private.memberships%rowtype;
 contract private.billing_plans%rowtype; financial private.billing_plans%rowtype; effective private.billing_plans%rowtype;
 trial private.membership_feature_trials%rowtype; trial_plan private.billing_plans%rowtype;
 checked timestamptz:=clock_timestamp(); boundary timestamptz; feature_end timestamptz;
 age_state text; approved boolean:=false; source text:='free'; limits jsonb; usage jsonb;
 catalogue_version integer; financial_version integer; readiness jsonb; result jsonb;
begin
 select * into account from public.profiles where id=_owner;
 if not found then raise exception 'Account not found.' using errcode='42501'; end if;
 if account.role in ('student','tutor') then
  select * into financial from private.billing_plans where id=private.current_free_plan(account.role);
  select * into member from private.memberships where owner=_owner;
  select * into contract from private.billing_plans where id=member.plan_id and audience=account.role;
  if contract.price_cents>0 and member.period_start<=checked and member.period_end>checked then
   financial:=contract; source:='subscription'; boundary:=member.period_end;
  elsif contract.price_cents=0 then
   -- Free follows the currently approved catalogue; legacy paid contracts stay immutable.
   source:='free';
  end if;
 end if;
 approved:=account.role='tutor' and private.learning_tutor_approved(_owner) and not account.identity_correction_required;
 if account.role='student' then age_state:=private.learning_age_state(_owner); end if;
 readiness:=jsonb_build_object('verifiedEmail',account.is_verified,'profileComplete',not account.profile_setup_pending,
  'tutorApproved',approved,'learningState',age_state);
 effective:=financial; feature_end:=boundary;
 select * into trial from private.membership_feature_trials where owner=_owner;
 select * into trial_plan from private.billing_plans where id=trial.plan_id and audience=account.role and tier='premium';
 if financial.tier='free' and trial_plan.id is not null and trial.revoked_at is null
  and trial.starts_at<=checked and trial.expires_at>checked and account.is_verified and not account.profile_setup_pending
  and ((account.role='tutor' and approved) or (account.role='student' and age_state='enabled'))
  and not exists(select 1 from private.billing_events e where e.owner=_owner and e.kind in ('subscription','renewal')
    and e.status='succeeded' and e.amount_cents>0 and e.created_at>=trial.starts_at) then
  effective:=trial_plan; source:='trial'; feature_end:=trial.expires_at;
  boundary:=least(boundary,trial.expires_at);
 end if;
 if trial.revoked_at is null and trial.starts_at>checked then boundary:=least(boundary,trial.starts_at); end if;
 select version into catalogue_version from private.membership_catalogues where id=effective.catalogue_id;
 select version into financial_version from private.membership_catalogues where id=financial.catalogue_id;
 limits:=case when account.role='student' then jsonb_build_object(
  'activePlans',coalesce((effective.limits->>'activePlans')::integer,case effective.tier when 'premium' then 15 when 'pro' then 5 else 1 end),
  'activeGoals',coalesce((effective.limits->>'activeGoals')::integer,case effective.tier when 'premium' then 60 when 'pro' then 20 else 3 end))
  when account.role='tutor' then jsonb_build_object('templates',coalesce((effective.limits->>'templates')::integer,case effective.tier when 'premium' then 50 when 'pro' then 10 else 0 end)) else '{}'::jsonb end;
 -- Stored counts only. JOH-10 adds atomic active/paused/pending lifecycle and quotas.
 usage:=jsonb_build_object('storedPlans',(select count(*) from private.learning_plans where student_id=_owner),
  'storedGoals',(select count(*) from private.learning_goals g join private.learning_plans p on p.id=g.plan_id where p.student_id=_owner));
 result:=jsonb_build_object('ownerId',_owner,'audience',account.role,'policyVersion',1,'serverTime',checked,
  'nextChangeAt',boundary,'quotaEnforcementReady',false,'limits',limits,'usage',usage,'readiness',readiness,
  'financial',jsonb_build_object('tier',coalesce(financial.tier,'none'),'contractTier',contract.tier,
    'planId',financial.id,'contractPlanId',contract.id,'catalogueVersion',financial_version,
    'paidThrough',member.period_end,'commissionBps',coalesce(financial.fee_bps,0)),
  'features',jsonb_build_object('tier',coalesce(effective.tier,'free'),'source',source,'planId',effective.id,
    'catalogueVersion',catalogue_version,'validUntil',feature_end));
 return result || jsonb_build_object('version','1:'||md5((result-'serverTime')::text));
end;
$$;

create function private.feature_decision(_owner uuid,_feature text,_snapshot jsonb default null) returns jsonb language plpgsql set search_path='' as $$
declare snapshot jsonb:=coalesce(_snapshot,private.feature_snapshot(_owner)); policy jsonb:=private.feature_policy(_feature);
 reason text; tier text:=snapshot#>>'{features,tier}';
begin
 if policy is null then raise exception 'Unknown feature.' using errcode='22023'; end if;
 if (snapshot->>'ownerId')::uuid is distinct from _owner then raise exception 'Wrong entitlement owner.' using errcode='42501'; end if;
 if _feature in ('account.support','account.receipts') then reason:=null;
 elsif snapshot->>'audience' not in ('student','tutor')
  or (policy->>'scope'='tutor' and snapshot->>'audience'<>'tutor')
  or (policy->>'scope'='learner' and snapshot->>'audience'<>'student') then reason:='FEATURE_ROLE_REQUIRED';
 elsif not (snapshot#>>'{readiness,verifiedEmail}')::boolean then reason:='EMAIL_VERIFICATION_REQUIRED';
 elsif (snapshot#>>'{readiness,profileComplete}')::boolean is not true then reason:='PROFILE_REQUIRED';
 elsif snapshot->>'audience'='tutor' and not (snapshot#>>'{readiness,tutorApproved}')::boolean then reason:='TUTOR_APPROVAL_REQUIRED';
 elsif (policy->>'learning')::boolean and snapshot#>>'{readiness,learningState}' is distinct from 'enabled' then reason:='LEARNING_READINESS_REQUIRED';
 elsif private.feature_rank(tier)<private.feature_rank(policy->>'minimumTier') then reason:='FEATURE_TIER_REQUIRED';
 elsif not (policy->>'ready')::boolean then reason:='FEATURE_NOT_READY'; end if;
 return jsonb_build_object('allowed',reason is null,'code',reason,'feature',_feature,'ownerId',_owner,
  'requiredTier',policy->>'minimumTier','currentTier',tier,'readiness',snapshot->'readiness',
  'version',snapshot->>'version','validUntil',snapshot->'nextChangeAt','serverTime',snapshot->'serverTime');
end;
$$;

create function private.assert_feature(_owner uuid,_feature text) returns void language plpgsql set search_path='' as $$
declare decision jsonb:=private.feature_decision(_owner,_feature); message text;
begin
 if (decision->>'allowed')::boolean then return; end if;
 message:=case decision->>'code'
  when 'FEATURE_TIER_REQUIRED' then initcap(decision->>'requiredTier')||' is required for this feature.'
  when 'FEATURE_NOT_READY' then 'This feature is not available yet.'
  when 'PROFILE_REQUIRED' then 'Complete your profile to use this feature.'
  when 'EMAIL_VERIFICATION_REQUIRED' then 'Verify your email to use this feature.'
  when 'TUTOR_APPROVAL_REQUIRED' then 'Tutor approval is required to use this feature.'
  when 'LEARNING_READINESS_REQUIRED' then 'Complete the learner profile and required authorisation first.'
  else 'This feature is not available for this account.' end;
 raise exception using errcode='42501',message=message,detail=(decision||jsonb_build_object('kind','entitlement'))::text;
end;
$$;

create function private.feature_owner(_actor uuid,_feature text,_plan uuid) returns uuid language plpgsql set search_path='' as $$
declare owner_id uuid; policy jsonb:=private.feature_policy(_feature);
begin
 if _actor is null then raise exception 'Sign in to continue.' using errcode='42501'; end if;
 if policy is null then raise exception 'Unknown feature.' using errcode='22023'; end if;
 if _plan is null then return _actor; end if;
 if policy->>'scope'<>'learner' then raise exception 'This feature uses your own package.' using errcode='22023'; end if;
 select student_id into owner_id from private.learning_plans where id=_plan;
 if owner_id is null or (_actor<>owner_id and not (private.learning_tutor_approved(_actor)
  and (private.feature_decision(_actor,'booking.single')->>'allowed')::boolean and exists(
  select 1 from private.learning_access where plan_id=_plan and tutor_id=_actor and status='active' and expires_at>clock_timestamp()))) then
  raise exception 'This learning plan is unavailable.' using errcode='42501';
 end if;
 return owner_id;
end;
$$;

-- A private guard for the atomic lifecycle writers in JOH-10. Clients cannot
-- supply their own usage to this helper or use it to reserve a slot.
create function private.assert_feature_capacity(_owner uuid,_limit text,_used integer,_adding integer) returns void
language plpgsql set search_path='' as $$
declare snapshot jsonb:=private.feature_snapshot(_owner); capacity integer;
begin
 if _limit is null or _limit not in ('activePlans','activeGoals','templates') or _used is null or _adding is null
  or _used not between 0 and 10000000 or _adding not between 0 and 10000 then
  raise exception 'Invalid capacity check.' using errcode='22023';
 end if;
 capacity:=(snapshot->'limits'->>_limit)::integer;
 if capacity is null then raise exception 'This capacity does not apply to this account.' using errcode='22023'; end if;
 if _used+_adding>capacity then
  raise exception using errcode='42501',message='This package does not have enough available capacity.',
   detail=jsonb_build_object('kind','entitlement','code','FEATURE_LIMIT_REACHED','limitKey',_limit,'limit',capacity,
    'used',_used,'requested',_adding,'currentTier',snapshot#>>'{features,tier}','ownerId',_owner)::text;
 end if;
end;
$$;
revoke all on function private.assert_feature_capacity(uuid,text,integer,integer) from public,anon,authenticated,service_role;

create function private.my_feature_entitlements() returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=(select auth.uid()); snapshot jsonb; features jsonb;
begin
 if actor is null then raise exception 'Sign in to continue.' using errcode='42501'; end if;
 perform private.assert_platform_available(); snapshot:=private.feature_snapshot(actor);
 select jsonb_object_agg(feature,private.feature_decision(actor,feature,snapshot)) into features from unnest(array[
  'booking.single','booking.recurring.weekly','booking.recurring.daily','booking.recurring.monthly','learning.core',
  'learning.analysis.subject','learning.analysis.comparison','learning.checklist','learning.examPlanner',
  'learning.report.monthly','learning.report.flexible','learning.report.scheduled','tutor.resources.free',
  'tutor.resources.pro','tutor.resources.premium','tutor.templates','tutor.templates.bulk','tutor.analytics.monthly',
  'tutor.analytics.comparison','tutor.report.individual','tutor.report.scheduled','tutor.incomeStatement','account.support','account.receipts']) feature;
 return snapshot||jsonb_build_object('capabilities',features);
end;
$$;
create function private.check_my_feature_access(_feature text,_plan uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=(select auth.uid()); owner_id uuid;
begin
 perform private.assert_platform_available(); owner_id:=private.feature_owner(actor,_feature,_plan);
 return private.feature_decision(owner_id,_feature);
end;
$$;
create function private.feature_access_for_job(_actor uuid,_feature text,_plan uuid) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if (select auth.jwt()->>'role') is distinct from 'service_role' then raise exception 'Worker access required.' using errcode='42501'; end if;
 perform private.assert_platform_available();
 return private.feature_decision(private.feature_owner(_actor,_feature,_plan),_feature);
end;
$$;

revoke all on function private.feature_rank(text),private.feature_policy(text),private.feature_snapshot(uuid),
 private.feature_decision(uuid,text,jsonb),private.assert_feature(uuid,text),private.feature_owner(uuid,text,uuid),
 private.my_feature_entitlements(),private.check_my_feature_access(text,uuid),private.feature_access_for_job(uuid,text,uuid) from public,anon,authenticated,service_role;
grant execute on function private.my_feature_entitlements(),private.check_my_feature_access(text,uuid) to authenticated;
grant execute on function private.feature_access_for_job(uuid,text,uuid) to service_role;
create function public.my_feature_entitlements() returns jsonb language sql security invoker set search_path='' as $$select private.my_feature_entitlements()$$;
create function public.check_my_feature_access(_feature text,_plan uuid default null) returns jsonb language sql security invoker set search_path='' as $$select private.check_my_feature_access(_feature,_plan)$$;
-- Workers have no USAGE on private in production. Keep a single, JWT-checked
-- service-only entry point instead of opening the private schema to workers.
create function public.feature_access_for_job(_actor uuid,_feature text,_plan uuid default null) returns jsonb language sql security definer set search_path='' as $$select private.feature_access_for_job(_actor,_feature,_plan)$$;
revoke all on function public.my_feature_entitlements(),public.check_my_feature_access(text,uuid),public.feature_access_for_job(uuid,text,uuid) from public,anon,authenticated,service_role;
grant execute on function public.my_feature_entitlements(),public.check_my_feature_access(text,uuid) to authenticated;
grant execute on function public.feature_access_for_job(uuid,text,uuid) to service_role;

-- All recurring writers, including direct RPC, hit this before creating a series.
-- Replaying an already-created series remains valid after a downgrade.
create function private.guard_recurring_feature() returns trigger language plpgsql security definer set search_path='' as $$
declare frequency text:=new.payload->>'frequency';
begin
 if new.owner is distinct from (select auth.uid()) then raise exception 'Use your own account for a lesson request.' using errcode='42501'; end if;
 if frequency is null or frequency not in ('daily','weekly','monthly') then raise exception 'Choose a valid repeat frequency.' using errcode='22023'; end if;
 perform private.assert_feature(new.owner,'booking.recurring.'||frequency);
 return new;
end;
$$;
revoke all on function private.guard_recurring_feature() from public,anon,authenticated,service_role;
create trigger recurring_request_feature before insert on private.recurring_booking_requests
 for each row execute function private.guard_recurring_feature();

-- Essential platform, safety and goal-setting material always remains Free.
alter table private.tutor_library_items add column minimum_tier text not null default 'free'
 check(minimum_tier in ('free','pro','premium'));
alter table private.tutor_library_items add constraint essential_training_is_free check (
 id not in ('lesson-planning','goal-design-guide','goal-setting-lab','session-agreement','platform-practice') or minimum_tier='free');
update private.tutor_library_items set minimum_tier='pro'
 where id in ('assessment-pack','review-template','engagement','effective-lessons','online-teaching');
update private.tutor_library_items set minimum_tier='premium' where id='marketing-kit';

create function private.assert_library_feature(_owner uuid,_id text) returns void language plpgsql set search_path='' as $$
declare tier text;
begin
 select minimum_tier into tier from private.tutor_library_items where id=_id and status='published';
 if tier is null then raise exception 'This library item is unavailable.' using errcode='PT404'; end if;
 perform private.assert_feature(_owner,'tutor.resources.'||tier);
end;
$$;
create function private.guard_library_feature() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.owner is distinct from (select auth.uid()) then raise exception 'Use your own resource account.' using errcode='42501'; end if;
 perform private.assert_library_feature(new.owner,new.item_id); return new;
end;
$$;
revoke all on function private.assert_library_feature(uuid,text),private.guard_library_feature() from public,anon,authenticated,service_role;
create trigger library_save_feature before insert or update on private.tutor_library_saves for each row execute function private.guard_library_feature();
create trigger course_progress_feature before insert or update on private.tutor_course_progress for each row execute function private.guard_library_feature();

create or replace function public.my_tutor_resource_library() returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.tutor_library_account(); snapshot jsonb; result jsonb;
begin
 perform private.assert_feature(actor,'tutor.resources.free'); snapshot:=private.feature_snapshot(actor);
 select jsonb_build_object(
  'entitlementVersion',snapshot->>'version','expiresAt',snapshot->'nextChangeAt','serverTime',snapshot->'serverTime',
  'resources',coalesce((select jsonb_agg(jsonb_build_object('id',i.id,'title',i.title,'description',i.description,
    'category',i.category,'type',i.format,'minutes',i.minutes,'minimumTier',i.minimum_tier,
    'locked',not (access->>'allowed')::boolean,'access',access,
    'sections',case when (access->>'allowed')::boolean then i.sections else '[]'::jsonb end,
    'sourceUrl',case when (access->>'allowed')::boolean then i.source_url else null end,
    'updatedAt',i.updated_at,'version',i.version) order by i.title)
   from private.tutor_library_items i cross join lateral (select private.feature_decision(actor,'tutor.resources.'||i.minimum_tier,snapshot) as access) permitted
   where i.kind='resource' and i.status='published'),'[]'::jsonb),
  'courses',coalesce((select jsonb_agg(jsonb_build_object('id',i.id,'title',i.title,'description',i.description,
    'minimumTier',i.minimum_tier,'locked',not (access->>'allowed')::boolean,'access',access,'contentVersion',i.content_version,
    'resourceId',case when (access->>'allowed')::boolean then (select r.id from private.tutor_library_items r
      where r.id=i.supporting_resource_id and r.status='published'
       and (private.feature_decision(actor,'tutor.resources.'||r.minimum_tier,snapshot)->>'allowed')::boolean) end,
    'lessons',case when (access->>'allowed')::boolean then (select coalesce(jsonb_agg(lesson-'answer'-'explanation' order by position),'[]'::jsonb)
      from jsonb_array_elements(i.lessons) with ordinality as items(lesson,position)) else '[]'::jsonb end) order by i.title)
   from private.tutor_library_items i cross join lateral (select private.feature_decision(actor,'tutor.resources.'||i.minimum_tier,snapshot) as access) permitted
   where i.kind='course' and i.status='published'),'[]'::jsonb),
  'saved',coalesce((select jsonb_agg(s.item_id) from private.tutor_library_saves s join private.tutor_library_items i on i.id=s.item_id
    where s.owner=actor and i.status='published'),'[]'::jsonb),
  'completedLessons',coalesce((select jsonb_agg(p.item_id||':'||p.content_version||':'||p.lesson_id)
    from private.tutor_course_progress p join private.tutor_library_items i on i.id=p.item_id and i.content_version=p.content_version
    where p.owner=actor and i.status='published'),'[]'::jsonb)
 ) into result; return result;
end;
$$;

create or replace function public.answer_tutor_course_lesson(_id text,_lesson text,_answer integer,_version integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.tutor_library_account(); course private.tutor_library_items; lesson jsonb; correct boolean;
begin
 perform private.assert_library_feature(actor,_id);
 select * into course from private.tutor_library_items where id=_id and kind='course' and status='published' for share;
 if not found then raise exception 'This course is unavailable.' using errcode='PT404'; end if;
 if _version is distinct from course.content_version then raise exception 'This course was updated. Reload the library to continue.' using errcode='PT409'; end if;
 select value into lesson from jsonb_array_elements(course.lessons) where value->>'id'=_lesson;
 if lesson is null or _answer is null or _answer<0 or _answer>=jsonb_array_length(lesson->'options') then raise exception 'Choose an answer for this lesson.' using errcode='22023'; end if;
 correct:=_answer=(lesson->>'answer')::integer;
 if correct then insert into private.tutor_course_progress(owner,item_id,content_version,lesson_id) values(actor,_id,course.content_version,_lesson) on conflict do nothing; end if;
 return jsonb_build_object('correct',correct,'explanation',case when correct then lesson->>'explanation' else 'Review the lesson and try another answer.' end);
end;
$$;
-- Preserve the original explicit RPC grants; replacements add no new public access.
revoke all on function public.my_tutor_resource_library(),public.answer_tutor_course_lesson(text,text,integer,integer) from public,anon;
grant execute on function public.my_tutor_resource_library(),public.answer_tutor_course_lesson(text,text,integer,integer) to authenticated;

-- Keep the complete existing admin validator, revision checks and course rules.
create or replace function public.admin_save_tutor_library_item(_item jsonb,_expected integer) returns jsonb
language plpgsql security definer set search_path='' as $$
declare old_item private.tutor_library_items; edited private.tutor_library_items; section jsonb; lesson jsonb; option jsonb;
begin
  if not private.is_platform_admin() then raise exception 'Administrator access required.' using errcode='42501'; end if;
  perform private.assert_platform_available();
  if jsonb_typeof(_item) is distinct from 'object' or octet_length(_item::text)>180000
    or exists(select 1 from jsonb_object_keys(_item) field where field not in
      ('id','kind','title','description','category','format','minutes','sections','lessons','supporting_resource_id','source_url','status','minimum_tier')) then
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
  insert into private.tutor_library_items(id,kind,title,description,category,format,minutes,sections,lessons,supporting_resource_id,source_url,status,minimum_tier,version,content_version,updated_by)
  values(edited.id,edited.kind,btrim(edited.title),btrim(edited.description),btrim(edited.category),btrim(edited.format),edited.minutes,
    edited.sections,edited.lessons,edited.supporting_resource_id,edited.source_url,edited.status,edited.minimum_tier,edited.version,edited.content_version,(select auth.uid()))
  on conflict(id) do update set title=excluded.title,description=excluded.description,category=excluded.category,format=excluded.format,
    minutes=excluded.minutes,sections=excluded.sections,lessons=excluded.lessons,supporting_resource_id=excluded.supporting_resource_id,
    source_url=excluded.source_url,status=excluded.status,minimum_tier=excluded.minimum_tier,version=excluded.version,content_version=excluded.content_version,
    updated_by=excluded.updated_by,updated_at=now()
  returning * into edited;
  return to_jsonb(edited);
exception when data_exception or check_violation then
  if sqlstate='22023' then raise; end if;
  raise exception 'Check the library fields and content sizes.' using errcode='22023';
end; $$;


-- Preserve the existing domain validation behind the common owner/readiness boundary.
CREATE OR REPLACE FUNCTION public.my_learning_progress(_plan uuid DEFAULT NULL::uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare actor uuid := (select auth.uid()); progress jsonb; age_state text;
begin
  if _plan is not null then
    perform private.assert_feature(private.feature_owner(actor,'learning.core',_plan),'learning.core');
    if not exists(select 1 from private.learning_plans where id=_plan and student_id=actor) then
      perform private.assert_feature(actor,'booking.single');
    end if;
  elsif exists(select 1 from public.profiles where id=actor and role='student') then
    if not (private.feature_decision(actor,'learning.core')->>'allowed')::boolean then
      return jsonb_build_object('plans','[]'::jsonb,'candidates','[]'::jsonb,'enabled',false,
        'ageState',private.learning_age_state(actor),'access',private.feature_decision(actor,'learning.core'),
        'tutorialSeen',exists(select 1 from private.learning_tutorial_views where user_id=actor));
    end if;
  else
    perform private.assert_feature(actor,'booking.single');
  end if;
  progress := private.my_learning_progress(_plan);
  if _plan is not null then return progress; end if;
  if exists(select 1 from public.profiles where id=actor and role='student') then
    age_state := private.learning_age_state(actor);
  end if;
  return progress || jsonb_build_object(
    'ageState',age_state,
    'candidates',coalesce((select jsonb_agg(candidate || jsonb_build_object('ready',
      (candidate->>'ready')::boolean and private.learning_age_state((candidate->>'studentId')::uuid)='enabled') order by seq)
      from jsonb_array_elements(progress->'candidates') with ordinality as items(candidate,seq)),'[]'::jsonb),
    'tutorialSeen',exists(select 1 from private.learning_tutorial_views where user_id=actor)
  );
end;
$function$
;
CREATE OR REPLACE FUNCTION public.apply_learning_action(_action text, _plan uuid, _version integer, _request uuid, _data jsonb)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare actor uuid := (select auth.uid()); lesson public.bookings%rowtype;
begin
  if _action='enable' then
    perform private.assert_platform_available();
    if not exists(select 1 from public.profiles where id=actor and role='student') then
      raise exception 'A learner account is required.' using errcode='42501';
    end if;
    perform private.assert_feature(actor,'booking.single');
    perform private.activate_learning_from_profile(actor);
    perform private.bump_workspace(actor);
    return jsonb_build_object('enabled',true);
  elsif _action='startPlan' then
    perform private.assert_platform_available();
    lesson := private.learning_eligible_booking(actor,(_data->>'bookingId')::uuid);
    perform private.assert_feature(actor,'booking.single');
    perform private.assert_feature(lesson.student_id,'learning.core');
    if private.learning_age_state(lesson.student_id)<>'enabled' then
      raise exception 'The learner must complete their profile and learning authorisation before sharing a new plan.' using errcode='42501';
    end if;
  elsif _action='approveAccess' and exists (
    select 1 from private.learning_plans where id=_plan and student_id=actor
  ) and private.learning_age_state(actor)<>'enabled' then
    raise exception 'Complete your learning profile before granting new tutor access.' using errcode='42501';
  end if;
  if _action not in ('enable','startPlan') then
    -- Consent withdrawal is never gated by membership or an incomplete profile.
    if _action not in ('revokeAccess','declineAccess') then
      perform private.assert_feature(private.feature_owner(actor,'learning.core',_plan),'learning.core');
      if not exists(select 1 from private.learning_plans where id=_plan and student_id=actor) then
        perform private.assert_feature(actor,'booking.single');
      end if;
    end if;
  end if;
  return private.apply_learning_action(_action,_plan,_version,_request,_data);
exception when invalid_text_representation then
  raise exception 'Choose a valid lesson.' using errcode='22023';
end;
$function$
;
revoke all on function public.my_learning_progress(uuid),public.apply_learning_action(text,uuid,integer,uuid,jsonb) from public,anon;
grant execute on function public.my_learning_progress(uuid),public.apply_learning_action(text,uuid,integer,uuid,jsonb) to authenticated;
notify pgrst,'reload schema';


-- Import only currently accessible browser records; keep the one-time import atomic.
create or replace function public.import_tutor_library_progress(_saved text[],_completed text[]) returns void
language plpgsql security definer set search_path='' as $$
declare actor uuid:=private.tutor_library_account(); snapshot jsonb:=private.feature_snapshot(actor);
begin
  perform private.assert_feature(actor,'tutor.resources.free');
  if coalesce(cardinality(_saved),0)>200 or coalesce(cardinality(_completed),0)>500 then
    raise exception 'There are too many browser records to import.' using errcode='22023';
  end if;
  insert into private.tutor_library_imports(owner) values(actor) on conflict do nothing;
  if not found then return; end if;
  insert into private.tutor_library_saves(owner,item_id)
    select actor,id from private.tutor_library_items where status='published' and id=any(_saved) and (private.feature_decision(actor,'tutor.resources.'||minimum_tier,snapshot)->>'allowed')::boolean on conflict do nothing;
  insert into private.tutor_course_progress(owner,item_id,content_version,lesson_id,source)
    select actor,i.id,i.content_version,lesson->>'id','browser_import'
    from private.tutor_library_items i cross join jsonb_array_elements(i.lessons) lesson
    where (private.feature_decision(actor,'tutor.resources.'||i.minimum_tier,snapshot)->>'allowed')::boolean and i.kind='course' and i.status='published' and i.content_version=1 and i.id in ('effective-lessons','online-teaching','platform-practice') and lesson->>'id' in ('clear-outcomes','independent-check','access','participation','baseline','next-step') and lesson->>'id'=any(_completed)
    on conflict do nothing;
end; $$;


notify pgrst,'reload schema';
