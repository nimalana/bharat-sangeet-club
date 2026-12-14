-- Attendance audit trail (plan chunk D, file 3): a fuller log of every mark, a log of what happens to a
-- meeting, append-only guards on both, an audit that outlives account deletion, and one function to read it.
--
-- RELEASE ORDER: safe to apply BEFORE the new frontend. It adds columns, a table, triggers and a function; no
-- existing call is refused and no existing screen reads the new objects. The one visible change is that
-- attendance_record_audit rows now outlive the member they are about (see "Account deletion" below).
--
-- WHAT IS RECORDED
--   attendance_record_audit  one row per change of a mark: status, minutes late, note, source or unexcused units.
--                            It gains previous_minutes_late, new_minutes_late, previous_note, previous_source,
--                            previous_units, new_units and cause. A 30 minute tardy edited to 2 minutes reads 30 -> 2.
--   attendance_session_events  one row per thing that happens to a meeting: created, edited, renamed, opened,
--                            code_reset, display_opened, closed, auto_closed, canceled, voided, deleted.
--                            created/edited/renamed/opened/closed/auto_closed/canceled/voided/deleted are written by
--                            a trigger on attendance_sessions, so no function has to remember to. code_reset and
--                            display_opened are written by the rotating-code functions (chunk B).
--
-- THE CAUSE. A function that writes marks says why with
--     perform set_config('attendance.cause', '<cause>', true);
-- before it writes; the trigger reads it with current_setting('attendance.cause', true). With nothing set the
-- trigger falls back to what the row itself says (a self check-in is check_in, an approved excuse is
-- excuse_decision, a change of only the units is rerate) and then to officer_mark when an executive is signed in
-- and system otherwise. The setting lasts for the transaction, so a function that sets it clears it again.
--
-- APPEND-ONLY, for every role including the owner (a trigger that fires ALWAYS refuses UPDATE, DELETE and
-- TRUNCATE), exactly like content_audit_log. The one exception is a foreign key setting its own column to NULL
-- (a member's account or a meeting being deleted); nothing else about the row may change then. Retention is a
-- deliberate, manual act of whoever owns the database: disable the trigger, delete, enable it again.
--
-- ACCOUNT DELETION. 20261206220000_self_service_account deletes a member's own attendance on purpose. Through
-- member_id ... on delete cascade it also deleted the audit rows about that member, including what officers did.
-- member_id becomes nullable with on delete set null, so the officers' side of the history survives and the
-- member shows as "Deleted account". The same change is made to session_id, which a deleted draft would
-- otherwise cascade through (the append-only guard would refuse the delete).
--
-- READING. public.list_attendance_audit(...) is SECURITY INVOKER: the executive-only select policies on both
-- tables apply, and the function refuses everyone else with 42501. Group leaders get access with the leader chunk.
--
-- Safe to run twice. Tests: 94_attendance_audit.test.sql.

-- ---------------------------------------------------------------------------
-- 1. attendance_record_audit: more columns, survives account deletion
-- ---------------------------------------------------------------------------
alter table public.attendance_record_audit
  add column if not exists previous_minutes_late integer,
  add column if not exists new_minutes_late integer,
  add column if not exists previous_note text,
  add column if not exists previous_source public.attendance_mark_source,
  add column if not exists previous_units numeric(4,2),
  add column if not exists new_units numeric(4,2),
  add column if not exists cause text;

alter table public.attendance_record_audit alter column member_id drop not null;
alter table public.attendance_record_audit alter column session_id drop not null;

do $$
declare
  v_name text;
begin
  for v_name in
    select c.conname from pg_constraint c
    where c.conrelid = 'public.attendance_record_audit'::regclass and c.contype = 'f'
      and c.confrelid in ('public.profiles'::regclass, 'public.attendance_sessions'::regclass)
      and c.conkey <> (select array_agg(a.attnum) from pg_attribute a
                       where a.attrelid = 'public.attendance_record_audit'::regclass and a.attname = 'changed_by')
  loop
    execute format('alter table public.attendance_record_audit drop constraint %I', v_name);
  end loop;
end $$;

alter table public.attendance_record_audit
  add constraint attendance_record_audit_member_id_fkey
    foreign key (member_id) references public.profiles(id) on delete set null,
  add constraint attendance_record_audit_session_id_fkey
    foreign key (session_id) references public.attendance_sessions(id) on delete set null;

-- the table's only other foreign key column that is not indexed, used by "History for this member"
create index if not exists attendance_audit_member_idx on public.attendance_record_audit (member_id, changed_at desc);
create index if not exists attendance_audit_changed_at_idx on public.attendance_record_audit (changed_at desc, id desc);

-- ---------------------------------------------------------------------------
-- 2. attendance_session_events
-- ---------------------------------------------------------------------------
create table if not exists public.attendance_session_events (
  id bigint generated always as identity primary key,
  session_id bigint references public.attendance_sessions(id) on delete set null,
  action text not null,
  actor uuid,
  detail jsonb not null default '{}'::jsonb,
  at timestamptz not null default now(),
  constraint attendance_session_events_action_check check (action in (
    'created', 'edited', 'renamed', 'opened', 'code_reset', 'display_opened', 'closed', 'auto_closed', 'canceled', 'voided', 'deleted'))
);
create index if not exists attendance_session_events_session_idx on public.attendance_session_events (session_id, at desc, id desc);
create index if not exists attendance_session_events_at_idx on public.attendance_session_events (at desc, id desc);

alter table public.attendance_session_events enable row level security;
revoke all on table public.attendance_session_events from public, anon, authenticated;
grant select on table public.attendance_session_events to authenticated;

drop policy if exists "Active members only" on public.attendance_session_events;
create policy "Active members only" on public.attendance_session_events
  as restrictive for all to authenticated
  using ((select private.is_active_member()))
  with check ((select private.is_active_member()));

drop policy if exists "Executives read attendance session events" on public.attendance_session_events;
create policy "Executives read attendance session events" on public.attendance_session_events
  for select to authenticated
  using ((select private.is_executive()));

-- the rule every public table follows (20_deactivation.test.sql): a deactivated person writes nothing
drop trigger if exists block_deactivated_writer on public.attendance_session_events;
create trigger block_deactivated_writer before insert or update or delete on public.attendance_session_events
  for each statement execute function private.block_deactivated_writer();

-- ---------------------------------------------------------------------------
-- 3. Append-only guards on both tables
-- ---------------------------------------------------------------------------
-- tg_argv lists the columns a foreign key may set to NULL on its own.
create or replace function private.refuse_attendance_audit_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_col text;
begin
  if tg_op = 'UPDATE' then
    -- a foreign key's own ON DELETE SET NULL: only the listed columns, only to NULL, nothing else different
    if (to_jsonb(new) - tg_argv) = (to_jsonb(old) - tg_argv) then
      foreach v_col in array tg_argv loop
        if (to_jsonb(new) -> v_col) is distinct from 'null'::jsonb and (to_jsonb(new) -> v_col) is distinct from (to_jsonb(old) -> v_col) then
          raise exception 'The attendance audit log is append-only' using errcode = '42501';
        end if;
      end loop;
      return new;
    end if;
  end if;
  raise exception 'The attendance audit log is append-only' using errcode = '42501';
end;
$$;
revoke all on function private.refuse_attendance_audit_change() from public, anon, authenticated;

drop trigger if exists refuse_attendance_audit_change on public.attendance_record_audit;
create trigger refuse_attendance_audit_change before update or delete on public.attendance_record_audit
  for each row execute function private.refuse_attendance_audit_change('member_id', 'session_id');
alter table public.attendance_record_audit enable always trigger refuse_attendance_audit_change;

drop trigger if exists refuse_attendance_audit_truncate on public.attendance_record_audit;
create trigger refuse_attendance_audit_truncate before truncate on public.attendance_record_audit
  for each statement execute function private.refuse_attendance_audit_change();
alter table public.attendance_record_audit enable always trigger refuse_attendance_audit_truncate;

drop trigger if exists refuse_attendance_audit_change on public.attendance_session_events;
create trigger refuse_attendance_audit_change before update or delete on public.attendance_session_events
  for each row execute function private.refuse_attendance_audit_change('session_id');
alter table public.attendance_session_events enable always trigger refuse_attendance_audit_change;

drop trigger if exists refuse_attendance_audit_truncate on public.attendance_session_events;
create trigger refuse_attendance_audit_truncate before truncate on public.attendance_session_events
  for each statement execute function private.refuse_attendance_audit_change();
alter table public.attendance_session_events enable always trigger refuse_attendance_audit_truncate;

-- ---------------------------------------------------------------------------
-- 4. The mark trigger: one row when something that matters changed
-- ---------------------------------------------------------------------------
create or replace function private.audit_attendance_change()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_cause text := nullif(current_setting('attendance.cause', true), '');
begin
  if tg_op = 'UPDATE'
     and old.status is not distinct from new.status
     and old.minutes_late is not distinct from new.minutes_late
     and old.note is not distinct from new.note
     and old.source is not distinct from new.source
     and old.unexcused_units is not distinct from new.unexcused_units then
    return new;
  end if;

  if v_cause is null then
    v_cause := case
      when new.source = 'self_check_in' then 'check_in'
      when new.source = 'excuse_approval' then 'excuse_decision'
      when new.source = 'session_close' then 'session_close'
      when tg_op = 'UPDATE'
           and old.status is not distinct from new.status
           and old.minutes_late is not distinct from new.minutes_late
           and old.note is not distinct from new.note
           and old.source is not distinct from new.source then 'rerate'
      when auth.uid() is not null and private.is_executive() then 'officer_mark'
      else 'system'
    end;
  end if;

  insert into public.attendance_record_audit(
    session_id, member_id, previous_status, new_status, source, note, changed_by,
    previous_minutes_late, new_minutes_late, previous_note, previous_source, previous_units, new_units, cause)
  values (
    new.session_id, new.member_id,
    case when tg_op = 'UPDATE' then old.status end, new.status, new.source, new.note, auth.uid(),
    case when tg_op = 'UPDATE' then old.minutes_late end, new.minutes_late,
    case when tg_op = 'UPDATE' then old.note end,
    case when tg_op = 'UPDATE' then old.source end,
    case when tg_op = 'UPDATE' then old.unexcused_units end, new.unexcused_units,
    v_cause);
  return new;
end;
$$;
revoke all on function private.audit_attendance_change() from public, anon, authenticated;

drop trigger if exists audit_attendance_change on public.attendance_records;
create trigger audit_attendance_change
  after insert or update of status, minutes_late, note, source, unexcused_units on public.attendance_records
  for each row execute function private.audit_attendance_change();

-- Clearing a mark deletes the row, which no row trigger above sees, so the function writes its own audit row.
-- Same body as 20261126235100 with the new columns filled.
create or replace function public.clear_attendance_status(p_session_id bigint, p_member_id uuid)
returns void
language plpgsql security definer set search_path = '' as $$
declare removed public.attendance_records;
begin
  if not private.is_executive() then raise exception 'executive permission required' using errcode = '42501'; end if;
  if exists (select 1 from public.attendance_sessions where id = p_session_id and status = 'canceled') then
    raise exception 'This meeting was canceled, so its marks cannot be changed' using errcode = '22023';
  end if;
  delete from public.attendance_records
  where session_id = p_session_id and member_id = p_member_id
  returning * into removed;
  if not found then raise exception 'There is no mark to clear for this member' using errcode = 'P0002'; end if;

  insert into public.attendance_record_audit(
    session_id, member_id, previous_status, new_status, source, note, changed_by,
    previous_minutes_late, new_minutes_late, previous_note, previous_source, previous_units, new_units, cause)
  values (
    p_session_id, p_member_id, removed.status, null, 'executive', 'Mark cleared', auth.uid(),
    removed.minutes_late, null, removed.note, removed.source, removed.unexcused_units, null, 'clear');

  delete from public.attendance_remediations
  where session_id = p_session_id and member_id = p_member_id and status = 'pending';
end;
$$;
revoke all on function public.clear_attendance_status(bigint, uuid) from public, anon;
grant execute on function public.clear_attendance_status(bigint, uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- 5. Meeting events, written by a trigger on attendance_sessions
-- ---------------------------------------------------------------------------
create or replace function private.audit_attendance_session()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_action text;
  v_detail jsonb := '{}'::jsonb;
  v_cause text := nullif(current_setting('attendance.cause', true), '');
begin
  if tg_op = 'INSERT' then
    v_action := 'created';
    v_detail := jsonb_build_object('title', new.title, 'scope', new.scope, 'subgroup_id', new.subgroup_id, 'starts_at', new.starts_at);
  elsif tg_op = 'DELETE' then
    -- the meeting is gone, so the event cannot point at it: the id and title travel in detail
    insert into public.attendance_session_events(session_id, action, actor, detail)
    values (null, 'deleted', auth.uid(),
            jsonb_build_object('session_id', old.id, 'title', old.title, 'scope', old.scope, 'subgroup_id', old.subgroup_id,
                               'starts_at', old.starts_at, 'status', old.status));
    return old;
  elsif old.status is distinct from new.status then
    if new.status = 'open' and old.status is distinct from 'open' then
      v_action := 'opened';
      v_detail := jsonb_build_object('closes_at', new.closes_at);
    elsif new.status = 'closed' then
      v_action := case when v_cause = 'auto_close' then 'auto_closed' else 'closed' end;
      v_detail := jsonb_build_object('closed_at', new.closed_at);
    elsif new.status = 'canceled' and old.status = 'closed' then
      v_action := 'voided';
      v_detail := jsonb_build_object('reason', new.cancel_reason);
    elsif new.status = 'canceled' then
      v_action := 'canceled';
    else
      return new;
    end if;
  elsif old.title is distinct from new.title or old.starts_at is distinct from new.starts_at then
    -- a draft is edited; a meeting that has started is only ever renamed
    v_action := case when old.status = 'draft' then 'edited' else 'renamed' end;
    if old.title is distinct from new.title then v_detail := v_detail || jsonb_build_object('title', jsonb_build_array(old.title, new.title)); end if;
    if old.starts_at is distinct from new.starts_at then v_detail := v_detail || jsonb_build_object('starts_at', jsonb_build_array(old.starts_at, new.starts_at)); end if;
  else
    return new;
  end if;

  insert into public.attendance_session_events(session_id, action, actor, detail)
  values (new.id, v_action, auth.uid(), v_detail);
  return new;
end;
$$;
revoke all on function private.audit_attendance_session() from public, anon, authenticated;

drop trigger if exists audit_attendance_session_change on public.attendance_sessions;
create trigger audit_attendance_session_change
  after insert or update of status, title, starts_at or delete on public.attendance_sessions
  for each row execute function private.audit_attendance_session();
alter table public.attendance_sessions enable always trigger audit_attendance_session_change;

-- ---------------------------------------------------------------------------
-- 6. Reading it
-- ---------------------------------------------------------------------------
-- Mark changes and meeting events merged, newest first. p_before is the 'at' of the last row already shown
-- (keyset paging). A page holds p_limit rows (at most 500) and is completed with any further rows that share the
-- last row's timestamp, because a bulk close writes many rows in the same instant and 'before' could not tell
-- them apart on the next page (each side is read to at most 1000 rows, far more than one instant ever writes).
-- 'next_before' is null when there is nothing older.
create or replace function public.list_attendance_audit(
  p_session_id bigint default null,
  p_member_id uuid default null,
  p_before timestamptz default null,
  p_limit integer default 100
)
returns jsonb
language plpgsql
stable
security invoker
set search_path = ''
as $$
declare
  v_limit integer := least(greatest(coalesce(p_limit, 100), 1), 500);
  v_rows jsonb;
  v_last timestamptz;
  v_next timestamptz;
begin
  if not private.is_executive() then
    raise exception 'Only executives can read the attendance history' using errcode = '42501';
  end if;

  with merged as (
    select * from (select a.changed_at as at, 'mark'::text as kind, a.id,
           jsonb_build_object(
             'kind', 'mark', 'id', a.id, 'at', a.changed_at, 'cause', a.cause,
             'actor_id', a.changed_by, 'actor_name', coalesce(nullif(btrim(ap.full_name), ''), ap.email),
             'session_id', a.session_id, 'session_title', s.title,
             'member_id', a.member_id, 'member_name', coalesce(nullif(btrim(mp.full_name), ''), mp.email),
             'previous_status', a.previous_status, 'new_status', a.new_status,
             'previous_minutes_late', a.previous_minutes_late, 'new_minutes_late', a.new_minutes_late,
             'previous_units', a.previous_units, 'new_units', a.new_units,
             'previous_source', a.previous_source, 'source', a.source,
             'previous_note', a.previous_note, 'note', a.note) as item
    from public.attendance_record_audit a
    left join public.attendance_sessions s on s.id = a.session_id
    left join public.profiles ap on ap.id = a.changed_by
    left join public.profiles mp on mp.id = a.member_id
    where (p_session_id is null or a.session_id = p_session_id)
      and (p_member_id is null or a.member_id = p_member_id)
      and (p_before is null or a.changed_at < p_before)
    order by a.changed_at desc, a.id desc limit 1000) marks
    union all
    select * from (select e.at, 'event', e.id,
           jsonb_build_object(
             'kind', 'event', 'id', e.id, 'at', e.at, 'action', e.action,
             'actor_id', e.actor, 'actor_name', coalesce(nullif(btrim(ap.full_name), ''), ap.email),
             'session_id', e.session_id, 'session_title', coalesce(s.title, e.detail ->> 'title'),
             'detail', e.detail) as item
    from public.attendance_session_events e
    left join public.attendance_sessions s on s.id = e.session_id
    left join public.profiles ap on ap.id = e.actor
    where p_member_id is null
      and (p_session_id is null or e.session_id = p_session_id)
      and (p_before is null or e.at < p_before)
    order by e.at desc, e.id desc limit 1000) events
  ),
  ranked as (
    select m.*, row_number() over (order by m.at desc, m.kind, m.id desc) as rn from merged m
  ),
  cutoff as (
    -- the timestamp of the last row of the page
    select coalesce((select r.at from ranked r where r.rn = v_limit), (select min(r.at) from ranked r)) as at
  )
  select coalesce(jsonb_agg(r.item order by r.rn), '[]'::jsonb),
         (select c.at from cutoff c)
    into v_rows, v_last
  from ranked r
  where r.at >= (select c.at from cutoff c);

  -- anything older than the page left?
  if v_last is not null then
    select max(x.at) into v_next from (
      select max(a.changed_at) as at from public.attendance_record_audit a
        where a.changed_at < v_last and (p_session_id is null or a.session_id = p_session_id) and (p_member_id is null or a.member_id = p_member_id)
      union all
      select max(e.at) from public.attendance_session_events e
        where p_member_id is null and e.at < v_last and (p_session_id is null or e.session_id = p_session_id)
    ) x;
  end if;

  return jsonb_build_object('rows', v_rows, 'next_before', case when v_next is not null then v_last end);
end;
$$;
revoke all on function public.list_attendance_audit(bigint, uuid, timestamptz, integer) from public, anon;
grant execute on function public.list_attendance_audit(bigint, uuid, timestamptz, integer) to authenticated;
