-- delete_subgroup and rename_attendance_session (20261206000000).
begin;
do $$
declare
  v_exec uuid := test.make_user('Exec Nine', 'executive');
  v_manager uuid := test.make_user('Manager Nine');
  v_member uuid := test.make_user('Member Nine');
  v_empty bigint;
  v_busy bigint;
  v_session bigint;
  v_draft bigint;
  v_void bigint;
  message text;
begin
  perform test.login(v_exec);
  select id into v_empty from public.create_subgroup('Mistake Ensemble', '', 'approval');
  select id into v_busy from public.create_subgroup('Busy Ensemble', '', 'approval');
  perform public.add_subgroup_member(v_empty, v_manager);
  perform public.set_subgroup_member_role(v_empty, v_manager, 'manager');
  perform public.add_subgroup_member(v_empty, v_member);
  insert into public.announcements (title, body, subgroup_id, created_by) values ('Hello', 'Group only', v_empty, v_exec);
  insert into public.events (title, starts_at, subgroup_id, created_by) values ('First rehearsal', now() + interval '2 days', v_empty, v_exec);
  select id into v_session from public.create_attendance_session('subgroup', v_busy, 'Rehersal', now() - interval '5 minutes');
  perform test.logout();

  -- ------------------------------------------------------------- delete_subgroup
  message := test.error_as(v_manager, format('select public.delete_subgroup(%s)', v_empty));
  assert message like 'Only executives can delete a group%', 'a group manager cannot delete: ' || coalesce(message, 'no error');
  message := test.error_as(v_member, format('select public.delete_subgroup(%s)', v_empty));
  assert message like 'Only executives can delete a group%', 'a member cannot delete: ' || coalesce(message, 'no error');
  message := test.error_as(null, format('select public.delete_subgroup(%s)', v_empty));
  assert message like 'permission denied%', 'an anonymous visitor cannot call it: ' || coalesce(message, 'no error');

  message := test.error_as(v_exec, format('select public.delete_subgroup(%s)', v_empty));
  assert message like 'Archive the group before deleting it%', 'a live group is refused: ' || coalesce(message, 'no error');
  message := test.error_as(v_exec, 'select public.delete_subgroup(-1)');
  assert message like 'Group not found%', 'a missing group is refused: ' || coalesce(message, 'no error');

  perform test.login(v_exec);
  perform public.set_subgroup_archived(v_busy, true);
  perform test.logout();
  message := test.error_as(v_exec, format('select public.delete_subgroup(%s)', v_busy));
  assert message like 'This group has attendance%', 'a group with meetings is refused: ' || coalesce(message, 'no error');
  assert exists (select 1 from public.subgroups where id = v_busy), 'the group with history stays';
  assert exists (select 1 from public.attendance_sessions where id = v_session), 'and so does its meeting';

  perform test.login(v_exec);
  perform public.set_subgroup_archived(v_empty, true);
  perform public.delete_subgroup(v_empty);
  perform test.logout();
  assert not exists (select 1 from public.subgroups where id = v_empty), 'the empty archived group is gone';
  assert not exists (select 1 from public.subgroup_memberships where subgroup_id = v_empty), 'its memberships went with it';
  assert not exists (select 1 from public.announcements where subgroup_id = v_empty), 'its announcements went with it';
  assert not exists (select 1 from public.events where subgroup_id = v_empty), 'its dates went with it';
  assert exists (select 1 from public.content_audit_log where entity_type = 'subgroup' and entity_id = v_empty::text and action = 'delete'), 'the delete is in the audit trail';

  -- ------------------------------------------------------------- rename_attendance_session
  perform test.login(v_exec);
  perform public.set_subgroup_archived(v_busy, false);
  perform public.open_attendance_session(v_session, 30);
  perform public.rename_attendance_session(v_session, '  Rehearsal  ');
  perform public.close_attendance_session(v_session);
  perform public.rename_attendance_session(v_session, 'Rehearsal (strings)');
  select id into v_draft from public.create_attendance_session('club', null, 'Draft', now() + interval '1 day');
  perform public.rename_attendance_session(v_draft, 'Draft meeting');
  select id into v_void from public.create_attendance_session('club', null, 'Voided', now() - interval '5 minutes');
  perform public.open_attendance_session(v_void, 30);
  perform public.close_attendance_session(v_void);
  perform public.void_attendance_session(v_void, 'Held by mistake');
  perform test.logout();
  assert (select title from public.attendance_sessions where id = v_session) = 'Rehearsal (strings)', 'an open then closed meeting can be renamed';
  assert (select status from public.attendance_sessions where id = v_session) = 'closed', 'renaming leaves the status alone';
  assert (select title from public.attendance_sessions where id = v_draft) = 'Draft meeting', 'a draft can be renamed too';

  message := test.error_as(v_exec, format('select public.rename_attendance_session(%s, %L)', v_void, 'New name'));
  assert message like 'A voided or canceled meeting cannot be renamed%', 'a voided meeting is refused: ' || coalesce(message, 'no error');
  message := test.error_as(v_exec, format('select public.rename_attendance_session(%s, %L)', v_session, '   '));
  assert message like 'Give the meeting a title%', 'a blank title is refused: ' || coalesce(message, 'no error');
  message := test.error_as(v_exec, format('select public.rename_attendance_session(%s, %L)', v_session, repeat('x', 161)));
  assert message like 'The title is too long%', 'a long title is refused: ' || coalesce(message, 'no error');
  message := test.error_as(v_exec, 'select public.rename_attendance_session(-1, ''Nope'')');
  assert message like 'Meeting not found%', 'a missing meeting is refused: ' || coalesce(message, 'no error');
  message := test.error_as(v_member, format('select public.rename_attendance_session(%s, %L)', v_session, 'Mine now'));
  assert message like 'executive permission required%', 'a member cannot rename: ' || coalesce(message, 'no error');
  message := test.error_as(null, format('select public.rename_attendance_session(%s, %L)', v_session, 'Anon'));
  assert message like 'permission denied%', 'an anonymous visitor cannot call it: ' || coalesce(message, 'no error');
end;
$$;
rollback;
