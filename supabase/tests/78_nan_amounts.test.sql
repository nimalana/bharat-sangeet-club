-- Second security review, F1 (migration 20261128032000): "not a number" is not a money amount.
--
-- The finance feature that took money amounts was removed (20261129000000), so what is left is the catalog guard:
-- every numeric column of public either has a NaN constraint or is on a short allow-list with a reason, and every
-- function that takes a numeric argument tests for NaN. A money column or amount argument added later fails this
-- file until somebody decides.
--
-- Failures are collected and raised together, so one run shows every broken line.
begin;

create table test.m78_fail (what text not null);
create function test.m78_expect(p_what text, p_got text, p_like text) returns void language plpgsql as $$
begin
  if p_like is null then
    if p_got is not null then insert into test.m78_fail values (format('%s: expected success, got [%s]', p_what, p_got)); end if;
  elsif p_like = '*' then
    if p_got is null then insert into test.m78_fail values (format('%s: expected a refusal, got no error', p_what)); end if;
  elsif p_got is null or p_got not like p_like then
    insert into test.m78_fail values (format('%s: expected [%s], got [%s]', p_what, p_like, coalesce(p_got, 'no error')));
  end if;
end $$;


do $$
declare
  v_msg text;
begin
  -- -----------------------------------------------------------------------------------------------------
  -- Catalog: every numeric column of public has a NaN constraint, or a reason.
  -- -----------------------------------------------------------------------------------------------------
  select string_agg(format('%s.%s', c.relname, a.attname), ', ' order by c.relname, a.attname) into v_msg
  from pg_attribute a
  join pg_class c on c.oid = a.attrelid and c.relnamespace = 'public'::regnamespace and c.relkind in ('r', 'p')
  where a.attnum > 0 and not a.attisdropped and a.atttypid in ('numeric'::regtype, 'float4'::regtype, 'float8'::regtype)
    and format('%s.%s', c.relname, a.attname) not in (
      'attendance_record_audit.previous_units',  -- a copy of attendance_records.unexcused_units, written only by a trigger
      'attendance_record_audit.new_units',
      'attendance_records.unexcused_units',  -- computed by a trigger from the attendance status, never from client input
      'recordings.duration_seconds')         -- a length of time, not money
    and not exists (
      select 1 from pg_constraint k
      where k.conrelid = c.oid and k.contype = 'c' and a.attnum = any (k.conkey) and pg_get_constraintdef(k.oid) like '%''NaN''::numeric%');
  perform test.m78_expect('every money column has a NaN constraint', case when v_msg is null then null else 'without one: ' || v_msg end, null);

  -- Every function of public or private that takes a numeric argument: a NaN-aware test, or a documented reason.
  select string_agg(p.oid::regprocedure::text, ', ') into v_msg
  from pg_proc p
  where p.pronamespace in ('public'::regnamespace, 'private'::regnamespace)
    and exists (select 1 from unnest(p.proargtypes::oid[]) t where t = 'numeric'::regtype)
    and pg_get_functiondef(p.oid) not like '%''NaN''::numeric%';
  perform test.m78_expect('every function with an amount argument tests for NaN', case when v_msg is null then null else 'without a test: ' || v_msg end, null);

  select string_agg(what, E'\n  ') into v_msg from test.m78_fail;
  if v_msg is not null then raise exception E'NaN AMOUNTS: % failure(s):\n  %', (select count(*) from test.m78_fail), v_msg; end if;
end $$;

rollback;
