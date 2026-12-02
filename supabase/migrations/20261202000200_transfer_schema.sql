-- =============================================================================
-- State 3915 — Migration 2: Transfer Management tables and constraints
-- Requirements: Transfer Management plan Revision 3, as amended by Revision 5
-- (no applicant accounts or editing; calculated power cap / passes eligibility).
-- DRAFT FOR APPROVAL.
-- =============================================================================

create type public.transfer_cycle_status      as enum ('draft', 'active', 'closed', 'archived');
create type public.transfer_group_status      as enum ('pending', 'approved', 'rejected', 'closed');
create type public.transfer_leader_type       as enum ('primary', 'additional');
create type public.transfer_leader_status     as enum ('pending', 'active', 'revoked');
create type public.transfer_submission_source as enum ('public_form', 'group_link', 'leader_add', 'leader_upload',
  'admin_add', 'admin_upload');
create type public.transfer_app_status        as enum ('submitted', 'under_review', 'action_required',
  'power_reduction_required', 'passes_required', 'special_invite_required', 'approved', 'waitlisted',
  'invitation_sent', 'transferred', 'denied', 'withdrawn');
create type public.transfer_invite_type       as enum ('regular', 'special');
create type public.transfer_invite_status     as enum ('requested', 'approved', 'reserved', 'sent', 'used',
  'revoked', 'expired', 'released');

create table public.transfer_furnace_levels (
  code       text primary key check (code ~ '^(F|FC)[0-9]{1,2}$'),
  label      text not null,
  sort_order int  not null unique
);
insert into public.transfer_furnace_levels (code, label, sort_order)
  select 'F' || n, 'Furnace ' || n, n from generate_series(1, 30) n
  union all
  select 'FC' || n, 'Fire Crystal ' || n, 30 + n from generate_series(1, 10) n;

create table public.transfer_cycles (
  id                      uuid primary key default gen_random_uuid(),
  name                    text not null check (char_length(name) between 1 and 80),
  code                    text not null unique check (code ~ '^[A-Z0-9]{2,10}$'),   -- used in application references, e.g. DEC26-0042
  destination_state       int  not null default 3915 check (destination_state > 0),
  status                  public.transfer_cycle_status not null default 'draft',
  next_application_number int  not null default 1 check (next_application_number >= 1),
  created_at              timestamptz not null default now(),
  created_by              uuid,
  closed_at               timestamptz,
  archived_at             timestamptz,
  updated_at              timestamptz not null default now(),
  updated_by              uuid,
  version                 int not null default 1
);
create unique index transfer_one_active_cycle on public.transfer_cycles ((true)) where status = 'active';

create table public.transfer_settings (
  cycle_id                      uuid primary key references public.transfer_cycles(id) on delete restrict,
  power_cap_millions            numeric(8,2) check (power_cap_millions >= 0),
  max_incoming                  int check (max_incoming >= 0),
  max_regular_invites           int not null default 0 check (max_regular_invites >= 0),
  max_special_invites           int not null default 0 check (max_special_invites >= 0),
  opens_at                      timestamptz,
  closes_at                     timestamptz,
  application_deadline          timestamptz,
  max_furnace_code              text references public.transfer_furnace_levels(code),
  accepting_applications        boolean not null default false,
  accepting_group_registrations boolean not null default false,
  leader_edits_enabled          boolean not null default true,
  admin_processing_enabled      boolean not null default true,
  -- Public submission limits (enforced in the database, per hashed client address and overall)
  public_limit_per_ip_hour      int not null default 5   check (public_limit_per_ip_hour between 1 and 100),
  public_limit_per_10min        int not null default 60  check (public_limit_per_10min between 1 and 10000),
  updated_at                    timestamptz not null default now(),
  updated_by                    uuid,
  version                       int not null default 1,
  check (closes_at is null or opens_at is null or closes_at > opens_at)
);

create table public.transfer_groups (
  id                    uuid primary key default gen_random_uuid(),
  cycle_id              uuid not null references public.transfer_cycles(id) on delete restrict,
  name                  text not null check (char_length(btrim(name)) between 1 and 60),
  original_state        int  not null check (original_state between 1 and 99999),
  original_alliance_tag text check (char_length(original_alliance_tag) <= 10),
  contact_info          text check (char_length(contact_info) <= 200),
  approval_status       public.transfer_group_status not null default 'pending',
  registered_at         timestamptz not null default now(),
  registered_by         uuid not null,
  decided_at            timestamptz,
  decided_by            uuid,
  updated_at            timestamptz not null default now(),
  updated_by            uuid,
  version               int not null default 1,
  unique (cycle_id, id)
);
create unique index transfer_groups_name_uq on public.transfer_groups (cycle_id, lower(btrim(name)));

create table public.transfer_group_links (
  group_id   uuid primary key references public.transfer_groups(id) on delete restrict,
  token      text not null unique default encode(extensions.gen_random_bytes(32), 'hex'),
  rotated_at timestamptz not null default now(),
  rotated_by uuid
);

create table public.transfer_group_leaders (
  group_id     uuid not null references public.transfer_groups(id) on delete restrict,
  user_id      uuid not null references public.core_profiles(user_id) on delete restrict,
  leader_type  public.transfer_leader_type not null,
  status       public.transfer_leader_status not null default 'pending',
  requested_at timestamptz not null default now(),
  requested_by uuid not null,
  decided_at   timestamptz,
  decided_by   uuid,
  revoked_at   timestamptz,
  revoked_by   uuid,
  primary key (group_id, user_id)
);
create index transfer_leaders_user_idx on public.transfer_group_leaders (user_id, status);

