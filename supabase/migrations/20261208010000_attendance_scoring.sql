-- Attendance scoring fixes (chunk A of the attendance plan, file 1 of 2).
-- Release-order section 1. Tests: 93_attendance_scoring.test.sql and
-- concurrency/93_attendance_rerate_race.sh. File 2
-- (20261208010100_attendance_rerate_current_term.sql) is the one-time re-rate
-- of the current term and is applied only after its dry-run list is approved.
--
-- Six problems of the attendance review, one change of approach: a record's
-- units are no longer computed alone, in entry order, when it is written. One
-- function, private.rerate_attendance_bucket, ranks a member's normal tardies
-- of a "bucket" (member, workspace, group, term) by meeting date, and every
-- path that can change a ranking calls it.
--
--   1. No grace period: a check-in within grace_minutes (default 5) of the
--      baseline is present.
--   2. Lateness was counted from the scheduled start. The baseline is now the
--      later of the scheduled start and the moment the check-in opened.
--   3. Voiding a meeting could raise penalties (its own entry-order re-rate,
--      deleted here). A trigger on attendance_sessions re-rates by date.
--   4. Correcting an early tardy could add a penalty. Any write to a normal
--      tardy re-rates the bucket by date.
--   5. Denying a lateness form turned a tardy into an absence. Deny leaves a
--      present or tardy mark as it is, and writes "absent" only when the member
--      has no mark and the meeting is closed.
--   6. Tardies of different groups were pooled. The bucket includes subgroup_id,
--      so each group has its own free-tardy allowance.
--   Also: an excused absence needs no follow-up (remediation) item.
--
-- Changes to what the deployed screens can see: a check-in that used to be
-- "tardy 1" is now present when it is inside the grace, and an executive who
-- denies a lateness form no longer turns the mark into an absence. Neither
-- refuses anything. Safe to run twice (create or replace, drop if exists,
-- add column if not exists).
--
-- Owned by this file (and by no other chunk): calculate_attendance_units,
-- attendance_lateness, rerate_attendance_bucket, the three remediation trigger
-- functions, the meeting-change trigger, void_attendance_session,
-- review_attendance_excuse (deny fix only), check_in_attendance(text) (grace
-- only), set_attendance_rules, the settings columns.

-- ---------------------------------------------------------------------------
-- Settings
-- ---------------------------------------------------------------------------
alter table public.attendance_settings
  add column if not exists grace_minutes integer not null default 5 check (grace_minutes between 0 and 30),
  add column if not exists free_tardies integer not null default 3 check (free_tardies between 0 and 20),
  add column if not exists long_tardy_minutes integer not null default 10 check (long_tardy_minutes between 1 and 120),
  add column if not exists excuse_deadline_days integer not null default 7 check (excuse_deadline_days between 1 and 60);

-- ---------------------------------------------------------------------------
-- Lateness: the grace and the baseline
-- ---------------------------------------------------------------------------
create or replace function private.attendance_lateness(p_session_id bigint, p_at timestamptz)
returns table(status public.attendance_status, minutes_late integer)
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_start timestamptz;
  v_opened timestamptz;
  v_grace integer;
  v_baseline timestamptz;
begin
  select s.starts_at, s.opened_at into v_start, v_opened
  from public.attendance_sessions s where s.id = p_session_id;
  select coalesce((select grace_minutes from public.attendance_settings where id), 5) into v_grace;
  -- A meeting opened late is measured from the moment it opened.
  v_baseline := greatest(v_start, coalesce(v_opened, v_start));
  if p_at <= v_baseline + make_interval(mins => v_grace) then
    return query select 'present'::public.attendance_status, 0;
  else
    return query select 'tardy'::public.attendance_status,
      least(1440, ceil(extract(epoch from (p_at - v_baseline)) / 60.0)::integer);
  end if;
end;
$$;
revoke all on function private.attendance_lateness(bigint, timestamptz) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Units that do not depend on any other record
-- ---------------------------------------------------------------------------
-- absent 1, long tardy 0.5, present and excused 0, anything in a canceled or
-- non-counting meeting 0. A normal tardy is 0 here; the bucket re-rate ranks it.
create or replace function private.attendance_base_units(
  p_status public.attendance_status, p_minutes_late integer, p_dead boolean, p_long integer
)
returns numeric
language sql
immutable
set search_path = ''
as $$
  select case
    when p_dead then 0
    when p_status = 'absent' then 1
    when p_status = 'tardy' and p_minutes_late > p_long then 0.5
    else 0
  end::numeric;
