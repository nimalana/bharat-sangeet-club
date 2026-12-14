-- Reset attendance for the new semester (MANUAL, run once by hand, NOT a migration)
--
-- STATUS: prepared for review. Not run anywhere yet.
--   1. Run it on the TEST project first (ref bldytniesexkwbtyinsi) once the dev deployment is up.
--   2. Run it on production only after the test run looks right and the club signs off.
--
-- This file lives outside supabase/migrations on purpose, so no migration tool or replay picks it up.
--
-- WHAT IT DOES
--   * Copies every attendance table into a new schema, attendance_archive_2026_fall, so last semester can be
--     looked at or restored later. The schema is not exposed to the API and anon/authenticated get no access.
--   * Deletes every meeting in public.attendance_sessions. Through ON DELETE CASCADE that removes every mark
--     (attendance_records), roster snapshot (attendance_session_participants), excuse (attendance_excuses) and
--     follow-up (attendance_remediations). Everyone starts the semester with a clean slate.
--
-- WHAT IT KEEPS
--   * attendance_settings: the club's rules (grace minutes, free tardies, warning and critical limits).
--   * attendance_eligibility: it is keyed by term (e.g. 2026-fall), so the new term starts empty on its own.
--   * The audit trail (attendance_record_audit, attendance_session_events). Both are append-only by design.
--     Their session_id is set to NULL by the foreign key, and each deleted meeting writes one 'deleted' event,
--     so the log shows that this reset happened and who ran it.
--   * Groups, members and everything outside attendance.
--
-- NOT HANDLED HERE
--   * Excuse proof files in the 'attendance-excuses' storage bucket. Their paths are kept in the archive.
--     Remove them from the Storage page (or the storage API) afterwards if the club wants them gone.
--
-- HOW TO RUN
--   Paste into the SQL editor of the project. As written it ends with ROLLBACK, so the first run is a dry run
--   that prints the counts and changes nothing. Change the last line to COMMIT to really do it.
--
-- RESTORE (if needed, in this order)
--   insert into public.attendance_sessions overriding system value select * from attendance_archive_2026_fall.attendance_sessions;
--   then attendance_session_participants, attendance_records, attendance_excuses (overriding system value),
--   attendance_remediations (overriding system value) the same way. Restoring meetings writes 'created' events.

begin;

-- 0. Refuse to run twice into the same archive.
do $$
begin
  if exists (select 1 from pg_namespace where nspname = 'attendance_archive_2026_fall') then
    raise exception 'attendance_archive_2026_fall already exists: this reset has already been run';
  end if;
end $$;

-- 1. Archive
create schema attendance_archive_2026_fall;
revoke all on schema attendance_archive_2026_fall from public, anon, authenticated;

create table attendance_archive_2026_fall.attendance_sessions             as table public.attendance_sessions;
create table attendance_archive_2026_fall.attendance_session_participants as table public.attendance_session_participants;
create table attendance_archive_2026_fall.attendance_records              as table public.attendance_records;
create table attendance_archive_2026_fall.attendance_excuses              as table public.attendance_excuses;
create table attendance_archive_2026_fall.attendance_remediations         as table public.attendance_remediations;
create table attendance_archive_2026_fall.attendance_eligibility          as table public.attendance_eligibility;
create table attendance_archive_2026_fall.attendance_settings             as table public.attendance_settings;

-- 2. Counts before
select 'before' as phase,
  (select count(*) from public.attendance_sessions)             as meetings,
  (select count(*) from public.attendance_records)              as marks,
  (select count(*) from public.attendance_session_participants) as roster_rows,
  (select count(*) from public.attendance_excuses)              as excuses,
  (select count(*) from public.attendance_remediations)         as follow_ups;

-- 3. Reset. Deleting the meetings cascades to marks, roster snapshots, excuses and follow-ups.
delete from public.attendance_sessions;

-- 4. Check: everything is empty and the archive holds what was there.
select 'after' as phase,
  (select count(*) from public.attendance_sessions)             as meetings,
  (select count(*) from public.attendance_records)              as marks,
  (select count(*) from public.attendance_session_participants) as roster_rows,
  (select count(*) from public.attendance_excuses)              as excuses,
  (select count(*) from public.attendance_remediations)         as follow_ups,
  (select count(*) from attendance_archive_2026_fall.attendance_sessions) as archived_meetings,
  (select count(*) from attendance_archive_2026_fall.attendance_records)  as archived_marks;

-- Dry run by default. Change to COMMIT to apply.
rollback;
