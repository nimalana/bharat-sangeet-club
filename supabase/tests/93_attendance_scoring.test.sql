-- Attendance scoring (20261208010000): grace and baseline, ranking by meeting
-- date in every path (void, edit, entry order, clear), deny keeps the mark, one
-- free-tardy allowance per group, excused needs no follow-up, set_attendance_rules.
begin;

create function pg_temp.mk(p_exec uuid, p_title text, p_start timestamptz, p_subgroup bigint default null) returns bigint language plpgsql as $$
declare v_id bigint;
begin
  perform test.login(p_exec);
  select id into v_id from public.create_attendance_session(case when p_subgroup is null then 'club' else 'subgroup' end, p_subgroup, p_title, p_start);
  perform public.open_attendance_session(v_id, 60);
  perform test.logout();
  return v_id;
end $$;
create function pg_temp.mark(p_exec uuid, p_session bigint, p_member uuid, p_status public.attendance_status, p_min integer default 0) returns void language plpgsql as $$
begin
  perform test.login(p_exec);
  perform public.set_attendance_status(p_session, p_member, p_status, '', p_min);
  perform test.logout();
end $$;
create function pg_temp.fin(p_exec uuid, p_session bigint) returns void language plpgsql as $$
begin
  perform test.login(p_exec);
  perform public.close_attendance_session(p_session);
  perform test.logout();
end $$;
create function pg_temp.units(p_member uuid, p_sessions bigint[]) returns numeric[] language sql as $$
  select array_agg(r.unexcused_units order by s.starts_at) from public.attendance_records r
  join public.attendance_sessions s on s.id = r.session_id where r.member_id = p_member and s.id = any (p_sessions);
$$;

do $$
declare
  v_exec uuid := test.make_user('Exec Scoring', 'executive');
  v_m uuid := test.make_user('Member Scoring');
  v_n uuid := test.make_user('Member Scoring Two');
  v_p uuid := test.make_user('Member Scoring Three');
  v_q uuid := test.make_user('Member Scoring Four');
  s bigint[] := '{}';
  v bigint; v2 bigint; v_a bigint; v_b bigint; v_ga bigint; v_gb bigint;
  v_start timestamptz := timestamptz '2026-09-01 19:00-04';
  r record; v_code text; v_rem bigint; v_ex bigint; v_term text;
  v_units numeric[]; v_msg text;
