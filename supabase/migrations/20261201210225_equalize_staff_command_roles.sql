CREATE OR REPLACE FUNCTION public.portal_role_level(staff_role text)
 RETURNS integer
 LANGUAGE sql
 IMMUTABLE
 SET search_path TO ''
AS $function$
 select case staff_role when 'employee' then 1 when 'senior_staff' then 2 when 'deputy' then 3
 when 'commissioner' then 4 when 'deputy_chief_of_staff' then 5 when 'chief_of_staff' then 5 else 0 end
$function$;

CREATE OR REPLACE FUNCTION public.portal_can_set_first_chief()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select exists (select 1 from public.portal_first_chief_setup where owner_id=(select auth.uid()))
   and not exists (select 1 from public.portal_accounts where role in ('chief_of_staff','deputy_chief_of_staff'))
$function$;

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
 if target_role in ('chief_of_staff','deputy_chief_of_staff') then
  perform pg_advisory_xact_lock(710022);
 end if;
 if target_role in ('chief_of_staff','deputy_chief_of_staff') and public.portal_can_set_first_chief() then
  update public.portal_accounts set role=target_role where user_id=target_user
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
 update public.portal_accounts set role=target_role where user_id=target_user and user_id is distinct from actor
  and public.portal_role_level(role) < public.portal_role_level(actor_role)
  and exists (select 1 from auth.users where id=target_user and confirmed_at is not null);
 if not found then raise exception 'Account not found or role cannot be edited' using errcode='42501'; end if;
end;
$function$;