$$;
revoke all on function private.attendance_base_units(public.attendance_status, integer, boolean, integer) from public, anon, authenticated;

create or replace function private.calculate_attendance_units()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_long integer;
  v_dead boolean;
begin
  if new.status <> 'tardy' then new.minutes_late := 0; end if;
  select coalesce((select long_tardy_minutes from public.attendance_settings where id), 10) into v_long;
  select (s.status = 'canceled' or not s.counts_toward_metrics) into v_dead
  from public.attendance_sessions s where s.id = new.session_id;
  new.unexcused_units := private.attendance_base_units(new.status, new.minutes_late, coalesce(v_dead, false), v_long);
  -- A normal tardy is ranked by the AFTER trigger. Keep the units it already
  -- has when the same normal tardy is only edited, so a typo fix does not
  -- flicker the follow-up item on and off.
  if new.status = 'tardy' and new.minutes_late <= v_long and not coalesce(v_dead, false)
     and tg_op = 'UPDATE' and old.status = 'tardy' and old.minutes_late <= v_long
     and old.session_id = new.session_id and old.member_id = new.member_id then
    new.unexcused_units := old.unexcused_units;
  end if;
  return new;
end;
$$;
revoke all on function private.calculate_attendance_units() from public, anon, authenticated;

drop trigger if exists calculate_attendance_units on public.attendance_records;
create trigger calculate_attendance_units
  before insert or update of session_id, member_id, status, minutes_late
  on public.attendance_records for each row execute function private.calculate_attendance_units();

-- ---------------------------------------------------------------------------
-- The re-rate of one bucket
-- ---------------------------------------------------------------------------
create or replace function private.rerate_attendance_bucket(
  p_member uuid, p_scope public.attendance_scope, p_subgroup_id bigint, p_term text
)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_free integer;
  v_long integer;
begin
  perform pg_advisory_xact_lock(hashtextextended(
    'attendance-bucket:' || p_member::text || ':' || p_scope::text || ':' || coalesce(p_subgroup_id, 0)::text || ':' || p_term, 0));
  select coalesce((select free_tardies from public.attendance_settings where id), 3),
         coalesce((select long_tardy_minutes from public.attendance_settings where id), 10)
  into v_free, v_long;

  update public.attendance_records target
  set unexcused_units = ranked.units
  from (
    select r.session_id, r.member_id,
           case when row_number() over (order by s.starts_at, s.id) > v_free then 1 else 0 end as units
    from public.attendance_records r
    join public.attendance_sessions s on s.id = r.session_id
    where r.member_id = p_member
      and r.status = 'tardy'
      and r.minutes_late <= v_long
      and s.status <> 'canceled'
      and s.counts_toward_metrics
      and s.scope = p_scope
      and s.subgroup_id is not distinct from p_subgroup_id
      and private.attendance_term_key(s.starts_at) = p_term
  ) ranked
  where target.session_id = ranked.session_id
    and target.member_id = ranked.member_id
    and target.unexcused_units is distinct from ranked.units;
end;
$$;
revoke all on function private.rerate_attendance_bucket(uuid, public.attendance_scope, bigint, text) from public, anon, authenticated;

-- After any write to a normal tardy: re-rate the old and the new bucket.
create or replace function private.rerate_attendance_after_mark()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_long integer;
  s_old public.attendance_sessions;
  s_new public.attendance_sessions;
  v_old_term text;
  v_new_term text;
  v_old_set boolean := false;
  v_new_set boolean := false;
  v_same boolean := false;
