#!/usr/bin/env bash
# Two-session test for the attendance re-rate (20261208010000): two executives mark two
# different tardies of the same member at the same moment. Each mark re-rates the
# member's bucket, and the bucket takes an advisory lock, so the second waits for the
# first to commit and then ranks the committed rows too. Without the lock both would
# rank only their own uncommitted row and the fourth tardy would carry no unit.
#
# Works on a private clone of the replayed database with committed data and two
# connections (see 76_membership_gate_review_race.sh for the interleaving helper).
#
#   scripts/db-replay.sh runs it after the SQL tests. By hand, against a cluster started with KEEP=1:
#
#     PGHOST=<socket dir> PGPORT=<port> PGUSER=postgres bash supabase/tests/concurrency/93_attendance_rerate_race.sh
set -uo pipefail

DBNAME="conc93_$$"
TMP="$(mktemp -d)"
PSQL=(psql -X -q -At -v ON_ERROR_STOP=1)
FAILED=0
PIDS=()

admin() { "${PSQL[@]}" -d postgres "$@"; }
q() { "${PSQL[@]}" -d "$DBNAME" -c "$1"; }

cleanup() {
  local pid
  for pid in "${PIDS[@]:-}"; do [ -n "$pid" ] && kill "$pid" 2>/dev/null; done
  admin -c "select pg_terminate_backend(pid) from pg_stat_activity where datname = '$DBNAME'" >/dev/null 2>&1
  admin -c "drop database if exists $DBNAME" >/dev/null 2>&1
  rm -rf "$TMP"
}
trap cleanup EXIT

expect() { # expect <label> <wanted> <got>
  if [ "$2" = "$3" ]; then echo "  ok   $1"; else echo "  FAIL $1: wanted [$2], got [$3]"; FAILED=1; fi
}
expect_text() { # expect_text <label> <pattern> <text>
  if grep -q "$2" <<<"$3"; then echo "  ok   $1"; else echo "  FAIL $1: /$2/ not found in: $3"; FAILED=1; fi
}

admin -c "create database $DBNAME template postgres" || { echo "could not clone the database (is another session connected to the postgres database?)"; exit 1; }


start_session() { # start_session <name> <sql>: its own connection, output in $TMP/<name>.out
  printf '%s\n' "$2" >"$TMP/$1.sql"
  PGAPPNAME="$1" "${PSQL[@]}" -v ON_ERROR_STOP=0 -d "$DBNAME" -f "$TMP/$1.sql" >"$TMP/$1.out" 2>&1 &
  PIDS+=("$!")
  LAST_PID=$!
}
wait_blocked() { # wait_blocked <name> [tenths of a second]
  local i
  for ((i = 0; i < ${2:-100}; i++)); do
    [ "$(admin -c "select count(*) from pg_stat_activity where application_name = '$1' and wait_event_type = 'Lock'")" != "0" ] && return 0
    sleep 0.1
  done
  return 1
}
wait_for_text() { # wait_for_text <name> <text> [tenths of a second]
  local i
  for ((i = 0; i < ${3:-100}; i++)); do
    grep -q "$2" "$TMP/$1.out" 2>/dev/null && return 0
    sleep 0.1
  done
  return 1
}


EXEC1="$(q "select test.make_user('Rerate Exec One', 'executive')")"
EXEC2="$(q "select test.make_user('Rerate Exec Two', 'executive')")"
M="$(q "select test.make_user('Rerate Member')")"

# Four closed club meetings; the member is already tardy in the first two.
"${PSQL[@]}" -d "$DBNAME" <<SQL >/dev/null
begin;
select test.login('$EXEC1');
do \$\$
declare s bigint; i int;
begin
  for i in 1..4 loop
    select id into s from public.create_attendance_session('club', null, 'Race ' || i, timestamptz '2026-09-01 19:00-04' + (i * interval '7 days'));
    perform public.open_attendance_session(s, 30);
    if i <= 2 then perform public.set_attendance_status(s, '$M', 'tardy', '', 5); end if;
    perform public.close_attendance_session(s);
  end loop;
end
\$\$;
commit;
SQL
S3="$(q "select id from public.attendance_sessions where title = 'Race 3'")"
S4="$(q "select id from public.attendance_sessions where title = 'Race 4'")"

start_session conc_a "begin;
select test.login('$EXEC1');
select public.set_attendance_status($S3, '$M', 'tardy', '', 5);
select 'A_HOLDING';
do \$\$
declare i int := 0;
begin
  while i < 80 and not exists (select 1 from pg_stat_activity where application_name = 'conc_b' and wait_event_type = 'Lock') loop
    perform pg_sleep(0.1);
    i := i + 1;
  end loop;
end
\$\$;
commit;"
PID_A=$LAST_PID
wait_for_text conc_a A_HOLDING 100 || { echo "  FAIL session A never reached its lock point"; cat "$TMP/conc_a.out"; FAILED=1; }
start_session conc_b "begin;
select test.login('$EXEC2');
select public.set_attendance_status($S4, '$M', 'tardy', '', 5);
select 'B_OK';
commit;"
PID_B=$LAST_PID
B_BLOCKED=0
wait_blocked conc_b 60 && B_BLOCKED=1
wait "$PID_A" "$PID_B" 2>/dev/null

echo "two executives mark the 3rd and 4th tardy of one member at once"
expect "B waited for A's bucket lock" "1" "$B_BLOCKED"
expect "B finished" "1" "$(grep -c B_OK "$TMP/conc_b.out")"
expect "units by meeting date: one unit, on the fourth" "0,0,0,1" "$(q "select string_agg(r.unexcused_units::int::text, ',' order by s.starts_at) from public.attendance_records r join public.attendance_sessions s on s.id = r.session_id where r.member_id = '$M'")"
expect "one follow-up item, on the fourth" "$S4" "$(q "select session_id from public.attendance_remediations where member_id = '$M' and status = 'pending'")"

exit $FAILED
