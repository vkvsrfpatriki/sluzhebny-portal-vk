create table public.portal_payroll_rules (
 week_start date primary key check (extract(isodow from week_start) = 1),
 revision uuid not null default gen_random_uuid(),
 settings jsonb not null
);
create table public.portal_payroll_weeks (
 week_start date primary key check (extract(isodow from week_start) = 1),
 revision uuid not null default gen_random_uuid(),
 fund bigint not null check (fund between 0 and 1000000000),
 note text not null check (length(note) <= 1000),
 adjustments jsonb not null,
 updated_at timestamptz not null default now(),
 updated_by uuid not null
);
create table public.portal_weekly_item_reviews (
 report_id uuid primary key references public.portal_reports(id),
 items jsonb not null,
 submitted_points bigint not null,
 assessed_at timestamptz not null default now(),
 assessed_by uuid not null
);
alter table public.portal_payroll_rules enable row level security;
alter table public.portal_payroll_weeks enable row level security;
alter table public.portal_weekly_item_reviews enable row level security;
revoke all on public.portal_payroll_rules, public.portal_payroll_weeks, public.portal_weekly_item_reviews from public, anon, authenticated;

create function public.portal_payroll_uint(value jsonb, maximum bigint)
returns boolean language sql immutable set search_path = '' as $$
 select case when jsonb_typeof(value) = 'number' and value::text ~ '^[0-9]{1,10}$'
             then (value::text)::bigint <= maximum else false end;
$$;

create function public.portal_payroll_week(selected_week date, settings_only boolean default false)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare settings jsonb; week_data jsonb; people jsonb; archived jsonb;
begin
 if not public.portal_is_leader() then raise exception 'Leadership required' using errcode='42501'; end if;
 if selected_week is null or extract(isodow from selected_week) <> 1 then raise exception 'Select a Monday' using errcode='22023'; end if;

 select to_jsonb(p) into settings from public.portal_payroll_rules p where p.week_start <= selected_week order by p.week_start desc limit 1;
 if settings_only then return jsonb_build_object('rules',settings); end if;
 select to_jsonb(w) into week_data from public.portal_payroll_weeks w where w.week_start = selected_week;
 select coalesce(jsonb_agg(jsonb_build_object(
   'id', e.employee_id, 'name',e.employee_name,'static',e.employee_static,'role',a.role,
   'reportId',e.report_id,'status',e.report_status,'submitted',e.report_created_at,'points',e.report_points,
   'approvedId',e.approved_id,'approvedAt',e.approved_created_at,'approvedPoints',e.approved_points,
   'items',r.weekly_breakdown,'review', ir.items
 ) order by e.employee_name,e.employee_id),'[]'::jsonb) into people
 from public.portal_weekly_submission_roster(selected_week,selected_week+6) e
 join public.portal_accounts a on a.user_id=e.employee_id
 left join public.portal_reports r on r.id=e.approved_id
 left join public.portal_weekly_item_reviews ir on ir.report_id=r.id;

 select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'name',a.game_name,'deletedAt',r.deleted_at,'status',r.review_status)
   order by r.deleted_at desc),'[]'::jsonb) into archived
 from public.portal_reports r left join public.portal_accounts a on a.user_id=r.author_id
 where r.kind='weekly' and r.week_start=selected_week and r.deleted_at is not null;
 return jsonb_build_object('rules',settings,'week',week_data,'people',people,'archive',archived);
end;
$$;

create function public.portal_save_payroll_rules(selected_week date, expected_revision uuid, new_settings jsonb)
returns void language plpgsql security definer set search_path = '' as $$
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
 foreach field in array array['employee','senior_staff','deputy','commissioner','deputy_chief_of_staff','chief_of_staff'] loop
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
$$;