begin
  select coalesce((select long_tardy_minutes from public.attendance_settings where id), 10) into v_long;
  if tg_op in ('UPDATE', 'DELETE') and old.status = 'tardy' and old.minutes_late <= v_long then
    select * into s_old from public.attendance_sessions where id = old.session_id;
    -- No meeting row: the whole meeting is being deleted.
    if found then v_old_set := true; v_old_term := private.attendance_term_key(s_old.starts_at); end if;
  end if;
  if tg_op in ('INSERT', 'UPDATE') and new.status = 'tardy' and new.minutes_late <= v_long then
    select * into s_new from public.attendance_sessions where id = new.session_id;
    if found then v_new_set := true; v_new_term := private.attendance_term_key(s_new.starts_at); end if;
  end if;
  if v_old_set then
    perform private.rerate_attendance_bucket(old.member_id, s_old.scope, s_old.subgroup_id, v_old_term);
  end if;
  if v_old_set and v_new_set then
    v_same := old.member_id = new.member_id and s_old.scope = s_new.scope
              and s_old.subgroup_id is not distinct from s_new.subgroup_id and v_old_term = v_new_term;
  end if;
  if v_new_set and not v_same then
    perform private.rerate_attendance_bucket(new.member_id, s_new.scope, s_new.subgroup_id, v_new_term);
  end if;
  return null;
end;
$$;
revoke all on function private.rerate_attendance_after_mark() from public, anon, authenticated;

-- The name starts with z on purpose: AFTER triggers of one event fire by name,
-- and this one must run after the remediation triggers of the same write, so
-- that the units it changes are the ones they see last (see the test that pins
-- the order).
drop trigger if exists relower_tardies_after_delete on public.attendance_records;
drop trigger if exists z_rerate_attendance_after_mark on public.attendance_records;
create trigger z_rerate_attendance_after_mark
  after insert or update of status, minutes_late, session_id, member_id or delete
  on public.attendance_records for each row execute function private.rerate_attendance_after_mark();

drop function if exists private.relower_tardies_after_delete();

-- After a meeting is canceled or voided, or moves to another term, workspace or
-- group, or changes whether it counts: its records follow, and so do the
-- buckets they were in.
create or replace function private.rerate_attendance_after_meeting_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_long integer;
  v_dead boolean;
  v_old_term text := private.attendance_term_key(old.starts_at);
  v_new_term text := private.attendance_term_key(new.starts_at);
  m record;
begin
  select coalesce((select long_tardy_minutes from public.attendance_settings where id), 10) into v_long;
  v_dead := new.status = 'canceled' or not new.counts_toward_metrics;

  -- Units that need no ranking, then everything in a meeting that no longer counts.
  update public.attendance_records r
  set unexcused_units = private.attendance_base_units(r.status, r.minutes_late, v_dead, v_long)
  where r.session_id = new.id
    and (v_dead or not (r.status = 'tardy' and r.minutes_late <= v_long))
    and r.unexcused_units is distinct from private.attendance_base_units(r.status, r.minutes_late, v_dead, v_long);

  for m in
    select distinct r.member_id from public.attendance_records r
    where r.session_id = new.id and r.status = 'tardy' and r.minutes_late <= v_long
  loop
    perform private.rerate_attendance_bucket(m.member_id, old.scope, old.subgroup_id, v_old_term);
    if not (old.scope = new.scope and old.subgroup_id is not distinct from new.subgroup_id and v_old_term = v_new_term) then
      perform private.rerate_attendance_bucket(m.member_id, new.scope, new.subgroup_id, v_new_term);
    end if;
  end loop;
  return null;
end;
$$;
revoke all on function private.rerate_attendance_after_meeting_change() from public, anon, authenticated;

drop trigger if exists rerate_attendance_after_meeting_change on public.attendance_sessions;
create trigger rerate_attendance_after_meeting_change
  after update of status, starts_at, counts_toward_metrics, scope, subgroup_id
  on public.attendance_sessions for each row
  when (
    (old.status is distinct from new.status and new.status = 'canceled')
    or old.starts_at is distinct from new.starts_at
    or old.counts_toward_metrics is distinct from new.counts_toward_metrics
    or old.scope is distinct from new.scope
    or old.subgroup_id is distinct from new.subgroup_id
  )
  execute function private.rerate_attendance_after_meeting_change();

-- Re-rates every record of one term: units that need no ranking first, then
-- every bucket that holds a normal tardy. Used by set_attendance_rules and by
-- the one-time re-rate (file 2).
create or replace function private.rerate_attendance_term(p_term text)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_long integer;
  b record;
