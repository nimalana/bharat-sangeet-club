-- delete_own_account (20261206220000): a member deletes their own account, a pending sign-up withdraws itself.
-- Who may, what is refused and in which words, what goes with the account, what is kept, and the audit row.
begin;

do $$
declare
  v_admin uuid := test.make_user('Self Admin', 'admin');
  v_admin2 uuid;
  v_exec uuid := test.make_user('Self Exec', 'executive');
  v_member uuid := test.make_user('Self Member');
  v_keeper uuid := test.make_user('Self Keeper');
  v_deact uuid := test.make_user('Self Deactivated', 'member', 'deactivated');
  v_rejected uuid := test.make_user('Self Rejected', 'member', 'rejected');
  v_pending uuid := test.make_user('Self Pending', 'member', 'pending');
  v_group bigint;
  v_resource bigint;
  message text;
  admins bigint;
begin
  -- Only an active administrator besides the bootstrap one makes the "last administrator" case testable: count them.
  select count(*) into admins from public.profiles where role = 'admin' and status = 'active';

  insert into public.subgroups (name, description, created_by) values ('Self Delete Group', '', v_exec) returning id into v_group;
  insert into public.subgroup_memberships (subgroup_id, member_id, status, membership_role) values (v_group, v_member, 'active', 'member');

  -- -------------------------------------------------------------------------
  -- Who cannot
  -- -------------------------------------------------------------------------
  message := test.error_as(null, 'select public.delete_own_account()');
  assert message is not null, 'an anonymous visitor cannot call it';

  message := test.error_as(v_deact, 'select public.delete_own_account()');
  assert message like 'This account was deactivated by an administrator%', 'a deactivated account is told to ask an administrator: ' || coalesce(message, 'null');
  assert exists (select 1 from public.profiles where id = v_deact), 'and stays';

  message := test.error_as(v_rejected, 'select public.delete_own_account()');
  assert message like 'This sign-up was declined%', 'a declined sign-up stays declined: ' || coalesce(message, 'null');
  assert exists (select 1 from public.profiles where id = v_rejected), 'and stays';

  -- The last active administrator cannot leave; with a second one they can.
  if admins = 1 then
    message := test.error_as(v_admin, 'select public.delete_own_account()');
    assert message like 'You are the only administrator%', 'the last administrator cannot leave: ' || coalesce(message, 'null');
  end if;
  v_admin2 := test.make_user('Self Admin Two', 'admin');
  assert test.error_as(v_admin2, 'select public.delete_own_account()') is null, 'an administrator who is not the last one can leave';
  assert not exists (select 1 from public.profiles where id = v_admin2), 'and is gone';

  -- A member with a recording in the library is told in words, and nothing is removed.
  insert into public.recordings (title, storage_path, uploaded_by, mime_type, media_kind, audience)
  values ('Keeper take', v_keeper || '/take.webm', v_keeper, 'audio/webm', 'audio', 'club');
  message := test.error_as(v_keeper, 'select public.delete_own_account()');
  assert message like 'You have recordings or notation in the club library%', 'library history blocks the delete: ' || coalesce(message, 'null');
  assert exists (select 1 from public.profiles where id = v_keeper), 'and the account stays';
  assert not exists (select 1 from public.admin_audit_log where target_id = v_keeper), 'and nothing is audited';

  -- -------------------------------------------------------------------------
  -- A member deletes their account
  -- -------------------------------------------------------------------------
  insert into public.resources (node_kind, media_kind, title, external_url, created_by, visibility, status)
  values ('link', null, 'Member link', 'https://example.com', v_member, 'members', 'ready') returning id into v_resource;

  assert test.error_as(v_member, 'select public.delete_own_account()') is null, 'an active member can delete their own account';
  assert not exists (select 1 from auth.users where id = v_member), 'the sign-in account is gone';
  assert not exists (select 1 from public.profiles where id = v_member), 'the profile is gone';
  assert not exists (select 1 from public.subgroup_memberships where member_id = v_member), 'the group memberships are gone';
  assert (select created_by from public.resources where id = v_resource) is null, 'a library item they added stays, without its author';
  assert (select count(*) from public.admin_audit_log where action = 'account_deleted' and target_id = v_member and actor_id is null) = 1,
    'one account_deleted row (actor cleared with the profile, the address kept)';
  assert (select target_email from public.admin_audit_log where action = 'account_deleted' and target_id = v_member) = 'self.member@test.invalid',
    'the audit row keeps the address';

  -- A second call by the same (now deleted) person is told the account is gone.
  message := test.error_as(v_member, 'select public.delete_own_account()');
  assert message = 'This account no longer exists', 'an old session of a deleted account: ' || coalesce(message, 'null');

  -- -------------------------------------------------------------------------
  -- A pending sign-up withdraws itself
  -- -------------------------------------------------------------------------
  assert test.error_as(v_pending, 'select public.delete_own_account()') is null, 'a pending sign-up can withdraw';
  assert not exists (select 1 from public.profiles where id = v_pending), 'and is gone from the queue';
  assert (select count(*) from public.admin_audit_log where action = 'signup_withdrawn' and target_id = v_pending) = 1, 'audited as signup_withdrawn';

  -- -------------------------------------------------------------------------
  -- The exemption in block_deactivated_writer is this function's only: a pending caller who sets the flag
  -- themselves is still refused a write, and so is a caller who sets it to somebody else's id.
  -- -------------------------------------------------------------------------
  v_pending := test.make_user('Self Pending Two', 'member', 'pending');
  perform set_config('app.account_self_delete', v_exec::text, true);
  message := test.error_as(v_pending, $q$insert into public.announcements (title, body, created_by) values ('x', 'y', auth.uid())$q$);
  assert message is not null, 'a pending caller with someone else''s id in the flag is still refused';
  perform set_config('app.account_self_delete', '', true);

  -- -------------------------------------------------------------------------
  -- Who can call it
  -- -------------------------------------------------------------------------
  assert has_function_privilege('authenticated', 'public.delete_own_account()', 'execute'), 'signed-in people may call it';
  assert not has_function_privilege('anon', 'public.delete_own_account()', 'execute'), 'anonymous visitors may not';
end $$;

rollback;
