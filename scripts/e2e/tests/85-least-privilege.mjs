// Least-privilege grants (20261127075000, 20261127090000): the attendance, audit and group tables are changed only through
// the portal's functions. Signed-in people hold SELECT on them (row-level security decides which rows), nothing else, so an
// executive, the administrator or a member who skips the functions and writes the table gets "permission denied for table".
// supabase/tests/permissions.snapshot is the list of what each role holds; this section checks the real project agrees.
import { readFileSync } from "node:fs";
import { ok, succeeded, describeError, firstRow } from "../lib/assert.mjs";
import { mark } from "../lib/ctx.mjs";

const inventory = JSON.parse(readFileSync(new URL("../inventory.json", import.meta.url), "utf8"));
// A plain column to aim an update at. (An identity column such as id cannot be set to NULL: Postgres rejects that while parsing,
// before it looks at privileges, so it would not show what we want to see.)
const plainColumn = (table) => {
  const columns = inventory.tables.find((x) => x.name === table).columns;
  return columns.includes("created_at") ? "created_at" : columns.find((name) => name !== "id") || columns[0];
};

// Tables whose only grant to `authenticated` is SELECT in the snapshot (profiles has a column-level UPDATE and is covered in section 00).
const FUNCTION_ONLY = [
  "admin_audit_log", "attendance_eligibility", "attendance_excuses", "attendance_record_audit", "attendance_records", "attendance_remediations",
  "attendance_session_participants", "attendance_sessions", "attendance_settings", "member_deactivations", "resource_links", "resource_tag_assignments",
  "resource_tags", "signup_reviews", "subgroup_memberships", "subgroups",
];
// (The finance tables and the legacy `transactions` ledger were on this list until 20261129000000 removed them.)

export default async function leastPrivilege(t, ctx) {
  const { c } = ctx;
  t.setSection("85 least privilege");

  await t.test(`an executive, the administrator and a member cannot write ${FUNCTION_ONLY.length} attendance, audit and group tables directly: insert, update and delete are "permission denied for table", while reading still works`, async () => {
    for (const table of FUNCTION_ONLY) ok(inventory.tables.some((x) => x.name === table), `${table} is not in inventory.json: regenerate it with inventory.sql`);
    const problems = [];
    for (const key of ["execA", "admin", "member1"]) {
      for (const table of FUNCTION_ONLY) {
        const first = plainColumn(table);
        const attempts = [
          ["insert", await c[key].from(table).insert({}).select()],
          ["update", await c[key].from(table).update({ [first]: null }).is(first, null).select()],
          ["delete", await c[key].from(table).delete().is(first, null).select()],
        ];
        for (const [what, res] of attempts) {
          if (!res.error) problems.push(`${key}: ${what} on ${table} was not refused (returned ${JSON.stringify(res.data)?.slice(0, 80)})`);
          else if (res.error.code !== "42501" || !/permission denied for table/i.test(res.error.message)) problems.push(`${key}: ${what} on ${table} failed with ${describeError(res.error)} (expected 42501 permission denied for table)`);
        }
      }
    }
    // Controls: the same people still read the tables the policies let them read, so a refusal above is about writing.
    for (const [key, table] of [["execA", "attendance_sessions"], ["execA", "attendance_records"], ["execA", "subgroups"], ["member1", "subgroups"], ["admin", "admin_audit_log"]]) {
      const res = await c[key].from(table).select("*").limit(1);
      if (res.error) problems.push(`${key}: reading ${table} failed with ${describeError(res.error)}`);
    }
    if (problems.length) throw new Error(`${problems.length} problem(s):\n${problems.slice(0, 12).join("\n")}`);
  });

  await t.test("the functions still do the writing for them: an executive creates a meeting and deletes it through the functions", async () => {
    const startsAt = new Date(Date.now() + 4 * 3600000).toISOString();
    const meeting = firstRow(succeeded(await c.execA.rpc("create_attendance_session", { p_scope: "club", p_subgroup_id: null, p_title: mark("least-privilege control meeting"), p_starts_at: startsAt }), "create_attendance_session"));
    ok(Number(meeting?.id) > 0, `create_attendance_session should return the meeting, got ${JSON.stringify(meeting)}`);
    succeeded(await c.execA.rpc("delete_attendance_session", { p_session_id: meeting.id }), "delete the control meeting");
  });
}