create table public.transfer_alliances (
  id              uuid primary key default gen_random_uuid(),
  cycle_id        uuid not null references public.transfer_cycles(id) on delete restrict,
  name            text not null check (char_length(name) between 1 and 40),
  tag             text not null check (char_length(tag) between 1 and 10),
  current_members int  not null default 0 check (current_members >= 0),
  max_capacity    int  not null default 100 check (max_capacity between 1 and 100),
  contact_person  text check (char_length(contact_person) <= 60),
  accepting       boolean not null default true,
  updated_at      timestamptz not null default now(),
  updated_by      uuid,
  version         int not null default 1,
  unique (cycle_id, id),
  check (current_members <= max_capacity)
);
create unique index transfer_alliances_tag_uq on public.transfer_alliances (cycle_id, lower(tag));

create table public.transfer_alliance_reservations (
  id          uuid primary key default gen_random_uuid(),
  cycle_id    uuid not null,
  alliance_id uuid not null,
  group_id    uuid,              -- null = general reservation for any incoming player
  spaces      int  not null check (spaces between 0 and 100),
  updated_at  timestamptz not null default now(),
  updated_by  uuid,
  version     int not null default 1,
  foreign key (cycle_id, alliance_id) references public.transfer_alliances(cycle_id, id) on delete restrict,
  foreign key (cycle_id, group_id)    references public.transfer_groups(cycle_id, id)    on delete restrict,
  unique nulls not distinct (alliance_id, group_id)
);

create table public.transfer_applications (
  id                   uuid primary key default gen_random_uuid(),
  cycle_id             uuid not null references public.transfer_cycles(id) on delete restrict,
  application_number   int  not null,
  created_at           timestamptz not null,
  created_by           uuid,
  ingame_name          text not null check (char_length(btrim(ingame_name)) between 1 and 40),
  player_id            text not null check (player_id ~ '^[0-9]{1,20}$'),
  player_id_corrected  boolean not null default false,
  origin_state         int  check (origin_state between 1 and 99999),
  furnace_level        text references public.transfer_furnace_levels(code),
  power_millions       numeric(8,2) check (power_millions >= 0),
  passes_owned         int  check (passes_owned between 0 and 100000),
  passes_required      int  check (passes_required between 0 and 100000),
  -- "Can/Does Meet Power Cap?" and "Enough Passes?" are CALCULATED (view
  -- transfer_application_readiness), never stored or editable.
  applied_alliance_id  uuid,
  assigned_alliance_id uuid,
  contact_person       text check (char_length(contact_person) <= 60),
  group_id             uuid,
  status               public.transfer_app_status not null default 'submitted',
  submission_source    public.transfer_submission_source not null,
  transferred_at       timestamptz,
  members_counted_at   timestamptz,
  withdrawn_at         timestamptz,
  updated_at           timestamptz not null default now(),
  updated_by           uuid,
  version              int not null default 1,
  unique (cycle_id, id),
  unique (cycle_id, application_number),
  unique (cycle_id, player_id),
  foreign key (cycle_id, group_id)             references public.transfer_groups(cycle_id, id)    on delete restrict,
  foreign key (cycle_id, applied_alliance_id)  references public.transfer_alliances(cycle_id, id) on delete restrict,
  foreign key (cycle_id, assigned_alliance_id) references public.transfer_alliances(cycle_id, id) on delete restrict
);
create index transfer_apps_group_idx    on public.transfer_applications (group_id);
create index transfer_apps_assigned_idx on public.transfer_applications (assigned_alliance_id);
create index transfer_apps_player_idx   on public.transfer_applications (player_id);

-- Public submission log for rate limiting. Holds only a salted hash of the
-- client address (never the address itself). No API role can read it.
create table public.transfer_submission_log (
  id         bigint generated always as identity primary key,
  cycle_id   uuid not null references public.transfer_cycles(id) on delete restrict,
  ip_hash    text not null check (char_length(ip_hash) between 16 and 128),
  created_at timestamptz not null default now()
);
create index transfer_submission_log_ip_idx on public.transfer_submission_log (ip_hash, created_at desc);
create index transfer_submission_log_time_idx on public.transfer_submission_log (created_at desc);

create table public.transfer_invitation_allocations (
  id                uuid primary key default gen_random_uuid(),
  cycle_id          uuid not null,
  application_id    uuid not null,
  invite_type       public.transfer_invite_type not null,
  status            public.transfer_invite_status not null default 'requested',
  needs_review      boolean not null default false,
  created_at        timestamptz not null default now(),
  created_by        uuid,
  status_changed_at timestamptz not null default now(),
  status_changed_by uuid,
  reason            text,
  updated_at        timestamptz not null default now(),
  updated_by        uuid,
  version           int not null default 1,
  foreign key (cycle_id, application_id) references public.transfer_applications(cycle_id, id) on delete restrict
);
-- One ACTIVE allocation per application; history rows never block a new one.
create unique index transfer_one_active_invite on public.transfer_invitation_allocations (application_id)
  where status in ('requested', 'approved', 'reserved', 'sent', 'used');

create table public.transfer_admin_notes (
  id             uuid primary key default gen_random_uuid(),
  cycle_id       uuid not null,
  application_id uuid not null,
  body           text not null check (char_length(btrim(body)) between 1 and 5000),
  created_at     timestamptz not null default now(),
  created_by     uuid,
  updated_at     timestamptz not null default now(),
  updated_by     uuid,
  version        int not null default 1,
  foreign key (cycle_id, application_id) references public.transfer_applications(cycle_id, id) on delete restrict
);
create index transfer_notes_app_idx on public.transfer_admin_notes (application_id);
