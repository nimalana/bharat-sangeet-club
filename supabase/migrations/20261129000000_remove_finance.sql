-- Remove the finance and reimbursement feature from the database.
--
-- RELEASE ORDER: APPLY THIS MIGRATION ONLY AFTER THE NEW FRONTEND IS LIVE. A browser tab still on an older frontend
-- would call the dropped finance functions and tables and get an error (docs/RELEASE_ORDER.md, section 3).
--
-- The club decided (2026-11-29) not to run finances or reimbursements in the portal. The screens, the API module
-- and the tests are gone; this migration removes what they used, so nothing is left that a signed-in person could
-- still call or read:
--
--   * tables: finance_expenses, finance_payments, personal_reimbursements, funding_claims, funding_claim_expenses,
--     finance_documents and its three link tables, finance_audit_log, and the legacy `transactions` ledger
--     (closed to every role since 20261128030400). Their triggers, indexes and policies go with them.
--   * every finance RPC (public) and helper (private).
--   * the `finance-private` storage bucket: its policies always; the bucket row itself only when it holds no
--     objects, because a bucket's files must be removed through the Storage API, not with SQL. If it still holds
--     files, the bucket stays with no policy left, so no signed-in person can read, write or list it; empty it in
--     the dashboard (Storage > finance-private) and delete it there.
--   * admin_delete_member no longer mentions finance history in its refusal.
--
-- DATA: dropping these tables deletes every finance record. Export them first on any project whose records matter
-- (docs/RUNBOOK.md, "Removing the finance tables"). Earlier migrations are left as they were, since they have
-- already been applied; replaying them from empty creates these objects and this file removes them again.
--
-- Every statement uses IF EXISTS, so the file applies on a project that never had some of these objects.

-- 1. Storage policies on the finance bucket (they call private.finance_path_registered and read finance_documents).
drop policy if exists "Members upload finance files to own folder" on storage.objects;
drop policy if exists "Members read permitted finance files" on storage.objects;
drop policy if exists "Members read own unregistered finance files" on storage.objects;
drop policy if exists "Members delete own unregistered finance files" on storage.objects;
drop policy if exists "Executives read finance files" on storage.objects;
drop policy if exists "Executives delete finance files" on storage.objects;
drop policy if exists "Executives upload finance files" on storage.objects;
drop policy if exists "Executives update finance files" on storage.objects;

-- 2. RPCs.
drop function if exists public.add_funding_claim_expense(bigint, bigint);
drop function if exists public.create_funding_claim(text, text, text, text, date, text, bigint[]);
drop function if exists public.get_finance_summary();
drop function if exists public.pay_personal_reimbursement(bigint, date, text);
drop function if exists public.record_club_expense(text, text, numeric, date, text, text, text, bigint, bigint, boolean, text, timestamptz, integer, text);
drop function if exists public.record_finance_income(text, numeric, date, text, text, text);
drop function if exists public.record_funding_claim_payment(bigint, numeric, date, text);
drop function if exists public.register_finance_document(text, text, text, text, bigint, text, bigint, bigint, bigint);
drop function if exists public.remove_finance_document(bigint);
drop function if exists public.remove_funding_claim_expense(bigint, bigint);
drop function if exists public.request_reimbursement_changes(bigint, text);
drop function if exists public.review_personal_reimbursement(bigint, text, numeric, text);
drop function if exists public.set_funding_claim_status(bigint, text, numeric, text);
drop function if exists public.submit_member_reimbursement(text, text, numeric, date, text, text, text, bigint, bigint, boolean, text, timestamptz, integer, text);
drop function if exists public.update_finance_expense(bigint, text, text, text, text, bigint, bigint, boolean, text, timestamptz, integer, text, numeric, date);
drop function if exists public.update_member_reimbursement(bigint, text, text, numeric, date, text, text, text, bigint, bigint, boolean, text, timestamptz, integer, text);
drop function if exists public.void_finance_expense(bigint, text);
drop function if exists public.void_finance_payment(bigint, text);
drop function if exists public.void_funding_claim(bigint, text);
drop function if exists public.withdraw_member_reimbursement(bigint);

