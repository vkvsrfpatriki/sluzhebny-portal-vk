alter table public.portal_accounts
 drop constraint portal_accounts_role_check,
 add constraint portal_accounts_role_check CHECK ((role = ANY (ARRAY['employee'::text, 'deputy_head_ok'::text, 'deputy_head_op'::text, 'head_ok'::text, 'head_op'::text, 'senior_staff'::text, 'deputy'::text, 'commissioner'::text, 'deputy_chief_of_staff'::text, 'chief_of_staff'::text])));

CREATE OR REPLACE FUNCTION public.portal_bonus_statement_roster(start_date date, end_date date)
 RETURNS TABLE(employee_name text, submitted boolean, points bigint, report_id uuid, review_status text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select coalesce(nullif(a.game_name,''),nullif(u.raw_user_meta_data->>'name',''),'Имя не указано'),
 r.id is not null,r.weekly_points,r.id,r.review_status
 from public.portal_accounts a join auth.users u on u.id=a.user_id
 left join lateral (
 select id,weekly_points,review_status from public.portal_reports
 where author_id=a.user_id and kind='weekly' and deleted_at is null
 and week_start=start_date and week_end=end_date and review_status='approved'
 order by created_at desc,id desc limit 1
 ) r on true
 where a.role in ('employee','senior_staff','deputy','commissioner','deputy_head_ok','deputy_head_op','head_ok','head_op')
 and (select public.portal_is_leader())
 order by a.game_name,a.user_id;
$function$;

CREATE OR REPLACE FUNCTION public.portal_send_weekly_reminders(start_date date, recipients uuid[])
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare sent integer;
begin
 if not public.portal_is_leader() then raise exception 'Access denied' using errcode='42501';end if;
 if start_date is null or extract(isodow from start_date)<>1 then raise exception 'Invalid week';end if;
 insert into public.portal_notifications(recipient_id,kind,reminder_week)
 select r.employee_id,'weekly_reminder',start_date
 from public.portal_weekly_submission_roster(start_date,start_date+6) r
 join public.portal_accounts a on a.user_id=r.employee_id
 where r.report_id is null and a.role in ('employee','senior_staff','deputy','commissioner','deputy_head_ok','deputy_head_op','head_ok','head_op') and r.employee_id=any(recipients)
 on conflict (recipient_id,reminder_week) where kind='weekly_reminder' do nothing;
 get diagnostics sent = row_count;
 return sent;
end;
$function$;

CREATE OR REPLACE FUNCTION public.portal_bonus_statement_details(start_date date, end_date date)
 RETURNS TABLE(employee_name text, submitted boolean, points bigint, report_id uuid, review_status text, latest_status text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select coalesce(nullif(a.game_name,''),nullif(u.raw_user_meta_data->>'name',''),'Имя не указано'),
 r.id is not null,r.weekly_points,r.id,r.review_status,latest.review_status
 from public.portal_accounts a join auth.users u on u.id=a.user_id
 left join lateral (
 select id,weekly_points,review_status from public.portal_reports
 where author_id=a.user_id and kind='weekly' and deleted_at is null
 and week_start=start_date and week_end=end_date and review_status='approved'
 order by created_at desc,id desc limit 1
 ) r on true
 left join lateral (
 select x.review_status from public.portal_reports x
 where x.author_id=a.user_id and x.kind='weekly' and x.deleted_at is null
 and x.week_start=start_date and x.week_end=end_date
 order by x.created_at desc,x.id desc limit 1
 ) latest on true
 where a.role in ('employee','senior_staff','deputy','commissioner','deputy_head_ok','deputy_head_op','head_ok','head_op')
 and (select public.portal_is_leader())
 order by a.game_name,a.user_id;
$function$;

CREATE OR REPLACE FUNCTION public.portal_bonus_statement_for_export(start_date date, end_date date)
 RETURNS TABLE(employee_name text, submitted boolean, points bigint, report_id uuid, review_status text, latest_status text, employee_static text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select coalesce(nullif(a.game_name,''),nullif(u.raw_user_meta_data->>'name',''),'Имя не указано'),
 r.id is not null,r.weekly_points,r.id,r.review_status,latest.review_status,a.game_static
 from public.portal_accounts a join auth.users u on u.id=a.user_id
 left join lateral (
 select id,weekly_points,review_status from public.portal_reports
 where author_id=a.user_id and kind='weekly' and deleted_at is null
 and week_start=start_date and week_end=end_date and review_status='approved'
 order by created_at desc,id desc limit 1
 ) r on true
 left join lateral (
 select x.review_status from public.portal_reports x
 where x.author_id=a.user_id and x.kind='weekly' and x.deleted_at is null
 and x.week_start=start_date and x.week_end=end_date
 order by x.created_at desc,x.id desc limit 1
 ) latest on true
 where a.role in ('employee','senior_staff','deputy','commissioner','deputy_head_ok','deputy_head_op','head_ok','head_op')
 and (select public.portal_is_leader())
 order by a.game_name,a.user_id;
$function$;

CREATE OR REPLACE FUNCTION public.portal_role_level(staff_role text)
 RETURNS integer
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
 select case staff_role when 'employee' then 1 when 'deputy_head_ok' then 1 when 'deputy_head_op' then 1 when 'head_ok' then 1 when 'head_op' then 1 when 'senior_staff' then 2 when 'deputy' then 3
 when 'commissioner' then 4 when 'deputy_chief_of_staff' then 5 when 'chief_of_staff' then 5 else 0 end
$function$;

CREATE OR REPLACE FUNCTION public.portal_bonus_roster(start_date date, end_date date)
 RETURNS TABLE(employee_name text, submitted boolean, points bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select coalesce(nullif(a.game_name,''),nullif(u.raw_user_meta_data->>'name',''),'Имя не указано'),
 r.id is not null,r.weekly_points
 from public.portal_accounts a join auth.users u on u.id=a.user_id
 left join lateral (
 select id,weekly_points from public.portal_reports
 where author_id=a.user_id and kind='weekly' and deleted_at is null
 and week_start=start_date and week_end=end_date
 order by created_at desc,id desc limit 1
 ) r on true
 where a.role in ('employee','senior_staff','deputy','commissioner','deputy_head_ok','deputy_head_op','head_ok','head_op')
 and (select public.portal_is_leader())
 order by a.game_name,a.user_id;
$function$;

CREATE OR REPLACE FUNCTION public.portal_save_payroll_rules(selected_week date, expected_revision uuid, new_settings jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare active_revision uuid; row_data record; field text; current_week date;
begin
 if not public.portal_is_leader() then raise exception 'Leadership required' using errcode='42501'; end if;
 current_week := date_trunc('week', now() at time zone 'Europe/Moscow')::date;
 if selected_week is distinct from current_week or jsonb_typeof(new_settings) is distinct from 'object'
    or octet_length(new_settings::text) > 40000 then raise exception 'Invalid payroll rules' using errcode='22023'; end if;

 foreach field in array array['pointMin','pointTarget','actionMin','actionTarget','deductionLow','deductionMin','awardMin','awardMax','seniorMax','fundMin','fundMax','deadlineDay','deadlineHour'] loop
  if not public.portal_payroll_uint(new_settings->field, case when field like 'deduction%' then 100 when field='deadlineDay' then 6 when field='deadlineHour' then 23 else 1000000000 end)
  then raise exception 'Invalid setting %',field using errcode='22023'; end if;
 end loop;
 if (new_settings->>'pointMin')::bigint > (new_settings->>'pointTarget')::bigint
    or (new_settings->>'actionMin')::bigint > (new_settings->>'actionTarget')::bigint
    or (new_settings->>'awardMin')::bigint > (new_settings->>'awardMax')::bigint
    or (new_settings->>'fundMin')::bigint > (new_settings->>'fundMax')::bigint then
  raise exception 'Minimum exceeds maximum' using errcode='22023';
 end if;

 if jsonb_typeof(new_settings->'rates') is distinct from 'object'
    or jsonb_typeof(new_settings->'positions') is distinct from 'object' then raise exception 'Invalid rates' using errcode='22023'; end if;
 for row_data in select * from jsonb_each(new_settings->'rates') loop
  if length(row_data.key) > 100 or jsonb_typeof(row_data.value->'plan') is distinct from 'boolean'
    or not public.portal_payroll_uint(row_data.value->'pay',1000000000) then raise exception 'Invalid action rate' using errcode='22023'; end if;
 end loop;
 if (select count(*) from jsonb_each(new_settings->'rates')) > 300 then raise exception 'Too many rates' using errcode='22023'; end if;
 foreach field in array array['employee','senior_staff','deputy','commissioner','deputy_chief_of_staff','chief_of_staff','deputy_head_ok','deputy_head_op','head_ok','head_op'] loop
  if field in ('deputy_head_ok','deputy_head_op','head_ok','head_op') and not (new_settings->'positions' ? field) then continue; end if;
  for row_data in select key from unnest(array['zero','min','normal','cap']) as key loop
   if not public.portal_payroll_uint(new_settings->'positions'->field->row_data.key,1000000000)
   then raise exception 'Invalid salary' using errcode='22023'; end if;
  end loop;
 end loop;

 perform pg_advisory_xact_lock(710061);
 select p.revision into active_revision from public.portal_payroll_rules p where p.week_start <= selected_week order by p.week_start desc limit 1;
 if active_revision is distinct from expected_revision then raise exception 'Payroll rules have changed' using errcode='40001'; end if;
 insert into public.portal_payroll_rules(week_start,settings) values(selected_week,new_settings)
 on conflict (week_start) do update set settings=excluded.settings,revision=gen_random_uuid();
end;
$function$;
