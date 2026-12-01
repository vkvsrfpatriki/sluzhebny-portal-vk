create table public.portal_payroll_transfers (
 week_start date primary key references public.portal_payroll_weeks(week_start),
 amount bigint not null check (amount between 0 and 1000000000),
 updated_by uuid not null,
 updated_at timestamptz not null default now()
);
alter table public.portal_payroll_transfers enable row level security;
revoke all on public.portal_payroll_transfers from public, anon, authenticated;

create function public.portal_payroll_overview(selected_week date)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare overview jsonb; names jsonb; transferred bigint; balance bigint;
begin
 overview := public.portal_payroll_week(selected_week,false);
 select coalesce(jsonb_object_agg(r.id,coalesce(nullif(left(trim(r.form_data#>>'{fields,recipient}'),160),''),'Военному комиссару')),'{}'::jsonb)
 into names
 from public.portal_reports r
 join jsonb_array_elements(overview->'people') entry on r.id=(entry->>'reportId')::uuid;
 select t.amount into transferred from public.portal_payroll_transfers t where t.week_start=selected_week;
 select coalesce((select sum(amount) from public.portal_payroll_transfers),0)
       - coalesce((select sum((a.value->>'budget')::bigint)
         from public.portal_payroll_weeks w cross join lateral jsonb_each(w.adjustments) a),0) into balance;
 return overview || jsonb_build_object('recipients',names,'transfer',transferred,'balance',balance,'stamp',md5(overview::text));
end;
$$;

create function public.portal_transfer_payroll_remainder(selected_week date, expected_stamp text, expected_transfer bigint, remainder bigint)
returns void language plpgsql security definer set search_path = '' as $$
declare overview jsonb; deadline timestamp; settings jsonb;
begin
 if not public.portal_is_leader() then raise exception 'Leadership required' using errcode='42501'; end if;
 if selected_week is null or extract(isodow from selected_week) <> 1 or remainder is null or remainder not between 0 and 1000000000 then
  raise exception 'Invalid transfer' using errcode='22023';
 end if;
 perform pg_advisory_xact_lock(710062, selected_week - date '2000-01-01');
 overview := public.portal_payroll_overview(selected_week);
 settings := overview#>'{rules,settings}';
 deadline := selected_week + make_interval(days=>coalesce((settings->>'deadlineDay')::int,6),hours=>coalesce((settings->>'deadlineHour')::int,19));
 if now() <= (deadline at time zone 'Europe/Moscow') or overview#>>'{week,fund}' is null
    or remainder > (overview#>>'{week,fund}')::bigint then raise exception 'Transfer is not available' using errcode='22023'; end if;
 if expected_stamp is distinct from overview->>'stamp' or expected_transfer is distinct from (overview->>'transfer')::bigint then
  raise exception 'Payroll changed' using errcode='40001';
 end if;
 if exists (
  select 1 from jsonb_array_elements(overview->'people') p
  where p->>'status'='pending' and (p->>'submitted')::timestamptz <= (deadline at time zone 'Europe/Moscow')
 ) then raise exception 'Review all reports first' using errcode='22023'; end if;
 insert into public.portal_payroll_transfers(week_start,amount,updated_by) values(selected_week,remainder,auth.uid())
 on conflict(week_start) do update set amount=excluded.amount,updated_by=excluded.updated_by,updated_at=now();
end;
$$;

revoke all on function public.portal_payroll_overview(date), public.portal_transfer_payroll_remainder(date,text,bigint,bigint) from public, anon, authenticated;
grant execute on function public.portal_payroll_overview(date), public.portal_transfer_payroll_remainder(date,text,bigint,bigint) to authenticated;
