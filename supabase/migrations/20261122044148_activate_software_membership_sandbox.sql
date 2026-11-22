-- Explicit owner request: activate the approved packages in simulated checkout.
-- This does not enable real payment processing, trials or unfinished entitlements.
alter table private.membership_catalogue_current add column software_checkout_mode text not null default 'disabled'
 check(software_checkout_mode in ('disabled','sandbox'));

create or replace function private.review_membership_catalogue(_id uuid,_revision integer,_action text,_reason text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare actor uuid:=(select auth.uid()); c private.membership_catalogues%rowtype; active uuid; approvals integer; p jsonb;
begin
 if not private.is_platform_admin() then raise exception 'Verified administrator access required.' using errcode='42501'; end if;
 select catalogue_id into active from private.membership_catalogue_current where singleton for update;
 select * into c from private.membership_catalogues where id=_id for update;
 if not found then raise exception 'Catalogue unavailable.' using errcode='PT404'; end if;
 if c.revision is distinct from _revision then raise exception 'This version changed. Review it again.' using errcode='PT409'; end if;
 if _action='submit' and c.proposer=actor and c.status='pending' then return private.membership_catalogue_snapshot(c.id); end if;
 if _action='submit' then
  if c.proposer is distinct from actor or c.status<>'draft' then raise exception 'Only the proposer can submit a draft.' using errcode='42501'; end if;
  perform private.validate_membership_catalogue(c.payload);
  if c.base_id is distinct from active then raise exception 'A newer catalogue is live. Revise this draft against it.' using errcode='PT409'; end if;
  update private.membership_catalogues set status='pending',updated_at=now() where id=c.id;
  insert into public.notifications(user_id,kind,title,body,data)
   select id,'system','Membership catalogue needs review',c.payload->>'name',jsonb_build_object('tab','settings','section','packages','catalogueId',c.id)
   from public.profiles where role in ('admin','superUser') and id<>actor;
 elsif _action in ('approve','reject') then
  if c.proposer is null or c.proposer=actor then raise exception 'The proposer cannot approve or reject their own release.' using errcode='42501'; end if;
  -- Qualify the PL/pgSQL variable to avoid ambiguous actor-column comparisons.
  if c.status in ('pending','published','rejected') and exists(select 1 from private.membership_catalogue_votes v where v.catalogue_id=c.id and v.revision=c.revision and v.actor=(select auth.uid()) and v.decision=_action) then return private.membership_catalogue_snapshot(c.id); end if;
  if c.status<>'pending' then raise exception 'Submit this draft before reviewing it.' using errcode='PT409'; end if;
  if char_length(coalesce(btrim(_reason),'')) not between 10 and 2000 then raise exception 'Enter review notes between 10 and 2,000 characters.' using errcode='22023'; end if;
  if c.base_id is distinct from active then raise exception 'Another release was published. Ask the proposer to revise this draft.' using errcode='PT409'; end if;
  if _action='approve' and (
    (c.payload->>'model'='software' and (select software_checkout_mode from private.membership_catalogue_current where singleton)<>'sandbox')
    or (c.payload->>'model'<>'software' and exists(select 1 from jsonb_array_elements(c.payload->'packages') x where x->'limits'<>'{}'::jsonb))
  )
   then raise exception 'Software releases require simulated checkout. Legacy packages cannot acquire software limits.' using errcode='PT409'; end if;
  insert into private.membership_catalogue_votes(catalogue_id,revision,actor,decision,reason)
   values(c.id,c.revision,actor,_action,btrim(_reason)) on conflict do nothing;
  if exists(select 1 from private.membership_catalogue_votes v where v.catalogue_id=c.id and v.revision=c.revision and v.actor=(select auth.uid()) and v.decision<>_action)
   then raise exception 'Your decision is already recorded for this revision.' using errcode='PT409'; end if;
  if _action='reject' then update private.membership_catalogues set status='rejected',updated_at=now() where id=c.id;
  else
   select count(*) into approvals from private.membership_catalogue_votes v join public.profiles u on u.id=v.actor
    where v.catalogue_id=c.id and v.revision=c.revision and v.decision='approve' and v.actor<>c.proposer and u.role in ('admin','superUser');
   if approvals >= (c.payload->>'requiredApprovals')::integer then
    update private.membership_catalogues set status='superseded' where id=active;
    update private.membership_catalogues set status='published',published_at=now(),updated_at=now() where id=c.id;
    for p in select value from jsonb_array_elements(c.payload->'packages') loop
     insert into private.billing_plans(id,audience,name,price_cents,lesson_credits,fee_bps,catalogue_id,package_key,tier,description,features,limits)
      values((p->>'key')||'-v'||c.version,p->>'audience',p->>'name',(p->>'priceCents')::integer,(p->>'lessonCredits')::integer,(p->>'commissionBps')::integer,c.id,p->>'key',p->>'tier',p->>'description',p->'features',p->'limits');
    end loop;
    update private.membership_catalogue_current set catalogue_id=c.id where singleton;
   end if;
  end if;
  insert into public.notifications(user_id,kind,title,body,data)
   values(c.proposer,'system','Membership catalogue review updated',c.payload->>'name',jsonb_build_object('tab','settings','section','packages','catalogueId',c.id));
 else raise exception 'Choose submit, approve or reject.' using errcode='22023'; end if;
 insert into private.membership_catalogue_audit(catalogue_id,actor,action,revision,snapshot)
  select c.id,actor,_action,c.revision,private.membership_catalogue_snapshot(c.id);
 return private.membership_catalogue_snapshot(c.id);
end $$;

create or replace function private.admin_membership_catalogues(_page integer default 1) returns jsonb
language plpgsql security definer set search_path='' as $$
declare active uuid;
begin
 if not private.is_platform_admin() then raise exception 'Verified administrator access required.' using errcode='42501'; end if;
 if _page is null or _page not between 1 and 10000 then raise exception 'Choose a valid page.' using errcode='22023'; end if;
 select catalogue_id into active from private.membership_catalogue_current where singleton;
 return jsonb_build_object('active',private.membership_catalogue_snapshot(active),
  'versions',coalesce((select jsonb_agg(private.membership_catalogue_snapshot(id) order by version desc)
    from (select id,version from private.membership_catalogues order by version desc offset ((_page-1)*5) limit 5) q),'[]'::jsonb),
  'total',(select count(*) from private.membership_catalogues),'page',_page,'pageSize',5,
  'staffCount',(select count(*) from public.profiles where role in ('admin','superUser')),
  'softwareReady',(select software_checkout_mode='sandbox' from private.membership_catalogue_current where singleton),'checkoutMode','sandbox');
end $$;

CREATE OR REPLACE FUNCTION public.change_membership(_plan text, _succeeds boolean, _request uuid)
 RETURNS jsonb
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare actor uuid := private.billing_account(); item private.memberships%rowtype; tier private.billing_plans%rowtype;
  result jsonb; result_status text;
begin
  perform private.assert_platform_available();
  perform private.billing_lock(actor);
  result := private.billing_replay(actor,_request,'subscription',_plan);
  if result is not null then return result; end if;
  select p.* into tier from private.billing_plans p join public.profiles u on u.role=p.audience where p.id=_plan and u.id=actor;
  if not found then raise exception 'Choose a plan for your account type.' using errcode='22023'; end if;
  if exists(select 1 from private.membership_catalogues c where c.id=tier.catalogue_id and c.payload->>'model'='software')
    and (select software_checkout_mode from private.membership_catalogue_current where singleton)<>'sandbox' then
    raise exception 'Software subscriptions require simulated checkout.' using errcode='PT409';
  end if;
  item := private.sync_membership(actor);
  if tier.catalogue_id is distinct from (select catalogue_id from private.membership_catalogue_current where singleton) and tier.id<>item.plan_id then
    raise exception 'This package version is no longer offered. Review current plans.' using errcode='PT409';
  end if;
  if item.period_end is not null then
    update private.memberships set next_plan_id=case when item.plan_id=tier.id then null else tier.id end where owner=actor;
    return private.record_mock_billing(actor,_request,'subscription',tier.id,0,'scheduled');
  end if;
  if tier.price_cents=0 then raise exception 'This is already your plan.' using errcode='PT409'; end if;
  result_status := private.mock_billing_result(_succeeds);
  result := private.record_mock_billing(actor,_request,'subscription',tier.id,tier.price_cents,result_status);
  if result_status='succeeded' then
    update private.memberships set plan_id=tier.id,next_plan_id=null,period_start=now(),period_end=now()+interval '30 days',credits_used=0 where owner=actor;
    perform private.billing_notice(actor,'Subscription activated','Your ' || tier.name || ' plan is active.','pricing');
  end if;
  return result;
end;
$function$
;

create or replace function private.public_membership_catalogue() returns jsonb
language sql stable security definer set search_path='' as $$
 select jsonb_build_object('version',c.version,'publishedAt',c.published_at,'model',c.payload->>'model',
  'checkoutMode',a.software_checkout_mode,'approvedBaseline',null,
  'plans',(select jsonb_agg(to_jsonb(p) order by p.audience,p.price_cents,p.id)
           from private.billing_plans p where p.catalogue_id=c.id))
 from private.membership_catalogue_current a join private.membership_catalogues c on c.id=a.catalogue_id;
$$;

do $activation$
declare active uuid; release_id uuid; release_version bigint; p jsonb; baseline jsonb; original jsonb;
 approved jsonb := $approved${"name":"Free, Pro and Premium memberships","reason":"Owner-approved JOH-5/6/7 packages activated for simulated subscriptions; no live charges or automatic contract migration","requiredApprovals":2,"model":"software","packages":[{"key":"student-free","audience":"student","tier":"free","name":"Free","description":"Learning tools for your subjects; tuition is purchased separately","priceCents":0,"lessonCredits":0,"commissionBps":0,"features":[{"text":"Individual lesson requests, saved tutors and availability","included":true},{"text":"Basic progress, self-recorded results and shared tutor feedback","included":true},{"text":"Deeper subject and date trends","included":false},{"text":"Study checklists","included":false},{"text":"On-demand monthly progress PDF","included":false},{"text":"Weekly recurring lesson requests","included":false},{"text":"Daily and monthly recurring requests","included":false},{"text":"Exam planning and reminders","included":false},{"text":"Flexible reports and scheduled summaries","included":false},{"text":"Compatible subject and period comparisons","included":false},{"text":"Priority general support after safety/severity triage","included":false}],"limits":{"activePlans":1,"activeGoals":3}},{"key":"student-pro","audience":"student","tier":"pro","name":"Pro","description":"Learning tools for your subjects; tuition is purchased separately","priceCents":7900,"lessonCredits":0,"commissionBps":0,"features":[{"text":"Individual lesson requests, saved tutors and availability","included":true},{"text":"Basic progress, self-recorded results and shared tutor feedback","included":true},{"text":"Deeper subject and date trends","included":true},{"text":"Study checklists","included":true},{"text":"On-demand monthly progress PDF","included":true},{"text":"Weekly recurring lesson requests","included":true},{"text":"Daily and monthly recurring requests","included":false},{"text":"Exam planning and reminders","included":false},{"text":"Flexible reports and scheduled summaries","included":false},{"text":"Compatible subject and period comparisons","included":false},{"text":"Priority general support after safety/severity triage","included":false}],"limits":{"activePlans":5,"activeGoals":20}},{"key":"student-premium","audience":"student","tier":"premium","name":"Premium","description":"Learning tools for your subjects; tuition is purchased separately","priceCents":14900,"lessonCredits":0,"commissionBps":0,"features":[{"text":"Individual lesson requests, saved tutors and availability","included":true},{"text":"Basic progress, self-recorded results and shared tutor feedback","included":true},{"text":"Deeper subject and date trends","included":true},{"text":"Study checklists","included":true},{"text":"On-demand monthly progress PDF","included":true},{"text":"Weekly recurring lesson requests","included":true},{"text":"Daily and monthly recurring requests","included":true},{"text":"Exam planning and reminders","included":true},{"text":"Flexible reports and scheduled summaries","included":true},{"text":"Compatible subject and period comparisons","included":true},{"text":"Priority general support after safety/severity triage","included":true}],"limits":{"activePlans":15,"activeGoals":60}},{"key":"tutor-free","audience":"tutor","tier":"free","name":"Free","description":"Tools for your tutoring practice; tuition is paid separately","priceCents":0,"lessonCredits":0,"commissionBps":1500,"features":[{"text":"Own rates, availability, students and booking tools","included":true},{"text":"Core learner goals, evidence review and feedback","included":true},{"text":"Essential platform, safety and goal-setting training","included":true},{"text":"Income statements, payouts and dispute support","included":true},{"text":"Pro training library and individual learner reports","included":false},{"text":"Monthly performance trends","included":false},{"text":"Weekly recurring lesson proposals","included":false},{"text":"Premium library, bulk preparation and scheduled reports","included":false},{"text":"Daily and monthly recurring proposals","included":false},{"text":"Priority general support after safety/severity triage","included":false}],"limits":{"templates":0}},{"key":"tutor-pro","audience":"tutor","tier":"pro","name":"Pro","description":"Tools for your tutoring practice; tuition is paid separately","priceCents":14900,"lessonCredits":0,"commissionBps":1200,"features":[{"text":"Own rates, availability, students and booking tools","included":true},{"text":"Core learner goals, evidence review and feedback","included":true},{"text":"Essential platform, safety and goal-setting training","included":true},{"text":"Income statements, payouts and dispute support","included":true},{"text":"Pro training library and individual learner reports","included":true},{"text":"Monthly performance trends","included":true},{"text":"Weekly recurring lesson proposals","included":true},{"text":"Premium library, bulk preparation and scheduled reports","included":false},{"text":"Daily and monthly recurring proposals","included":false},{"text":"Priority general support after safety/severity triage","included":false}],"limits":{"templates":10}},{"key":"tutor-premium","audience":"tutor","tier":"premium","name":"Premium","description":"Tools for your tutoring practice; tuition is paid separately","priceCents":29900,"lessonCredits":0,"commissionBps":1000,"features":[{"text":"Own rates, availability, students and booking tools","included":true},{"text":"Core learner goals, evidence review and feedback","included":true},{"text":"Essential platform, safety and goal-setting training","included":true},{"text":"Income statements, payouts and dispute support","included":true},{"text":"Pro training library and individual learner reports","included":true},{"text":"Monthly performance trends","included":true},{"text":"Weekly recurring lesson proposals","included":true},{"text":"Premium library, bulk preparation and scheduled reports","included":true},{"text":"Daily and monthly recurring proposals","included":true},{"text":"Priority general support after safety/severity triage","included":true}],"limits":{"templates":50}}]}$approved$::jsonb;
begin
 select catalogue_id into strict active from private.membership_catalogue_current where singleton for update;
 select snapshot->'payload' into original from private.membership_catalogue_audit
  where actor is null and action='bootstrap' and snapshot->'payload'->>'model'='software' order by id limit 1;
 if original is null then raise exception 'The original approved membership snapshot is required.'; end if;
 for p in select value from jsonb_array_elements(approved->'packages') loop
  select value into baseline from jsonb_array_elements(original->'packages') where value->>'key'=p->>'key';
  if baseline is null or row(baseline->'priceCents',baseline->'commissionBps') is distinct from row(p->'priceCents',p->'commissionBps')
   then raise exception 'Approved commercial baseline differs; review before activation.'; end if;
 end loop;
 perform private.validate_membership_catalogue(approved);
 insert into private.membership_catalogues(base_id,proposer,payload,status,published_at)
  values(active,null,approved,'published',now()) returning id,version into release_id,release_version;
 for p in select value from jsonb_array_elements(approved->'packages') loop
  insert into private.billing_plans(id,audience,name,price_cents,lesson_credits,fee_bps,catalogue_id,package_key,tier,description,features,limits)
   values((p->>'key')||'-v'||release_version,p->>'audience',p->>'name',(p->>'priceCents')::integer,0,
    (p->>'commissionBps')::integer,release_id,p->>'key',p->>'tier',p->>'description',p->'features',p->'limits');
 end loop;
 update private.membership_catalogues set status='superseded' where id=active;
 update private.membership_catalogue_current set catalogue_id=release_id,software_checkout_mode='sandbox' where singleton;
 insert into private.membership_catalogue_audit(catalogue_id,actor,action,revision,snapshot)
  values(release_id,null,'owner_sandbox_activation',1,jsonb_build_object('decisions',jsonb_build_array('JOH-5','JOH-6','JOH-7'),
   'mode','sandbox','catalogue',private.membership_catalogue_snapshot(release_id)));
end $activation$;

-- No new table grants, RPC signatures, votes, paid-contract updates or credit awards.