create function public.portal_save_payroll_week(selected_week date, expected_revision uuid, new_fund bigint, new_note text, new_adjustments jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare active_revision uuid; row_data record; field text;
begin
 if not public.portal_is_leader() then raise exception 'Leadership required' using errcode='42501'; end if;
 if selected_week is null or extract(isodow from selected_week) <> 1 or new_fund is null or new_fund not between 0 and 1000000000
    or new_note is null or length(new_note) > 1000 or jsonb_typeof(new_adjustments) is distinct from 'object'
    or octet_length(new_adjustments::text) > 500000 then raise exception 'Invalid payroll data' using errcode='22023'; end if;
 for row_data in select * from jsonb_each(new_adjustments) loop
  if row_data.key !~ '^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$' then raise exception 'Invalid employee' using errcode='22023'; end if;
  foreach field in array array['award','senior','budget'] loop
   if not public.portal_payroll_uint(row_data.value->field,1000000000) then raise exception 'Invalid bonus' using errcode='22023'; end if;
  end loop;
 end loop;
 perform pg_advisory_xact_lock(710062, selected_week - date '2000-01-01');
 select w.revision into active_revision from public.portal_payroll_weeks w where w.week_start = selected_week;
 if active_revision is distinct from expected_revision then raise exception 'Payroll week has changed' using errcode='40001'; end if;
 insert into public.portal_payroll_weeks(week_start,fund,note,adjustments,updated_by)
 values(selected_week,new_fund,new_note,new_adjustments,auth.uid())
 on conflict(week_start) do update set revision=gen_random_uuid(),fund=excluded.fund,note=excluded.note,
 adjustments=excluded.adjustments,updated_by=excluded.updated_by,updated_at=now();
end;
$$;

create function public.portal_review_weekly_items(report_id uuid, accepted jsonb)
returns boolean language plpgsql security definer set search_path = '' as $$
declare report public.portal_reports%rowtype; entry record; decision jsonb; points bigint := 0; quantity integer; item_count integer;
begin
 if not public.portal_is_leader() then raise exception 'Leadership required' using errcode='42501'; end if;
 select r.* into report from public.portal_reports r where r.id=report_id and r.kind='weekly' and r.deleted_at is null and r.review_status='pending' for update;
 if not found then return false; end if;
 if jsonb_typeof(accepted) is distinct from 'array' or jsonb_typeof(report.weekly_breakdown) is distinct from 'array'
    or jsonb_array_length(accepted) <> jsonb_array_length(report.weekly_breakdown) or octet_length(accepted::text)>100000
 then raise exception 'Invalid review' using errcode='22023'; end if;
 for entry in select value, ordinality::integer - 1 as index from jsonb_array_elements(report.weekly_breakdown) with ordinality loop
  decision := accepted->entry.index;
  item_count := (entry.value->>'count')::integer;
  if not public.portal_payroll_uint(decision->'count',item_count) or length(coalesce(decision->>'note','')) > 500 then
   raise exception 'Invalid accepted quantity' using errcode='22023';
  end if;
  quantity := (decision->>'count')::integer;
  points := points + coalesce(div((entry.value->>'points')::numeric * quantity,nullif(item_count,0)),0)::bigint;
 end loop;
 if not public.portal_review_report_with_reason(report_id,'approved',null) then return false; end if;
 insert into public.portal_weekly_item_reviews(report_id,items,submitted_points,assessed_by)
 values(report_id,accepted,coalesce(report.weekly_points,0),auth.uid());
 if jsonb_array_length(accepted)>0 then update public.portal_reports set weekly_points=points where id=report_id; end if;
 return true;
end;
$$;

revoke all on function public.portal_payroll_uint(jsonb,bigint), public.portal_payroll_week(date,boolean),
 public.portal_save_payroll_rules(date,uuid,jsonb), public.portal_save_payroll_week(date,uuid,bigint,text,jsonb),
 public.portal_review_weekly_items(uuid,jsonb) from public, anon, authenticated;
grant execute on function public.portal_payroll_week(date,boolean), public.portal_save_payroll_rules(date,uuid,jsonb),
 public.portal_save_payroll_week(date,uuid,bigint,text,jsonb), public.portal_review_weekly_items(uuid,jsonb) to authenticated;
CREATE OR REPLACE FUNCTION public.portal_submit_weekly(report_id uuid, report_body text, report_pdf text, start_date date, end_date date, actions jsonb)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 actor uuid := auth.uid();
 points bigint;
 breakdown jsonb;
 rank_name text;
 rules jsonb;
begin
 select regexp_replace(translate(lower(trim(game_rank)), '‐‑–—', '----'), '[[:space:]]+', ' ', 'g') into rank_name from public.portal_accounts where user_id=actor and role is not null;
 if not found then raise exception 'Access denied' using errcode='42501'; end if;
 if exists(select 1 from public.portal_reports where id=report_id and author_id=actor and kind='weekly') then return; end if;
 if start_date is null or end_date is distinct from start_date+6 or extract(isodow from start_date)<>1 or
 jsonb_typeof(actions) is distinct from 'object' then raise exception 'Invalid weekly report' using errcode='22023'; end if;
 rules := public.portal_weekly_rules_snapshot(start_date)->'actions';
 if exists(select 1 from jsonb_each_text(actions) j left join jsonb_to_recordset(rules) as r(id text, rate int, senior boolean) on r.id=j.key
 where r.id is null or j.value is null or j.value !~ '^[1-9][0-9]{0,5}$' or
 (r.senior and not coalesce(rank_name in ('капитан','майор','подполковник','полковник','генерал-майор','генерал-лейтенант','генерал-полковник','генерал армии','маршал российской федерации'),false))) then
 raise exception 'Invalid action or rank' using errcode='22023'; end if;
 select coalesce(sum(j.value::bigint*r.rate),0),coalesce(jsonb_agg(jsonb_build_object('id',r.id,'title',r.title,'count',j.value::integer,'points',j.value::bigint*r.rate) order by r.title),'[]')
 into points,breakdown from jsonb_each_text(actions) j join jsonb_to_recordset(rules) as r(id text, title text, rate int) on r.id=j.key;
 insert into public.portal_reports(id,author_id,kind,body,pdf_base64,week_start,week_end,weekly_points,weekly_breakdown)
 values(report_id,actor,'weekly',report_body,report_pdf,start_date,end_date,points,breakdown);
end;
$function$;

grant select on public.portal_weekly_item_reviews to authenticated;
create policy "Headquarters reads weekly item reviews" on public.portal_weekly_item_reviews for select to authenticated
 using ((select public.portal_is_leader()));

create function public.portal_payroll_deadline(selected_week date)
returns jsonb language sql stable security definer set search_path = '' as $$
 select jsonb_build_object('day',p.settings->'deadlineDay','hour',p.settings->'deadlineHour')
 from public.portal_payroll_rules p
 where p.week_start <= selected_week and auth.uid() is not null
 order by p.week_start desc limit 1;
$$;
revoke all on function public.portal_payroll_deadline(date) from public, anon, authenticated;
grant execute on function public.portal_payroll_deadline(date) to authenticated;
