create or replace function public.portal_payroll_deadline(selected_week date)
returns jsonb language sql stable security definer set search_path='' as $$
 select jsonb_build_object('day',p.settings->'deadlineDay','hour',p.settings->'deadlineHour','minute',coalesce(p.settings->'deadlineMinute','0'::jsonb))
 from public.portal_payroll_rules p where p.week_start<=selected_week and auth.uid() is not null
 order by p.week_start desc limit 1
$$;
do $migration$
declare definition text;
begin
 definition:=pg_get_functiondef('public.portal_save_payroll_rules(date,uuid,jsonb)'::regprocedure);
 definition:=replace(definition,' if new_settings ? ''thanksPoints'' and',
 $patch$ if new_settings ? 'deadlineMinute' and not public.portal_payroll_uint(new_settings->'deadlineMinute',59) then
 raise exception 'Invalid deadline minute' using errcode='22023'; end if;
 if new_settings ? 'thanksPoints' and$patch$);
 execute definition;
 definition:=pg_get_functiondef('public.portal_transfer_payroll_remainder(date,text,bigint,bigint)'::regprocedure);
 definition:=replace(definition,'hours=>coalesce((settings->>''deadlineHour'')::int,19))',
 'hours=>coalesce((settings->>''deadlineHour'')::int,19),mins=>coalesce((settings->>''deadlineMinute'')::int,0),secs=>case when coalesce((settings->>''deadlineMinute'')::int,0)>0 then 59.999 else 0 end)');
 execute definition;
end $migration$;
do $change$
declare w date:=date_trunc('week',now() at time zone 'Europe/Moscow')::date; saved jsonb;
begin
 perform pg_advisory_xact_lock(710061);
 select settings into saved from public.portal_payroll_rules where week_start<=w order by week_start desc limit 1;
 if saved is null then raise exception 'No payroll settings'; end if;
 insert into public.portal_payroll_rules(week_start,settings)
 values(w,saved||jsonb_build_object('deadlineDay',6,'deadlineHour',23,'deadlineMinute',59))
 on conflict(week_start) do update set settings=portal_payroll_rules.settings||jsonb_build_object('deadlineDay',6,'deadlineHour',23,'deadlineMinute',59),revision=gen_random_uuid();
end $change$;