begin
  select coalesce((select long_tardy_minutes from public.attendance_settings where id), 10) into v_long;
  update public.attendance_records r
  set unexcused_units = private.attendance_base_units(r.status, r.minutes_late, (s.status = 'canceled' or not s.counts_toward_metrics), v_long)
  from public.attendance_sessions s
  where s.id = r.session_id
    and private.attendance_term_key(s.starts_at) = p_term
    and ((s.status = 'canceled' or not s.counts_toward_metrics) or not (r.status = 'tardy' and r.minutes_late <= v_long))
    and r.unexcused_units is distinct from
        private.attendance_base_units(r.status, r.minutes_late, (s.status = 'canceled' or not s.counts_toward_metrics), v_long);
  for b in
    select distinct r.member_id, s.scope, s.subgroup_id
    from public.attendance_records r
    join public.attendance_sessions s on s.id = r.session_id
    where private.attendance_term_key(s.starts_at) = p_term
      and r.status = 'tardy' and r.minutes_late <= v_long
    order by r.member_id, s.scope, s.subgroup_id
  loop
    perform private.rerate_attendance_bucket(b.member_id, b.scope, b.subgroup_id, p_term);
  end loop;
end;
$$;
revoke all on function private.rerate_attendance_term(text) from public, anon, authenticated;

-- The old entry-order calculation is gone.
drop function if exists private.attendance_unexcused_units(bigint, uuid, public.attendance_status, integer);

-- ---------------------------------------------------------------------------
-- Follow-up items: an excused absence needs none
-- ---------------------------------------------------------------------------
create or replace function private.sync_attendance_remediation()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.status = 'absent' or (new.status = 'tardy' and new.unexcused_units > 0) then
    insert into public.attendance_remediations(session_id, member_id, assigned_by)
    values (new.session_id, new.member_id, auth.uid())
    on conflict (session_id, member_id) do nothing;
  end if;
  return new;
end;
$$;
revoke all on function private.sync_attendance_remediation() from public;

create or replace function private.waive_stale_attendance_remediation()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (old.status = 'absent' or (old.status = 'tardy' and old.unexcused_units > 0))
     and not (new.status = 'absent' or (new.status = 'tardy' and new.unexcused_units > 0)) then
    update public.attendance_remediations
    set status = 'waived',
        note = trim(coalesce(note || ' ', '') || 'Waived automatically: the attendance record no longer counts.'),
        updated_at = now()
    where session_id = new.session_id and member_id = new.member_id and status = 'pending';
  end if;
  return null;
end;
$$;
revoke all on function private.waive_stale_attendance_remediation() from public, anon, authenticated;

create or replace function private.reopen_waived_attendance_remediation()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.status = 'absent' or (new.status = 'tardy' and new.unexcused_units > 0) then
    -- A voided meeting no longer counts: leave its remediations as they are.
    if exists (select 1 from public.attendance_sessions s where s.id = new.session_id and s.status = 'canceled') then
      return null;
    end if;
    update public.attendance_remediations
    set status = 'pending',
        note = nullif(trim(regexp_replace(note, '\s*Waived automatically: the attendance record no longer counts\.$', '')), ''),
        updated_at = now()
    where session_id = new.session_id
      and member_id = new.member_id
      and status = 'waived'
      and completed_at is null
      and note like '%Waived automatically: the attendance record no longer counts.';
  end if;
  return null;
end;
$$;
revoke all on function private.reopen_waived_attendance_remediation() from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- Void: no re-rate of its own; the meeting-change trigger does it by date
-- ---------------------------------------------------------------------------
create or replace function public.void_attendance_session(p_session_id bigint, p_reason text)
returns public.attendance_sessions
language plpgsql security definer set search_path = '' as $$
declare
  target public.attendance_sessions;
  result public.attendance_sessions;
  v_reason text := trim(coalesce(p_reason, ''));
