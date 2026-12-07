-- Attendance audit trail (20261208020000): a mark change is logged with both values and its cause, meeting events
-- are written by a trigger, both tables are append-only, an account deletion keeps the officers' side, and only
-- executives can read it through list_attendance_audit.
begin;
do $$
declare
  v_exec uuid := test.make_user('Exec Audit', 'executive');
  v_other uuid := test.make_user('Exec Audit Two', 'executive');
  v_a uuid := test.make_user('Member Audit A');
  v_b uuid := test.make_user('Member Audit B');
  v_s bigint;
  v_draft bigint;
  v_res jsonb;
  v_row record;
  message text;
  n bigint;
begin
  -- A draft is created, edited, then deleted: three events, and the deleted one survives the meeting.
  perform test.login(v_exec);
  select id into v_draft from public.create_attendance_session('club', null, 'Audit draft', timestamptz '2026-10-05 19:00-04');
  perform public.update_attendance_session(v_draft, 'Audit draft renamed', timestamptz '2026-10-05 19:30-04');
  perform public.delete_attendance_session(v_draft);
  perform test.logout();
  assert (select count(*) from public.attendance_session_events where action = 'created' and detail ->> 'title' = 'Audit draft') = 1, 'created is logged';
  select * into v_row from public.attendance_session_events where action = 'edited' and detail -> 'title' ->> 0 = 'Audit draft';
  assert v_row.actor = v_exec and v_row.detail -> 'title' ->> 1 = 'Audit draft renamed' and v_row.detail ? 'starts_at', 'edited keeps old and new, and who';
  select * into v_row from public.attendance_session_events where action = 'deleted' and (detail ->> 'session_id')::bigint = v_draft;
  assert v_row.session_id is null and v_row.detail ->> 'title' = 'Audit draft renamed', 'a deleted draft keeps its event with the id and title in detail';
  assert (select count(*) from public.attendance_session_events where action = 'created' and detail ->> 'title' = 'Audit draft' and session_id is null) = 1, 'the earlier events lose the meeting link, not the row';

  -- A meeting: open, mark, edit a tardy, close, rename, void.
  perform test.login(v_exec);
  select id into v_s from public.create_attendance_session('club', null, 'Audit meeting', timestamptz '2026-10-12 19:00-04');
  perform public.open_attendance_session(v_s, 60);
  perform public.set_attendance_status(v_s, v_a, 'tardy', 'late bus', 30);
  perform public.set_attendance_status(v_s, v_a, 'tardy', 'late bus', 2);
  perform public.set_attendance_status(v_s, v_b, 'present', '', 0);
  perform public.set_attendance_status(v_s, v_b, 'present', '', 0);   -- nothing changed: nothing logged
  perform test.logout();

  select * into v_row from public.attendance_record_audit where session_id = v_s and member_id = v_a and previous_minutes_late = 30;
  assert v_row.new_minutes_late = 2 and v_row.previous_status = 'tardy' and v_row.new_status = 'tardy', 'a 30 to 2 minute edit is logged with both values';
  assert v_row.cause = 'officer_mark' and v_row.changed_by = v_exec and v_row.previous_note = 'late bus', 'with its cause, actor and the previous note';
  assert (select count(*) from public.attendance_record_audit where session_id = v_s and member_id = v_b) = 1, 'a write that changes nothing writes no row';
  assert (select count(*) from public.attendance_record_audit where session_id = v_s and member_id = v_a) = 2, 'the insert and the edit are the two rows';

  -- a set cause wins; units alone read as a re-rate
  perform set_config('attendance.cause', 'rerate_policy_2026_12', true);
  update public.attendance_records set unexcused_units = 0.5 where session_id = v_s and member_id = v_a;
  perform set_config('attendance.cause', '', true);
  select * into v_row from public.attendance_record_audit where session_id = v_s and member_id = v_a order by id desc limit 1;
  assert v_row.cause = 'rerate_policy_2026_12' and v_row.previous_units = 0 and v_row.new_units = 0.5, 'units moved by a re-rate are visible with the cause set by the function';
  update public.attendance_records set unexcused_units = 0 where session_id = v_s and member_id = v_a;
  select * into v_row from public.attendance_record_audit where session_id = v_s and member_id = v_a order by id desc limit 1;
  assert v_row.cause = 'rerate' and v_row.previous_units = 0.5 and v_row.new_units = 0, 'a change of only the units with no cause set reads as rerate';

  -- clearing writes its own row with the new columns filled
  perform test.login(v_exec);
  perform public.clear_attendance_status(v_s, v_b);
  perform public.close_attendance_session(v_s);
  perform public.rename_attendance_session(v_s, 'Audit meeting renamed');
  perform public.void_attendance_session(v_s, 'Held on the wrong night');
  perform test.logout();
  select * into v_row from public.attendance_record_audit where session_id = v_s and member_id = v_b and cause = 'clear';
  assert v_row.new_status is null and v_row.previous_status = 'present' and v_row.previous_source = 'executive', 'a clear is logged with what was removed';
  assert (select array_agg(action order by id) from public.attendance_session_events where session_id = v_s)
         = array['created', 'opened', 'closed', 'renamed', 'voided'], 'meeting events: ' || coalesce((select array_agg(action order by id)::text from public.attendance_session_events where session_id = v_s), 'none');
  assert (select detail ->> 'reason' from public.attendance_session_events where session_id = v_s and action = 'voided') = 'Held on the wrong night', 'the void records its reason';
  select count(*) into n from public.attendance_session_events where session_id = v_s and action = 'closed' and actor = v_exec;
  assert n = 1, 'closed records who';

  -- Append-only: nobody rewrites either table, and truncating is refused
  message := test.error_of('update public.attendance_record_audit set note = ''x''');
  assert message = 'The attendance audit log is append-only', 'UPDATE of the mark audit is refused: ' || coalesce(message, 'it worked');
  message := test.error_of('delete from public.attendance_record_audit');
  assert message = 'The attendance audit log is append-only', 'DELETE of the mark audit is refused: ' || coalesce(message, 'it worked');
  message := test.error_of('truncate public.attendance_record_audit');
  assert message = 'The attendance audit log is append-only', 'TRUNCATE of the mark audit is refused: ' || coalesce(message, 'it worked');
  message := test.error_of('update public.attendance_session_events set action = ''closed''');
  assert message = 'The attendance audit log is append-only', 'UPDATE of the meeting events is refused: ' || coalesce(message, 'it worked');
  message := test.error_of('delete from public.attendance_session_events');
  assert message = 'The attendance audit log is append-only', 'DELETE of the meeting events is refused: ' || coalesce(message, 'it worked');
  message := test.error_of('truncate public.attendance_session_events');
  assert message = 'The attendance audit log is append-only', 'TRUNCATE of the meeting events is refused: ' || coalesce(message, 'it worked');
  assert test.error_as(v_exec, 'delete from public.attendance_record_audit') is not null, 'an executive cannot delete either (no privilege or the guard)';
  assert test.error_as(v_exec, 'insert into public.attendance_session_events(action) values (''closed'')') is not null, 'and cannot write events directly';

  -- Account deletion keeps the officers' side of the history
  select count(*) into n from public.attendance_record_audit where member_id = v_a;
  assert n >= 2, 'setup: the member has audit rows';
  delete from auth.users where id = v_a;
  assert (select count(*) from public.attendance_record_audit where member_id is null and session_id = v_s and previous_minutes_late = 30) = 1,
    'deleting a member keeps the officer''s audit rows, with the member unset';

  -- Reading
  perform test.login(v_exec);
  v_res := public.list_attendance_audit(v_s);
  assert jsonb_typeof(v_res -> 'rows') = 'array' and jsonb_array_length(v_res -> 'rows') > 5, 'an executive reads the history';
  assert (v_res -> 'rows' -> 0 ->> 'at')::timestamptz >= (v_res -> 'rows' -> 1 ->> 'at')::timestamptz, 'newest first';
  assert exists (select 1 from jsonb_array_elements(v_res -> 'rows') r where r ->> 'kind' = 'mark' and r ->> 'member_name' is null and r ->> 'member_id' is null),
    'a deleted account reads as no member (the screen says Deleted account)';
  assert exists (select 1 from jsonb_array_elements(v_res -> 'rows') r where r ->> 'kind' = 'event' and r ->> 'action' = 'voided' and r ->> 'actor_name' like 'Exec Audit%'), 'events carry the actor name';
  v_res := public.list_attendance_audit(v_s, v_b);
  assert (select bool_and(r ->> 'kind' = 'mark' and r ->> 'member_id' = v_b::text) from jsonb_array_elements(v_res -> 'rows') r), 'filtered to one member: only that member''s marks';
  perform test.logout();

  -- Paging. A transaction stamps every row with one time, so write three rows at different times as the owner.
  insert into public.attendance_record_audit(session_id, member_id, new_status, source, changed_at, cause)
  values (v_s, v_b, 'absent', 'executive', now() - interval '3 days', 'officer_mark'),
         (v_s, v_b, 'present', 'executive', now() - interval '4 days', 'officer_mark'),
         (v_s, v_b, 'tardy', 'executive', now() - interval '5 days', 'officer_mark');
  perform test.login(v_exec);
  v_res := public.list_attendance_audit(v_s, v_b, now() - interval '2 days', 2);
  assert jsonb_array_length(v_res -> 'rows') = 2 and v_res ->> 'next_before' is not null, 'a small page says there is more';
  assert (v_res -> 'rows' -> 0 ->> 'new_status') = 'absent' and (v_res -> 'rows' -> 1 ->> 'new_status') = 'present', 'the page is the newest rows before p_before';
  v_res := public.list_attendance_audit(v_s, v_b, (v_res ->> 'next_before')::timestamptz, 2);
  assert jsonb_array_length(v_res -> 'rows') = 1 and (v_res -> 'rows' -> 0 ->> 'new_status') = 'tardy' and v_res ->> 'next_before' is null,
    'Load more continues after the last row and ends when nothing is older';
  perform test.logout();

  -- Everyone else gets nothing
  assert test.error_as(v_b, 'select public.list_attendance_audit()') like 'Only executives%', 'a member is refused';
  assert test.error_as(null, 'select public.list_attendance_audit()') is not null, 'an anonymous visitor is refused';
  assert test.count_as(v_b, 'select count(*) from public.attendance_session_events') = 0, 'a member reads no events';
  assert test.count_as(v_b, 'select count(*) from public.attendance_record_audit') = 0, 'a member reads no mark audit';
end $$;
rollback;
