-- One-time re-rate of the current term under the new attendance rules
-- (chunk A of the attendance plan, file 2 of 2). Release-order section 1, but
-- ONLY after the dry-run list below has been run and the person has approved it.
-- Depends on 20261208010000_attendance_scoring.sql. Tests:
-- 93_attendance_rerate_backfill.test.sql.
--
-- What it does, for the current term only (term of now(), "2026-fall" when it
-- is written). Past terms keep their stored numbers, because eligibility
-- decisions were already made on them:
--   1. Self check-ins (source self_check_in, status present or tardy, in a
--      meeting that was not voided) are measured again from marked_at against
--      the later of the scheduled start and the moment the meeting opened,
--      with the grace from attendance_settings (5 minutes by default). A
--      check-in inside the grace becomes present with 0 minutes; any other
--      keeps tardy with the recomputed minutes. Tardies an officer typed by
--      hand (source executive) keep their minutes.
--   2. Every bucket of the term (member, workspace, group) is ranked again by
--      meeting date: from the fourth normal tardy of a bucket on, one unit.
--      Long tardies are 0.5, absences 1, everything in a voided meeting 0.
--   3. Pending follow-up items of excused absences are waived with the note
--      "Waived: excused absences need no follow-up." Follow-up items of marks
--      whose units changed follow the records through the triggers of file 1
--      (waived where a record drops to 0, created or reopened where it rises).
--   4. One row per changed record is written to attendance_record_audit with
--      the cause rerate_policy_2026_12 (in the note until the audit-trail file
--      adds a cause column, and in that column when it exists).
-- Safe to run twice: the second run changes nothing.
--
-- DRY RUN. Run the two queries below (without the leading "-- ") on the test
-- project BEFORE applying this file; they write nothing and list every mark and
-- every follow-up item the migration would change. They use the default rules
-- (grace 5, free tardies 3, long tardy 10 minutes); after set_attendance_rules
-- has been used, change the three numbers in the first line to the saved values.
-- 93_attendance_rerate_backfill.test.sql runs the same text and checks that it
-- lists exactly the rows this file changes. Keep the two in step.
--
-- DRY RUN BEGIN (marks)
-- with params as (
--   select 5 as grace, 3 as free, 10 as long_min, private.attendance_term_key(now()) as term
-- ), base as (
--   select r.session_id, r.member_id, r.status as old_status, r.minutes_late as old_minutes,
--          r.unexcused_units as old_units, r.source, r.marked_at, s.title, s.starts_at, s.scope, s.subgroup_id,
--          (s.status = 'canceled' or not s.counts_toward_metrics) as dead,
--          (r.source = 'self_check_in' and r.status in ('present', 'tardy') and s.status <> 'canceled') as recheck,
--          greatest(s.starts_at, coalesce(s.opened_at, s.starts_at)) as baseline
--   from public.attendance_records r
--   join public.attendance_sessions s on s.id = r.session_id
--   cross join params p
--   where private.attendance_term_key(s.starts_at) = p.term
-- ), step1 as (
--   select b.*,
--          case when not b.recheck then b.old_status
--               when b.marked_at <= b.baseline + make_interval(mins => p.grace) then 'present'::public.attendance_status
--               else 'tardy'::public.attendance_status end as new_status,
--          case when not b.recheck then b.old_minutes
--               when b.marked_at <= b.baseline + make_interval(mins => p.grace) then 0
--               else least(1440, ceil(extract(epoch from (b.marked_at - b.baseline)) / 60.0)::integer) end as new_minutes
--   from base b cross join params p
-- ), step2 as (
--   select s1.*,
--          (s1.new_status = 'tardy' and s1.new_minutes <= p.long_min and not s1.dead) as normal_tardy
--   from step1 s1 cross join params p
-- ), step3 as (
--   select s2.*,
--          case when s2.dead then 0
--               when s2.new_status = 'absent' then 1
--               when s2.new_status = 'tardy' and s2.new_minutes > p.long_min then 0.5
--               when s2.normal_tardy then
--                 (case when row_number() over (partition by s2.member_id, s2.scope, coalesce(s2.subgroup_id, 0), s2.normal_tardy
--                                               order by s2.starts_at, s2.session_id) > p.free then 1 else 0 end)
--               else 0 end::numeric as new_units
--   from step2 s2 cross join params p
-- )
-- select s3.session_id, s3.member_id, pr.full_name as member, s3.title as meeting, s3.starts_at, s3.source,
--        s3.old_status, s3.new_status, s3.old_minutes, s3.new_minutes, s3.old_units, s3.new_units,
--        case when (s3.old_status = 'absent' or (s3.old_status = 'tardy' and s3.old_units > 0))
--                  and not (s3.new_status = 'absent' or (s3.new_status = 'tardy' and s3.new_units > 0)) then 'follow-up waived'
--             when not (s3.old_status = 'absent' or (s3.old_status = 'tardy' and s3.old_units > 0))
--                  and (s3.new_status = 'absent' or (s3.new_status = 'tardy' and s3.new_units > 0)) then 'follow-up created or reopened'
--             else '' end as follow_up
-- from step3 s3
-- left join public.profiles pr on pr.id = s3.member_id
-- where (s3.old_status, s3.old_minutes, s3.old_units) is distinct from (s3.new_status, s3.new_minutes, s3.new_units)
-- order by pr.full_name, s3.starts_at;
-- DRY RUN END (marks)
--
-- DRY RUN BEGIN (follow-up items of excused absences)
-- select pr.full_name as member, s.title as meeting, s.starts_at, rem.status as follow_up_status, rem.assignment
-- from public.attendance_remediations rem
-- join public.attendance_sessions s on s.id = rem.session_id
-- join public.attendance_records r on r.session_id = rem.session_id and r.member_id = rem.member_id
-- left join public.profiles pr on pr.id = rem.member_id
-- where rem.status = 'pending' and r.status = 'excused'
--   and private.attendance_term_key(s.starts_at) = private.attendance_term_key(now())
-- order by pr.full_name, s.starts_at;
-- DRY RUN END (follow-up items of excused absences)

