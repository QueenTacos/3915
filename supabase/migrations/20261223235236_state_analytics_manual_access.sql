create table public.state_analytics_access (
  user_id uuid primary key references public.core_profiles(user_id) on delete cascade,
  granted_at timestamptz not null default now()
);
alter table public.state_analytics_access enable row level security;
revoke all on public.state_analytics_access from public, anon, authenticated, service_role;
grant select, delete on public.state_analytics_access to authenticated;
grant insert (user_id) on public.state_analytics_access to authenticated;
create policy analytics_read on public.state_analytics_access for select to authenticated
using (private.is_owner() or (user_id = (select auth.uid()) and exists (
  select 1 from public.core_profiles p where p.user_id = (select auth.uid())
    and p.account_status = 'active' and p.account_class = 'state_member' and not p.must_change_password)));
create policy analytics_grant on public.state_analytics_access for insert to authenticated
with check (private.is_owner() and exists (
  select 1 from public.core_profiles p where p.user_id = state_analytics_access.user_id
    and p.account_status = 'active' and p.account_class = 'state_member'));
create policy analytics_revoke on public.state_analytics_access for delete to authenticated
using (private.is_owner());