-- Aggregates only: no evidence text, IDs, child attributes, SQL/error messages or tokens.
-- Existing owner/capacity/directory indexes remain; these support the new time-window aggregates.
create index learning_entries_operational_window on private.learning_entries(created_at,plan_id) where kind in('assessment','work','practice');
create index billing_events_operational_pending on private.billing_events(financial_environment,created_at) where status='pending';
create index feature_trials_operational_cohort on private.membership_feature_trials(starts_at,owner);
create function private.operational_snapshot() returns jsonb language plpgsql security definer set search_path='' as $$
declare result jsonb; jobs jsonb:='[]'; environment text;
begin
 if not private.is_platform_admin() then raise exception 'Administrator verification required.' using errcode='42501';end if;
 select data_environment into environment from private.deployment_data_binding where singleton;
 with people as (select id from public.profiles p where p.role='student' and coalesce(to_jsonb(p)->>'demo_dataset','')=''),
 learners as (select distinct p.student_id from private.learning_plans p join people a on a.id=p.student_id),
 engaged as (select distinct p.student_id from private.learning_entries e join private.learning_plans p on p.id=e.plan_id join people a on a.id=p.student_id where e.created_at>=now()-interval '30 days' and e.kind in('assessment','work','practice')),
 cohort as (select t.owner,t.starts_at from private.membership_feature_trials t join public.profiles p on p.id=t.owner where coalesce(to_jsonb(p)->>'demo_dataset','')='' and t.starts_at>=now()-interval '60 days' and t.starts_at<now()-interval '30 days'),
 converted as (select c.owner from cohort c where exists(select 1 from private.billing_events b where b.owner=c.owner and b.kind='subscription' and b.status='succeeded' and b.financial_environment=environment and b.amount_cents>0 and b.created_at>=c.starts_at and b.created_at<c.starts_at+interval '30 days'))
 select jsonb_build_object('generatedAt',statement_timestamp(),'environment',environment,
  'learning',jsonb_build_object('evidenceLearners',(select count(*) from engaged),'planLearners',(select count(*) from learners),'windowDays',30,'definition','Distinct non-demo learners with assessment, work or practice evidence recorded in the last 30 days, divided by non-demo learners with a plan. This measures participation, not verified improvement.'),
  'trialConversion',jsonb_build_object('converted',(select count(*) from converted),'cohort',(select count(*) from cohort),'definition','Non-demo trials started 30–60 days ago; conversion is a successful positive subscription payment in the first 30 days, within this database financial environment. Sandbox payments are not real revenue.'),
  'reports',jsonb_build_object('overdue',(select count(*) from private.learning_report_schedules where enabled and next_due<now()-interval '15 minutes'),'oldestLagSeconds',(select coalesce(greatest(0,extract(epoch from now()-min(next_due))),0) from private.learning_report_schedules where enabled and next_due<now()),'failed',(select count(*) from private.learning_report_runs where status='failed'),'retrying',(select count(*) from private.learning_report_runs where status='failed' and attempts<3),'blocked',(select count(*) from private.learning_report_runs where status='blocked')),
  'featured',jsonb_build_object('expiredAwaitingWorker',(select count(*) from private.featured_selections where state='active' and ends_at<=now()),'suspended',(select count(*) from private.featured_selections where state='suspended')),
  'payments',jsonb_build_object('pendingOver15Minutes',(select count(*) from private.billing_events where financial_environment=environment and status='pending' and created_at<now()-interval '15 minutes'),'failedLast30Days',(select count(*) from private.billing_events where financial_environment=environment and status='failed' and created_at>=now()-interval '30 days')),
  'expiry',jsonb_build_object('expiredTrials',(select count(*) from private.membership_feature_trials where expires_at<=now()),'expiredContracts',(select count(*) from private.memberships where period_end<now()-interval '7 days'))
 ) into result;
 if to_regclass('cron.job') is not null and to_regclass('cron.job_run_details') is not null then
  execute $q$select coalesce(jsonb_agg(jsonb_build_object('name',j.jobname,'active',j.active,'lastSuccess',r.success,'lastFailure',r.failure,'stale',not j.active or r.success is null or r.success<now()-interval '30 minutes') order by j.jobname),'[]'::jsonb)
   from cron.job j left join lateral(select max(end_time) filter(where status='succeeded') success,max(end_time) filter(where status='failed') failure from cron.job_run_details where jobid=j.jobid and start_time>=now()-interval '7 days') r on true
   where j.jobname in('aerogen-learning-reports','aerogen-featured-review','aerogen-membership-lifecycle','aerogen-billing-queue')$q$ into jobs;
 end if;
 return result||jsonb_build_object('jobs',jobs,'schedulerObservable',to_regclass('cron.job_run_details') is not null);
end;$$;
revoke all on function private.operational_snapshot() from public,anon,authenticated,service_role;
grant execute on function private.operational_snapshot() to authenticated;
create function public.admin_operational_snapshot() returns jsonb language sql security invoker set search_path='' as $$select private.operational_snapshot()$$;
revoke all on function public.admin_operational_snapshot() from public,anon,authenticated,service_role;
grant execute on function public.admin_operational_snapshot() to authenticated;
