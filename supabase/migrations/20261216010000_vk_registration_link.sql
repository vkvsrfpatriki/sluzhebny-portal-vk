alter table public.portal_accounts add column auto_link_pending boolean not null default false,
 add constraint vk_pending_card check(not auto_link_pending or (role is null and staff_id is not null and not request_rejected));

create function portal_private.vk_attach_registration() returns trigger
language plpgsql security definer set search_path='' as $$
begin
 if new.role is null and new.staff_id is null and not new.request_rejected
 and public.vk_key(new.game_static) is not null then
  select m.id into new.staff_id from public.portal_manual_staff m
  where public.vk_key(m.player_static)=public.vk_key(new.game_static)
  and m.service_status is distinct from 'dismissed' for update;
  new.auto_link_pending:=new.staff_id is not null;
 end if;
 return new;
end $$;
revoke all on function portal_private.vk_attach_registration() from public,anon,authenticated;
create trigger vk_attach_registration before insert or update of game_static on public.portal_accounts
 for each row execute function portal_private.vk_attach_registration();

CREATE OR REPLACE FUNCTION portal_private.check_vk_link()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 if new.role is not null and old.role is null and new.staff_id is null then raise exception 'Confirm staff record first'; end if;
 if old.staff_id is not null and new.staff_id is distinct from old.staff_id
 and not (old.auto_link_pending and new.request_rejected and new.staff_id is null and new.role is null) then raise exception 'Existing link'; end if;
 if new.staff_id is not null and not exists(select 1 from public.portal_manual_staff m where m.id=new.staff_id and public.vk_key(m.player_static)=public.vk_key(new.game_static)) then raise exception 'Static mismatch'; end if;
 if old.role is not null and public.vk_key(new.game_static) is distinct from public.vk_key(old.game_static) and not public.portal_is_leader() then raise exception 'Leader required'; end if;
 if new.request_rejected and public.vk_key(new.game_static) is not null then raise exception 'Rejected'; end if;
 return new;
end $function$;

CREATE OR REPLACE FUNCTION public.vk_review(target uuid, expected_static text, expected_card uuid, decision text, grant_role text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare a public.portal_accounts; m public.portal_manual_staff;
begin
 if not public.portal_is_leader() or target=auth.uid() then raise exception 'Another leader required'; end if;
 select * into strict a from public.portal_accounts where user_id=target for update;
 if (a.staff_id is not null and not a.auto_link_pending) or a.request_rejected or public.vk_key(a.game_static) is null or a.game_static is distinct from expected_static then raise exception 'Refresh required'; end if;
 if decision='reject' and a.role is null then
  update public.portal_accounts set game_static='',request_rejected=true,staff_id=null,auto_link_pending=false where user_id=target;
  return;
 end if;
 select * into m from public.portal_manual_staff where public.vk_key(player_static)=public.vk_key(a.game_static) for update;
 if m.id is distinct from expected_card or m.service_status='dismissed' then raise exception 'Check record'; end if;
 if m.id is null and decision='create' then
  insert into public.portal_manual_staff(full_name,player_static,position,rank,joined_on)
  values(a.game_name,a.game_static,coalesce(nullif(trim(a.game_position),''),'Сотрудник ВК'),coalesce(a.game_rank,''),current_date) returning * into m;
 elsif m.id is null or decision is distinct from 'link' then raise exception 'Invalid decision'; end if;
 update public.portal_accounts set staff_id=m.id,auto_link_pending=false,game_name=m.full_name,game_rank=coalesce(nullif(m.rank,''),game_rank),game_position=m.position where user_id=target;
 if a.role is null then
  if grant_role is null or grant_role not in ('employee','deputy') then raise exception 'Choose role'; end if;
  perform public.portal_assign_role(target,grant_role);
 end if;
end $function$;

-- Keep linked as the verified state for clients using the previous interface.
drop function public.vk_requests();
CREATE OR REPLACE FUNCTION public.vk_requests()
 RETURNS TABLE(account uuid, card uuid, card_name text, linked boolean, blocked boolean, rejected boolean, auto_link_pending boolean)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select a.user_id,m.id,m.full_name,a.staff_id is not null and not a.auto_link_pending,m.service_status='dismissed',a.request_rejected,a.auto_link_pending
 from public.portal_accounts a left join public.portal_manual_staff m on public.vk_key(m.player_static)=public.vk_key(a.game_static)
 where public.portal_is_leader()
$function$;
revoke all on function public.vk_requests() from public,anon;
grant execute on function public.vk_requests() to authenticated;
