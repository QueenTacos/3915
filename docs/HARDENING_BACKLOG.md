# Hardening backlog (not part of the Phase 1/2 release)

## 1. Version check on members' direct saves is cooperative
- **Where:** direct table updates protected by `private.bump_version()` — e.g.
  `svs_bags`, `svs_battle_signups`, `core_state_settings` (and earlier tables
  that use the same foundation trigger).
- **Behaviour:** the trigger rejects a *different* version, but an update that
  omits the `version` column keeps the old value and is accepted. The website
  always sends the version, so normal use is protected.
- **Exposure:** only someone bypassing the website with their own session, and
  only on rows RLS already lets them change (their own bag/signup; admins on
  settings). Administrator actions on other people's data and all schedule
  changes go through functions that require the version, including the
  null-version case (tests P2-13a–d).
- **Possible fix (future, needs approval):** require the version explicitly,
  e.g. move these writes into functions with a mandatory `p_expected_version`,
  or add a per-request "version supplied" marker checked by the trigger.
