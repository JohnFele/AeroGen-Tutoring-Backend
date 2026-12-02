CREATE OR REPLACE FUNCTION public.request_tutoring_booking(_tutor uuid, _student uuid, _subject bigint, _starts_at timestamp with time zone, _duration integer, _mode text, _type text, _notes text)
 RETURNS uuid
 LANGUAGE sql
 SET search_path TO ''
AS $function$
  select public.request_tutoring_booking(_tutor,_student,_subject,_starts_at,_duration,_mode,_type,_notes,null::text);
$function$;
