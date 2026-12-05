-- Claim delivery atomically before insertion; row locks alone can observe a stale candidate snapshot.
create or replace function private.process_exam_reminders(_batch integer default 100) returns jsonb language plpgsql security definer set search_path='' as $$
declare account record;today date:=(clock_timestamp() at time zone 'Africa/Johannesburg')::date;
 due uuid[];notification uuid;delivered integer:=0;exam_count integer:=0;
begin
 if _batch is null or _batch not between 1 and 500 then raise exception 'Choose a reminder batch between 1 and 500.' using errcode='22023';end if;
 -- Pause during maintenance, and never use a worker credential as a recipient entitlement.
 begin perform private.assert_platform_available();exception when sqlstate 'PT503' then return jsonb_build_object('notifications',0,'paused',true);end;
 for account in select p.id from public.profiles p where p.role='student'
  and not exists(select 1 from private.exam_reminder_days d where d.owner=p.id and d.day=today)
  and not exists(select 1 from public.user_notification_preferences pref where pref.user_id=p.id and pref.push_booking_updates=false)
  and exists(select 1 from private.exam_plans e join private.learning_plans lp on lp.id=e.plan_id and lp.student_id=p.id and lp.status='active'
   where e.owner=p.id and e.status='active' and e.reminders and e.exam_date between today and today+7
    and private.exam_reminder_at(e)<=clock_timestamp() and private.exam_reminder_at(e)>clock_timestamp()-interval '24 hours' and private.exam_deadline(e)>clock_timestamp()
    and exists(select 1 from private.study_checklist_items i join private.learning_goals g on g.id=i.goal_id
     where i.id=any(e.topics) and i.owner=p.id and i.status='open' and g.status='active' and g.achieved_at is null))
  -- Exclude ineligible owners before LIMIT so paused records cannot starve the queue.
  and coalesce((private.feature_decision(p.id,'learning.examPlanner')->>'allowed')::boolean,false)
  order by p.id limit _batch for update of p skip locked loop
  perform private.learning_quota_lock(account.id);
  if exists(select 1 from private.exam_reminder_days where owner=account.id and day=today) then continue;end if;
  if not coalesce((private.feature_decision(account.id,'learning.examPlanner')->>'allowed')::boolean,false) then continue;end if;
  select array_agg(e.id order by e.exam_date,e.id) into due from (select e.* from private.exam_plans e join private.learning_plans p on p.id=e.plan_id
   where e.owner=account.id and p.student_id=account.id and p.status='active' and e.status='active' and e.reminders
    and private.exam_reminder_at(e)<=clock_timestamp() and private.exam_reminder_at(e)>clock_timestamp()-interval '24 hours' and private.exam_deadline(e)>clock_timestamp()
    and exists(select 1 from private.study_checklist_items i join private.learning_goals g on g.id=i.goal_id
     where i.id=any(e.topics) and i.owner=account.id and i.status='open' and g.status='active' and g.achieved_at is null)
   order by e.exam_date,e.id limit 100)e;
  if coalesce(cardinality(due),0)=0 then continue;end if;
  -- Claim the unique owner/day before producing a notification, including overlapping snapshots.
  insert into private.exam_reminder_days(owner,day,exam_ids) values(account.id,today,due) on conflict(owner,day) do nothing;
  if not found then continue;end if;
  insert into public.notifications(user_id,kind,title,body,data) values(account.id,'calendar','Your exam preparation reminder',
   format('%s upcoming exam/review plan(s) have practice to revisit. Open your planner, check the dates and choose one manageable next step. This is a study reminder, not a prediction of your results.',cardinality(due)),
   jsonb_build_object('event','exam_reminder','tab','progress','learningView','exams','examId',case when cardinality(due)=1 then due[1] end,'timeZone','Africa/Johannesburg')) returning id into notification;
  if notification is not null then
   update private.exam_reminder_days set notification_id=notification where owner=account.id and day=today;
   delivered:=delivered+1;exam_count:=exam_count+cardinality(due);
  else
   delete from private.exam_reminder_days where owner=account.id and day=today and notification_id is null;
  end if;
 end loop;
 return jsonb_build_object('notifications',delivered,'exams',exam_count,'paused',false);
end;
$$;
revoke all on function private.process_exam_reminders(integer) from public,anon,authenticated,service_role;
-- The service role has no broad USAGE on private. Use a narrow checked worker entry point.
create or replace function public.process_exam_reminders(_batch integer default 100) returns jsonb language plpgsql security definer set search_path='' as $$
begin
 if auth.jwt()->>'role' is distinct from 'service_role' then raise exception 'Worker access required.' using errcode='42501';end if;
 return private.process_exam_reminders(_batch);
end;
$$;
revoke all on function public.process_exam_reminders(integer) from public,anon,authenticated,service_role;
grant execute on function public.process_exam_reminders(integer) to service_role;
