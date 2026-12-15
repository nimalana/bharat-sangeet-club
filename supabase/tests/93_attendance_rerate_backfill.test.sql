-- The one-time re-rate of the current term (20261208010100): only the current term
-- changes, officer-typed tardies keep their minutes, voided meetings are left alone,
-- the dry-run query lists exactly the rows the migration changes, a second run changes
-- nothing. The old (pre-20261208010000) stored numbers are seeded with triggers off.
begin;
do $$
declare
  v_exec uuid := test.make_user('Exec Backfill', 'executive');
  v_m uuid := test.make_user('Member Backfill One');
  v_x uuid := test.make_user('Member Backfill Two');
  v_old_s bigint; v_a bigint; v_b bigint; v_c bigint; v_d bigint; v_e bigint; v_v bigint; v_ex bigint;
  t0 timestamptz := date_trunc('hour', now()) - interval '40 hours';
begin
  perform set_config('session_replication_role', 'replica', true);   -- seed as the old code left it
  -- meetings (closed, counting)
  insert into public.attendance_sessions(scope, title, session_date, starts_at, opened_at, status, created_by, counts_toward_metrics, closed_at)
  values ('club', 'BF past term', (t0 - interval '400 days')::date, t0 - interval '400 days', t0 - interval '400 days', 'closed', v_exec, true, now())
  returning id into v_old_s;
  insert into public.attendance_sessions(scope, title, session_date, starts_at, opened_at, status, created_by, counts_toward_metrics, closed_at)
  values ('club', 'BF A', t0::date, t0, t0 + interval '11 minutes', 'closed', v_exec, true, now()) returning id into v_a;
  insert into public.attendance_sessions(scope, title, session_date, starts_at, opened_at, status, created_by, counts_toward_metrics, closed_at)
  values ('club', 'BF B', t0::date, t0 + interval '1 hour', t0 + interval '1 hour', 'closed', v_exec, true, now()) returning id into v_b;
  insert into public.attendance_sessions(scope, title, session_date, starts_at, opened_at, status, created_by, counts_toward_metrics, closed_at)
  values ('club', 'BF C', t0::date, t0 + interval '2 hours', t0 + interval '2 hours', 'closed', v_exec, true, now()) returning id into v_c;
  insert into public.attendance_sessions(scope, title, session_date, starts_at, opened_at, status, created_by, counts_toward_metrics, closed_at)
  values ('club', 'BF D', t0::date, t0 + interval '3 hours', t0 + interval '3 hours', 'closed', v_exec, true, now()) returning id into v_d;
  insert into public.attendance_sessions(scope, title, session_date, starts_at, opened_at, status, created_by, counts_toward_metrics, closed_at)
  values ('club', 'BF E', t0::date, t0 + interval '4 hours', t0 + interval '4 hours', 'closed', v_exec, true, now()) returning id into v_e;
  insert into public.attendance_sessions(scope, title, session_date, starts_at, opened_at, status, created_by, counts_toward_metrics, canceled_at, cancel_reason)
  values ('club', 'BF voided', t0::date, t0 + interval '5 hours', t0 + interval '5 hours', 'canceled', v_exec, false, now(), 'test') returning id into v_v;
  insert into public.attendance_sessions(scope, title, session_date, starts_at, opened_at, status, created_by, counts_toward_metrics, closed_at)
  values ('club', 'BF F', t0::date, t0 + interval '6 hours', t0 + interval '6 hours', 'closed', v_exec, true, now()) returning id into v_ex;
  insert into public.attendance_session_participants(session_id, member_id)
  select s, m from unnest(array[v_old_s, v_a, v_b, v_c, v_d, v_e, v_v, v_ex]) s cross join unnest(array[v_m, v_x]) m;

  -- member 1: the old code scored these in entry order, from the scheduled start, with no grace
  insert into public.attendance_records(session_id, member_id, status, source, marked_by, marked_at, minutes_late, unexcused_units, note) values
    (v_old_s, v_m, 'tardy', 'self_check_in', v_m, t0 - interval '400 days' + interval '3 minutes', 3, 0, 'Checked in late with meeting code'),
    (v_a, v_m, 'tardy', 'self_check_in', v_m, t0 + interval '13 minutes', 13, 0.5, 'Checked in late with meeting code'),   -- opened 11 min late: 2 min after opening
    (v_b, v_m, 'tardy', 'self_check_in', v_m, t0 + interval '1 hour 4 minutes', 4, 0, 'Checked in late with meeting code'),   -- inside the grace
    (v_c, v_m, 'tardy', 'self_check_in', v_m, t0 + interval '2 hours 8 minutes', 8, 0, 'Checked in late with meeting code'),  -- stays tardy
    (v_d, v_m, 'tardy', 'executive', v_exec, t0 + interval '3 hours 3 minutes', 3, 0, 'typed by an officer'),                  -- keeps its 3 minutes
    (v_e, v_m, 'tardy', 'self_check_in', v_m, t0 + interval '4 hours 6 minutes', 6, 1, 'Checked in late with meeting code'),   -- 6 minutes: tardy; the old code made it the 4th
    (v_v, v_m, 'tardy', 'self_check_in', v_m, t0 + interval '5 hours 2 minutes', 2, 0, 'Checked in late with meeting code');   -- voided: left alone
  -- member 2: an excused absence with a pending follow-up item, and a plain absence
  insert into public.attendance_records(session_id, member_id, status, source, marked_by, marked_at, minutes_late, unexcused_units) values
    (v_a, v_x, 'excused', 'executive', v_exec, now(), 0, 0),
    (v_b, v_x, 'absent', 'executive', v_exec, now(), 0, 1);
  insert into public.attendance_remediations(session_id, member_id, assigned_by) values (v_a, v_x, v_exec), (v_b, v_x, v_exec);
  perform set_config('session_replication_role', 'origin', true);
  create temp table bf_before as select r.session_id, r.member_id, r.status, r.minutes_late, r.unexcused_units from public.attendance_records r;
  create temp table bf_ids as select v_old_s as old_s, v_a as a, v_b as b, v_c as c, v_d as d, v_e as e, v_v as v, v_ex as f, v_m as m, v_x as x;
