create table public.portal_weekly_rule_versions (
 week_start date primary key,
 revision uuid not null default gen_random_uuid(),
 minimum integer not null check (minimum between 0 and 1000000),
 target integer not null check (target between minimum and 1000000),
 actions jsonb not null
);
alter table public.portal_weekly_rule_versions enable row level security;
revoke all on public.portal_weekly_rule_versions from anon, authenticated;

insert into public.portal_weekly_rule_versions(week_start, minimum, target, actions)
select '0001-01-01', 200, 400, jsonb_agg(
 jsonb_build_object('id',id,'title',title,'rate',rate,'senior',senior,
 'category',case when id in ('1','3','6','7','8','9','10','11','12','17','18','procedure','academyOath','dismissal','enlistment','promote') then 0 else 1 end)
 order by rate desc, id)
from public.portal_weekly_rates;

create function public.portal_weekly_rules_snapshot(for_week date)
returns jsonb language sql stable set search_path = '' as $$
 select jsonb_build_object('revision',revision,'minimum',minimum,'target',target,'actions',actions)
 from public.portal_weekly_rule_versions
 where week_start <= for_week
 order by week_start desc limit 1
$$;
revoke all on function public.portal_weekly_rules_snapshot(date) from public, anon, authenticated;

create function public.portal_report_rules()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
 if not exists (select 1 from public.portal_accounts where user_id=auth.uid() and role is not null) then
  raise exception 'Access denied' using errcode='42501';
 end if;
 return (select jsonb_agg(to_jsonb(v) order by week_start desc) from public.portal_weekly_rule_versions v);
end;
$$;

create function public.portal_save_report_rules(expected_revision uuid, new_minimum integer, new_target integer, new_actions jsonb)
returns void language plpgsql security definer set search_path = '' as $$
declare
 monday date := date_trunc('week', now() at time zone 'Europe/Minsk')::date;
 current_rules jsonb;
 cleaned jsonb;
begin
 if not public.portal_is_leader() then raise exception 'Access denied' using errcode='42501'; end if;
 perform pg_advisory_xact_lock(710021);
 current_rules := public.portal_weekly_rules_snapshot(monday);
 if (current_rules->>'revision')::uuid is distinct from expected_revision then
  raise exception 'Rules changed' using errcode='40001';
 end if;
 if new_minimum is null or new_target is null or new_minimum not between 0 and 1000000
    or new_target not between new_minimum and 1000000 or jsonb_typeof(new_actions) is distinct from 'array' then
  raise exception 'Invalid thresholds or actions' using errcode='22023';
 end if;
 if jsonb_array_length(new_actions) not between 1 and 150 or exists (
  select 1 from jsonb_array_elements(new_actions) as e(item)
  where jsonb_typeof(item) is distinct from 'object'
    or coalesce(item->>'id','') !~ '^[A-Za-z0-9-]{1,60}$'
    or char_length(trim(coalesce(item->>'title',''))) not between 1 and 160
    or jsonb_typeof(item->'senior') is distinct from 'boolean'
    or coalesce(item->>'category','') not in ('0','1')
    or coalesce(item->>'rate','') !~ '^[0-9]{1,5}$'
 ) then raise exception 'Invalid action settings' using errcode='22023'; end if;
 if exists (select 1 from jsonb_array_elements(new_actions) e(item) group by item->>'id' having count(*) > 1)
    or exists (
      select 1 from jsonb_array_elements(current_rules->'actions') old(item)
      where not exists (select 1 from jsonb_array_elements(new_actions) fresh(item) where fresh.item->>'id'=old.item->>'id')
    ) then raise exception 'Duplicate or missing actions' using errcode='22023'; end if;
 select jsonb_agg(jsonb_build_object('id',item->>'id','title',trim(item->>'title'),
  'rate',(item->>'rate')::int,'senior',(item->>'senior')::boolean,'category',(item->>'category')::int)
  order by (item->>'rate')::int desc, trim(item->>'title'), item->>'id')
 into cleaned from jsonb_array_elements(new_actions) e(item);
 insert into public.portal_weekly_rule_versions(week_start, minimum, target, actions)
 values(monday, new_minimum, new_target, cleaned)
 on conflict (week_start) do update set minimum=excluded.minimum,target=excluded.target,
 actions=excluded.actions,revision=gen_random_uuid();
end;
$$;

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
 select coalesce(sum(j.value::bigint*r.rate),0),coalesce(jsonb_agg(jsonb_build_object('title',r.title,'count',j.value::integer,'points',j.value::bigint*r.rate) order by r.title),'[]')
 into points,breakdown from jsonb_each_text(actions) j join jsonb_to_recordset(rules) as r(id text, title text, rate int) on r.id=j.key;
 insert into public.portal_reports(id,author_id,kind,body,pdf_base64,week_start,week_end,weekly_points,weekly_breakdown)
 values(report_id,actor,'weekly',report_body,report_pdf,start_date,end_date,points,breakdown);
end;
$function$;

create function public.portal_submit_weekly_configured(report_id uuid, report_body text, report_pdf text, start_date date, end_date date,
 actions jsonb, form_data jsonb, rules_revision uuid)
returns void language plpgsql security definer set search_path = '' as $$
begin
 perform pg_advisory_xact_lock_shared(710021);
 if not exists(select 1 from public.portal_reports where id=report_id and author_id=auth.uid() and kind='weekly')
   and (public.portal_weekly_rules_snapshot(start_date)->>'revision')::uuid is distinct from rules_revision then
  raise exception 'Rules changed' using errcode='40001';
 end if;
 perform public.portal_submit_weekly_with_form(report_id,report_body,report_pdf,start_date,end_date,actions,form_data);
end;
$$;

revoke all on function public.portal_report_rules(), public.portal_save_report_rules(uuid,integer,integer,jsonb),
 public.portal_submit_weekly_configured(uuid,text,text,date,date,jsonb,jsonb,uuid) from public, anon;
grant execute on function public.portal_report_rules(), public.portal_save_report_rules(uuid,integer,integer,jsonb),
 public.portal_submit_weekly_configured(uuid,text,text,date,date,jsonb,jsonb,uuid) to authenticated;
