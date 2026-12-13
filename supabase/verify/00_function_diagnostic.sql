-- =============================================================================
-- State 3915 — function fingerprint diagnostic (READ-ONLY).
-- Compares every public/private function with the approved migrations
-- (20261202000100–600) one by one. Lists only functions that differ, then a
-- summary. Classification:
--   LINE ENDINGS ONLY  – identical once Windows line endings (CR) are removed
--   WHITESPACE ONLY    – identical once all spaces/tabs/newlines are ignored
--   CODE DIFFERS       – real difference in the function body
--   SECURITY DIFFERS   – SECURITY DEFINER flag or search_path setting differs
--   MISSING / EXTRA    – function absent, or present but not in the migrations
-- =============================================================================
with expected(nsp, name, args, secdef, md5_raw, md5_no_cr, md5_no_ws, config) as (values
    ('private', 'alliance_capacity', 'p_alliance uuid', true, '32fd37bfa78b9ababb15c96b59a374b9', '32fd37bfa78b9ababb15c96b59a374b9', '97ca8fa2a6caa13735c569cd8f697e57', '{"search_path=\"\""}'),
    ('private', 'app_invitation_stage', 'p_app uuid', true, 'b07791adc991e9689b255403f307f144', 'b07791adc991e9689b255403f307f144', '6515367fb74f59b2db2780c8affbc757', '{"search_path=\"\""}'),
    ('private', 'assert_cycle_writable', 'p_cycle uuid', true, 'e659141e805fa4d6607a6d3995b64b18', 'e659141e805fa4d6607a6d3995b64b18', 'f27fe668d701a843a2aaa8cf4879276c', '{"search_path=\"\""}'),
    ('private', 'audit', 'p_module text, p_entity_type text, p_entity_id text, p_action text, p_field text, p_old jsonb, p_new jsonb, p_reason text, p_visibility text, p_cycle_id uuid, p_application_id uuid, p_actor uuid, p_affected_user uuid', true, '37707e2790150c421cd66db9417875ea', '37707e2790150c421cd66db9417875ea', '80bd6cd57a1129c94190380baa52fe24', '{"search_path=\"\""}'),
    ('private', 'audit_log_guard', '', false, '1204d787a15623772bb10957d1d7b764', '1204d787a15623772bb10957d1d7b764', '442204f9adcfc5464cc2dc0f3a180dc0', ''),
    ('private', 'audit_row_changes', '', true, '7385c6d25d43a3d0dd1248c0ab66ef6e', '7385c6d25d43a3d0dd1248c0ab66ef6e', '20df04d3285bdb0dae3f7273892fd15f', '{"search_path=\"\""}'),
    ('private', 'bump_version', '', false, '2d8de37c6c5a474dd48f4e08ac22532c', '2d8de37c6c5a474dd48f4e08ac22532c', 'be08db82d798dfa69ec6293c14dfcc07', ''),
    ('private', 'can_act_on_account', 'p_actor uuid, p_target uuid', true, 'bcb950794f66b9e549e4c8fe70ba2a70', 'bcb950794f66b9e549e4c8fe70ba2a70', 'd04330c7d937e32719034cc985ca5f62', '{"search_path=\"\""}'),
    ('private', 'can_receive_topic', 'p_topic text', true, '71dedd5f927d7d6aaa5401ea2ef73983', '71dedd5f927d7d6aaa5401ea2ef73983', '363e669f783e578ac5acc7c91af3bd4b', '{"search_path=\"\""}'),
    ('private', 'capacity_snapshot', 'p_alliances uuid[]', true, '7f8ce4423fcaca6fe619b4fd455e15e7', '7f8ce4423fcaca6fe619b4fd455e15e7', 'e9b9dbaac49caded3a77b69e06720a91', '{"search_path=\"\""}'),
    ('private', 'change_admin_status', 'p_user_id uuid, p_from core_admin_status[], p_to core_admin_status, p_reason text', true, '71a66a009a927d47685b117131086a5b', '71a66a009a927d47685b117131086a5b', '9a9eec9b93dc3669f35021d7e3cfed87', '{"search_path=\"\""}'),
    ('private', 'check_alliance_capacity', 'p_alliance uuid', true, 'd6d989b3dcb5cdb645b0605b148edf9f', 'd6d989b3dcb5cdb645b0605b148edf9f', '5683723a8b26795c4bc0517ba694eac6', '{"search_path=\"\""}'),
    ('private', 'check_alliances', 'p_alliances uuid[]', true, '4914020608915a454911b0ebbbcee21b', '4914020608915a454911b0ebbbcee21b', 'faa4fb78d44e9c753a8495798758a010', '{"search_path=\"\""}'),
    ('private', 'check_cycle_incoming', 'p_cycle uuid', true, 'e2686bef70103065fa381ea10742e377', 'e2686bef70103065fa381ea10742e377', '8a5d2040934b914a5f6e2cf6c774778e', '{"search_path=\"\""}'),
    ('private', 'core_admins_guard', '', false, 'cc856852d1a6e1ec6daf4fe098f25eec', 'cc856852d1a6e1ec6daf4fe098f25eec', '58b798e44094d435a5325ed9b8ecabcd', ''),
    ('private', 'core_owner_guard', '', false, 'cc7248c53c6a3582e4fb94d0a1518790', 'cc7248c53c6a3582e4fb94d0a1518790', 'ce2e55e7c6db1284337c6b362c2d2929', ''),
    ('private', 'core_profiles_guard', '', false, 'a95e8e17b49a6c6aebe25d2c4dde06a0', 'a95e8e17b49a6c6aebe25d2c4dde06a0', 'b20b9a6d62b8ed122cad7431d69ff634', ''),
    ('private', 'core_site_settings_guard', '', false, '7e27591a2ccaa21ffdefbdafb643fe69', '7e27591a2ccaa21ffdefbdafb643fe69', '604d37b87ce697f26f4901f28294c74e', ''),
    ('private', 'cycle_power_cap', 'p_cycle uuid', true, '47e7f450edfb16c5e7f4e6817cffc0b3', '47e7f450edfb16c5e7f4e6817cffc0b3', 'e9f20cf6e51b413deef5eaaddd2f3161', '{"search_path=\"\""}'),
    ('private', 'cycle_status', 'p_cycle uuid', true, '1255d22cc8cae9b13013ea6bd43f82cc', '1255d22cc8cae9b13013ea6bd43f82cc', '0f6fa83dbf9c3fd34941cb8d5a4c1a3a', '{"search_path=\"\""}'),
    ('private', 'dry_run_marker', '', false, '17c904ec9145eedb74e8781e26c73919', '17c904ec9145eedb74e8781e26c73919', 'b318082900ef9a05e3abc1294911ffce', ''),
    ('private', 'fail', 'p_message text, p_code text', false, '72acaab11dac3c109b59e10bfd3b534f', '72acaab11dac3c109b59e10bfd3b534f', '311e2c7c1c351d66b768260f6e6af115', ''),
    ('private', 'group_cycle', 'p_group uuid', true, 'c9a2e812525647bd5b4a7e601f01575d', 'c9a2e812525647bd5b4a7e601f01575d', '6d8050cdfe9136c19b65127710a61508', '{"search_path=\"\""}'),
    ('private', 'handle_new_auth_user', '', true, 'd56040aec945d7a72ad6cb3219e9f39b', 'd56040aec945d7a72ad6cb3219e9f39b', '1ebd7215f8d16885a3a6c2bf6ecfbc7a', '{"search_path=\"\""}'),
    ('private', 'has_leader_row', 'p_group uuid', true, 'c47fe28f42d6efa22009b61831b79568', 'c47fe28f42d6efa22009b61831b79568', '8605ef60229f5741bf3f7cf2ddb41b7d', '{"search_path=\"\""}'),
    ('private', 'initialize_owner', 'p_user_id uuid, p_gamer_id text, p_ingame_name text, p_state integer', true, 'd294b8b62441b69110af92a11a46f221', 'd294b8b62441b69110af92a11a46f221', '42b58f08d1872772d8bef8601e7ee3e2', '{"search_path=\"\""}'),
    ('private', 'invite_slots_check', 'p_cycle uuid', true, '30853fd1ceae4b421ead1629fa92f636', '30853fd1ceae4b421ead1629fa92f636', '66df669fc45c1d05f70d7a300ccdb728', '{"search_path=\"\""}'),
    ('private', 'is_active_uid', 'p_uid uuid', true, 'e39d64a96dfbcf5a92d2ab85e145462e', 'e39d64a96dfbcf5a92d2ab85e145462e', '195251022dae9dbf6f1cbe3a6623ff5f', '{"search_path=\"\""}'),
    ('private', 'is_active_user', '', true, '3305f21a0207e95d010ccef7912eb19f', '3305f21a0207e95d010ccef7912eb19f', '6b8caf1241675dce2ad93b0190fb1c30', '{"search_path=\"\""}'),
    ('private', 'is_admin', '', true, 'd0b59836fb8484c48ad91cb247ffd430', 'd0b59836fb8484c48ad91cb247ffd430', 'f2fc78ce265524ef9f4fb7e521e16987', '{"search_path=\"\""}'),
    ('private', 'is_admin_uid', 'p_uid uuid', true, 'c314f75c117eeebfc2f1e51e58bff9bb', 'c314f75c117eeebfc2f1e51e58bff9bb', '2452706cdf9846e26fc3479a62388ed3', '{"search_path=\"\""}'),
    ('private', 'is_group_leader', 'p_group uuid', true, '1d3352459106a681736f0037108096e2', '1d3352459106a681736f0037108096e2', '9d0cd025b791bea2c95c7fa4c03b0156', '{"search_path=\"\""}'),
    ('private', 'is_member', '', true, '679783e2c2797c0b4e7ed4d5a1e115df', '679783e2c2797c0b4e7ed4d5a1e115df', '3ab7ddac14aa3837a0f7cb984fc97f2e', '{"search_path=\"\""}'),
    ('private', 'is_owner', '', true, '430a67f9723a641732214416e01c54dd', '430a67f9723a641732214416e01c54dd', 'ef339ef01a3ed108946921b54b6fce91', '{"search_path=\"\""}'),
    ('private', 'is_owner_uid', 'p_uid uuid', true, '734c29221b4eae9e18f6e4d6b9f0c5a9', '734c29221b4eae9e18f6e4d6b9f0c5a9', 'abf3d293471c301fb012d38cfa6ace9d', '{"search_path=\"\""}'),
    ('private', 'is_protected_account', 'p_target uuid', true, '7ed6855c2e5db7e25f7e8654924f34d7', '7ed6855c2e5db7e25f7e8654924f34d7', '3a8f6981bfc29fe1c9068d9ed347de95', '{"search_path=\"\""}'),
    ('private', 'items', 'p_items jsonb', false, 'de1c5d63c41494f3c8bda5b9cc4b810b', 'de1c5d63c41494f3c8bda5b9cc4b810b', '623a9cf332fb5b72bb54def4217fb845', ''),
    ('private', 'lock_applications', 'p_items jsonb', true, 'b600411188d92fb4dc46cd2f8d98f627', 'b600411188d92fb4dc46cd2f8d98f627', '612a4595daeac414a6ba6d71146b1792', '{"search_path=\"\""}'),
    ('private', 'lock_settings', 'p_cycle uuid', true, '3f75b73dd855987e121d62b1b637ddbf', '3f75b73dd855987e121d62b1b637ddbf', 'a31faae638ddc949c9872733f33fd961', '{"search_path=\"\""}'),
    ('private', 'my_alliance', '', true, 'cf10ee3f2d90dea3e08b2915e9d1da9c', 'cf10ee3f2d90dea3e08b2915e9d1da9c', 'd30f8a8774e1618a7d1c054f7345788f', '{"search_path=\"\""}'),
    ('private', 'new_batch', 'p_reason text', false, 'aa17e87a77440466ad7482a9cafb3c38', 'aa17e87a77440466ad7482a9cafb3c38', '0b0d7099991d59890548bd269a869e94', ''),
    ('private', 'next_application_number', 'p_cycle uuid', true, '9af1aa39e28a543893e97ab789a968a8', '9af1aa39e28a543893e97ab789a968a8', 'adcc27761aa6a39046fc9c7aab35a846', '{"search_path=\"\""}'),
    ('private', 'owner_recovery', 'p_reason text, p_reset_two_factor boolean', true, '87be6128600bfc61b990e693cb0579e3', '87be6128600bfc61b990e693cb0579e3', '6764130899363c526d5038f87af0881b', '{"search_path=\"\""}'),
    ('private', 'processing_allowed', 'p_cycle uuid', true, 'e835fc6d22e40676e7f8a42180444e65', 'e835fc6d22e40676e7f8a42180444e65', '991aaafb2808cd4999dc83a21102e989', '{"search_path=\"\""}'),
    ('private', 'readiness_counts', 'p_cycle uuid, p_group uuid', true, '3261689e8bb10659aced611b771a72c9', '3261689e8bb10659aced611b771a72c9', 'b8234bd54ad30564361234ca978014bf', '{"search_path=\"\""}'),
    ('private', 'reconcile_invitations', 'p_app_ids uuid[]', true, '5fe2d7e4b4afff8e3f0ffb358864195b', '5fe2d7e4b4afff8e3f0ffb358864195b', '658ef3e635015f80e3b2a4c19425df6a', '{"search_path=\"\""}'),
    ('private', 'require_account_action', 'p_target uuid', true, '30d3ddfd451d9a5ee985cc2af9cafc9b', '30d3ddfd451d9a5ee985cc2af9cafc9b', 'f50540530fb1fb4933208ac620c36410', '{"search_path=\"\""}'),
    ('private', 'require_admin_action', 'p_cycle uuid', true, '54b97419d4d84d2bc1ec8bdef76b86b9', '54b97419d4d84d2bc1ec8bdef76b86b9', '7973554b28231a611d21a109b25538d7', '{"search_path=\"\""}'),
    ('private', 'require_owner', '', true, 'a64879e9b309434158c0e23ca626e5ee', 'a64879e9b309434158c0e23ca626e5ee', 'ac4fe8a106a4c4d7140bc1d0cd41d8bb', '{"search_path=\"\""}'),
    ('private', 'require_reason', 'p_reason text', false, 'f65e3014c44a9cabab2353069b7d04f7', 'f65e3014c44a9cabab2353069b7d04f7', '82eaeaa4fdbd2d4a36c6fe8587cb3e8f', ''),
    ('private', 'role_label_uid', 'p_uid uuid', true, '8ac5cf54e52efac4ededbcb6a9bcbf6a', '8ac5cf54e52efac4ededbcb6a9bcbf6a', '11c52f25587b3e9f9049c3290b467a4b', '{"search_path=\"\""}'),
    ('private', 'set_context', 'p_reason text, p_batch uuid', false, '2b6badacd2d96fe52efd52b5290372e8', '2b6badacd2d96fe52efd52b5290372e8', 'd0a0a7ac99d5e0a3cfc478231959cc57', ''),
    ('private', 'set_login_domain', 'p_domain text', true, '23e6551712943a0d34bbbfbe397cb3fc', '23e6551712943a0d34bbbfbe397cb3fc', 'a6937059debed2d3306a189ce5c1dbe2', '{"search_path=\"\""}'),
    ('private', 'svs_audit', '', true, '37f8f62288d7c86117001d43144d1b5c', '37f8f62288d7c86117001d43144d1b5c', 'dce49e2fa2510a98540b592a0f3118b9', '{"search_path=\"\""}'),
    ('private', 'svs_bag_guard', '', false, 'b1f8c5f1e492e496f9408f0b2cea3cff', 'b1f8c5f1e492e496f9408f0b2cea3cff', 'd430cf604509ba88966ece2b9c66c291', ''),
    ('private', 'svs_bag_note_guard', '', false, 'f1172001ca9476ff4ef3555ecc5ea724', 'f1172001ca9476ff4ef3555ecc5ea724', 'd1126ab0dfd111192566ee9c51fe4a62', ''),
    ('private', 'svs_require_reason_for_other', 'p_owner uuid', false, '2b5beb91ffa1f887f7197cfa0db72a8a', '2b5beb91ffa1f887f7197cfa0db72a8a', '51c30a9edabf551201fddb76457cca27', ''),
    ('private', 'svs_score_guard', '', false, 'eff022d7b193797e930953fb8edf1bba', 'eff022d7b193797e930953fb8edf1bba', '0610a6222a2a4759ddebfa0f04cfcddd', ''),
    ('private', 'transfer_app_before_insert', '', false, '330f3f2549098c56d5e949aa3f4ac1db', '330f3f2549098c56d5e949aa3f4ac1db', 'f57d5a6089f4ab0595292039d3b13457', ''),
    ('private', 'transfer_app_guard', '', false, '6b8899b26b10f61a5f0952c3aacdfd36', '6b8899b26b10f61a5f0952c3aacdfd36', '8542bb61dc2e28e3b55f768c8509e26f', ''),
    ('private', 'transfer_audit', '', true, '15fb304debe1d29b1bf91dd4a55ce808', '15fb304debe1d29b1bf91dd4a55ce808', '6a6e4b4cb14d37ee9e5be1efab6d2f08', '{"search_path=\"\""}'),
    ('private', 'transfer_block_archived', '', false, 'f5c6820346cd75845543d8033adb4d0e', 'f5c6820346cd75845543d8033adb4d0e', 'b543a771a140bce6bcca01d653c70284', ''),
    ('private', 'transfer_broadcast', '', true, 'b1fed6ea51ed0ce33819f3f6eb3116a1', 'b1fed6ea51ed0ce33819f3f6eb3116a1', '09f850970929c2df23c4f8e4c5c59289', '{"search_path=\"\""}'),
    ('private', 'transfer_note_guard', '', false, 'ad0acc03a285043181c19c2808e0466e', 'ad0acc03a285043181c19c2808e0466e', '0b797ee2938c38345a9b3ee71466d114', ''),
    ('private', 'validate_player_fields', 'p jsonb, p_cycle uuid', true, '643a879cdd3f516d53269cba4ef346d1', '643a879cdd3f516d53269cba4ef346d1', '2dbabc2725f364f7d48dcd2915049ab2', '{"search_path=\"\""}'),
    ('public', 'core_admin_update_profile', 'p_user_id uuid, p_expected_version integer, p_ingame_name text, p_current_state integer, p_alliance_text text, p_reason text', true, '3d291f20d5fdfadad0645b12f62743b7', '3d291f20d5fdfadad0645b12f62743b7', '1401615f2e31b5dc936963b6b1abffd1', '{"search_path=\"\""}'),
    ('public', 'core_appoint_admin', 'p_user_id uuid, p_reason text', true, '93ea874dab430737fff4987dd9ff0bbd', '93ea874dab430737fff4987dd9ff0bbd', '1a14187be213ad8be686d843ddc2080e', '{"search_path=\"\""}'),
    ('public', 'core_clear_password_change_flag', '', true, 'd17f5e161d3a8a9288443813552ee2f9', 'd17f5e161d3a8a9288443813552ee2f9', '89a9b690984a393bbc8a79b4560fabf3', '{"search_path=\"\""}'),
    ('public', 'core_decide_member', 'p_user_id uuid, p_approve boolean, p_expected_version integer, p_alliance_id uuid, p_reason text', true, 'da55d297d86fbef5b12ddfe920e933d4', 'da55d297d86fbef5b12ddfe920e933d4', '56d78ceff1cf16dd2035935705459917', '{"search_path=\"\""}'),
    ('public', 'core_find_account', 'p_gamer_id text', true, '6543d0bf314c54a92e976b897e225960', '6543d0bf314c54a92e976b897e225960', '3e9f6b461ec2994a2f889c618a2752cd', '{"search_path=\"\""}'),
    ('public', 'core_list_admins', '', true, '44e3b50ae2e2cb93ee2260d57382690f', '44e3b50ae2e2cb93ee2260d57382690f', '7e21d4ef513fac07974676566a030479', '{"search_path=\"\""}'),
    ('public', 'core_public_config', '', true, 'd77b401c7aa116ba31c9b5211797e5e5', 'd77b401c7aa116ba31c9b5211797e5e5', 'e48d3d167928d94ae8dbe5d4b024ad94', '{"search_path=\"\""}'),
    ('public', 'core_reclassify_account', 'p_user_id uuid, p_class core_account_class, p_expected_version integer, p_reason text', true, '94f9948cc7fee2469b479459589a7579', '94f9948cc7fee2469b479459589a7579', 'a9e9baeedcd20e9aa1c9ecbd75e11063', '{"search_path=\"\""}'),
    ('public', 'core_reinstate_admin', 'p_user_id uuid, p_reason text', true, '3e79f628776b31b3fa5ec296bb991c31', '3e79f628776b31b3fa5ec296bb991c31', 'a5eba1bfeede3b41af9d02fa1f67bb34', '{"search_path=\"\""}'),
    ('public', 'core_revoke_admin', 'p_user_id uuid, p_reason text', true, 'ee791e83089872855e8b020def2c2963', 'ee791e83089872855e8b020def2c2963', 'c5ce1212e0e0a4b5d6afeb6143487948', '{"search_path=\"\""}'),
    ('public', 'core_set_account_status', 'p_user_id uuid, p_status core_account_status, p_expected_version integer, p_reason text', true, '08bb30c691351fd825016cba8801e93c', '08bb30c691351fd825016cba8801e93c', '18d600137b9f0d71196851e3acce1c45', '{"search_path=\"\""}'),
    ('public', 'core_set_member_alliance', 'p_user_id uuid, p_alliance_id uuid, p_expected_version integer, p_reason text', true, '618686c0bfb92842677555a77801eef2', '618686c0bfb92842677555a77801eef2', '8bc86d1c4eb26c9d665af11bc5e953ff', '{"search_path=\"\""}'),
    ('public', 'core_set_registration_open', 'p_open boolean', true, '4a936b986194b21936c94f4ddda9c8a1', '4a936b986194b21936c94f4ddda9c8a1', 'eabb0f246aeb0ab2b8afe965b9a9bb43', '{"search_path=\"\""}'),
    ('public', 'core_suspend_admin', 'p_user_id uuid, p_reason text', true, 'e4b2e3cde87e137af7100d7a047d52e1', 'e4b2e3cde87e137af7100d7a047d52e1', '3d241225ff69b728d71562de17430240', '{"search_path=\"\""}'),
    ('public', 'core_svc_authorize_gamer_id_correction', 'p_actor uuid, p_target uuid, p_new_gamer_id text, p_reason text', true, 'fddf6fc7788d0f60955c609596229789', 'fddf6fc7788d0f60955c609596229789', '260801089977218f718c84d71dc4df34', '{"search_path=\"\""}'),
    ('public', 'core_svc_authorize_password_reset', 'p_actor uuid, p_target uuid', true, 'a8549fc175803ce88ac23abcbb5e074a', 'a8549fc175803ce88ac23abcbb5e074a', 'd8cb7408100703af86d7450efecb1d6a', '{"search_path=\"\""}'),
    ('public', 'core_touch_activity', '', true, '939af46d35e48848165c9c8bcfe69886', '939af46d35e48848165c9c8bcfe69886', '7c45e301003aa495e93893c763803403', '{"search_path=\"\""}'),
    ('public', 'svs_admin_set_bag_item', 'p_user_id uuid, p_item_key text, p_quantity numeric, p_expected_version integer, p_reason text', true, '1afb272e0e2335437cda9567e4904506', '1afb272e0e2335437cda9567e4904506', '1f6694515720362e254173d666b2f766', '{"search_path=\"\""}'),
    ('public', 'svs_admin_set_bag_note', 'p_user_id uuid, p_note text, p_expected_version integer, p_reason text', true, '69bb718e0a300e043472609d5f384c17', '69bb718e0a300e043472609d5f384c17', 'fe3857143dae9e4abb049d2c34c50451', '{"search_path=\"\""}'),
    ('public', 'svs_admin_set_score', 'p_event_id uuid, p_user_id uuid, p_day_number integer, p_points bigint, p_expected_version integer, p_reason text', true, '295573763e50db98304c636c19581041', '295573763e50db98304c636c19581041', 'ee9c89e376a7f4d4f35d248fe11d119c', '{"search_path=\"\""}'),
    ('public', 'svs_projected_points', 'p_event_id uuid, p_user_id uuid', true, 'a72c26badae02702681d369a07598272', 'a72c26badae02702681d369a07598272', '08fcaf339d168f98bc088b4dd7d18f87', '{"search_path=\"\""}'),
    ('public', 'svs_scoreboard', 'p_event_id uuid', true, '79cbcdcd129f6a9a9127dde98ea32f67', '79cbcdcd129f6a9a9127dde98ea32f67', 'a7fa88649311bd19776c22e1419bf534', '{"search_path=\"\""}'),
    ('public', 'transfer_admin_summary', 'p_cycle_id uuid', true, '3aa2901ec25c06eeaf2185835edd27ac', '3aa2901ec25c06eeaf2185835edd27ac', '37194bb3b5fc22c02fa99a7ea2acef31', '{"search_path=\"\""}'),
    ('public', 'transfer_alliance_overview', 'p_cycle_id uuid', true, 'de9071612ccb14cfcbd5bc509206ae0b', 'de9071612ccb14cfcbd5bc509206ae0b', '9348c8e7693c529195ec4bb9337f18de', '{"search_path=\"\""}'),
    ('public', 'transfer_assign_alliance', 'p_items jsonb, p_alliance_id uuid, p_dry_run boolean, p_reason text', true, '9cd7a30fc50216ea14640aad6141f863', '9cd7a30fc50216ea14640aad6141f863', '2f981034d4835f551b5f7e15cdf72d8d', '{"search_path=\"\""}'),
    ('public', 'transfer_bulk_upload', 'p_group_id uuid, p_rows jsonb, p_cycle_id uuid, p_dry_run boolean', true, '5d8cfc4575e0d0f5dc38c5320d735025', '5d8cfc4575e0d0f5dc38c5320d735025', '3d308f510e68610f0cc9b92a6be4d01b', '{"search_path=\"\""}'),
    ('public', 'transfer_complete_transfers', 'p_items jsonb, p_dry_run boolean, p_reason text', true, '708afd1058f3b51d1d751de7736621c0', '708afd1058f3b51d1d751de7736621c0', '5186928fe9acf270b295f3e9941e1b2c', '{"search_path=\"\""}'),
    ('public', 'transfer_correct_player_id', 'p_application_id uuid, p_expected_version integer, p_new_player_id text, p_reason text', true, '313e4e8f20481f79040fe4f910ab05fe', '313e4e8f20481f79040fe4f910ab05fe', '164442874ab706577e6db79086c4a46b', '{"search_path=\"\""}'),
    ('public', 'transfer_create_cycle', 'p_name text, p_code text, p_destination_state integer, p_copy_alliances_from uuid', true, '6be10ce05f276bca8c1203a2fb701a55', '6be10ce05f276bca8c1203a2fb701a55', '9aabe22128475fc0c88f585b5f71d0fb', '{"search_path=\"\""}'),
    ('public', 'transfer_decide_group', 'p_group_id uuid, p_expected_version integer, p_status transfer_group_status, p_reason text', true, '6d419626c2ca077e1d9f62779cbe0213', '6d419626c2ca077e1d9f62779cbe0213', 'abaa08a7fc7267eee6c423e594fef1ae', '{"search_path=\"\""}'),
    ('public', 'transfer_decide_leader', 'p_group_id uuid, p_user_id uuid, p_action text, p_reason text', true, 'e07210e2307a8efb16102c0fca9fc601', 'e07210e2307a8efb16102c0fca9fc601', 'b7ff5b61bb7c251e5d06d727da1362d1', '{"search_path=\"\""}'),
    ('public', 'transfer_group_summary', 'p_group_id uuid', true, '8f16689564bc4acaa3a347265ffdec94', '8f16689564bc4acaa3a347265ffdec94', 'c5f309ae990547126e6bfdb720b2a368', '{"search_path=\"\""}'),
    ('public', 'transfer_invitation_action', 'p_items jsonb, p_action text, p_invite_type transfer_invite_type, p_dry_run boolean, p_reason text', true, '528861ca1ab632bd6b6ff87e6648eaac', '528861ca1ab632bd6b6ff87e6648eaac', '1aa5acf732926b0d0b65db94e6575914', '{"search_path=\"\""}'),
    ('public', 'transfer_log_export', 'p_cycle_id uuid, p_scope text, p_row_count integer, p_include_notes boolean, p_group_id uuid', true, '0232e1729d72e5e6dcec8d9a003db036', '0232e1729d72e5e6dcec8d9a003db036', '31c83d4d0160d67462ba085ce3fc293f', '{"search_path=\"\""}'),
    ('public', 'transfer_move_group', 'p_items jsonb, p_group_id uuid, p_dry_run boolean, p_reason text', true, '3fcebaef02dcd036753002b61589bec1', '3fcebaef02dcd036753002b61589bec1', '9cfc2b718f6314d55c7284f2490b992b', '{"search_path=\"\""}'),
    ('public', 'transfer_public_info', '', true, 'a96dad43d27649b9a7b20c36678d263f', 'a96dad43d27649b9a7b20c36678d263f', '970af87ce79bcec70d7398fed994e91b', '{"search_path=\"\""}'),
    ('public', 'transfer_register_group', 'p_name text, p_original_state integer, p_original_alliance_tag text, p_contact_info text', true, '7cf3a4aa560ae2dac9feebfdeed939f0', '7cf3a4aa560ae2dac9feebfdeed939f0', '63764eb160751a99219aaa76a43841bb', '{"search_path=\"\""}'),
    ('public', 'transfer_request_leader', 'p_group_id uuid, p_gamer_id text', true, '0f1e8660c1ec323d85dc18d91a32c1f1', '0f1e8660c1ec323d85dc18d91a32c1f1', '92ffa828b8cd75e5515cd4ff4c9489cf', '{"search_path=\"\""}'),
    ('public', 'transfer_resolve_group_link', 'p_token text', true, '27a2cc6c1e196234671601a7f3f37453', '27a2cc6c1e196234671601a7f3f37453', 'de861e35911d03b890a76d98204593b2', '{"search_path=\"\""}'),
    ('public', 'transfer_rotate_group_link', 'p_group_id uuid', true, '9159bd0e3af187e6590078f04cb998d8', '9159bd0e3af187e6590078f04cb998d8', 'be548fe868ff6d2eee4e98a2a2275f27', '{"search_path=\"\""}'),
    ('public', 'transfer_save_alliance', 'p_cycle_id uuid, p_alliance_id uuid, p_expected_version integer, p_name text, p_tag text, p_current_members integer, p_max_capacity integer, p_contact_person text, p_accepting boolean, p_reason text', true, '423e4a8de7f50aca77acf14cd25387d6', '423e4a8de7f50aca77acf14cd25387d6', '352bc54171bbc1ed26b00381cfdeda6c', '{"search_path=\"\""}'),
    ('public', 'transfer_set_cycle_status', 'p_cycle_id uuid, p_expected_version integer, p_status transfer_cycle_status, p_reason text', true, '10e20e81a2ccad38ab14bf0411ed6943', '10e20e81a2ccad38ab14bf0411ed6943', '034db9dd0d0857d19dd84116503296a5', '{"search_path=\"\""}'),
    ('public', 'transfer_set_reservation', 'p_alliance_id uuid, p_group_id uuid, p_spaces integer, p_reason text', true, '2efeb54cace591368dc026c9ce203222', '2efeb54cace591368dc026c9ce203222', '35564f22afb19cbb027d20a7c67a4f54', '{"search_path=\"\""}'),
    ('public', 'transfer_set_status', 'p_items jsonb, p_status transfer_app_status, p_dry_run boolean, p_reason text', true, 'c323ff1ad8714043ae4ab7b7404db44f', 'c323ff1ad8714043ae4ab7b7404db44f', '5ba38c9bac6680aef438eee44f715b62', '{"search_path=\"\""}'),
    ('public', 'transfer_svc_submit_application', 'p_fields jsonb, p_group_token text, p_ip_hash text', true, '92dcd7f8c2dcbf6d723bcfc00e14f274', '92dcd7f8c2dcbf6d723bcfc00e14f274', '30ffa43dbe683d0d2b1097753df3a659', '{"search_path=\"\""}'),
    ('public', 'transfer_update_settings', 'p_cycle_id uuid, p_expected_version integer, p jsonb, p_reason text', true, 'b41b451c581f2054898da0913a31c8a9', 'b41b451c581f2054898da0913a31c8a9', '59bbe40988db0397870a67756b66b663', '{"search_path=\"\""}')),