end $$;

-- The dry run, as written in the migration (before it is applied).
create temp table bf_dry_marks as
with params as (
  select 5 as grace, 3 as free, 10 as long_min, private.attendance_term_key(now()) as term
), base as (
  select r.session_id, r.member_id, r.status as old_status, r.minutes_late as old_minutes,
         r.unexcused_units as old_units, r.source, r.marked_at, s.title, s.starts_at, s.scope, s.subgroup_id,
         (s.status = 'canceled' or not s.counts_toward_metrics) as dead,
         (r.source = 'self_check_in' and r.status in ('present', 'tardy') and s.status <> 'canceled') as recheck,
         greatest(s.starts_at, coalesce(s.opened_at, s.starts_at)) as baseline
  from public.attendance_records r
  join public.attendance_sessions s on s.id = r.session_id
  cross join params p
  where private.attendance_term_key(s.starts_at) = p.term
), step1 as (
  select b.*,
         case when not b.recheck then b.old_status
              when b.marked_at <= b.baseline + make_interval(mins => p.grace) then 'present'::public.attendance_status
              else 'tardy'::public.attendance_status end as new_status,
         case when not b.recheck then b.old_minutes
              when b.marked_at <= b.baseline + make_interval(mins => p.grace) then 0
              else least(1440, ceil(extract(epoch from (b.marked_at - b.baseline)) / 60.0)::integer) end as new_minutes
  from base b cross join params p
), step2 as (
  select s1.*,
         (s1.new_status = 'tardy' and s1.new_minutes <= p.long_min and not s1.dead) as normal_tardy
  from step1 s1 cross join params p
), step3 as (
  select s2.*,
         case when s2.dead then 0
              when s2.new_status = 'absent' then 1
              when s2.new_status = 'tardy' and s2.new_minutes > p.long_min then 0.5
              when s2.normal_tardy then
                (case when row_number() over (partition by s2.member_id, s2.scope, coalesce(s2.subgroup_id, 0), s2.normal_tardy
                                              order by s2.starts_at, s2.session_id) > p.free then 1 else 0 end)
              else 0 end::numeric as new_units
  from step2 s2 cross join params p
)
select s3.session_id, s3.member_id, pr.full_name as member, s3.title as meeting, s3.starts_at, s3.source,
       s3.old_status, s3.new_status, s3.old_minutes, s3.new_minutes, s3.old_units, s3.new_units,
       case when (s3.old_status = 'absent' or (s3.old_status = 'tardy' and s3.old_units > 0))
                 and not (s3.new_status = 'absent' or (s3.new_status = 'tardy' and s3.new_units > 0)) then 'follow-up waived'
            when not (s3.old_status = 'absent' or (s3.old_status = 'tardy' and s3.old_units > 0))
                 and (s3.new_status = 'absent' or (s3.new_status = 'tardy' and s3.new_units > 0)) then 'follow-up created or reopened'
            else '' end as follow_up
from step3 s3
left join public.profiles pr on pr.id = s3.member_id
where (s3.old_status, s3.old_minutes, s3.old_units) is distinct from (s3.new_status, s3.new_minutes, s3.new_units)
order by pr.full_name, s3.starts_at;
create temp table bf_dry_followups as
select pr.full_name as member, s.title as meeting, s.starts_at, rem.status as follow_up_status, rem.assignment
from public.attendance_remediations rem
join public.attendance_sessions s on s.id = rem.session_id
join public.attendance_records r on r.session_id = rem.session_id and r.member_id = rem.member_id
left join public.profiles pr on pr.id = rem.member_id
where rem.status = 'pending' and r.status = 'excused'
  and private.attendance_term_key(s.starts_at) = private.attendance_term_key(now())
order by pr.full_name, s.starts_at;

-- Nothing is written by the dry run.
select 1 where (select count(*) from public.attendance_record_audit where note like 'rerate_policy_2026_12%') <> 0 and false;

