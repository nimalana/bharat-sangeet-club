-- A person can leave the portal on their own (Phase 5, "complete account flows").
--
--   delete_own_account()   an active member deletes their own account, and a pending sign-up withdraws itself.
--
-- Until now only an administrator could remove an account (admin_delete_member), so a member who left the club
-- and a stranger who signed up by mistake had to ask somebody. The rules are the administrator's, applied to oneself:
--
--   * active or pending only. A deactivated account was closed by an administrator and stays for them to decide;
--     a declined sign-up stays declined (deleting it would let the person sign up again past the decision).
--   * the last active administrator cannot leave (the same count admin_delete_member and role changes check,
--     under the same advisory lock, so two administrators cannot both leave at once).
--   * records that must keep their owner refuse the delete, in words, and nothing is removed: recordings and
--     notation in the library (checked first, with a sentence that says what to do), and anything else held by a
--     restricting foreign key (finance history while it exists).
--   * one admin_audit_log row: 'account_deleted' for a member, 'signup_withdrawn' for a pending sign-up.
--
-- Deleting auth.users cascades to the profile, group memberships and attendance, and ends every session.
--
-- block_deactivated_writer (the statement trigger that refuses writes by an account that is not active) has to let
-- this one function through: a pending caller writes the audit row and deletes their own profile, and once the
-- profile is gone every cascaded write is made by a caller with no profile at all. The exemption is a transaction-local
-- setting that only this function sets, to the caller's own id; nothing a client can send through PostgREST sets it.
--
-- Written to be run again: create or replace, drop constraint if exists.

alter table public.admin_audit_log drop constraint if exists admin_audit_log_action_check;
alter table public.admin_audit_log add constraint admin_audit_log_action_check
  check (action in ('role_changed', 'member_deleted', 'member_updated', 'member_deactivated', 'member_reactivated',
                    'signup_approved', 'signup_declined', 'account_deleted', 'signup_withdrawn'));

create or replace function private.block_deactivated_writer()
returns trigger language plpgsql security definer set search_path = '' as $$
declare
  v_status text;
begin
  if (select auth.uid()) is not null then
    select status into v_status from public.profiles where id = (select auth.uid());
    if v_status is distinct from 'active' then
      -- delete_own_account: the audit row and the deletion of the caller's own profile by a pending sign-up, and the
      -- rows the deletion cascades to once the profile is gone (no status at all), for a pending sign-up or a member.
      if (v_status is null or v_status = 'pending')
         and coalesce(current_setting('app.account_self_delete', true), '') = (select auth.uid())::text then
        return null;
      end if;
      raise exception '%', case v_status
        when 'deactivated' then 'Your access to the portal has been deactivated'
        when 'pending' then 'Your sign-up is waiting for approval by a club executive'
        when 'rejected' then 'Your sign-up was not approved'
        else 'Your account is not an active club member'
      end using errcode = '42501';
    end if;
  end if;
  return null;
end;
$$;
revoke all on function private.block_deactivated_writer() from public, anon, authenticated;

create or replace function public.delete_own_account()
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_id uuid := (select auth.uid());
  v_me public.profiles%rowtype;
begin
  if v_id is null then
    raise exception 'Sign in to delete your account' using errcode = '42501';
  end if;

  -- The lock role changes, deactivation and admin_delete_member take: the count of administrators below cannot
  -- change while this runs, so two administrators cannot both leave and take the last administrator with them.
  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('bharat_sangeet_admin_role_change'));

  select * into v_me from public.profiles where id = v_id for update;
  if not found then
    raise exception 'This account no longer exists' using errcode = 'P0002';
  end if;

  if v_me.status = 'deactivated' then
    raise exception 'This account was deactivated by an administrator. Ask a club administrator to delete it.' using errcode = '42501';
  elsif v_me.status = 'rejected' then
    raise exception 'This sign-up was declined, so it cannot be deleted from here. Ask a club administrator to remove it.' using errcode = '42501';
  elsif v_me.status not in ('active', 'pending') then
    raise exception 'This account cannot be deleted from here. Ask a club administrator.' using errcode = '42501';
  end if;

  if v_me.role = 'admin'
     and (select count(*) from public.profiles where role = 'admin' and status = 'active') <= 1 then
    raise exception 'You are the only administrator. Make another member an administrator before you delete your account.' using errcode = '22023';
  end if;

  -- Said in words before anything is tried: the library keeps its uploader, so these rows block the delete.
  if exists (select 1 from public.recordings where uploaded_by = v_id)
     or exists (select 1 from public.recording_notes where uploaded_by = v_id) then
    raise exception 'You have recordings or notation in the club library, so your account cannot be deleted yet. Delete them first, or ask a club administrator to deactivate your account instead.' using errcode = '23503';
  end if;

  perform set_config('app.account_self_delete', v_id::text, true);

  insert into public.admin_audit_log (action, actor_id, actor_email, target_id, target_email, details)
  values (case when v_me.status = 'pending' then 'signup_withdrawn' else 'account_deleted' end,
    v_id, v_me.email, v_id, v_me.email,
    jsonb_build_object('role', v_me.role::text, 'full_name', v_me.full_name, 'previous_status', v_me.status));

  -- Deleting auth.users cascades to the profile, its group memberships and its attendance, and signs the person out
  -- everywhere (the sessions go with it). Any other record that must keep its owner refuses, and nothing is deleted.
  begin
    delete from auth.users where id = v_id;
    if not found then
      raise exception 'Your sign-in account could not be removed' using errcode = 'P0002';
    end if;
  exception when foreign_key_violation or restrict_violation then
    raise exception 'Your account has club records that must be kept, so it cannot be deleted. Ask a club administrator to deactivate it instead.' using errcode = '23503';
  end;

  perform set_config('app.account_self_delete', '', true);
end;
$$;

revoke all on function public.delete_own_account() from public, anon;
grant execute on function public.delete_own_account() to authenticated;
