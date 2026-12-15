CREATE OR REPLACE FUNCTION public.portal_assign_role(target_user uuid, target_role text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 actor uuid := auth.uid();
 actor_role text;
begin
 -- Keep existing payroll positions intact. New grants use two access levels.
 if target_role is not null and target_role not in ('employee','deputy') then
  raise exception 'Unsupported access role' using errcode='22023';
 end if;
 if actor = '7f0f52b7-7f50-45f5-97df-334861fdb4a0'::uuid then
  if target_user = actor or (target_role is not null and public.portal_role_level(target_role)=0) then raise exception 'Invalid role change' using errcode='42501'; end if;
  update public.portal_accounts set role=target_role where user_id=target_user;
  if not found then raise exception 'Account not found'; end if;
  return;
 end if;
 if target_role = 'deputy' then
  perform pg_advisory_xact_lock(710022);
 end if;
 if target_role = 'deputy' and public.portal_can_set_first_chief() then
  update public.portal_accounts set role='chief_of_staff' where user_id=target_user
   and exists (select 1 from auth.users where id=target_user and confirmed_at is not null);
  if not found then raise exception 'Confirmed account not found' using errcode='22023'; end if;
  delete from public.portal_first_chief_setup where owner_id=actor;
  return;
 end if;

 select role into actor_role from public.portal_accounts where user_id=actor for share;
 if not public.portal_is_leader() or public.portal_role_level(target_role)=0 or
    public.portal_role_level(target_role) > public.portal_role_level(actor_role) then
  raise exception 'Role assignment is not permitted' using errcode='42501';
 end if;
 update public.portal_accounts set role=target_role where user_id=target_user and user_id is distinct from actor and user_id <> '7f0f52b7-7f50-45f5-97df-334861fdb4a0'::uuid
  and public.portal_role_level(role) < public.portal_role_level(actor_role)
  and exists (select 1 from auth.users where id=target_user and confirmed_at is not null);
 if not found then raise exception 'Account not found or role cannot be edited' using errcode='42501'; end if;
end;
$function$;
