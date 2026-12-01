alter table public.portal_accounts drop constraint portal_accounts_role_check;
update public.portal_accounts set role='employee' where role='trainee';
alter table public.portal_accounts add constraint portal_accounts_role_check
check (role in ('employee','senior_staff','deputy','commissioner','deputy_chief_of_staff','chief_of_staff'));

create function public.portal_role_level(staff_role text)
returns integer language sql immutable set search_path = '' as $$
 select case staff_role when 'employee' then 1 when 'senior_staff' then 2 when 'deputy' then 3
 when 'commissioner' then 4 when 'deputy_chief_of_staff' then 5 when 'chief_of_staff' then 6 else 0 end
$$;
revoke all on function public.portal_role_level(text) from public, anon, authenticated;

create table public.portal_first_chief_setup (
 owner_id uuid primary key references public.portal_accounts(user_id) on delete cascade
);
alter table public.portal_first_chief_setup enable row level security;
revoke all on public.portal_first_chief_setup from public, anon, authenticated;

do $seed$
declare setup_owner uuid;
begin
 select user_id into strict setup_owner from public.portal_accounts where role='commissioner';
 insert into public.portal_first_chief_setup(owner_id) values(setup_owner);
end;
$seed$;

create function public.portal_can_set_first_chief()
returns boolean language sql stable security definer set search_path = '' as $$
 select exists (select 1 from public.portal_first_chief_setup where owner_id=(select auth.uid()))
   and not exists (select 1 from public.portal_accounts where role='chief_of_staff')
$$;
revoke all on function public.portal_can_set_first_chief() from public, anon;
grant execute on function public.portal_can_set_first_chief() to authenticated;

CREATE OR REPLACE FUNCTION public.portal_is_leader()
 RETURNS boolean
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
  select exists (
    select 1 from public.portal_accounts
    where user_id = (select auth.uid()) and role in ('chief_of_staff','deputy_chief_of_staff')
  );
$function$;

create or replace function public.portal_assign_role(target_user uuid, target_role text)
returns void language plpgsql security definer set search_path = '' as $$
declare
 actor uuid := auth.uid();
 actor_role text;
begin
 if target_role='chief_of_staff' then
  perform pg_advisory_xact_lock(710022);
  if not public.portal_can_set_first_chief() then
   raise exception 'First chief setup is not permitted' using errcode='42501';
  end if;
  update public.portal_accounts set role=target_role where user_id=target_user
   and exists (select 1 from auth.users where id=target_user and confirmed_at is not null);
  if not found then raise exception 'Confirmed account not found' using errcode='22023'; end if;
  delete from public.portal_first_chief_setup where owner_id=actor;
  return;
 end if;

 select role into actor_role from public.portal_accounts where user_id=actor for share;
 if not public.portal_is_leader() or public.portal_role_level(target_role)=0 or
    public.portal_role_level(target_role) >= public.portal_role_level(actor_role) then
  raise exception 'Role assignment is not permitted' using errcode='42501';
 end if;
 update public.portal_accounts set role=target_role where user_id=target_user and user_id is distinct from actor
  and public.portal_role_level(role) < public.portal_role_level(actor_role)
  and exists (select 1 from auth.users where id=target_user and confirmed_at is not null);
 if not found then raise exception 'Account not found or role cannot be edited' using errcode='42501'; end if;
end;
$$;

CREATE OR REPLACE FUNCTION public.portal_role_directory()
 RETURNS TABLE(user_id uuid, staff_role text, game_name text, game_static text, game_rank text, discord_name text, discord_id text, last_sign_in timestamp with time zone)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select a.user_id,a.role,a.game_name,a.game_static,a.game_rank,
 left(coalesce(i.identity_data->>'full_name',i.identity_data->>'name',i.identity_data->>'preferred_username','Пользователь'),100),
 i.provider_id,u.last_sign_in_at
 from public.portal_accounts a join auth.users u on u.id=a.user_id
 left join lateral (select x.identity_data,x.provider_id from auth.identities x where x.user_id=u.id and x.provider='discord' order by x.created_at limit 1) i on true
 where u.confirmed_at is not null and ((select public.portal_is_leader()) or (select public.portal_can_set_first_chief()))
 order by a.role is not null, u.last_sign_in_at desc nulls last, a.user_id;
$function$;

