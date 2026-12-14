-- Runs after 20260810234500 and before 20260812000000_admin_console.sql.
-- That migration raises unless the owner's profile exists and revokes a
-- function that only hosted Supabase creates, so both are provided here.
-- The token columns are '' rather than NULL: Supabase Auth reads them as strings and fails every sign-in for this
-- email ("converting NULL to string is unsupported") when they are NULL, which on a hosted project looks like a login loop.
insert into auth.users (email, raw_user_meta_data, confirmation_token, recovery_token, email_change_token_new, email_change)
select current_setting('replay.bootstrap_email'), '{"full_name":"Bootstrap Admin"}'::jsonb, '', '', '', '';
create function public.rls_auto_enable() returns void language sql as $$ select $$;
