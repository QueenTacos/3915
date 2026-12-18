-- State 3915 RUNTIME TEST: interrupted Gamer ID correction and Owner recovery.
-- Run in the Supabase SQL Editor between runner phase 1 and phase 2.
-- Uses only the disposable account QA-GidInterrupt (99159115).
-- Every row must show OK.
begin;
create temp table qa_r (n int, step text, ok boolean, detail text) on commit drop;
do $t$
declare v_admin uuid := (select user_id from public.core_profiles where gamer_id = '99159101');
        v_t uuid := (select user_id from public.core_profiles where gamer_id = '99159115');
        v_msg text;
begin
  insert into qa_r values (1, 'Account starts consistent',
    not exists (select 1 from private.login_mismatch_report() where user_id = v_t), '');
  -- Simulate the Edge Function stopping after the profile change, before the login change.
  perform public.core_svc_correct_gamer_id(v_admin, v_t, '99159115', '99159195', 'QA simulated interrupted correction');
  insert into qa_r values (2, 'Interruption leaves the account flagged as mismatched',
    exists (select 1 from private.login_mismatch_report() where user_id = v_t and gamer_id = '99159195'), '');
  begin
    perform public.core_svc_correct_gamer_id(v_admin, v_t, '99159195', '99159197', 'QA second attempt while mismatched');
    insert into qa_r values (3, 'Further corrections refused while mismatched', false, 'was accepted');
  exception when others then
    get stacked diagnostics v_msg = message_text;
    insert into qa_r values (3, 'Further corrections refused while mismatched', v_msg like '%in progress or awaiting Owner review%', v_msg);
  end;
  begin
    perform private.owner_resolve_login_mismatch(v_t, 'QA recovery attempted too early');
    insert into qa_r values (8, 'Recovery waits 10 minutes for a possibly delayed login change', false, 'was accepted');
  exception when others then
    get stacked diagnostics v_msg = message_text;
    insert into qa_r values (8, 'Recovery waits 10 minutes for a possibly delayed login change', v_msg like '%delayed login change%', v_msg);
  end;
  -- Test only: treat the 10 minutes as passed (the real procedure simply waits).
  update private.gamer_id_corrections set created_at = created_at - interval '11 minutes'
   where target = v_t and status in ('pending', 'needs_review');
  insert into qa_r values (4, 'Owner recovery aligns the Gamer ID to the login',
    private.owner_resolve_login_mismatch(v_t, 'QA recovery test after simulated interruption') = '99159115', '');
  insert into qa_r values (7, 'Open correction closed as resolved',
    not exists (select 1 from private.gamer_id_corrections where target = v_t and status in ('pending', 'needs_review')), '');
  insert into qa_r values (5, 'No mismatched accounts remain',
    not exists (select 1 from private.login_mismatch_report()), '');
  insert into qa_r values (6, 'Recovery recorded in the audit history',
    exists (select 1 from public.core_audit_log where field = 'gamer_id' and affected_user_id = v_t
             and reason = 'Owner login recovery: QA recovery test after simulated interruption'), '');
end $t$;
select n, step, case when ok then 'OK' else 'FAIL' end result, detail from qa_r order by n;
commit;
