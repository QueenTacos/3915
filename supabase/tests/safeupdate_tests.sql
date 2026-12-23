-- LOCAL TESTING ONLY. Run with safeupdate loaded (as Supabase does for API
-- connections), after the other suites. Registration ends CLOSED.
select test.ok(current_setting('session_preload_libraries', true) like '%safeupdate%', 'SU0 safeupdate is loaded for this session');
select test.throws($$update public.core_profiles set version = version$$, '%WHERE clause%', 'SU1 safeupdate active: an UPDATE without WHERE is refused');
set role authenticated; select test.login('1000');
select test.runs($$select public.core_set_registration_open(false)$$, 'SU2 Owner can close registration');
select test.runs($$select public.core_set_registration_open(true)$$, 'SU3 Owner can open registration');
reset role;
select test.ok((select registration_open from public.core_site_settings), 'SU4 Registration is open');
set role authenticated; select test.login('1000');
select test.runs($$select public.core_set_registration_open(false)$$, 'SU5 Owner can close it again');
reset role;
select test.ok(not (select registration_open from public.core_site_settings), 'SU6 Registration is closed');
select test.ok((select count(*) from public.core_audit_log where entity_type = 'site_settings' and field = 'registration_open'
                 and occurred_at > now() - interval '1 minute') >= 3, 'SU7 Every open/close audited');
set role authenticated; select test.login('2001');
select test.throws($$select public.core_set_registration_open(true)$$, '%Only the Owner%', 'SU8 Site administrator cannot open registration');
select test.login('6102');
select test.throws($$select public.core_set_registration_open(true)$$, '%Only the Owner%', 'SU9 Member cannot open registration');
reset role; set role anon;
select test.throws($$select public.core_set_registration_open(true)$$, '%permission denied%', 'SU10 Visitors cannot open registration');
reset role;
select test.ok(not (select registration_open from public.core_site_settings), 'SU11 Registration still closed after refused attempts');
select test.ok(private.set_login_domain('login.state3915-test.gg') like 'Login domain set to%', 'SU12 Login domain function works with safeupdate');
set role authenticated; select test.login('1000');
select test.runs($$select public.transfer_update_settings(test.id('cycle'), (select version from public.transfer_settings where cycle_id = test.id('cycle')), '{"accepting_applications": true}')$$, 'SU13 Owner opens a Transfer cycle (Cycles & Settings)');
select test.runs($$select public.transfer_update_settings(test.id('cycle'), (select version from public.transfer_settings where cycle_id = test.id('cycle')), '{"accepting_applications": false}')$$, 'SU14 Owner closes the Transfer cycle');
reset role;
select test.ok(not (select accepting_applications from public.transfer_settings where cycle_id = test.id('cycle')), 'SU15 Transfer applications closed');
