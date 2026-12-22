-- Weekly summary uses the same accepted report + manual activity totals as the board.
create or replace function public.portal_weekly_summary(selected_week date)
returns table(id text,title text,count bigint)
language plpgsql stable security definer set search_path='' as $$
begin
 if not public.portal_is_leader() then
  raise exception 'Leadership access required' using errcode='42501';
 end if;
 return query
 select i->>'id',max(i->>'title'),sum((i->>'count')::bigint)::bigint
 from portal_private.portal_board_weekly_scores(selected_week,selected_week+6) s
 cross join lateral jsonb_array_elements(s.items) i
 group by i->>'id'
 having sum((i->>'count')::bigint)>0;
end;
$$;
revoke all on function public.portal_weekly_summary(date) from public,anon;
grant execute on function public.portal_weekly_summary(date) to authenticated;
