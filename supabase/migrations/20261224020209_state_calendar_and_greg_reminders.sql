-- State-wide calendar only; never imports private alliance data.
create table public.state_calendar_events (
 id uuid primary key default gen_random_uuid(),
 title text not null check (length(btrim(title)) between 1 and 100),
 category text not null default 'Other' check (category in ('Battle','State event','Registration','Transfer','Meeting','Other')),
 starts_at timestamptz not null, ends_at timestamptz,
 registration_closes_at timestamptz,
 repeat_every_days int not null default 0 check (repeat_every_days in (0,1,2,7,14,28)),
 repeat_until timestamptz,
 details text not null default '' check (length(details)<=2000),
 signup_url text check (signup_url is null or signup_url ~ '^https://discord\.com/channels/[0-9]+/[0-9]+/[0-9]+$'),
 reminder_minutes int[] not null default '{}' check (reminder_minutes <@ array[0,15,30,60] and array_position(reminder_minutes,null) is null and cardinality(reminder_minutes)<=4),
 created_at timestamptz not null default now(),
 check(ends_at is null or ends_at>=starts_at),
 check(registration_closes_at is null or registration_closes_at<=starts_at),
 check((repeat_every_days=0 and repeat_until is null) or (repeat_every_days>0 and repeat_until>=starts_at and repeat_until<=starts_at+interval '366 days'))
);
create table public.state_calendar_svs_reminders (
 source_key text primary key check (source_key ~ '^svs:[0-9a-f-]{36}:(prep|battle)$|^svsday:[0-9a-f-]{36}$'),
 reminder_minutes int[] not null default '{}' check (reminder_minutes <@ array[0,15,30,60] and array_position(reminder_minutes,null) is null and cardinality(reminder_minutes)<=4)
);
alter table public.state_calendar_events enable row level security;
alter table public.state_calendar_events force row level security;
revoke all on public.state_calendar_events from public,anon,authenticated,service_role;
grant select,insert,update,delete on public.state_calendar_events to authenticated;
create policy calendar_read on public.state_calendar_events for select to authenticated using (((select private.is_member()) or (select private.is_admin())) and exists (select 1 from public.core_profiles p where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password));
create policy calendar_insert on public.state_calendar_events for insert to authenticated with check ((select private.is_admin()) and exists (select 1 from public.core_profiles p where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password));
create policy calendar_update on public.state_calendar_events for update to authenticated using ((select private.is_admin()) and exists (select 1 from public.core_profiles p where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password)) with check ((select private.is_admin()) and exists (select 1 from public.core_profiles p where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password));
create policy calendar_delete on public.state_calendar_events for delete to authenticated using ((select private.is_admin()) and exists (select 1 from public.core_profiles p where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password));
alter table public.state_calendar_svs_reminders enable row level security;
alter table public.state_calendar_svs_reminders force row level security;
revoke all on public.state_calendar_svs_reminders from public,anon,authenticated,service_role;
grant select,insert,update,delete on public.state_calendar_svs_reminders to authenticated;
create policy calendar_read on public.state_calendar_svs_reminders for select to authenticated using (((select private.is_member()) or (select private.is_admin())) and exists (select 1 from public.core_profiles p where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password));
create policy calendar_insert on public.state_calendar_svs_reminders for insert to authenticated with check ((select private.is_admin()) and exists (select 1 from public.core_profiles p where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password));
create policy calendar_update on public.state_calendar_svs_reminders for update to authenticated using ((select private.is_admin()) and exists (select 1 from public.core_profiles p where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password)) with check ((select private.is_admin()) and exists (select 1 from public.core_profiles p where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password));
create policy calendar_delete on public.state_calendar_svs_reminders for delete to authenticated using ((select private.is_admin()) and exists (select 1 from public.core_profiles p where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password));
create table private.state_calendar_greg_pair (
 singleton boolean primary key default true check(singleton),
 token_hash text not null check(token_hash ~ '^[0-9a-f]{64}$'),
 paired_at timestamptz not null default now(),last_poll timestamptz
);
alter table private.state_calendar_greg_pair enable row level security;
revoke all on private.state_calendar_greg_pair from public,anon,authenticated,service_role;
create function public.state_calendar_pair_greg(p_token_hash text) returns boolean
language plpgsql security definer set search_path='' as $$
begin
 if not (select private.is_owner_uid(auth.uid())) or not exists(select 1 from public.core_profiles where user_id=auth.uid() and account_status='active' and not must_change_password) then
   raise exception 'Owner only' using errcode='42501';
 end if;
 if p_token_hash is null or p_token_hash !~ '^[0-9a-f]{64}$' then raise exception 'Invalid pairing digest'; end if;
 insert into private.state_calendar_greg_pair(singleton,token_hash) values(true,p_token_hash)
 on conflict(singleton) do update set token_hash=excluded.token_hash,paired_at=now(),last_poll=null;
 return true;