-- 3. Tables (children first; CASCADE only reaches the triggers, indexes, policies and foreign keys among them).
drop table if exists public.finance_claim_documents cascade;
drop table if exists public.finance_reimbursement_documents cascade;
drop table if exists public.finance_expense_documents cascade;
drop table if exists public.finance_documents cascade;
drop table if exists public.funding_claim_expenses cascade;
drop table if exists public.finance_payments cascade;
drop table if exists public.funding_claims cascade;
drop table if exists public.personal_reimbursements cascade;
drop table if exists public.finance_expenses cascade;
drop table if exists public.finance_audit_log cascade;
drop table if exists public.transactions cascade;

-- 4. Private helpers (now unused).
drop function if exists private.apply_expense_details(bigint, text, text, text, text, bigint, bigint, boolean, text, timestamptz, integer, text, numeric, date);
drop function if exists private.audit_finance_change();
drop function if exists private.expense_on_frozen_claim(bigint);
drop function if exists private.expense_on_live_claim(bigint);
drop function if exists private.expense_unclaimed_amount(bigint);
drop function if exists private.finance_path_registered(text);
drop function if exists private.funding_claim_missing(bigint);
drop function if exists private.guard_finance_document_path();
drop function if exists private.lock_finance_expenses(bigint[]);
drop function if exists private.reopen_claims_missing_evidence(bigint[]);
drop function if exists private.require_event_details(boolean, text, timestamptz, integer, text);
drop function if exists private.require_void_reason(text);
drop function if exists private.touch_finance_updated_at();
drop function if exists private.validate_claim_expense_amounts();

-- 5. The finance bucket: removed when empty, otherwise left with no policy (see the header).
do $$
begin
  if exists (select 1 from storage.buckets where id = 'finance-private')
     and not exists (select 1 from storage.objects where bucket_id = 'finance-private') then
    -- Hosted Supabase refuses a direct delete from storage tables unless this is set for the transaction.
    perform set_config('storage.allow_delete_query', 'true', true);
    delete from storage.buckets where id = 'finance-private';
  end if;
end $$;

-- 6. Member deletion: same rules, refusal no longer mentions finance.
create or replace function public.admin_delete_member(p_target_id uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_actor_id uuid := auth.uid();
  v_actor_email text;
  v_target public.profiles%rowtype;
begin
  if v_actor_id is null or not private.is_admin() then
    raise exception 'Only administrators can remove members' using errcode = '42501';
  end if;

  perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtext('bharat_sangeet_admin_role_change'));

  if p_target_id = v_actor_id then
    raise exception 'Administrators cannot delete themselves' using errcode = '22023';
  end if;

  select email into v_actor_email from public.profiles where id = v_actor_id;
  select * into v_target from public.profiles where id = p_target_id;
  if not found then
    raise exception 'Member not found' using errcode = 'P0002';
  end if;

  if v_target.role = 'admin' and v_target.status = 'active'
     and (select count(*) from public.profiles where role = 'admin' and status = 'active') <= 1 then
    raise exception 'The last administrator cannot be deleted' using errcode = '22023';
  end if;

  insert into public.admin_audit_log (action, actor_id, actor_email, target_id, target_email, details)
  values ('member_deleted', v_actor_id, coalesce(v_actor_email, ''), v_target.id, v_target.email,
    jsonb_build_object('role', v_target.role::text, 'full_name', v_target.full_name));

  -- Deleting auth.users cascades to public.profiles. Records that must be
  -- kept (recordings and their notes) block the delete.
  begin
    delete from auth.users where id = p_target_id;
    if not found then
      raise exception 'Could not remove the member authentication account' using errcode = 'P0002';
    end if;
  exception when foreign_key_violation or restrict_violation or check_violation or not_null_violation then
    raise exception 'This member has recording history, so the account cannot be deleted. Deactivate it instead.'
      using errcode = '23503';
  end;
end;
$$;
