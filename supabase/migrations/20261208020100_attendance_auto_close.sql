-- Auto-close of overdue meetings (plan chunk D, file 4).
--
-- A meeting whose check-in window has ended (closes_at in the past) but that nobody closed stays 'open'
-- forever: its absentees are never marked and it blocks the next meeting in the same workspace. This migration
-- closes such meetings by itself.
--
-- RELEASE ORDER: safe to apply BEFORE the new frontend. close_attendance_session keeps its signature,
-- permission check and behaviour; get_attendance_pulse only gains a key.
--
--   private.close_attendance_session_core(p_session_id, p_actor, p_cause)
--       marks every roster member with no mark absent (source session_close, marked_by = p_actor) and sets the
--       meeting to closed. With cause 'auto_close' the close is stamped at closes_at, not at now(), so a meeting
--       closed an hour late still says it closed when check-in ended. Any other cause stamps now().
--   public.close_attendance_session(p_session_id)
--       the old function, now a wrapper: executive check, then the core with cause session_close.
--   private.close_overdue_attendance_sessions(p_scope, p_subgroup_id)
--       closes every open meeting whose closes_at has passed, with cause auto_close, and returns how many.
--       With no arguments it covers every workspace (the schedule); with a scope it covers that workspace only
--       (open_attendance_session, old and new, call it first for its own audience: chunk B).
--   get_attendance_pulse
--       every open meeting gains overdue: true once closes_at has passed, so the live card can say
--       "Check-in ended at 19:00. Close now" on a project where the schedule is not enabled.
--
-- WHO IS RECORDED. marked_by is NOT NULL. The meeting's created_by is used when nobody is signed in (the
-- schedule). When a signed-in person's action runs the closer (opening the next meeting), the actor-column
-- guard (20261128030200) requires marked_by to be that person, so it is them; the audit row's cause, auto_close,
-- says what really happened. If a meeting has no created_by (its creator's account was deleted) an
-- active executive is used.
--
-- THE SCHEDULE. Guarded, so the plain PostgreSQL test harness replays this file. The migration does not create
-- pg_cron. Enabling it on a project is a manual step (Dashboard, Integrations, Cron); after enabling it, run the
-- block at the bottom of this file once by hand. Until then the fallback above keeps the next meeting from being
-- blocked, and the pulse shows the meeting as overdue.
--
-- Safe to run twice. Tests: 94_attendance_auto_close.test.sql.

-- ---------------------------------------------------------------------------
-- The close, in one place
-- ---------------------------------------------------------------------------
create or replace function private.close_attendance_session_core(p_session_id bigint, p_actor uuid, p_cause text)
returns public.attendance_sessions
language plpgsql
security definer
set search_path = ''
as $$
declare
  target public.attendance_sessions;
  result public.attendance_sessions;
  v_closed_at timestamptz;
begin
  select * into target from public.attendance_sessions where id = p_session_id and status = 'open' for update;
  if not found then raise exception 'session is not open'; end if;
  v_closed_at := case when p_cause = 'auto_close' then coalesce(target.closes_at, now()) else now() end;

  perform set_config('attendance.cause', p_cause, true);

  insert into public.attendance_records(session_id, member_id, status, source, note, marked_by, marked_at)
  select p_session_id, p.member_id, 'absent', 'session_close',
         case when p_cause = 'auto_close' then 'Automatically marked absent when check-in ended'
              else 'Automatically marked absent when check-in closed' end,
         p_actor, v_closed_at
  from public.attendance_session_participants p
  where p.session_id = p_session_id
    and not exists (select 1 from public.attendance_records r where r.session_id = p.session_id and r.member_id = p.member_id);

  update public.attendance_sessions
  set status = 'closed', closed_at = v_closed_at, code_hash = null, code_expires_at = null
  where id = p_session_id
  returning * into result;

  perform set_config('attendance.cause', '', true);
  return result;
end;
$$;
revoke all on function private.close_attendance_session_core(bigint, uuid, text) from public, anon, authenticated;

create or replace function public.close_attendance_session(p_session_id bigint)
returns public.attendance_sessions
language plpgsql security definer set search_path = '' as $$
begin
  if not private.is_executive() then raise exception 'executive permission required' using errcode = '42501'; end if;
  return private.close_attendance_session_core(p_session_id, auth.uid(), 'session_close');
end;
$$;
revoke all on function public.close_attendance_session(bigint) from public, anon;
grant execute on function public.close_attendance_session(bigint) to authenticated;

-- ---------------------------------------------------------------------------
-- The overdue closer
-- ---------------------------------------------------------------------------
create or replace function private.close_overdue_attendance_sessions(
  p_scope public.attendance_scope default null,
  p_subgroup_id bigint default null
)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_session record;
  v_actor uuid;
  v_count integer := 0;
begin
  for v_session in
    select s.id, s.created_by
    from public.attendance_sessions s
    where s.status = 'open'
      and s.closes_at is not null and s.closes_at < now()
      and (p_scope is null or s.scope = p_scope)
      and (p_subgroup_id is null or s.subgroup_id = p_subgroup_id)
    order by s.closes_at, s.id
    for update skip locked
  loop
    v_actor := coalesce(auth.uid(), v_session.created_by,
                        (select p.id from public.profiles p where p.role = 'executive' and p.status = 'active' order by p.id limit 1));
    continue when v_actor is null;
    perform private.close_attendance_session_core(v_session.id, v_actor, 'auto_close');
    v_count := v_count + 1;
  end loop;
  return v_count;
end;
$$;
revoke all on function private.close_overdue_attendance_sessions(public.attendance_scope, bigint) from public, anon, authenticated;

-- ---------------------------------------------------------------------------
-- The pulse: an 'overdue' key on every open meeting
-- ---------------------------------------------------------------------------
-- Same body as 20261127080000_attendance_light_round2 with one added key.
create or replace function public.get_attendance_pulse(
  p_scope text default 'all',
  p_subgroup_id bigint default null,
  p_term_key text default null,
  p_since timestamptz default (now() - interval '18 months')
)
returns jsonb
language plpgsql stable security invoker set search_path = '' as $$
declare
  v_me uuid := (select auth.uid());
  v_exec boolean := coalesce((select private.is_executive()), false);
  v_ids bigint[];
begin
  -- The meetings in this audience: the same rule the overview applies, so a
  -- count here always means what the same count there means.
  select coalesce(array_agg(s.id), '{}'::bigint[]) into v_ids
  from public.attendance_sessions s
  where s.starts_at >= p_since
    and (p_scope = 'all'
      or (p_scope = 'club' and s.scope = 'club')
      or (p_scope = 'subgroup' and s.subgroup_id = p_subgroup_id))
    and (p_term_key is null
      or p_term_key = extract(year from (s.starts_at at time zone 'America/New_York'))::integer::text || '-' ||
         case when extract(month from (s.starts_at at time zone 'America/New_York')) between 1 and 6 then 'spring' else 'fall' end);

  return jsonb_build_object(
    'sessions', coalesce((
      select jsonb_agg(jsonb_build_object(
          'id', s.id, 'status', s.status, 'closes_at', s.closes_at, 'code_expires_at', s.code_expires_at,
          'overdue', (s.closes_at is not null and s.closes_at < now()),
          'live', case when v_exec then (
            select jsonb_build_object(
              'roster_count', (select count(*) from public.attendance_session_participants p where p.session_id = s.id),
              'checked_in_count', count(*) filter (where r.status in ('present', 'tardy')),
              'version', private.attendance_roster_version(s.id))
            from public.attendance_records r where r.session_id = s.id) end,
          'my_record', (
            select jsonb_build_object('session_id', r.session_id, 'member_id', r.member_id, 'status', r.status, 'source', r.source,
              'note', r.note, 'marked_at', r.marked_at, 'minutes_late', r.minutes_late, 'unexcused_units', r.unexcused_units)
            from public.attendance_records r where r.session_id = s.id and r.member_id = v_me)
        ) order by s.starts_at desc, s.id desc)
      from public.attendance_sessions s
      where s.status = 'open' and s.id = any(v_ids)
    ), '[]'::jsonb),
    'pending_excuses', case when v_exec then (
      select count(*) from public.attendance_excuses x where x.session_id = any(v_ids) and x.status = 'pending'
    ) end,
    -- What a member sees of their own forms and follow-up: the page reads the
    -- overview again when this text differs from the one it holds.
    'items_version', private.attendance_items_version(v_ids)
  );
end;
$$;
revoke all on function public.get_attendance_pulse(text, bigint, text, timestamptz) from public, anon;
grant execute on function public.get_attendance_pulse(text, bigint, text, timestamptz) to authenticated;

-- ---------------------------------------------------------------------------
-- The schedule: every 5 minutes, only where pg_cron is installed
-- ---------------------------------------------------------------------------
-- To run by hand after enabling pg_cron (Dashboard, Integrations, Cron):
--     select cron.schedule('attendance-close-overdue', '*/5 * * * *', 'select private.close_overdue_attendance_sessions()');
do $$
begin
  if to_regnamespace('cron') is not null and to_regprocedure('cron.schedule(text,text,text)') is not null then
    perform cron.schedule('attendance-close-overdue', '*/5 * * * *', 'select private.close_overdue_attendance_sessions()');
  else
    raise notice 'attendance auto-close: pg_cron is not installed here; the schedule was not created (see OWNER_CHECKLIST.md)';
  end if;
end $$;