do $rerate$
declare
  v_term text := private.attendance_term_key(now());
  v_grace integer;
  v_has_cause boolean;
  c record;
begin
  select coalesce((select grace_minutes from public.attendance_settings where id), 5) into v_grace;

  drop table if exists attendance_rerate_before;
  create temporary table attendance_rerate_before on commit drop as
  select r.session_id, r.member_id, r.status, r.minutes_late, r.unexcused_units, r.source, r.note
  from public.attendance_records r
  join public.attendance_sessions s on s.id = r.session_id
  where private.attendance_term_key(s.starts_at) = v_term;

  -- The audit rows are written below, one per changed record; the status trigger
  -- would add a second, partial one.
  alter table public.attendance_records disable trigger audit_attendance_change;

  -- 1. Self check-ins measured again, with the grace. The row triggers of file 1
  --    set the units that need no ranking and re-rate the bucket.
  update public.attendance_records r
  set status = calc.new_status,
      minutes_late = calc.new_minutes,
      note = case
        when calc.new_status = 'present' and r.note = 'Checked in late with meeting code' then 'Checked in with meeting code'
        when calc.new_status = 'tardy' and r.note = 'Checked in with meeting code' then 'Checked in late with meeting code'
        else r.note end,
      updated_at = now()
  from (
    select r2.session_id, r2.member_id,
           case when r2.marked_at <= greatest(s.starts_at, coalesce(s.opened_at, s.starts_at)) + make_interval(mins => v_grace)
                then 'present'::public.attendance_status else 'tardy'::public.attendance_status end as new_status,
           case when r2.marked_at <= greatest(s.starts_at, coalesce(s.opened_at, s.starts_at)) + make_interval(mins => v_grace)
                then 0
                else least(1440, ceil(extract(epoch from (r2.marked_at - greatest(s.starts_at, coalesce(s.opened_at, s.starts_at)))) / 60.0)::integer)
           end as new_minutes
    from public.attendance_records r2
    join public.attendance_sessions s on s.id = r2.session_id
    where r2.source = 'self_check_in' and r2.status in ('present', 'tardy')
      and s.status <> 'canceled'
      and private.attendance_term_key(s.starts_at) = v_term
  ) calc
  where r.session_id = calc.session_id and r.member_id = calc.member_id
    and (r.status, r.minutes_late) is distinct from (calc.new_status, calc.new_minutes);

  -- 2. Every bucket of the term, by meeting date.
  perform private.rerate_attendance_term(v_term);

  -- 3. Excused absences need no follow-up.
  update public.attendance_remediations rem
  set status = 'waived', note = 'Waived: excused absences need no follow-up.', updated_at = now()
  from public.attendance_records r, public.attendance_sessions s
  where rem.status = 'pending'
    and r.session_id = rem.session_id and r.member_id = rem.member_id and r.status = 'excused'
    and s.id = rem.session_id and private.attendance_term_key(s.starts_at) = v_term;

  alter table public.attendance_records enable trigger audit_attendance_change;

  -- 4. One audit row per changed record.
  select exists (select 1 from information_schema.columns
                 where table_schema = 'public' and table_name = 'attendance_record_audit' and column_name = 'cause')
  into v_has_cause;
  for c in
    select r.session_id, r.member_id, r.source, r.status as new_status, r.minutes_late as new_minutes, r.unexcused_units as new_units,
           b.status as old_status, b.minutes_late as old_minutes, b.unexcused_units as old_units
    from public.attendance_records r
    join attendance_rerate_before b on b.session_id = r.session_id and b.member_id = r.member_id
    where (b.status, b.minutes_late, b.unexcused_units) is distinct from (r.status, r.minutes_late, r.unexcused_units)
  loop
    -- The cause goes in with the row itself. Once the audit-trail file has run the table is append-only,
    -- so setting the cause with a later UPDATE would be refused (this file can run after it: the test
    -- replays it, and the test project got the audit-trail file first).
    execute format(
      'insert into public.attendance_record_audit(session_id, member_id, previous_status, new_status, source, note, changed_by%s)
       values ($1, $2, $3, $4, $5, $6, null%s)',
      case when v_has_cause then ', cause' else '' end,
      case when v_has_cause then ', $7' else '' end)
    using c.session_id, c.member_id, c.old_status, c.new_status, c.source,
          'rerate_policy_2026_12: status ' || c.old_status || ' to ' || c.new_status
            || ', minutes ' || c.old_minutes || ' to ' || c.new_minutes
            || ', units ' || c.old_units || ' to ' || c.new_units,
          'rerate_policy_2026_12'::text;
  end loop;
end
$rerate$;
