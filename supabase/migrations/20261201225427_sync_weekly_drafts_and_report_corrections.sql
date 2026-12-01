create table public.portal_weekly_drafts (
 owner_id uuid not null references auth.users(id) on delete cascade,
 draft_key text not null,
 draft jsonb not null,
 revision uuid not null default gen_random_uuid(),
 updated_at timestamptz not null default now(),
 primary key (owner_id,draft_key)
);
alter table public.portal_weekly_drafts enable row level security;
revoke all on public.portal_weekly_drafts from public, anon, authenticated;

create function public.portal_get_weekly_draft(account_id uuid, draft_id text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
 if account_id is null or account_id is distinct from auth.uid() or not exists
  (select 1 from public.portal_accounts a where a.user_id=account_id and a.role is not null)
 then raise exception 'Draft access denied' using errcode='42501'; end if;
 return (select jsonb_build_object('revision',d.revision,'draft',d.draft)
  from public.portal_weekly_drafts d where d.owner_id=account_id and d.draft_key=draft_id);
end;
$$;

create function public.portal_save_weekly_draft(account_id uuid, draft_id text, expected_revision uuid, payload jsonb)
returns uuid language plpgsql security definer set search_path = '' as $$
declare new_revision uuid;
begin
 if account_id is null or account_id is distinct from auth.uid() or not exists
  (select 1 from public.portal_accounts a where a.user_id=account_id and a.role is not null)
 then raise exception 'Draft access denied' using errcode='42501'; end if;
 if draft_id is null or draft_id !~ '^([0-9]{4}-[0-9]{2}-[0-9]{2}|correction\.[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12})$'
    or jsonb_typeof(payload->'fields') is distinct from 'object'
    or jsonb_typeof(payload->'entries') is distinct from 'object'
    or octet_length(payload::text)>1000000
 then raise exception 'Invalid draft' using errcode='22023'; end if;
 if expected_revision is null then
  insert into public.portal_weekly_drafts(owner_id,draft_key,draft)
  values(account_id,draft_id,payload) on conflict do nothing returning revision into new_revision;
 else
  update public.portal_weekly_drafts d set draft=payload,revision=gen_random_uuid(),updated_at=now()
  where d.owner_id=account_id and d.draft_key=draft_id and d.revision=expected_revision
  returning revision into new_revision;
 end if;
 return new_revision;
end;
$$;

create policy "Authors read their own weekly item reviews" on public.portal_weekly_item_reviews for select to authenticated
 using (exists(select 1 from public.portal_reports r
  where r.id=report_id and r.author_id=(select auth.uid()) and r.deleted_at is null));

alter table public.portal_reports add column resubmission_of uuid references public.portal_reports(id) on delete set null,
 add column submitted_for_deadline_at timestamptz;
create unique index portal_reports_live_resubmission_idx on public.portal_reports(resubmission_of)
 where kind='weekly' and resubmission_of is not null and deleted_at is null;

create function public.portal_submit_weekly_correction(report_id uuid, source_id uuid, report_body text, report_pdf text, start_date date,
 end_date date, actions jsonb, form_data jsonb, rules_revision uuid)
returns void language plpgsql security definer set search_path = '' as $$
declare original public.portal_reports%rowtype;
begin
 if auth.uid() is null or not exists(select 1 from public.portal_accounts a where a.user_id=auth.uid() and a.role is not null)
 then raise exception 'Access denied' using errcode='42501'; end if;
 select r.* into original from public.portal_reports r
 where r.id=source_id and r.author_id=auth.uid() and r.kind='weekly' and r.deleted_at is null for update;
 if not found or original.week_start is distinct from start_date or original.week_end is distinct from end_date
 then raise exception 'Invalid source report' using errcode='22023'; end if;
 if exists(select 1 from public.portal_reports r where r.id=report_id and r.resubmission_of=source_id and r.author_id=auth.uid()) then return; end if;
 if exists(select 1 from public.portal_reports r where r.id=report_id) then raise exception 'Invalid correction id' using errcode='22023';end if;
 if original.review_status <> 'rejected' and (
  original.review_status <> 'approved' or not exists (
   select 1 from public.portal_weekly_item_reviews ir
   cross join lateral jsonb_array_elements(ir.items) with ordinality as reviewed(item,n)
   where ir.report_id=source_id and ((reviewed.item->>'count')::int < (original.weekly_breakdown->((reviewed.n-1)::int)->>'count')::int
    or nullif(trim(reviewed.item->>'note'),'') is not null)
  )
 ) then raise exception 'No correction requested' using errcode='22023'; end if;
 if exists(select 1 from public.portal_reports r where r.author_id=original.author_id and r.kind='weekly' and r.week_start=start_date
     and r.deleted_at is null and r.resubmission_of=source_id)
 then raise exception 'A corrected report already exists' using errcode='55000'; end if;
 perform public.portal_submit_weekly_configured(report_id,report_body,report_pdf,start_date,end_date,actions,form_data,rules_revision);
 update public.portal_reports r set resubmission_of=source_id,submitted_for_deadline_at=coalesce(original.submitted_for_deadline_at,original.created_at)
 where r.id=report_id and r.author_id=auth.uid() and r.kind='weekly' and r.resubmission_of is null;
 if not found then raise exception 'Invalid correction id' using errcode='22023';end if;
end;
$$;
revoke all on function public.portal_get_weekly_draft(uuid,text), public.portal_save_weekly_draft(uuid,text,uuid,jsonb),
 public.portal_submit_weekly_correction(uuid,uuid,text,text,date,date,jsonb,jsonb,uuid) from public, anon, authenticated;
grant execute on function public.portal_get_weekly_draft(uuid,text), public.portal_save_weekly_draft(uuid,text,uuid,jsonb),
 public.portal_submit_weekly_correction(uuid,uuid,text,text,date,date,jsonb,jsonb,uuid) to authenticated;

CREATE OR REPLACE FUNCTION public.portal_payroll_week(selected_week date, settings_only boolean DEFAULT false)
 RETURNS jsonb
 LANGUAGE plpgsql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare settings jsonb; week_data jsonb; people jsonb; archived jsonb;
begin
 if not public.portal_is_leader() then raise exception 'Leadership required' using errcode='42501'; end if;
 if selected_week is null or extract(isodow from selected_week) <> 1 then raise exception 'Select a Monday' using errcode='22023'; end if;

 select to_jsonb(p) into settings from public.portal_payroll_rules p where p.week_start <= selected_week order by p.week_start desc limit 1;
 if settings_only then return jsonb_build_object('rules',settings); end if;
 select to_jsonb(w) into week_data from public.portal_payroll_weeks w where w.week_start = selected_week;
 select coalesce(jsonb_agg(jsonb_build_object(
   'id', e.employee_id, 'name',e.employee_name,'static',e.employee_static,'role',a.role,
   'reportId',e.report_id,'status',e.report_status,'submitted',coalesce(latest.submitted_for_deadline_at,e.report_created_at),'points',e.report_points,
   'approvedId',e.approved_id,'approvedAt',coalesce(r.submitted_for_deadline_at,e.approved_created_at),'approvedPoints',e.approved_points,
   'items',r.weekly_breakdown,'review', ir.items
 ) order by e.employee_name,e.employee_id),'[]'::jsonb) into people
 from public.portal_weekly_submission_roster(selected_week,selected_week+6) e
 join public.portal_accounts a on a.user_id=e.employee_id
 left join public.portal_reports latest on latest.id=e.report_id
 left join public.portal_reports r on r.id=e.approved_id
 left join public.portal_weekly_item_reviews ir on ir.report_id=r.id;

 select coalesce(jsonb_agg(jsonb_build_object('id',r.id,'name',a.game_name,'deletedAt',r.deleted_at,'status',r.review_status)
   order by r.deleted_at desc),'[]'::jsonb) into archived
 from public.portal_reports r left join public.portal_accounts a on a.user_id=r.author_id
 where r.kind='weekly' and r.week_start=selected_week and r.deleted_at is not null;
 return jsonb_build_object('rules',settings,'week',week_data,'people',people,'archive',archived);
end;
$function$;
