-- Immutable, admin-only saved SvS scouting datasets.
create table public.svs_scout_snapshots (
  id uuid primary key default gen_random_uuid(),
  created_by uuid not null default auth.uid(),
  created_at timestamptz not null default now(),
  enemy_state integer not null check (enemy_state between 1 and 999999 and enemy_state <> 3915),
  label text not null check (length(btrim(label)) between 1 and 100),
  dataset jsonb not null,
  record_count integer generated always as (case when jsonb_typeof(dataset->'records')='array' then jsonb_array_length(dataset->'records') else 0 end) stored,
  constraint svs_scout_dataset_shape check (
    coalesce(jsonb_typeof(dataset)='object' and dataset->>'format'='state3915.svs-scout.v1'
      and dataset->'homeState'=to_jsonb(3915) and dataset->'enemyState'=to_jsonb(enemy_state)
      and jsonb_typeof(dataset->'records')='array'
      and jsonb_typeof(dataset->'collectedAt')='string',false)
  ),
  constraint svs_scout_dataset_bounds check (record_count between 1 and 500 and octet_length(dataset::text) <= 5000000)
);
create index svs_scout_snapshots_enemy_created_idx on public.svs_scout_snapshots(enemy_state,created_at desc,id);
alter table public.svs_scout_snapshots enable row level security;
alter table public.svs_scout_snapshots force row level security;
revoke all on public.svs_scout_snapshots from public, anon, authenticated, service_role;
grant select on public.svs_scout_snapshots to authenticated;
grant insert (enemy_state,label,dataset) on public.svs_scout_snapshots to authenticated;
create policy svs_scout_snapshots_read on public.svs_scout_snapshots for select to authenticated
using (
  (select private.is_admin()) and exists (
    select 1 from public.core_profiles p
    where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password
  )
);
create policy svs_scout_snapshots_insert on public.svs_scout_snapshots for insert to authenticated
with check (
  created_by=(select auth.uid()) and (select private.is_admin()) and exists (
    select 1 from public.core_profiles p
    where p.user_id=(select auth.uid()) and p.account_status='active' and not p.must_change_password
  )
);
comment on table public.svs_scout_snapshots is 'Immutable user-collected Whiteout Stats scouting snapshots. Accessible only to active owner/site admins with no password reset pending. No public grants.';
