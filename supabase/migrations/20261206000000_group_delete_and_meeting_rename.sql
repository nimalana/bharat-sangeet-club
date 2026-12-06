-- RELEASE ORDER: only adds two functions; apply before the frontend that calls them (docs/RELEASE_ORDER.md, section 1).
--
-- Two missing "change or remove" paths for groups and attendance.
--
-- 1. delete_subgroup: an executive can delete a group for good. Until now a group
--    could only be archived, so a group made by mistake (a typo, a duplicate) stayed
--    in the executives' list forever. Deleting is deliberately narrow:
--      * executives only (the same people who may archive);
--      * the group must be archived first, so a delete is always a second step;
--      * the group must have no history that the club keeps: attendance meetings,
--        recordings, archive items, library resources or imports, or finance
--        expenses. Those would otherwise be wiped (cascade) or block the delete
--        (restrict). A group with history stays archived.
--    What goes with it: its memberships and requests, its own dates and its own
--    announcements (the confirmation on screen says so). The content audit
--    triggers on subgroups, subgroup_memberships, events and announcements record
--    every row removed, so the delete leaves a trail.
--
-- 2. rename_attendance_session: an executive can correct the title of a meeting
--    that has already opened or closed. update_attendance_session only edits a
--    draft (its start time decides the term and the lateness of every check-in,
--    so that rule stays); a typo in the title of a closed meeting could not be
--    fixed. Only the title changes here, never the time, status or marks. A
--    voided or canceled meeting is left as it is.

create or replace function public.delete_subgroup(p_subgroup_id bigint)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_group public.subgroups;
  v_has_expenses boolean := false;
begin
  if (select auth.uid()) is null then
    raise exception 'Sign in required' using errcode = '42501';
  end if;
  if not private.is_executive() then
    raise exception 'Only executives can delete a group' using errcode = '42501';
  end if;

  select * into v_group from public.subgroups where id = p_subgroup_id for update;
  if not found then
    raise exception 'Group not found' using errcode = 'P0002';
  end if;
  if v_group.archived_at is null then
    raise exception 'Archive the group before deleting it' using errcode = '22023';
  end if;

  -- finance_expenses may be absent on a database where finance was removed.
  if to_regclass('public.finance_expenses') is not null then
    execute 'select exists (select 1 from public.finance_expenses where subgroup_id = $1)'
      into v_has_expenses using p_subgroup_id;
  end if;

  if exists (select 1 from public.attendance_sessions where subgroup_id = p_subgroup_id)
     or exists (select 1 from public.recordings where subgroup_id = p_subgroup_id)
     or exists (select 1 from public.archive_items where subgroup_id = p_subgroup_id)
     or exists (select 1 from public.resources where subgroup_id = p_subgroup_id)
     or exists (select 1 from public.resource_imports where subgroup_id = p_subgroup_id)
     or v_has_expenses then
    raise exception 'This group has attendance, recordings, resources or finance history, so it cannot be deleted. Keep it archived instead.'
      using errcode = '23503';
  end if;

  delete from public.subgroups where id = p_subgroup_id;
end;
$$;
revoke all on function public.delete_subgroup(bigint) from public, anon;
grant execute on function public.delete_subgroup(bigint) to authenticated;

create or replace function public.rename_attendance_session(p_session_id bigint, p_title text)
returns public.attendance_sessions
language plpgsql
security definer
set search_path = ''
as $$
declare
  result public.attendance_sessions;
  v_title text := btrim(coalesce(p_title, ''));
begin
  if not private.is_executive() then
    raise exception 'executive permission required' using errcode = '42501';
  end if;
  if v_title = '' then
    raise exception 'Give the meeting a title' using errcode = '22023';
  end if;
  if char_length(v_title) > 160 then
    raise exception 'The title is too long (160 characters at most)' using errcode = '22023';
  end if;

  update public.attendance_sessions
  set title = v_title
  where id = p_session_id and status in ('draft', 'open', 'closed')
  returning * into result;
  if not found then
    if exists (select 1 from public.attendance_sessions where id = p_session_id) then
      raise exception 'A voided or canceled meeting cannot be renamed' using errcode = '22023';
    end if;
    raise exception 'Meeting not found' using errcode = 'P0002';
  end if;
  return result;
end;
$$;
revoke all on function public.rename_attendance_session(bigint, text) from public, anon;
grant execute on function public.rename_attendance_session(bigint, text) to authenticated;