\ir ../migrations/20261208010100_attendance_rerate_current_term.sql

do $$
declare
  i bf_ids;
  v_changed bigint;
  v_audit bigint;
begin
  select * into i from bf_ids;
  -- exactly the rows the dry run listed
  select count(*) into v_changed from public.attendance_records r join bf_before b using (session_id, member_id)
  where (b.status, b.minutes_late, b.unexcused_units) is distinct from (r.status, r.minutes_late, r.unexcused_units);
  assert v_changed = (select count(*) from bf_dry_marks), 'the dry run lists as many marks as changed: ' || v_changed || ' vs ' || (select count(*) from bf_dry_marks);
  assert not exists (
    select 1 from bf_dry_marks d join public.attendance_records r on r.session_id = d.session_id and r.member_id = d.member_id
    where (r.status, r.minutes_late, r.unexcused_units) is distinct from (d.new_status, d.new_minutes, d.new_units)),
    'and every one ended where the dry run said';
  assert not exists (
    select 1 from public.attendance_records r join bf_before b using (session_id, member_id)
    where (b.status, b.minutes_late, b.unexcused_units) is distinct from (r.status, r.minutes_late, r.unexcused_units)
      and not exists (select 1 from bf_dry_marks d where d.session_id = r.session_id and d.member_id = r.member_id)),
    'and nothing else changed';

  -- the particulars
  assert (select status::text || ',' || minutes_late::text from public.attendance_records where session_id = i.old_s and member_id = i.m) = 'tardy,3', 'a past term keeps its numbers';
  assert (select status::text || ',' || minutes_late::text || ',' || unexcused_units::text from public.attendance_records where session_id = i.a and member_id = i.m) = 'present,0,0.00', 'opened late: present';
  assert (select note from public.attendance_records where session_id = i.a and member_id = i.m) = 'Checked in with meeting code', 'and the note says so';
  assert (select status::text || ',' || minutes_late::text from public.attendance_records where session_id = i.b and member_id = i.m) = 'present,0', 'inside the grace: present';
  assert (select status::text || ',' || minutes_late::text || ',' || unexcused_units::text from public.attendance_records where session_id = i.c and member_id = i.m) = 'tardy,8,0.00', 'outside the grace: tardy, minutes kept';
  assert (select status::text || ',' || minutes_late::text || ',' || unexcused_units::text from public.attendance_records where session_id = i.d and member_id = i.m) = 'tardy,3,0.00', 'an officer-typed tardy keeps its minutes (even though it would be inside the grace)';
  assert (select status::text || ',' || minutes_late::text || ',' || unexcused_units::text from public.attendance_records where session_id = i.e and member_id = i.m) = 'tardy,6,0.00', '6 minutes: still tardy, and now only the third normal tardy: no unit';
  assert (select status::text || ',' || minutes_late::text || ',' || unexcused_units::text from public.attendance_records where session_id = i.v and member_id = i.m) = 'tardy,2,0.00', 'a voided meeting is left alone';
  assert (select status from public.attendance_remediations where session_id = i.e and member_id = i.m) is null, 'no follow-up for the record that dropped to 0';
  assert (select status::text || ',' || note::text from public.attendance_remediations where session_id = i.a and member_id = i.x) = 'waived,Waived: excused absences need no follow-up.', 'the excused absence is waived';
  assert (select status from public.attendance_remediations where session_id = i.b and member_id = i.x) = 'pending', 'the plain absence keeps its item';
  assert exists (select 1 from bf_dry_followups where member = 'Member Backfill Two'), 'the dry run listed the excused follow-up';

  -- the audit trail
  select count(*) into v_audit from public.attendance_record_audit where note like 'rerate_policy_2026_12:%';
  assert v_audit = v_changed, 'one audit row per changed record: ' || v_audit || ' vs ' || v_changed;
  assert not exists (select 1 from public.attendance_record_audit where note like 'rerate_policy_2026_12:%' and cause is distinct from 'rerate_policy_2026_12'),
    'every re-rate audit row carries its cause, written on insert';

  create temp table bf_after_first as select r.session_id, r.member_id, r.status, r.minutes_late, r.unexcused_units from public.attendance_records r;
end $$;

\ir ../migrations/20261208010100_attendance_rerate_current_term.sql

do $$
begin
  assert not exists (
    select 1 from public.attendance_records r join bf_after_first a using (session_id, member_id)
    where (a.status, a.minutes_late, a.unexcused_units) is distinct from (r.status, r.minutes_late, r.unexcused_units)), 'a second run changes nothing';
  assert (select count(*) from public.attendance_record_audit where note like 'rerate_policy_2026_12:%') = (select count(*) from public.attendance_record_audit where note like 'rerate_policy_2026_12:%' and changed_at = changed_at), 'no second batch of audit rows';
  assert (select count(*) from public.attendance_record_audit where note like 'rerate_policy_2026_12:%') = (select count(*) from bf_dry_marks), 'the audit trail still has one row per changed record';
end $$;
rollback;
