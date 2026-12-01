create function public.portal_weekly_category_leaderboard(start_date date, end_date date, category text)
returns table(place bigint, name text, total bigint)
language sql stable security definer set search_path = '' as $$
 with selected as (
  select distinct on (r.author_id) r.id,r.author_id,r.weekly_breakdown
  from public.portal_reports r
  where r.kind='weekly' and r.review_status='approved' and r.deleted_at is null
   and r.week_start=start_date and r.week_end=end_date
   and category in ('recruitment','instruction','excursions','academy_reviews')
   and exists (select 1 from public.portal_accounts viewer where viewer.user_id=(select auth.uid()) and viewer.role is not null)
  order by r.author_id,r.created_at desc,r.id desc
 ),
 actions as (
  select s.author_id, coalesce(i.item->>'id',case lower(trim(i.item->>'title'))
   when 'участие в призыве' then '7'
   when 'проведение лекции (минимум 1 человек)' then '11'
   when 'организация и проведение экзамена' then '6'
   when 'принять экзамен ва' then '18'
   when 'экскурсия по вч' then '12'
   when 'экскурсия с лекцией о службе для граждан по территории вс рф (около 15 минут)' then '12'
   when 'рассмотрение рапорта военнослужащего из военной академии' then '8'
   end) action_id,
   (i.item->>'count')::int submitted,
   (ir.items->((i.n-1)::int)->>'count')::int accepted
  from selected s
  left join public.portal_weekly_item_reviews ir on ir.report_id=s.id
  cross join lateral jsonb_array_elements(case when jsonb_typeof(s.weekly_breakdown)='array'
   then s.weekly_breakdown else '[]'::jsonb end) with ordinality as i(item,n)
 ),
 totals as (
  select author_id,sum(greatest(0,least(submitted,coalesce(accepted,submitted)))) count
  from actions
  where action_id = any(case category
   when 'recruitment' then array['7']
   when 'instruction' then array['6','11','18']
   when 'excursions' then array['12']
   when 'academy_reviews' then array['8']
   end)
  group by author_id
 )
 select rank() over(order by t.count desc),
  coalesce(nullif(trim(a.game_name),''),'Имя не указано'),t.count
 from totals t join public.portal_accounts a on a.user_id=t.author_id
 where t.count>0 and a.role is not null
 order by t.count desc,a.game_name,a.user_id;
$$;
revoke all on function public.portal_weekly_category_leaderboard(date,date,text) from public, anon, authenticated;
grant execute on function public.portal_weekly_category_leaderboard(date,date,text) to authenticated;