begin
  if not private.is_executive() then raise exception 'executive permission required' using errcode = '42501'; end if;
  if char_length(v_reason) < 3 then raise exception 'Say why this meeting is being voided' using errcode = '22023'; end if;
  select * into target from public.attendance_sessions where id = p_session_id for update;
  if not found then raise exception 'Meeting not found' using errcode = 'P0002'; end if;
  if target.status <> 'closed' then
    raise exception 'Only closed meetings can be voided. Cancel a draft or open meeting instead.' using errcode = '22023';
  end if;

  -- First, so these say "Meeting voided" before the records are zeroed and the
  -- automatic waiver would otherwise get there first.
  update public.attendance_remediations
  set status = 'waived', note = left('Meeting voided: ' || v_reason, 500), updated_at = now()
  where session_id = p_session_id and status = 'pending';

  update public.attendance_excuses
  set status = 'withdrawn', reviewed_by = auth.uid(), reviewed_at = now(), review_note = 'Meeting voided'
  where session_id = p_session_id and status = 'pending';

  -- The trigger on attendance_sessions zeroes this meeting's records and
  -- re-rates, by date, every bucket that had a tardy in it.
  update public.attendance_sessions
  set status = 'canceled', canceled_at = now(), cancel_reason = left(v_reason, 500), counts_toward_metrics = false
  where id = p_session_id
  returning * into result;
  return result;
end;
$$;

-- ---------------------------------------------------------------------------
-- Deny keeps a present or tardy mark
-- ---------------------------------------------------------------------------
create or replace function public.review_attendance_excuse(p_excuse_id bigint, p_decision text, p_note text default '')
returns public.attendance_excuses language plpgsql security definer set search_path = '' as $$
declare
  result public.attendance_excuses;
  v_existing public.attendance_status;
begin
  if not private.is_executive() then raise exception 'executive permission required' using errcode = '42501'; end if;
  if p_decision not in ('approved', 'denied') then raise exception 'decision must be approved or denied'; end if;
  update public.attendance_excuses
  set status = p_decision::public.attendance_excuse_status,
      reviewed_by = auth.uid(),
      reviewed_at = now(),
      review_note = nullif(trim(p_note), '')
  where id = p_excuse_id and status = 'pending'
  returning * into result;
  if not found then raise exception 'excuse not found or already reviewed'; end if;

  if p_decision = 'approved' then
    insert into public.attendance_records(session_id, member_id, status, source, note, marked_by, marked_at)
    values (result.session_id, result.member_id, 'excused', 'excuse_approval', coalesce(nullif(trim(p_note), ''), 'Excuse approved'), auth.uid(), now())
    on conflict (session_id, member_id) do update set
      status = case when public.attendance_records.status = 'present' then public.attendance_records.status else 'excused' end,
      source = case when public.attendance_records.status = 'present' then public.attendance_records.source else 'excuse_approval' end,
      note = case when public.attendance_records.status = 'present' then public.attendance_records.note else excluded.note end,
      marked_by = case when public.attendance_records.status = 'present' then public.attendance_records.marked_by else auth.uid() end,
      marked_at = case when public.attendance_records.status = 'present' then public.attendance_records.marked_at else now() end,
      updated_at = now();
  else
    select r.status into v_existing from public.attendance_records r
    where r.session_id = result.session_id and r.member_id = result.member_id;
    if found and v_existing in ('present', 'tardy') then
      null;  -- the member came; a denied form does not undo that
    elsif found then
      update public.attendance_records
      set status = 'absent', source = 'executive',
          note = coalesce(nullif(trim(p_note), ''), 'Absence form denied'),
          marked_by = auth.uid(), marked_at = now(), updated_at = now()
      where session_id = result.session_id and member_id = result.member_id;
    elsif exists (select 1 from public.attendance_sessions s where s.id = result.session_id and s.status = 'closed') then
      insert into public.attendance_records(session_id, member_id, status, source, note, marked_by, marked_at)
      values (result.session_id, result.member_id, 'absent', 'executive', coalesce(nullif(trim(p_note), ''), 'Absence form denied'), auth.uid(), now());
    end if;
    -- An open meeting with no mark yet: nothing is written; closing the meeting marks the member absent.
  end if;
  return result;
end;
$$;

