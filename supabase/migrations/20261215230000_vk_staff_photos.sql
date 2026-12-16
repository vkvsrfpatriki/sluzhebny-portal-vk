create table portal_private.vk_photos(
 account uuid primary key references public.portal_accounts(user_id) on delete cascade,
 approved bytea check(octet_length(approved)<=98304),
 pending bytea check(octet_length(pending)<=98304),
 rejected boolean not null default false,
 revision uuid not null default gen_random_uuid(),
 reviewed_by uuid,
 changed_at timestamptz not null default now()
);
alter table portal_private.vk_photos enable row level security;
revoke all on portal_private.vk_photos from public,anon,authenticated;

create function public.vk_photo_list(manage boolean default false)
returns table(uid uuid,staff uuid,player text,player_static text,photo text,draft text,declined boolean,rev uuid)
language sql stable security definer set search_path='' as $$
 select a.user_id,a.staff_id,coalesce(nullif(m.full_name,''),a.game_name),a.game_static,
 replace(encode(p.approved,'base64'),chr(10),''),
 replace(encode(p.pending,'base64'),chr(10),''),coalesce(p.rejected,false),p.revision
 from public.portal_accounts a left join portal_private.vk_photos p on p.account=a.user_id
 left join public.portal_manual_staff m on a.staff_id=m.id
 where public.portal_role_level(a.role)>0 and (a.user_id=auth.uid() or
 (manage and public.portal_is_leader() and (p.approved is not null or p.pending is not null)))
 order by p.changed_at desc nulls last
$$;
revoke all on function public.vk_photo_list from public,anon;
grant execute on function public.vk_photo_list to authenticated;

create function public.vk_photo_change(target uuid,operation text,expected uuid,picture text default null)
returns void language plpgsql security definer set search_path='' as $$
declare
 actor uuid:=auth.uid(); linked uuid; current_photo portal_private.vk_photos; payload bytea;
begin
 if actor is null or target is null or (target<>actor and not public.portal_is_leader()) then
  raise exception 'Forbidden' using errcode='42501';
 end if;
 select staff_id into strict linked from public.portal_accounts
 where user_id=target and public.portal_role_level(role)>0 for update;
 select * into current_photo from portal_private.vk_photos where account=target for update;
 if current_photo.revision is distinct from expected then raise exception 'Refresh required' using errcode='40001'; end if;
 if operation='submit' and actor=target then
  if picture is null or length(picture)>131072 then raise exception 'Invalid size'; end if;
  payload:=decode(picture,'base64');
  if length(payload)<24 or substring(payload from 1 for 4)<>decode('52494646','hex')
    or substring(payload from 9 for 7)<>decode('57454250565038','hex') then raise exception 'Expected WebP'; end if;
  insert into portal_private.vk_photos(account,pending) values(target,payload)
  on conflict(account) do update set pending=excluded.pending,rejected=false,revision=gen_random_uuid(),changed_at=now();
 elsif operation='withdraw' and actor=target and current_photo.pending is not null then
  update portal_private.vk_photos set pending=null,rejected=false,revision=gen_random_uuid(),changed_at=now() where account=target;
 elsif operation='remove' and current_photo.approved is not null then
  update portal_private.vk_photos set approved=null,revision=gen_random_uuid(),changed_at=now() where account=target;
 elsif operation in ('approve','reject') and actor<>target and current_photo.pending is not null then
  if operation='approve' and linked is null then raise exception 'Link required';end if;
  update portal_private.vk_photos set approved=case when operation='approve' then pending else approved end,
    pending=null,rejected=operation='reject',reviewed_by=actor,revision=gen_random_uuid(),changed_at=now() where account=target;
 else raise exception 'Forbidden' using errcode='42501';
 end if;
end $$;
revoke all on function public.vk_photo_change from public,anon;
grant execute on function public.vk_photo_change to authenticated;
