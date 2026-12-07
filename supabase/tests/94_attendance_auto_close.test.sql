-- Auto-close of overdue meetings (20261208020100).
begin;
do $$
declare
  v_exec uuid := test.make_user('Exec Autoclose', 'executive');
  v_other uuid := test.make_user('Exec Autoclose Two', 'executive');
  v_a uuid := test.make_user('Member Autoclose A');
  v_b uuid := test.make_user('Member Autoclose B');
  v_old bigint;
  v_future bigint;
  v_closes timestamptz;
  v_res jsonb;
  v_row record;
  n integer;
begin
  perform test.login(v_exec);
  select id into v_old from public.create_attendance_session('club', null, 'Forgotten meeting', now() - interval '3 hours');
  perform public.open_attendance_session(v_old, 30);
  perform public.set_attendance_status(v_old, v_a, 'present', '', 0);
  perform test.logout();

  -- Nothing is overdue yet
  perform test.login(v_exec);
  v_res := public.get_attendance_pulse('all');
  assert (v_res -> 'sessions' -> 0 ->> 'overdue')::boolean = false, 'a meeting inside its window is not overdue';
  perform test.logout();
  assert private.close_overdue_attendance_sessions() = 0, 'a meeting not yet due is left';
  assert (select status from public.attendance_sessions where id = v_old) = 'open';

  -- Its window ends three hours ago
  update public.attendance_sessions set closes_at = now() - interval '2 hours' where id = v_old returning closes_at into v_closes;
  perform test.login(v_exec);
  v_res := public.get_attendance_pulse('all');
  assert (v_res -> 'sessions' -> 0 ->> 'overdue')::boolean = true, 'the pulse says overdue';
  perform test.logout();

  -- A scoped call for another workspace leaves it alone
  assert private.close_overdue_attendance_sessions('subgroup', 999999) = 0, 'another workspace is left';
  assert (select status from public.attendance_sessions where id = v_old) = 'open';

  assert private.close_overdue_attendance_sessions() = 1, 'the overdue meeting is closed';
  select * into v_row from public.attendance_sessions where id = v_old;
  assert v_row.status = 'closed' and v_row.closed_at = v_closes, 'closed_at is closes_at, not now';
  assert v_row.code_hash is null, 'the code is gone';
  select * into v_row from public.attendance_records where session_id = v_old and member_id = v_b;
  assert v_row.status = 'absent' and v_row.source = 'session_close' and v_row.marked_by = v_exec and v_row.marked_at = v_closes,
    'the absentee is marked absent, by the meeting''s creator, at closes_at';
  assert (select status from public.attendance_records where session_id = v_old and member_id = v_a) = 'present', 'people who checked in keep their mark';
  assert (select cause from public.attendance_record_audit where session_id = v_old and member_id = v_b) = 'auto_close', 'the audit says auto_close';
  assert (select count(*) from public.attendance_session_events where session_id = v_old and action = 'auto_closed') = 1
     and (select count(*) from public.attendance_session_events where session_id = v_old and action = 'closed') = 0, 'one auto_closed event and no plain closed';
  assert current_setting('attendance.cause', true) in ('', null), 'the cause setting is cleared';
  assert private.close_overdue_attendance_sessions() = 0, 'running it again does nothing';

  -- A manual close still works as before, with its own cause
  perform test.login(v_exec);
  select id into v_future from public.create_attendance_session('club', null, 'Next meeting', now());
  perform public.open_attendance_session(v_future, 60);
  perform test.logout();
  assert test.error_as(v_a, format('select public.close_attendance_session(%s)', v_future)) like 'executive permission required%', 'members cannot close';
  perform test.login(v_exec);
  perform public.close_attendance_session(v_future);
  perform test.logout();
  assert (select closed_at from public.attendance_sessions where id = v_future) <= now(), 'a manual close stamps now';
  assert (select cause from public.attendance_record_audit where session_id = v_future and member_id = v_b) = 'session_close', 'manual close cause is session_close';
  assert test.error_as(v_exec, format('select public.close_attendance_session(%s)', v_future)) = 'session is not open', 'closing twice says so';

  -- The closer called by a signed-in person (opening the next meeting): marked_by is that person
  perform test.login(v_exec);
  select id into v_old from public.create_attendance_session('club', null, 'Forgotten two', now() - interval '3 hours');
  perform public.open_attendance_session(v_old, 30);
  perform test.logout();
  update public.attendance_sessions set closes_at = now() - interval '1 hour' where id = v_old;
  perform set_config('request.jwt.claim.sub', v_other::text, true);
  n := private.close_overdue_attendance_sessions('club', null);
  perform set_config('request.jwt.claim.sub', '', true);
  assert n = 1 and (select marked_by from public.attendance_records where session_id = v_old and member_id = v_a) = v_other,
    'closed on behalf of the signed-in person when one is signed in';

  -- The schedule is skipped without pg_cron, and the migrations replayed regardless
  assert to_regnamespace('cron') is null, 'the harness has no pg_cron, and the migration replayed all the same';
end $$;
rollback;
