create table portal_private.vk_password_codes(
 target uuid primary key references public.portal_accounts(user_id) on delete cascade,
 issuer uuid not null,
 static_key text not null,
 digest bytea not null,
 issued_at timestamptz not null default now(),
 consumed_at timestamptz
);
revoke all on portal_private.vk_password_codes from public,anon,authenticated;
alter table portal_private.vk_password_codes enable row level security;

create function portal_private.vk_can_issue(actor uuid, recipient uuid, key_value text)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(
  select 1 from public.portal_accounts a cross join public.portal_accounts b
  where a.user_id=actor and b.user_id=recipient and actor<>recipient
  and public.portal_role_level(a.role)=5 and public.portal_role_level(b.role)>0
  and (actor='7f0f52b7-7f50-45f5-97df-334861fdb4a0' or public.portal_role_level(b.role)<5)
  and recipient<>'7f0f52b7-7f50-45f5-97df-334861fdb4a0'
  and public.vk_key(b.game_static)=key_value
 )
$$;
revoke all on function portal_private.vk_can_issue from public,anon,authenticated;

create function public.vk_issue_reset(recipient uuid,expected_static text)
returns text language plpgsql security definer set search_path='' as $$
declare
 actor uuid:=auth.uid();
 k text:=public.vk_key(expected_static);
 token text:=encode(extensions.gen_random_bytes(12),'hex');
begin
 if not portal_private.vk_can_issue(actor,recipient,k) then
  raise exception 'Reset unavailable' using errcode='42501';
 end if;
 insert into portal_private.vk_password_codes(target,issuer,static_key,digest)
 values(recipient,actor,k,sha256(convert_to(token,'UTF8')))
 on conflict(target) do update set issuer=actor,static_key=k,digest=excluded.digest,issued_at=now(),consumed_at=null;
 return token;
end $$;
revoke all on function public.vk_issue_reset from public,anon;
grant execute on function public.vk_issue_reset to authenticated;

-- The owner alone can prepare a one-time offline recovery code before losing access.
create function public.vk_owner_backup() returns text language plpgsql security definer set search_path='' as $$
declare
 actor uuid:=auth.uid();
 k text;
 token text:=encode(extensions.gen_random_bytes(12),'hex');
begin
 if actor is distinct from '7f0f52b7-7f50-45f5-97df-334861fdb4a0'::uuid or not public.portal_is_leader() then
  raise exception 'Owner only' using errcode='42501';
 end if;
 select public.vk_key(game_static) into strict k from public.portal_accounts where user_id=actor;
 if k is null then raise exception 'Missing static';end if;
 insert into portal_private.vk_password_codes(target,issuer,static_key,digest)
 values(actor,actor,k,sha256(convert_to(token,'UTF8')))
 on conflict(target) do update set issuer=actor,static_key=k,digest=excluded.digest,issued_at=now(),consumed_at=null;
 return token;
end $$;
revoke all on function public.vk_owner_backup from public,anon;
grant execute on function public.vk_owner_backup to authenticated;

create function public.vk_redeem_reset(s text,token text)
returns uuid language plpgsql security definer set search_path='' as $$
declare recipient uuid;
begin
 update portal_private.vk_password_codes c set consumed_at=now()
 where c.target=public.vk_login_id(s) and c.static_key=public.vk_key(s)
 and c.consumed_at is null
 and c.digest=sha256(convert_to(token,'UTF8'))
 and ((c.issued_at>now()-interval '15 minutes' and portal_private.vk_can_issue(c.issuer,c.target,c.static_key))
   or (c.target='7f0f52b7-7f50-45f5-97df-334861fdb4a0' and c.issuer=c.target
       and exists(select from public.portal_accounts a where a.user_id=c.target and public.portal_role_level(a.role)=5)))
 returning target into recipient;
 return recipient;
end $$;
revoke all on function public.vk_redeem_reset from public,anon,authenticated;
grant execute on function public.vk_redeem_reset to service_role;
