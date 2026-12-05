-- Restrict candidate plans by the indexed tutor access grant before per-plan privacy checks.
create or replace function private.my_tutor_templates(_status text,_page integer) returns jsonb language plpgsql security definer set search_path='' as $$
declare actor uuid:=auth.uid();rows jsonb;plans jsonb;total integer;
begin
 perform private.assert_platform_available();perform private.assert_feature(actor,'tutor.templates');perform private.reconcile_tutor_templates(actor);
 if _status is null or _status not in ('all','active','excess') or _page is null or _page not between 1 and 10000 then raise exception 'Choose a valid template view.' using errcode='22023';end if;
 select count(*) into total from private.tutor_templates where owner=actor and (_status='all' or status=_status);
 select coalesce(jsonb_agg(private.tutor_template_json(t) order by t.created_at,t.id),'[]') into rows from(select * from private.tutor_templates where owner=actor and (_status='all' or status=_status) order by created_at,id limit 10 offset (_page-1)*10)t;
 select coalesce(jsonb_agg(jsonb_build_object('id',p.id,'title',p.title,'studentName',concat_ws(' ',s.first_name,s.last_name)) order by s.first_name,p.title,p.id),'[]') into plans
  from private.learning_access a join private.learning_plans p on p.id=a.plan_id join public.profiles s on s.id=p.student_id where a.tutor_id=actor and a.status='active' and a.expires_at>clock_timestamp() and p.status='active' and actor=private.learning_current_tutor(p.id)
   and private.learning_age_state(p.student_id)='enabled' and private.guardian_sharing_allowed(p.student_id);
 return jsonb_build_object('ownerId',actor,'items',rows,'total',total,'page',_page,'pageSize',10,'usage',private.tutor_template_usage(actor),
  'limit',private.feature_snapshot(actor)#>'{limits,templates}','plans',plans);
end;
$$;
notify pgrst,'reload schema';
