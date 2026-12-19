create or replace function portal_private.sync_staff_rank_to_account()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 update public.portal_accounts a set game_rank=new.rank
 where a.staff_id=new.id and a.role is not null and not a.auto_link_pending and not a.request_rejected
 and a.game_rank is distinct from new.rank;
 return new;
end $$;
revoke all on function portal_private.sync_staff_rank_to_account() from public,anon,authenticated;
create trigger vk_sync_staff_rank after update of rank on public.portal_manual_staff
for each row when (old.rank is distinct from new.rank)
execute function portal_private.sync_staff_rank_to_account();
update public.portal_accounts a set game_rank=m.rank
from public.portal_manual_staff m
where a.staff_id=m.id and a.role is not null and not a.auto_link_pending and not a.request_rejected
and m.service_status<>'dismissed' and a.game_rank is distinct from m.rank;
