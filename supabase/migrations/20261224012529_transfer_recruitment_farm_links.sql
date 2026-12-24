-- Persistent, manually confirmed farm/main connections; no application status changes.
create table public.transfer_farm_links (
  farm_player_id text primary key check (farm_player_id ~ '^[1-9][0-9]*$'),
  main_player_id text not null check (main_player_id ~ '^[1-9][0-9]*$'),
  created_by uuid not null default auth.uid(),
  created_at timestamptz not null default now(),
  check (farm_player_id <> main_player_id)
);
create index transfer_farm_links_main_idx on public.transfer_farm_links(main_player_id);
alter table public.transfer_farm_links enable row level security;
alter table public.transfer_farm_links force row level security;
revoke all on public.transfer_farm_links from public, anon, authenticated, service_role;
grant select, delete on public.transfer_farm_links to authenticated;
grant insert(farm_player_id,main_player_id) on public.transfer_farm_links to authenticated;
create policy transfer_farm_links_read on public.transfer_farm_links for select to authenticated using (
  (select private.is_admin()) and exists (select 1 from public.core_profiles p where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password)
);
create policy transfer_farm_links_add on public.transfer_farm_links for insert to authenticated with check (
  created_by=(select auth.uid()) and (select private.is_admin()) and exists (select 1 from public.core_profiles p where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password)
);
create policy transfer_farm_links_remove on public.transfer_farm_links for delete to authenticated using (
  (select private.is_admin()) and exists (select 1 from public.core_profiles p where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password)
);
create function private.validate_transfer_farm_link() returns trigger
language plpgsql security invoker set search_path='' as $$
begin
  if not private.is_admin() then raise exception 'Admin access required' using errcode='42501'; end if;
  perform pg_catalog.pg_advisory_xact_lock(3915, 7241);
  if exists (select 1 from public.transfer_farm_links where farm_player_id=new.main_player_id or main_player_id=new.farm_player_id) then
    raise exception 'An account cannot be both a farm and a main.';
  end if;
  if not exists (select 1 from public.transfer_applications where ltrim(player_id,'0')=new.farm_player_id)
    or not exists (select 1 from public.transfer_applications where ltrim(player_id,'0')=new.main_player_id) then
    raise exception 'Both Gamer IDs must belong to existing transfer applicants.';
  end if;
  return new;
end $$;
revoke all on function private.validate_transfer_farm_link() from public, anon, authenticated, service_role;
create trigger validate_transfer_farm_link before insert on public.transfer_farm_links for each row execute function private.validate_transfer_farm_link();
