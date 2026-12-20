do $migration$
declare definition text; start_at integer; end_at integer;
replacement text:=$branch$
 if selected_week>=date '2026-11-30' then
 with manual as (
  select * from public.portal_manual_weekly_scores(selected_week)
 ), roster as (
  select * from public.portal_weekly_submission_roster(selected_week,selected_week+6)
 )
 select coalesce(jsonb_agg(jsonb_build_object(
 'id',m.employee_id,'name',m.name,'static',m.player_static,
 'role',case when s.position in ('employee','senior_staff','deputy','commissioner','deputy_head_ok','deputy_head_op','head_ok','head_op','deputy_chief_of_staff','chief_of_staff') then s.position else 'employee' end,
 'reportId',e.report_id,
 'status',coalesce(e.report_status,case when m.points>0 then 'approved' else 'missing' end),
 'submitted',coalesce(latest.submitted_for_deadline_at,e.report_created_at),
 'points',e.report_points,
 'approvedId',e.approved_id,
 'approvedAt',coalesce(r.submitted_for_deadline_at,e.approved_created_at),
 'approvedPoints',m.points+coalesce(e.approved_points,0),
 'items',m.items,'review',null,'manual',true,'combined',true,
 'manualPoints',m.points,'manualItems',m.items,
 'reportPoints',coalesce(e.approved_points,0),'reportItems',coalesce(r.weekly_breakdown,'[]'::jsonb),'reportReview',ir.items
 ) order by m.name,m.employee_id),'[]'::jsonb) into people
 from manual m join public.portal_manual_staff s on s.id=m.employee_id
 left join public.portal_accounts a on a.staff_id=m.employee_id and a.role is not null and not a.auto_link_pending and not a.request_rejected
 left join roster e on e.employee_id=a.user_id
 left join public.portal_reports latest on latest.id=e.report_id
 left join public.portal_reports r on r.id=e.approved_id
 left join public.portal_weekly_item_reviews ir on ir.report_id=r.id;
 end if;
$branch$;
begin
 definition:=pg_get_functiondef('public.portal_payroll_week(date,boolean)'::regprocedure);
 start_at:=strpos(definition,' if selected_week>=date ''2026-11-30'' then');
 if start_at=0 then raise exception 'Unexpected payroll definition'; end if;
 end_at:=strpos(substr(definition,start_at),' end if;');
 if end_at=0 then raise exception 'Payroll branch boundary missing'; end if;
 definition:=substr(definition,1,start_at-1)||replacement||substr(definition,start_at+end_at-1+length(' end if;'));
 execute definition;
end $migration$;
