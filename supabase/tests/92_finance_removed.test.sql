-- 20261129000000_remove_finance.sql: the finance and reimbursement feature is gone from the database.
-- Nothing a signed-in person could call, read or upload to is left behind: no table, no function, no storage
-- policy and no bucket, and member deletion no longer talks about finance history.
begin;

do $$
declare
  v_left text;
begin
  select string_agg(c.relname, ', ') into v_left
  from pg_class c
  where c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p', 'v', 'm')
    and (c.relname ~ '(financ|reimburs|funding)' or c.relname = 'transactions');
  assert v_left is null, 'finance tables left: ' || v_left;

  select string_agg(p.oid::regprocedure::text, ', ') into v_left
  from pg_proc p
  where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
    and (p.proname ~ '(financ|reimburs|funding|expense)' or pg_get_functiondef(p.oid) ~* '(financ|reimburs|funding_claim)');
  assert v_left is null, 'finance functions left: ' || v_left;

  select string_agg(policyname, ', ') into v_left
  from pg_policies
  where schemaname = 'storage' and (policyname ~* 'financ' or coalesce(qual, '') || coalesce(with_check, '') ~ 'finance');
  assert v_left is null, 'finance storage policies left: ' || v_left;

  assert not exists (select 1 from storage.buckets where id = 'finance-private'), 'the empty finance-private bucket was not removed';
end $$;

-- An admin deleting a member with recording history gets a refusal that does not mention finance.
do $$
declare
  v_admin uuid := test.make_user('Removal Admin', 'admin');
  v_member uuid := test.make_user('Removal Member');
  v_message text;
begin
  insert into public.recordings (title, storage_path, uploaded_by)
  values ('Kept take', v_member::text || '/kept.webm', v_member);
  perform test.login(v_admin);
  begin
    perform public.admin_delete_member(v_member);
  exception when others then v_message := sqlerrm;
  end;
  perform test.logout();
  assert v_message = 'This member has recording history, so the account cannot be deleted. Deactivate it instead.',
    format('unexpected refusal: %s', coalesce(v_message, 'none'));
  assert exists (select 1 from public.profiles where id = v_member), 'the member must be kept';
end $$;

rollback;