-- ---------------------------------------------------------------------------
-- Self check-in with the grace (the old fixed-code function)
-- ---------------------------------------------------------------------------
create or replace function public.check_in_attendance(p_code text)
returns public.attendance_records
language plpgsql
security definer
set search_path = ''
as $$
declare
  target public.attendance_sessions;
  result public.attendance_records;
  checkin_status public.attendance_status;
  late_minutes integer;
begin
  if auth.uid() is null then raise exception 'sign in required' using errcode = '42501'; end if;
  select * into target
  from public.attendance_sessions
  where status = 'open'
    and code_expires_at > now()
    and code_hash = extensions.crypt(trim(p_code), code_hash)
  order by opened_at desc limit 1;
  if not found then raise exception 'The code is invalid or has expired'; end if;
  -- On the roster snapshot AND, for a group meeting, still an active member of the group.
  if not (target.id = any ((select private.my_attendance_session_ids())::bigint[])) then raise exception 'You are not eligible for this meeting' using errcode = '42501'; end if;

  select l.status, l.minutes_late into checkin_status, late_minutes from private.attendance_lateness(target.id, now()) l;
  insert into public.attendance_records(session_id, member_id, status, source, note, marked_by, marked_at, minutes_late)
  values (target.id, auth.uid(), checkin_status, 'self_check_in', case when checkin_status = 'tardy' then 'Checked in late with meeting code' else 'Checked in with meeting code' end, auth.uid(), now(), late_minutes)
  on conflict (session_id, member_id) do update set
    status = excluded.status,
    source = 'self_check_in',
    note = excluded.note,
    marked_by = auth.uid(),
    marked_at = now(),
    minutes_late = excluded.minutes_late,
    updated_at = now()
  returning * into result;
  return result;
end;
$$;

-- ---------------------------------------------------------------------------
-- Executive rules, with a consistent re-rate of the current term
-- ---------------------------------------------------------------------------
create or replace function public.set_attendance_rules(
  p_grace integer, p_free_tardies integer, p_long_tardy integer, p_deadline_days integer
)
returns public.attendance_settings
language plpgsql security definer set search_path = '' as $$
declare result public.attendance_settings;
begin
  if not private.is_executive() then raise exception 'executive permission required' using errcode = '42501'; end if;
  if p_grace is null or p_grace not between 0 and 30 then raise exception 'The grace period must be between 0 and 30 minutes' using errcode = '22023'; end if;
  if p_free_tardies is null or p_free_tardies not between 0 and 20 then raise exception 'Free tardies must be between 0 and 20' using errcode = '22023'; end if;
  if p_long_tardy is null or p_long_tardy not between 1 and 120 then raise exception 'A long tardy must start between 1 and 120 minutes' using errcode = '22023'; end if;
  if p_deadline_days is null or p_deadline_days not between 1 and 60 then raise exception 'The absence form deadline must be between 1 and 60 days' using errcode = '22023'; end if;
  insert into public.attendance_settings(id, grace_minutes, free_tardies, long_tardy_minutes, excuse_deadline_days, updated_by, updated_at)
  values (true, p_grace, p_free_tardies, p_long_tardy, p_deadline_days, auth.uid(), now())
  on conflict (id) do update set
    grace_minutes = excluded.grace_minutes,
    free_tardies = excluded.free_tardies,
    long_tardy_minutes = excluded.long_tardy_minutes,
    excuse_deadline_days = excluded.excuse_deadline_days,
    updated_by = excluded.updated_by,
    updated_at = now()
  returning * into result;
  -- The grace applies to check-ins from now on; it does not rewrite past ones.
  -- Everything that depends on the other rules is re-rated in this transaction.
  perform private.rerate_attendance_term(private.attendance_term_key(now()));
  return result;
end;
$$;

revoke all on function public.void_attendance_session(bigint, text) from public, anon;
revoke all on function public.review_attendance_excuse(bigint, text, text) from public, anon;
revoke all on function public.check_in_attendance(text) from public, anon;
revoke all on function public.set_attendance_rules(integer, integer, integer, integer) from public, anon;
grant execute on function public.void_attendance_session(bigint, text) to authenticated;
grant execute on function public.review_attendance_excuse(bigint, text, text) to authenticated;
grant execute on function public.check_in_attendance(text) to authenticated;
grant execute on function public.set_attendance_rules(integer, integer, integer, integer) to authenticated;