begin
  -- ---------------------------------------------------------------- 1. Lateness
  v := pg_temp.mk(v_exec, 'Lateness', v_start);
  perform pg_temp.fin(v_exec, v);
  update public.attendance_sessions set opened_at = v_start where id = v;
  select * into r from private.attendance_lateness(v, v_start + interval '20 seconds');
  assert r.status = 'present' and r.minutes_late = 0, '20 s after the start is present';
  select * into r from private.attendance_lateness(v, v_start - interval '10 minutes');
  assert r.status = 'present', 'early is present';
  select * into r from private.attendance_lateness(v, v_start + interval '5 minutes');
  assert r.status = 'present' and r.minutes_late = 0, '5 minutes is inside the grace: ' || r.status;
  select * into r from private.attendance_lateness(v, v_start + interval '5 minutes 1 second');
  assert r.status = 'tardy' and r.minutes_late = 6, 'just past the grace is tardy 6: ' || r.minutes_late;
  select * into r from private.attendance_lateness(v, v_start + interval '6 minutes');
  assert r.status = 'tardy' and r.minutes_late = 6, '6 minutes is tardy 6: ' || r.minutes_late;
  -- Opened 11 minutes late: counted from the opening.
  update public.attendance_sessions set opened_at = v_start + interval '11 minutes' where id = v;
  select * into r from private.attendance_lateness(v, v_start + interval '13 minutes');
  assert r.status = 'present', 'opened 11 minutes late, check-in 2 minutes after opening: present';
  select * into r from private.attendance_lateness(v, v_start + interval '17 minutes');
  assert r.status = 'tardy' and r.minutes_late = 6, 'counted from the opening: ' || r.minutes_late;

  -- End to end through the deployed check-in function: a member who checks in on a
  -- meeting that starts in the past (opened just now) is present.
  perform test.login(v_exec);
  select id into v2 from public.create_attendance_session('club', null, 'Checkin now', now() - interval '3 minutes');
  select check_in_code into v_code from public.open_attendance_session(v2, 30);
  perform test.logout();
  perform test.login(v_m);
  assert (public.check_in_attendance(v_code)).status = 'present', 'checking in 3 minutes after the scheduled start, right after opening, is present';
  perform test.logout();
  update public.attendance_sessions set opened_at = now() - interval '9 minutes', starts_at = now() - interval '9 minutes' where id = v2;
  perform test.login(v_n);
  r := public.check_in_attendance(v_code);
  perform test.logout();
  assert r.status = 'tardy' and r.minutes_late = 9, 'checking in 9 minutes after the baseline is tardy 9 and the units are not ranked yet: ' || r.minutes_late;
  assert r.unexcused_units = 0, 'a long-enough-ago tardy is a normal one worth no unit yet';
  perform pg_temp.fin(v_exec, v2);

  -- ---------------------------------------------------------------- 2. Void does not raise penalties
  s := '{}';
  for i in 1..5 loop
    v := pg_temp.mk(v_exec, 'Void ' || i, v_start + (i * interval '7 days'));
    perform pg_temp.mark(v_exec, v, v_p, 'tardy', 5);
    perform pg_temp.fin(v_exec, v);
    s := s || v;
  end loop;
  assert pg_temp.units(v_p, s) = array[0, 0, 0, 1, 1]::numeric[], 'five normal tardies: units on the 4th and 5th: ' || pg_temp.units(v_p, s)::text;
  perform test.login(v_exec);
  perform public.void_attendance_session(s[1], 'Wrong date');
  perform test.logout();
  assert pg_temp.units(v_p, s) = array[0, 0, 0, 0, 1]::numeric[], 'after voiding the first, one unit in all (it was 2): ' || pg_temp.units(v_p, s)::text;
  assert (select count(*) from public.attendance_remediations where member_id = v_p and status = 'pending' and session_id = any (s)) = 1, 'and one open follow-up item, on the unit';
  assert (select unexcused_units from public.attendance_records where session_id = s[1] and member_id = v_p) = 0, 'the voided meeting''s record is 0';
  -- Void the meeting that carries a unit: its follow-up says it was voided.
  perform test.login(v_exec);
  perform public.void_attendance_session(s[5], 'Cancelled by mistake');
  perform test.logout();
  assert (select note from public.attendance_remediations where session_id = s[5] and member_id = v_p) like 'Meeting voided: %', 'the follow-up says Meeting voided: ' || (select note from public.attendance_remediations where session_id = s[5] and member_id = v_p);
  assert pg_temp.units(v_p, s) = array[0, 0, 0, 0, 0]::numeric[], 'three tardies left, no unit';

  -- ---------------------------------------------------------------- 3. Correcting an early tardy
  s := '{}';
  for i in 1..4 loop
    v := pg_temp.mk(v_exec, 'Edit ' || i, v_start + interval '70 days' + (i * interval '7 days'));
    perform pg_temp.mark(v_exec, v, v_q, 'tardy', 5);
    perform pg_temp.fin(v_exec, v);
    s := s || v;
  end loop;
  assert pg_temp.units(v_q, s) = array[0, 0, 0, 1]::numeric[], 'four tardies, one unit';
  perform pg_temp.mark(v_exec, s[1], v_q, 'tardy', 4);
  assert pg_temp.units(v_q, s) = array[0, 0, 0, 1]::numeric[], 'editing meeting 1 from 5 to 4 minutes does not move the unit: ' || pg_temp.units(v_q, s)::text;
  assert (select status from public.attendance_remediations where session_id = s[4] and member_id = v_q) = 'pending', 'the follow-up item stays pending (no flicker)';
  assert (select count(*) from public.attendance_remediations where member_id = v_q and session_id = any (s)) = 1, 'and is the only one';
  -- Marks entered out of date order rank by date.
  s := '{}';
  for i in 1..4 loop
    v := pg_temp.mk(v_exec, 'Order ' || i, v_start + interval '120 days' + (i * interval '7 days'));
    perform pg_temp.fin(v_exec, v);
    s := s || v;
  end loop;
  perform pg_temp.mark(v_exec, s[3], v_m, 'tardy', 3);
  perform pg_temp.mark(v_exec, s[1], v_m, 'tardy', 3);
  perform pg_temp.mark(v_exec, s[4], v_m, 'tardy', 3);
  perform pg_temp.mark(v_exec, s[2], v_m, 'tardy', 3);
  assert pg_temp.units(v_m, s) = array[0, 0, 0, 1]::numeric[], 'the unit lands on the latest meeting however they were entered: ' || pg_temp.units(v_m, s)::text;
  -- Clearing the fourth, then the first, re-ranks both ways.
  perform test.login(v_exec);
  perform public.clear_attendance_status(s[4], v_m);
  perform test.logout();
  assert pg_temp.units(v_m, s) = array[0, 0, 0]::numeric[], 'cleared the 4th: none';
  perform pg_temp.mark(v_exec, s[4], v_m, 'tardy', 3);
  assert pg_temp.units(v_m, s) = array[0, 0, 0, 1]::numeric[], 'marked again: back';
  perform test.login(v_exec);
  perform public.clear_attendance_status(s[1], v_m);
  perform test.logout();
  assert pg_temp.units(v_m, s) = array[0, 0, 0]::numeric[], 'cleared the 1st: the 4th is now the 3rd';

  -- ---------------------------------------------------------------- 4. Deny keeps the mark
  v := pg_temp.mk(v_exec, 'Deny', v_start + interval '200 days');
  perform pg_temp.mark(v_exec, v, v_n, 'tardy', 4);
  perform test.login(v_n);
  select id into v_ex from public.submit_attendance_excuse(v, 'My bus was late that afternoon.', null, 'other', null);
  perform test.logout();
  perform test.login(v_exec);
  perform public.review_attendance_excuse(v_ex, 'denied', 'No.');
  perform test.logout();
  assert (select status from public.attendance_records where session_id = v and member_id = v_n) = 'tardy', 'deny keeps a tardy a tardy';
  assert (select unexcused_units from public.attendance_records where session_id = v and member_id = v_n) = 0, 'and a free tardy stays free';
  -- No mark, meeting still open: nothing is written.
  perform test.login(v_p);
  select id into v_ex from public.submit_attendance_excuse(v, 'A family matter came up suddenly.', null, 'family_emergency', null);
  perform test.logout();
  perform test.login(v_exec);
  perform public.review_attendance_excuse(v_ex, 'denied', 'No.');
  perform test.logout();
  assert not exists (select 1 from public.attendance_records where session_id = v and member_id = v_p), 'denying with no mark on an open meeting writes nothing';
  perform pg_temp.fin(v_exec, v);
  assert (select status from public.attendance_records where session_id = v and member_id = v_p) = 'absent', 'closing the meeting marks them absent';
  -- No mark, meeting already closed.
  v2 := pg_temp.mk(v_exec, 'Deny closed', v_start + interval '210 days');
  perform test.login(v_exec);
  perform public.close_attendance_session(v2);
  perform test.logout();
  -- (closing marked everyone absent; remove q's mark to have none, then deny)
  delete from public.attendance_records where session_id = v2 and member_id = v_q;
  perform test.login(v_q);
  select id into v_ex from public.submit_attendance_excuse(v2, 'A family matter came up suddenly.', null, 'family_emergency', null);
  perform test.logout();
  perform test.login(v_exec);
  perform public.review_attendance_excuse(v_ex, 'denied', 'No.');
  perform test.logout();
  assert (select status from public.attendance_records where session_id = v2 and member_id = v_q) = 'absent', 'denying with no mark on a closed meeting writes absent';

  -- ---------------------------------------------------------------- 5. One allowance per group
  perform test.login(v_exec);
  select id into v_ga from public.create_subgroup('Scoring Group A', '', 'open');
  select id into v_gb from public.create_subgroup('Scoring Group B', '', 'open');
  perform public.add_subgroup_member(v_ga, v_n);
  perform public.add_subgroup_member(v_gb, v_n);
  perform test.logout();
  s := '{}';
  for i in 1..3 loop
    v_a := pg_temp.mk(v_exec, 'GA ' || i, v_start + interval '300 days' + (i * interval '7 days'), v_ga);
    perform pg_temp.mark(v_exec, v_a, v_n, 'tardy', 5);
    perform pg_temp.fin(v_exec, v_a);
    v_b := pg_temp.mk(v_exec, 'GB ' || i, v_start + interval '300 days' + (i * interval '7 days' + interval '1 day'), v_gb);
    perform pg_temp.mark(v_exec, v_b, v_n, 'tardy', 5);
    perform pg_temp.fin(v_exec, v_b);
    s := s || v_a || v_b;
  end loop;
  assert coalesce((select sum(x.unexcused_units) from public.attendance_records x where x.member_id = v_n and x.session_id = any (s)), 0) = 0,
    '3 tardies in group A and 3 in group B: no unit';
  v_a := pg_temp.mk(v_exec, 'GA 4', v_start + interval '300 days' + interval '28 days', v_ga);
  perform pg_temp.mark(v_exec, v_a, v_n, 'tardy', 5);
  perform pg_temp.fin(v_exec, v_a);
  assert (select unexcused_units from public.attendance_records where session_id = v_a and member_id = v_n) = 1, 'a fourth in group A is worth a unit';

  -- ---------------------------------------------------------------- 6. Excused needs no follow-up
  v := pg_temp.mk(v_exec, 'Excused', v_start + interval '400 days');
  perform pg_temp.mark(v_exec, v, v_p, 'excused');
  perform pg_temp.mark(v_exec, v, v_q, 'absent');
  assert not exists (select 1 from public.attendance_remediations where session_id = v and member_id = v_p), 'excused creates no follow-up';
  assert (select status from public.attendance_remediations where session_id = v and member_id = v_q) = 'pending', 'absent creates one';
  perform pg_temp.mark(v_exec, v, v_q, 'excused');
  assert (select status from public.attendance_remediations where session_id = v and member_id = v_q) = 'waived', 'an absence later excused has its follow-up waived';
  perform pg_temp.fin(v_exec, v);

  -- ---------------------------------------------------------------- 7. set_attendance_rules
  perform test.login(v_m);
  v_msg := test.error_of($q$select public.set_attendance_rules(5, 3, 10, 7)$q$);
  perform test.logout();
  assert v_msg like '%executive permission required%', 'members cannot set the rules: ' || coalesce(v_msg, 'allowed');
  perform test.login(v_exec);
  assert test.error_of($q$select public.set_attendance_rules(31, 3, 10, 7)$q$) like '%between 0 and 30%', 'grace out of range';
  assert test.error_of($q$select public.set_attendance_rules(5, 21, 10, 7)$q$) like '%between 0 and 20%', 'free tardies out of range';
  assert test.error_of($q$select public.set_attendance_rules(5, 3, 0, 7)$q$) like '%between 1 and 120%', 'long tardy out of range';
  assert test.error_of($q$select public.set_attendance_rules(5, 3, 10, 61)$q$) like '%between 1 and 60%', 'deadline out of range';
  perform test.logout();
  v_term := private.attendance_term_key(now());
  s := '{}';
  for i in 1..4 loop
    -- hours, not days, so every meeting stays in the same term as now()
    v := pg_temp.mk(v_exec, 'Rules ' || i, now() - (i * interval '1 hour'));
    perform pg_temp.mark(v_exec, v, v_m, 'tardy', 7);
    perform pg_temp.fin(v_exec, v);
    s := s || v;
  end loop;
  assert pg_temp.units(v_m, s) = array[0, 0, 0, 1]::numeric[], 'default rules: 4th tardy has a unit (units ' || pg_temp.units(v_m, s)::text || ')';
  perform test.login(v_exec);
  perform public.set_attendance_rules(5, 4, 10, 7);
  perform test.logout();
  assert pg_temp.units(v_m, s) = array[0, 0, 0, 0]::numeric[], '4 free tardies: none';
  perform test.login(v_exec);
  perform public.set_attendance_rules(5, 3, 6, 7);
  perform test.logout();
  assert pg_temp.units(v_m, s) = array[0.5, 0.5, 0.5, 0.5]::numeric[], 'a long tardy starts at 7 minutes when the rule is 6: ' || pg_temp.units(v_m, s)::text;
  perform test.login(v_exec);
  perform public.set_attendance_rules(5, 3, 10, 7);
  perform test.logout();
  assert pg_temp.units(v_m, s) = array[0, 0, 0, 1]::numeric[], 'back to the defaults: ' || pg_temp.units(v_m, s)::text;
  assert (select grace_minutes || '/' || free_tardies || '/' || long_tardy_minutes || '/' || excuse_deadline_days from public.attendance_settings) = '5/3/10/7', 'rules saved';

  -- ---------------------------------------------------------------- 8. Trigger order
  assert (select tgname from pg_trigger where tgrelid = 'public.attendance_records'::regclass and not tgisinternal
          and (tgtype & 2) = 0 and (tgtype & 1) = 1 order by tgname desc limit 1) = 'z_rerate_attendance_after_mark',
    'the re-rate trigger fires after every other AFTER trigger of the same write';
end $$;
rollback;
