create function public.vk_key(s text) returns text language sql immutable strict set search_path='' as $$
 select nullif(lower(regexp_replace(s,'[[:space:]-]','','g')),'')
$$;
create unique index vk_account_static_unique on public.portal_accounts(public.vk_key(game_static));
alter table public.portal_accounts add column staff_id uuid unique references public.portal_manual_staff(id),
 add column request_rejected boolean not null default false;
create function public.vk_login_id(s text) returns uuid language sql stable security definer set search_path='' as $$
 select user_id from public.portal_accounts where public.vk_key(game_static)=public.vk_key(s) and role is not null
$$;
revoke all on function public.vk_login_id from public,anon,authenticated;
grant execute on function public.vk_login_id to service_role;

-- Only the Auth admin API can supply app_metadata. A conflict rolls back signup.
create or replace function public.portal_register_account() returns trigger language plpgsql security definer set search_path='' as $$
declare s text:=trim(new.raw_app_meta_data->>'vk_static'); n text:=trim(new.raw_app_meta_data->>'vk_name');
begin
 if s is null then
  insert into public.portal_accounts(user_id,email) values(new.id,new.email);
 else
  if public.vk_key(s) is null or length(s)>40 or n is null or length(n) not between 3 and 100 then raise exception 'Invalid application'; end if;
  insert into public.portal_accounts(user_id,email,game_static,game_name) values(new.id,new.email,s,n);
  insert into public.portal_notifications(recipient_id,kind,related_account_id)
   select user_id,'role_pending',new.id from public.portal_accounts where role in ('commissioner','deputy');
 end if;
 return new;
end $$;

create function portal_private.check_vk_link() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.role is not null and old.role is null and new.staff_id is null then raise exception 'Confirm staff record first'; end if;
 if old.staff_id is not null and new.staff_id is distinct from old.staff_id then raise exception 'Existing link'; end if;
 if new.staff_id is not null and not exists(select 1 from public.portal_manual_staff m where m.id=new.staff_id and public.vk_key(m.player_static)=public.vk_key(new.game_static)) then raise exception 'Static mismatch'; end if;
 if old.role is not null and public.vk_key(new.game_static) is distinct from public.vk_key(old.game_static) and not public.portal_is_leader() then raise exception 'Leader required'; end if;
 if new.request_rejected and public.vk_key(new.game_static) is not null then raise exception 'Rejected'; end if;
 return new;
end $$;
create trigger vk_link_guard before update of role,staff_id,game_static on public.portal_accounts for each row execute function portal_private.check_vk_link();
create function portal_private.check_vk_card() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if public.vk_key(new.player_static) is distinct from public.vk_key(old.player_static) and exists(select from public.portal_accounts where staff_id=old.id) then raise exception 'Linked static'; end if;
 return new;
end $$;
create trigger vk_card_guard before update of player_static on public.portal_manual_staff for each row execute function portal_private.check_vk_card();

create function public.vk_requests() returns table(account uuid,card uuid,card_name text,linked boolean,blocked boolean,rejected boolean)
language sql stable security definer set search_path='' as $$
 select a.user_id,m.id,m.full_name,a.staff_id is not null,m.service_status='dismissed',a.request_rejected
 from public.portal_accounts a left join public.portal_manual_staff m on public.vk_key(m.player_static)=public.vk_key(a.game_static)
 where public.portal_is_leader()
$$;

create function public.vk_review(target uuid,expected_static text,expected_card uuid,decision text,grant_role text)
returns void language plpgsql security definer set search_path='' as $$
declare a public.portal_accounts; m public.portal_manual_staff;
begin
 if not public.portal_is_leader() or target=auth.uid() then raise exception 'Another leader required'; end if;
 select * into strict a from public.portal_accounts where user_id=target for update;
 if a.staff_id is not null or a.request_rejected or public.vk_key(a.game_static) is null or a.game_static is distinct from expected_static then raise exception 'Refresh required'; end if;
 if decision='reject' and a.role is null then
  update public.portal_accounts set game_static='',request_rejected=true where user_id=target;
  return;
 end if;
 select * into m from public.portal_manual_staff where public.vk_key(player_static)=public.vk_key(a.game_static) for update;
 if m.id is distinct from expected_card or m.service_status='dismissed' then raise exception 'Check record'; end if;
 if m.id is null and decision='create' then
  insert into public.portal_manual_staff(full_name,player_static,position,rank,joined_on)
  values(a.game_name,a.game_static,coalesce(nullif(trim(a.game_position),''),'Сотрудник ВК'),coalesce(a.game_rank,''),current_date) returning * into m;
 elsif m.id is null or decision is distinct from 'link' then raise exception 'Invalid decision'; end if;
 update public.portal_accounts set staff_id=m.id,game_name=m.full_name,game_rank=coalesce(nullif(m.rank,''),game_rank),game_position=m.position where user_id=target;
 if a.role is null then
  if grant_role is null or grant_role not in ('employee','deputy') then raise exception 'Choose role'; end if;
  perform public.portal_assign_role(target,grant_role);
 end if;
end $$;
revoke all on function public.vk_requests(),public.vk_review(uuid,text,uuid,text,text) from public,anon;
grant execute on function public.vk_requests(),public.vk_review(uuid,text,uuid,text,text) to authenticated;

create table portal_private.vk_limits(bucket text primary key,started timestamptz not null,attempts int not null);
create function public.vk_signup_allowed(bucket_id text,s text) returns boolean language plpgsql security definer set search_path='' as $$
declare n int;
begin
 delete from portal_private.vk_limits where started<now()-interval '15 minutes';
 insert into portal_private.vk_limits values(bucket_id,now(),1)
 on conflict(bucket) do update set attempts=portal_private.vk_limits.attempts+1 returning attempts into n;
 return n<=8 and public.vk_key(s) is not null and not exists(select from public.portal_accounts where public.vk_key(game_static)=public.vk_key(s));
end $$;
revoke all on function public.vk_signup_allowed(text,text) from public,anon,authenticated;
grant execute on function public.vk_signup_allowed(text,text) to service_role;