CREATE OR REPLACE FUNCTION public.portal_change_staff_rank(target_user uuid, target_rank text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 actor uuid := auth.uid();
 actor_role text;
 prior jsonb;
begin
 select role into actor_role from public.portal_accounts where user_id=actor and role in ('chief_of_staff','deputy_chief_of_staff') for share;
 if not found then raise exception 'Rank editing is not permitted' using errcode='42501'; end if;
 if target_rank is null or target_rank not in ('Рядовой','Ефрейтор','Младший сержант','Сержант','Старший сержант','Старшина','Прапорщик','Старший прапорщик','Младший лейтенант','Лейтенант','Старший лейтенант','Капитан','Майор','Подполковник') then
  raise exception 'Invalid rank' using errcode='22023';
 end if;
 select jsonb_build_object('name',game_name,'rank',game_rank,'static',game_static,'position',game_position)
 into prior from public.portal_accounts
 where user_id=target_user and role is not null and (
  target_user=actor or public.portal_role_level(role) < public.portal_role_level(actor_role)
 ) for update;
 if not found then raise exception 'Rank editing is not permitted' using errcode='42501'; end if;
 if prior->>'rank'=target_rank then return; end if;
 update public.portal_accounts set game_rank=target_rank where user_id=target_user;
 insert into public.portal_profile_log(target_id,editor_id,previous_values,new_values)
 values(target_user,actor,prior,jsonb_set(prior,'{rank}',to_jsonb(target_rank)));
end;
$function$;

CREATE OR REPLACE FUNCTION public.portal_save_profile(target_user uuid, player_name text, player_rank text, player_static text, player_position text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
 actor uuid := auth.uid();
 prior jsonb;
 updated jsonb;
begin
 if actor is null or not exists (
  select 1 from public.portal_accounts where user_id = actor and role is not null
 ) or (target_user is distinct from actor and not public.portal_is_leader()) then
  raise exception 'Profile editing is not permitted' using errcode = '42501';
 end if;
 player_name := trim(coalesce(player_name, ''));
 player_rank := trim(coalesce(player_rank, ''));
 player_static := trim(coalesce(player_static, ''));
 player_position := trim(coalesce(player_position, ''));
 if char_length(player_name) not between 1 and 100 or
    char_length(player_rank) > 80 or
    char_length(player_static) not between 1 and 40 or char_length(player_position) > 100 then
  raise exception 'Invalid profile fields' using errcode = '22023';
 end if;
 select jsonb_build_object('name',game_name,'rank',game_rank,'static',game_static,'position',game_position)
 into prior from public.portal_accounts where user_id=target_user and role is not null
  and (target_user=actor or public.portal_role_level(role) <
    (select public.portal_role_level(a.role) from public.portal_accounts a where a.user_id=actor))
 for update;
 if not found then raise exception 'Profile not found'; end if;
 if target_user=actor and not public.portal_is_leader() then
  player_rank := prior->>'rank';
 end if;
 updated := jsonb_build_object('name',player_name,'rank',player_rank,'static',player_static,'position',player_position);
 if prior = updated then return; end if;
 update public.portal_accounts set game_name=player_name, game_rank=player_rank,
  game_static=player_static, game_position=player_position where user_id=target_user;
 insert into public.portal_profile_log(target_id,editor_id,previous_values,new_values) values (target_user,actor,prior,updated);
end;
$function$;

CREATE OR REPLACE FUNCTION public.portal_manage_profiles()
 RETURNS TABLE(user_id uuid, discord_name text, game_name text, game_rank text, game_static text, game_position text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select a.user_id, left(coalesce(nullif(trim(u.raw_user_meta_data->>'full_name'),''),
 nullif(trim(u.raw_user_meta_data->>'name'),''), nullif(trim(u.raw_user_meta_data->>'preferred_username'),''), 'Discord'),80),
 a.game_name,a.game_rank,a.game_static,a.game_position
 from public.portal_accounts a join auth.users u on u.id=a.user_id
 where a.role is not null and public.portal_is_leader()
 and (a.user_id=(select auth.uid()) or public.portal_role_level(a.role) <
      (select public.portal_role_level(actor.role) from public.portal_accounts actor where actor.user_id=(select auth.uid())))
 order by a.game_name,a.user_id;
$function$;

CREATE OR REPLACE FUNCTION public.portal_notify_report()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
begin
 insert into public.portal_notifications(recipient_id,kind,related_report_id)
 select user_id,new.kind,new.id from public.portal_accounts where role in ('chief_of_staff','deputy_chief_of_staff');
 return new;
end;
$function$;

CREATE OR REPLACE FUNCTION public.portal_staff_leadership()
 RETURNS TABLE(staff_role text, display_name text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select a.role, coalesce(nullif(trim(a.game_name),''), 'Имя и фамилия не указаны')
 from public.portal_accounts a
 where a.role in ('chief_of_staff','deputy_chief_of_staff')
 and exists(select 1 from public.portal_accounts viewer where viewer.user_id=(select auth.uid()) and viewer.role is not null)
 order by public.portal_role_level(a.role) desc, a.user_id;
$function$;

CREATE OR REPLACE FUNCTION public.portal_bonus_roster(start_date date, end_date date)
 RETURNS TABLE(employee_name text, submitted boolean, points bigint)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select coalesce(nullif(a.game_name,''),nullif(u.raw_user_meta_data->>'name',''),'Имя не указано'),
 r.id is not null,r.weekly_points
 from public.portal_accounts a join auth.users u on u.id=a.user_id
 left join lateral (
 select id,weekly_points from public.portal_reports
 where author_id=a.user_id and kind='weekly' and deleted_at is null
 and week_start=start_date and week_end=end_date
 order by created_at desc,id desc limit 1
 ) r on true
 where a.role in ('employee','senior_staff','deputy','commissioner')
 and (select public.portal_is_leader())
 order by a.game_name,a.user_id;
$function$;

CREATE OR REPLACE FUNCTION public.portal_bonus_statement_details(start_date date, end_date date)
 RETURNS TABLE(employee_name text, submitted boolean, points bigint, report_id uuid, review_status text, latest_status text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select coalesce(nullif(a.game_name,''),nullif(u.raw_user_meta_data->>'name',''),'Имя не указано'),
 r.id is not null,r.weekly_points,r.id,r.review_status,latest.review_status
 from public.portal_accounts a join auth.users u on u.id=a.user_id
 left join lateral (
 select id,weekly_points,review_status from public.portal_reports
 where author_id=a.user_id and kind='weekly' and deleted_at is null
 and week_start=start_date and week_end=end_date and review_status='approved'
 order by created_at desc,id desc limit 1
 ) r on true
 left join lateral (
 select x.review_status from public.portal_reports x
 where x.author_id=a.user_id and x.kind='weekly' and x.deleted_at is null
 and x.week_start=start_date and x.week_end=end_date
 order by x.created_at desc,x.id desc limit 1
 ) latest on true
 where a.role in ('employee','senior_staff','deputy','commissioner')
 and (select public.portal_is_leader())
 order by a.game_name,a.user_id;
$function$;

CREATE OR REPLACE FUNCTION public.portal_bonus_statement_for_export(start_date date, end_date date)
 RETURNS TABLE(employee_name text, submitted boolean, points bigint, report_id uuid, review_status text, latest_status text, employee_static text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select coalesce(nullif(a.game_name,''),nullif(u.raw_user_meta_data->>'name',''),'Имя не указано'),
 r.id is not null,r.weekly_points,r.id,r.review_status,latest.review_status,a.game_static
 from public.portal_accounts a join auth.users u on u.id=a.user_id
 left join lateral (
 select id,weekly_points,review_status from public.portal_reports
 where author_id=a.user_id and kind='weekly' and deleted_at is null
 and week_start=start_date and week_end=end_date and review_status='approved'
 order by created_at desc,id desc limit 1
 ) r on true
 left join lateral (
 select x.review_status from public.portal_reports x
 where x.author_id=a.user_id and x.kind='weekly' and x.deleted_at is null
 and x.week_start=start_date and x.week_end=end_date
 order by x.created_at desc,x.id desc limit 1
 ) latest on true
 where a.role in ('employee','senior_staff','deputy','commissioner')
 and (select public.portal_is_leader())
 order by a.game_name,a.user_id;
$function$;

CREATE OR REPLACE FUNCTION public.portal_bonus_statement_roster(start_date date, end_date date)
 RETURNS TABLE(employee_name text, submitted boolean, points bigint, report_id uuid, review_status text)
 LANGUAGE sql
 STABLE SECURITY DEFINER
 SET search_path TO ''
AS $function$
 select coalesce(nullif(a.game_name,''),nullif(u.raw_user_meta_data->>'name',''),'Имя не указано'),
 r.id is not null,r.weekly_points,r.id,r.review_status
 from public.portal_accounts a join auth.users u on u.id=a.user_id
 left join lateral (
 select id,weekly_points,review_status from public.portal_reports
 where author_id=a.user_id and kind='weekly' and deleted_at is null
 and week_start=start_date and week_end=end_date and review_status='approved'
 order by created_at desc,id desc limit 1
 ) r on true
 where a.role in ('employee','senior_staff','deputy','commissioner')
 and (select public.portal_is_leader())
 order by a.game_name,a.user_id;
$function$;

CREATE OR REPLACE FUNCTION public.portal_send_weekly_reminders(start_date date, recipients uuid[])
 RETURNS integer
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare sent integer;
begin
 if not public.portal_is_leader() then raise exception 'Access denied' using errcode='42501';end if;
 if start_date is null or extract(isodow from start_date)<>1 then raise exception 'Invalid week';end if;
 insert into public.portal_notifications(recipient_id,kind,reminder_week)
 select r.employee_id,'weekly_reminder',start_date
 from public.portal_weekly_submission_roster(start_date,start_date+6) r
 join public.portal_accounts a on a.user_id=r.employee_id
 where r.report_id is null and a.role in ('employee','senior_staff','deputy','commissioner') and r.employee_id=any(recipients)
 on conflict (recipient_id,reminder_week) where kind='weekly_reminder' do nothing;
 get diagnostics sent = row_count;
 return sent;
end;
$function$;