end $$;
revoke all on function public.state_calendar_pair_greg(text) from public,anon,authenticated,service_role;
grant execute on function public.state_calendar_pair_greg(text) to authenticated;
create function public.state_calendar_greg_status() returns jsonb
language plpgsql stable security definer set search_path='' as $$
begin
 if not ((select private.is_admin()) and exists (select 1 from public.core_profiles p where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password)) then raise exception 'Admin only' using errcode='42501'; end if;
 return coalesce((select jsonb_build_object('paired',true,'last_poll',last_poll) from private.state_calendar_greg_pair),jsonb_build_object('paired',false,'last_poll',null));
end $$;
revoke all on function public.state_calendar_greg_status() from public,anon,authenticated,service_role;
grant execute on function public.state_calendar_greg_status() to authenticated;
-- Narrow token-gated bot endpoint: due state-wide titles + dates only, no user, alliance or signup data.
create function public.state_calendar_greg_due(p_token text) returns jsonb
language plpgsql security definer set search_path='' as $$
declare n timestamptz := now(); output jsonb;
begin
 if p_token is null or p_token !~ '^[0-9a-f]{64}$' or not exists(
   select 1 from private.state_calendar_greg_pair where token_hash=encode(extensions.digest(p_token,'sha256'),'hex')
 ) then raise exception 'Invalid calendar pairing' using errcode='42501'; end if;
 update private.state_calendar_greg_pair set last_poll=n where singleton and (last_poll is null or last_poll<n-interval '30 seconds');
 with occurrences as (
  select 'custom:'||e.id::text as k,e.title,e.starts_at+make_interval(days=>g.d) as start_at,e.reminder_minutes as offsets
  from public.state_calendar_events e
  cross join lateral generate_series(0,case when e.repeat_every_days=0 then 0 else floor(extract(epoch from (e.repeat_until-e.starts_at))/86400)::int end,greatest(1,e.repeat_every_days)) g(d)
  where cardinality(e.reminder_minutes)>0
  union all
  select s.k,s.title,s.start_at,r.reminder_minutes
  from (
    select 'svs:'||id||':prep' k,title||' — Prep starts' title,prep_starts_at start_at from public.svs_events where status in ('scheduled','active')
    union all select 'svs:'||id||':battle',title||' — Battle starts',battle_starts_at from public.svs_events where status in ('scheduled','active')
    union all select 'svsday:'||d.id,e.title||' — Day '||d.day_number||': '||d.title,d.starts_at from public.svs_event_days d join public.svs_events e on e.id=d.event_id where e.status in ('scheduled','active')
  ) s join public.state_calendar_svs_reminders r on r.source_key=s.k
 ),
 due as (
  select distinct k,title,start_at,m as minutes_before from occurrences cross join lateral unnest(offsets) m
  where start_at-make_interval(mins=>m) between n-interval '2 minutes' and n and (m=0 or start_at>n)
 )
 select coalesce(jsonb_agg(jsonb_build_object('key',k||':'||extract(epoch from start_at)::bigint||':'||minutes_before,'title',left(title,150),'starts_at',start_at,'minutes_before',minutes_before) order by start_at,k,minutes_before),'[]'::jsonb) into output from due;
 return output;
end $$;
revoke all on function public.state_calendar_greg_due(text) from public,anon,authenticated,service_role;
grant execute on function public.state_calendar_greg_due(text) to anon;