actual as (
  select n.nspname as nsp, p.proname as name, pg_get_function_identity_arguments(p.oid) as args, p.prosecdef as secdef,
         md5(p.prosrc) as md5_raw, md5(replace(p.prosrc, chr(13), '')) as md5_no_cr, md5(regexp_replace(p.prosrc, '\s+', '', 'g')) as md5_no_ws,
         coalesce(p.proconfig::text, '') as config, length(p.prosrc) as len, length(p.prosrc) - length(replace(p.prosrc, chr(13), '')) as cr_count
    from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname in ('public', 'private')),
cmp as (
  select coalesce(a.nsp, e.nsp) || '.' || coalesce(a.name, e.name) || '(' || coalesce(a.args, e.args) || ')' as function,
         case when a.name is null then 'MISSING'
              when e.name is null then 'EXTRA'
              when a.secdef <> e.secdef or a.config <> e.config then 'SECURITY DIFFERS'
              when a.md5_raw = e.md5_raw then 'MATCH'
              when a.md5_no_cr = e.md5_no_cr then 'LINE ENDINGS ONLY'
              when a.md5_no_ws = e.md5_no_ws then 'WHITESPACE ONLY'
              else 'CODE DIFFERS' end as status,
         a.cr_count, a.len
    from actual a full join expected e on e.nsp = a.nsp and e.name = a.name and e.args = a.args)
select function, status, cr_count as windows_line_breaks, len as body_length from cmp where status <> 'MATCH'
union all
select '== SUMMARY ==', string_agg(status || ': ' || n, ', ' order by status), null, null
  from (select status, count(*) n from cmp group by status) s
order by 1;
