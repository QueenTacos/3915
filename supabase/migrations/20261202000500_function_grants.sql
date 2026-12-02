-- =============================================================================
-- State 3915 — Migration 5: function privileges (applied last)
-- Supabase grants EXECUTE on new public functions to anon, authenticated and
-- service_role by default. This file removes that from EVERY State 3915
-- function, then grants each one only to the role that needs it.
-- DRAFT FOR APPROVAL.
-- =============================================================================
do $$
declare f record;
begin
  for f in
    select p.oid::regprocedure as sig from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and (p.proname like 'core\_%' or p.proname like 'transfer\_%' or p.proname like 'svs\_%')
  loop
    execute format('revoke execute on function %s from public, anon, authenticated, service_role', f.sig);
  end loop;
end $$;

-- Visitors (no account): public information and the group-link name lookup.
grant execute on function
  public.core_public_config(),
  public.transfer_public_info(),
  public.transfer_resolve_group_link(text)
  to anon, authenticated;

-- Edge Functions only (service role): public submission, password reset, Gamer ID correction.
grant execute on function
  public.transfer_svc_submit_application(jsonb, text, text),
  public.core_svc_authorize_password_reset(uuid, uuid),
  public.core_svc_authorize_gamer_id_correction(uuid, uuid, text, text)
  to service_role;

-- Signed-in users. Each function checks Owner / administrator / leader itself.
grant execute on function
  -- Owner only (checked inside)
  public.core_find_account(text), public.core_appoint_admin(uuid, text),
  public.core_suspend_admin(uuid, text), public.core_reinstate_admin(uuid, text), public.core_revoke_admin(uuid, text),
  public.core_list_admins(), public.core_set_registration_open(boolean),
  -- Administrators (checked inside; never on other admins or the Owner)
  public.core_touch_activity(),
  public.core_decide_member(uuid, boolean, int, uuid, text),
  public.core_set_member_alliance(uuid, uuid, int, text),
  public.core_reclassify_account(uuid, public.core_account_class, int, text),
  public.core_set_account_status(uuid, public.core_account_status, int, text),
  public.core_admin_update_profile(uuid, int, text, int, text, text),
  -- Any signed-in user, about themselves
  public.core_clear_password_change_flag(),
  -- Transfer: leaders (own group) and administrators
  public.transfer_register_group(text, int, text, text),
  public.transfer_request_leader(uuid, text),
  public.transfer_rotate_group_link(uuid),
  public.transfer_bulk_upload(uuid, jsonb, uuid, boolean),
  public.transfer_group_summary(uuid),
  public.transfer_log_export(uuid, text, int, boolean, uuid),
  -- Transfer: administrators
  public.transfer_decide_group(uuid, int, public.transfer_group_status, text),
  public.transfer_decide_leader(uuid, uuid, text, text),
  public.transfer_assign_alliance(jsonb, uuid, boolean, text),
  public.transfer_set_status(jsonb, public.transfer_app_status, boolean, text),
  public.transfer_complete_transfers(jsonb, boolean, text),
  public.transfer_move_group(jsonb, uuid, boolean, text),
  public.transfer_correct_player_id(uuid, int, text, text),
  public.transfer_save_alliance(uuid, uuid, int, text, text, int, int, text, boolean, text),
  public.transfer_set_reservation(uuid, uuid, int, text),
  public.transfer_alliance_overview(uuid),
  public.transfer_invitation_action(jsonb, text, public.transfer_invite_type, boolean, text),
  public.transfer_create_cycle(text, text, int, uuid),
  public.transfer_update_settings(uuid, int, jsonb, text),
  public.transfer_set_cycle_status(uuid, int, public.transfer_cycle_status, text),
  public.transfer_admin_summary(uuid),
  -- SVS
  public.svs_admin_set_score(uuid, uuid, int, bigint, int, text),
  public.svs_admin_set_bag_item(uuid, text, numeric, int, text),
  public.svs_admin_set_bag_note(uuid, text, int, text),
  public.svs_projected_points(uuid, uuid)
  to authenticated;
