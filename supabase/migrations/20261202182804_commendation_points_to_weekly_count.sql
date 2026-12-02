create function public.portal_thanks_rate(selected_week date)
returns integer
language sql stable security definer set search_path = '' as $$
 select coalesce((
  select (p.settings->>'thanksPoints')::integer from public.portal_payroll_rules p
  where p.week_start <= selected_week order by p.week_start desc limit 1
 ),50);
$$;

create function public.portal_weekly_thanks_rates()
returns jsonb
language sql stable security definer set search_path = '' as $$
 select coalesce(jsonb_agg(jsonb_build_object('week_start',p.week_start,'points',coalesce((p.settings->>'thanksPoints')::integer,50)) order by p.week_start desc),'[]'::jsonb)
 from public.portal_payroll_rules p
 where exists (select 1 from public.portal_accounts a where a.user_id=(select auth.uid()) and a.role is not null);
$$;

revoke all on function public.portal_thanks_rate(date),public.portal_weekly_thanks_rates() from public,anon,authenticated;
grant execute on function public.portal_weekly_thanks_rates() to authenticated;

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
 if new_settings ? 'thanksPoints' and (not public.portal_payroll_uint(new_settings->'thanksPoints',10000)
  or (new_settings->>'thanksPoints')::integer < 1) then
  raise exception 'Invalid points per commendation' using errcode='22023';
 end if;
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
 insert into public.portal_payroll_rules(week_start,settings) values(selected_week,case when new_settings ? 'thanksPoints' then new_settings else new_settings || jsonb_build_object('thanksPoints',public.portal_thanks_rate(selected_week)) end)
 on conflict (week_start) do update set settings=excluded.settings,revision=gen_random_uuid();
end;
$function$;

CREATE OR REPLACE FUNCTION public.portal_submit_weekly_configured(report_id uuid, report_body text, report_pdf text, start_date date, end_date date, actions jsonb, form_data jsonb, rules_revision uuid)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare entered jsonb := form_data#>'{entries,thanks,thanksPoints}'; rate integer; submitted_count text;
begin
 perform pg_advisory_xact_lock_shared(710021);
 if not exists(select 1 from public.portal_reports where id=report_id and author_id=auth.uid() and kind='weekly')
   and (public.portal_weekly_rules_snapshot(start_date)->>'revision')::uuid is distinct from rules_revision then
  raise exception 'Rules changed' using errcode='40001';
 end if;
 if entered is not null and not exists(select 1 from public.portal_reports r where r.id=report_id and r.author_id=auth.uid() and r.kind='weekly') then
  perform pg_advisory_xact_lock_shared(710061);
  rate := public.portal_thanks_rate(start_date);
  submitted_count := coalesce(actions->>'thanks','0');
  if not public.portal_payroll_uint(entered,1000000::bigint * rate - 1) or submitted_count !~ '^[0-9]{1,6}$' then
   raise exception 'Invalid commendation points' using errcode='22023';
  end if;
  if (entered::text)::bigint / rate <> submitted_count::integer then
   raise exception 'Commendation rate changed' using errcode='40001';
  end if;
 end if;
 perform public.portal_submit_weekly_with_form(report_id,report_body,report_pdf,start_date,end_date,actions,form_data);
end;
$function$;
