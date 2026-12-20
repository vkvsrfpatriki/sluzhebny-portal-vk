create or replace function portal_private.portal_board_weekly_scores(selected_week date, selected_end date)
returns table(employee_id uuid,name text,points bigint,items jsonb)
language sql stable set search_path='' as $$
with viewer as (
 select exists(select 1 from public.portal_accounts a where a.user_id=(select auth.uid()) and a.role is not null) allowed
), selected as (
 select distinct on (coalesce(a.staff_id,a.user_id))
 coalesce(a.staff_id,a.user_id) employee_id,
 coalesce(nullif(btrim(m.full_name),''),nullif(btrim(a.game_name),''),'Имя не указано') name,
 r.id,r.weekly_points,r.weekly_breakdown
 from public.portal_reports r
 join public.portal_accounts a on a.user_id=r.author_id
 left join public.portal_manual_staff m on m.id=a.staff_id
 where r.kind='weekly' and r.review_status='approved' and r.deleted_at is null
 and r.week_start=selected_week and r.week_end=selected_end
 and a.role is not null and not a.auto_link_pending and not a.request_rejected
 and (select allowed from viewer)
 order by coalesce(a.staff_id,a.user_id),r.created_at desc,r.id desc
), approved as (
 select s.employee_id,s.name,coalesce(s.weekly_points,0)::bigint points,
 coalesce((
  select jsonb_agg(jsonb_build_object(
   'id',coalesce(i.item->>'id',case lower(trim(i.item->>'title'))
    when 'участие в призыве' then '7'
    when 'проведение лекции (минимум 1 человек)' then '11'
    when 'организация и проведение экзамена' then '6'
    when 'принять экзамен ва' then '18'
    when 'экскурсия по вч' then '12'
    when 'рассмотрение рапорта военнослужащего из военной академии' then '8' end),
   'title',i.item->>'title',
   'count',greatest(0,least((i.item->>'count')::bigint,coalesce((ir.items->((i.n-1)::int)->>'count')::bigint,(i.item->>'count')::bigint))),
   'points',coalesce(div((i.item->>'points')::numeric *
    greatest(0,least((i.item->>'count')::bigint,coalesce((ir.items->((i.n-1)::int)->>'count')::bigint,(i.item->>'count')::bigint))),
    nullif((i.item->>'count')::bigint,0)),0)::bigint
  ) order by i.n)
  from jsonb_array_elements(case when jsonb_typeof(s.weekly_breakdown)='array' then s.weekly_breakdown else '[]'::jsonb end) with ordinality i(item,n)
 ),'[]'::jsonb) items
 from selected s left join public.portal_weekly_item_reviews ir on ir.report_id=s.id
)
select a.employee_id,a.name,a.points,a.items from approved a
union all
select m.employee_id,m.name,m.points,m.items from public.portal_manual_weekly_scores(selected_week) m
where selected_end=selected_week+6 and (select allowed from viewer)
and not exists(select 1 from approved a where a.employee_id=m.employee_id)
$$;
revoke all on function portal_private.portal_board_weekly_scores(date,date) from public,anon,authenticated;
do $$
declare fn regprocedure; definition text;
begin
 foreach fn in array array['public.portal_weekly_leaderboard(date,date)'::regprocedure,'public.portal_weekly_category_leaderboard(date,date,text)'::regprocedure] loop
  definition:=pg_get_functiondef(fn);
  if position('public.portal_manual_weekly_scores(start_date)' in definition)=0 then raise exception 'Unexpected leaderboard definition'; end if;
  definition:=replace(definition,'public.portal_manual_weekly_scores(start_date)','portal_private.portal_board_weekly_scores(start_date,end_date)');
  execute definition;
 end loop;
end $$;
