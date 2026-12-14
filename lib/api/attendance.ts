// Every call the attendance screens make to Supabase: the overview, roster and poll reads, check-in, meetings and their
// corrections, marks, absence forms (with the proof image in the attendance-excuses bucket), follow-up items, eligibility and
// the policy thresholds. Plain async functions: no React, no toast, no sentences. A database or storage error is thrown as an
// ApiError (message, code, status as the database sent them); the screen turns it into the sentence the person sees.
//
// The table, function and bucket names stay literal here because the contract check (scripts/contract-check) reads them.
import { ApiError, toApiError } from "../errors";
import type { AttendanceStatus, EligibilityStatus, RemediationStatus, RpcArgs, RpcReturns, Tables } from "../db";
import { supabase } from "../supabase";
import { must, safeFileName, uploadWithProgress, type UploadProgress } from "./_core";

// What the screen is showing: the audience (all, club-wide, or one subgroup) and the term (null: every term).
export type AttendanceViewArgs = Pick<RpcArgs<"get_attendance_overview">, "p_scope" | "p_subgroup_id" | "p_term_key">;

function db() {
  if (!supabase) throw new ApiError("The portal is not connected.");
  return supabase;
}

// ---------------------------------------------------------------- reads

/** The whole screen in one request: totals and the open review queues, never every mark. `listLimit` caps the queues. */
export async function getAttendanceOverview(view: AttendanceViewArgs, listLimit: number): Promise<RpcReturns<"get_attendance_overview">> {
  const client = db();
  return must(await client.rpc("get_attendance_overview", { ...view, p_list_limit: listLimit }));
}

/** The members of one meeting with their marks. */
export async function getAttendanceRoster(sessionId: number): Promise<RpcReturns<"get_attendance_roster">> {
  const client = db();
  return must(await client.rpc("get_attendance_roster", { p_session_id: sessionId }));
}

/** The small answer the poll asks every 10 seconds while a meeting is open (no queue cap: the poll never lists items). */
export async function getAttendancePulse(view: AttendanceViewArgs): Promise<RpcReturns<"get_attendance_pulse">> {
  const client = db();
  return must(await client.rpc("get_attendance_pulse", view));
}

/** @public No screen calls this yet: the History tab is a later chunk of the attendance plan (knip would otherwise report it).
 * One line of the attendance history: a change of a mark (`kind: "mark"`) or something that happened to a meeting (`kind: "event"`). */
export type AttendanceAuditRow = {
  kind: "mark" | "event";
  id: number;
  at: string;
  actor_id: string | null;
  actor_name: string | null;
  session_id: number | null;
  session_title: string | null;
  // mark rows
  cause?: string | null;
  member_id?: string | null;
  member_name?: string | null;
  previous_status?: AttendanceStatus | null;
  new_status?: AttendanceStatus | null;
  previous_minutes_late?: number | null;
  new_minutes_late?: number | null;
  previous_units?: number | null;
  new_units?: number | null;
  previous_source?: string | null;
  source?: string | null;
  previous_note?: string | null;
  note?: string | null;
  // event rows: created, edited, renamed, opened, code_reset, display_opened, closed, auto_closed, canceled, voided, deleted
  action?: string;
  detail?: Record<string, unknown>;
};

/** @public `nextBefore` goes back in as `before` for "Load more"; it is null when nothing older is left. */
export type AttendanceAuditPage = { rows: AttendanceAuditRow[]; nextBefore: string | null };

/** @public The attendance history, newest first, for executives: mark changes and meeting events, optionally for one meeting or one member. */
export async function listAttendanceAudit(filter: { sessionId?: number; memberId?: string; before?: string; limit?: number } = {}): Promise<AttendanceAuditPage> {
  const client = db();
  const data = must(
    await client.rpc("list_attendance_audit", {
      p_session_id: filter.sessionId,
      p_member_id: filter.memberId,
      p_before: filter.before,
      p_limit: filter.limit,
    }),
  ) as { rows?: AttendanceAuditRow[]; next_before?: string | null } | null;
  return { rows: data?.rows ?? [], nextBefore: data?.next_before ?? null };
}

/** One member's marks on some meetings and their eligibility for a term, for an executive's summary of that member. */
export type MemberAttendance = {
  records: Array<Pick<Tables<"attendance_records">, "session_id" | "status" | "minutes_late" | "unexcused_units" | "marked_at">>;
  /** null: no row, which means eligible. */
  eligibility: Pick<Tables<"attendance_eligibility">, "term_key" | "status" | "reason"> | null;
};

/**
 * The marks of ONE member on the meetings given (the overview sends an executive no marks, only totals for the flagged), and their
 * eligibility row for `termKey` (null: no term to ask about). Two plain reads of tables an executive may select under row-level
 * security (attendance_records, attendance_eligibility); the answer is the whole value or it throws, never half of it.
 */
export async function getMemberAttendance(memberId: string, sessionIds: number[], termKey: string | null): Promise<MemberAttendance> {
  const client = db();
  const readRecords = async (): Promise<MemberAttendance["records"]> => sessionIds.length
    ? must(await client.from("attendance_records").select("session_id,status,minutes_late,unexcused_units,marked_at").eq("member_id", memberId).in("session_id", sessionIds)) ?? []
    : [];
  const readEligibility = async (): Promise<MemberAttendance["eligibility"]> => termKey
    ? must(await client.from("attendance_eligibility").select("term_key,status,reason").eq("member_id", memberId).eq("term_key", termKey).maybeSingle())
    : null;
  const [records, eligibility] = await Promise.all([readRecords(), readEligibility()]);
  return { records, eligibility };
}

// ---------------------------------------------------------------- check-in and meetings

/**
 * What check_in_attendance_v2 answers. A wrong code does not raise (the failure row has to commit so the attempts can be counted): it
 * comes back as `ok: false` with a reason. A person who is not signed in, or not on the meeting's roster, is still a thrown ApiError.
 */
export type CheckInResult =
  | { ok: true; session_id: number; title: string; status: "present" | "tardy"; minutes_late: number | null }
  | { ok: false; reason: "invalid" | "throttled" | (string & {}); retry_after_seconds?: number };

/** A member checks in with the code: from the QR link (the meeting is named) or typed (every open meeting they are on the roster of). */
export async function checkInAttendance(code: string, sessionId?: number): Promise<CheckInResult> {
  const client = db();
  const args = sessionId === undefined ? { p_code: code } : { p_code: code, p_session_id: sessionId };
  return must(await client.rpc("check_in_attendance_v2", args)) as CheckInResult;
}

/** What the Show check-in screen needs to turn the clock into the code (get_attendance_display; only while the meeting is open). */
export type AttendanceDisplay = {
  /** The meeting's secret, base64. Never shown: the screen turns it into a code every period. */
  secret: string;
  period_seconds: number;
  digits: number;
  /** The server's clock when it answered. */
  server_now: string;
  closes_at: string;
  title: string;
  /** The portal's address the QR link starts with. */
  check_in_url_base: string;
};

export async function getAttendanceDisplay(sessionId: number): Promise<AttendanceDisplay> {
  const client = db();
  return must(await client.rpc("get_attendance_display", { p_session_id: sessionId })) as AttendanceDisplay;
}

/** Replaces the meeting's secret (a screen was photographed or left unattended); every screen showing the old one must fetch again. */
export async function resetAttendanceCode(sessionId: number): Promise<void> {
  const client = db();
  must(await client.rpc("reset_attendance_code", { p_session_id: sessionId }));
}

/** Opens check-in on a meeting. The answer carries no code: the officer's screen draws it from the secret (getAttendanceDisplay). */
export async function openAttendanceSession(sessionId: number, durationMinutes: number): Promise<RpcReturns<"open_attendance_session_v2">> {
  const client = db();
  return must(await client.rpc("open_attendance_session_v2", { p_session_id: sessionId, p_duration_minutes: durationMinutes }));
}

/** `subgroupId` is null for a club-wide meeting. */
export async function createAttendanceSession(input: { scope: "club" | "subgroup"; subgroupId: number | null; title: string; startsAt: string }): Promise<RpcReturns<"create_attendance_session">> {
  const client = db();
  return must(await client.rpc("create_attendance_session", {
    p_scope: input.scope,
    p_subgroup_id: input.subgroupId as number, // NULL for a club-wide meeting: the function takes it, the generated type cannot say so for a required argument
    p_title: input.title,
    p_starts_at: input.startsAt,
  }));
}

export async function rotateAttendanceCode(sessionId: number): Promise<RpcReturns<"rotate_attendance_code">> {
  const client = db();
  return must(await client.rpc("rotate_attendance_code", { p_session_id: sessionId }));
}

export async function closeAttendanceSession(sessionId: number): Promise<void> {
  const client = db();
  must(await client.rpc("close_attendance_session", { p_session_id: sessionId }));
}

export async function cancelAttendanceSession(sessionId: number): Promise<void> {
  const client = db();
  must(await client.rpc("cancel_attendance_session", { p_session_id: sessionId }));
}

/** Edits a meeting that has not opened. */
export async function updateAttendanceSession(input: { sessionId: number; title: string; startsAt: string }): Promise<void> {
  const client = db();
  must(await client.rpc("update_attendance_session", { p_session_id: input.sessionId, p_title: input.title, p_starts_at: input.startsAt }));
}

/** Corrects the title of a meeting that is a draft, open or closed (its time and marks are not touched). */
export async function renameAttendanceSession(sessionId: number, title: string): Promise<void> {
  const client = db();
  must(await client.rpc("rename_attendance_session", { p_session_id: sessionId, p_title: title }));
}

/** Deletes a meeting that has not opened. */
export async function deleteAttendanceSession(sessionId: number): Promise<void> {
  const client = db();
  must(await client.rpc("delete_attendance_session", { p_session_id: sessionId }));
}

/** Voids a closed meeting that should never have counted; the marks stay on file. */
export async function voidAttendanceSession(sessionId: number, reason: string): Promise<void> {
  const client = db();
  must(await client.rpc("void_attendance_session", { p_session_id: sessionId, p_reason: reason }));
}

// ---------------------------------------------------------------- marks

export async function setAttendanceStatus(input: { sessionId: number; memberId: string; status: AttendanceStatus; note: string; minutesLate: number }): Promise<void> {
  const client = db();
  must(await client.rpc("set_attendance_status", { p_session_id: input.sessionId, p_member_id: input.memberId, p_status: input.status, p_note: input.note, p_minutes_late: input.minutesLate }));
}

/** Returns a member to "pending" for a meeting. */
export async function clearAttendanceStatus(sessionId: number, memberId: string): Promise<void> {
  const client = db();
  must(await client.rpc("clear_attendance_status", { p_session_id: sessionId, p_member_id: memberId }));
}

// ---------------------------------------------------------------- absence forms

/**
 * Uploads the proof image under the member's own folder and the meeting's; resolves to the stored path. `onProgress` hears how many
 * bytes have gone (the same request storage-js sends, through XMLHttpRequest: see uploadWithProgress in _core.ts).
 */
export async function uploadExcuseProof(userId: string, sessionId: number, file: File, onProgress?: (progress: UploadProgress) => void): Promise<string> {
  const client = db();
  const path = `${userId}/${sessionId}/${crypto.randomUUID()}-${safeFileName(file)}`;
  const upload = await uploadWithProgress(client, "attendance-excuses", path, file, { upsert: false }, onProgress);
  if (upload.error) throw upload.error;
  return path;
}

/**
 * Removes a proof that no form points at (the form was refused). Storage answers a refused delete with an empty list, not an
 * error, and this does not read the answer: the old code did not either (kept; the form was refused and the person is told that).
 */
export async function removeExcuseProof(path: string): Promise<void> {
  const client = db();
  await client.storage.from("attendance-excuses").remove([path]);
}

/** A link to the proof that works for 5 minutes, or null when storage gave none. */
export async function createExcuseProofUrl(path: string): Promise<string | null> {
  const client = db();
  const { data, error } = await client.storage.from("attendance-excuses").createSignedUrl(path, 300);
  if (error) throw toApiError(error);
  return data?.signedUrl ?? null;
}

export async function submitAttendanceExcuse(input: { sessionId: number; reason: string; proofPath: string | null; reasonCategory: string; notifiedAt: string | null }): Promise<void> {
  const client = db();
  must(await client.rpc("submit_attendance_excuse", {
    p_session_id: input.sessionId,
    p_reason: input.reason,
    p_proof_path: input.proofPath,
    p_reason_category: input.reasonCategory,
    p_notified_at: input.notifiedAt,
  }));
}

export async function reviewAttendanceExcuse(input: { excuseId: number; decision: "approved" | "denied"; note: string }): Promise<void> {
  const client = db();
  must(await client.rpc("review_attendance_excuse", { p_excuse_id: input.excuseId, p_decision: input.decision, p_note: input.note }));
}

export async function withdrawAttendanceExcuse(excuseId: number): Promise<void> {
  const client = db();
  must(await client.rpc("withdraw_attendance_excuse", { p_excuse_id: excuseId }));
}

// ---------------------------------------------------------------- follow-up, eligibility, policy

export async function setAttendanceRemediation(input: { remediationId: number; status: RemediationStatus; assignment: string; dueAt: string | null; note: string | null }): Promise<void> {
  const client = db();
  must(await client.rpc("set_attendance_remediation", { p_remediation_id: input.remediationId, p_status: input.status, p_assignment: input.assignment, p_due_at: input.dueAt, p_note: input.note }));
}

export async function setAttendanceEligibility(input: { termKey: string; memberId: string; status: EligibilityStatus; reason: string }): Promise<void> {
  const client = db();
  must(await client.rpc("set_attendance_eligibility", { p_term_key: input.termKey, p_member_id: input.memberId, p_status: input.status, p_reason: input.reason }));
}

/** Unexcused units in a term before a member is flagged (warning) and before they are reviewed (critical). */
export async function setAttendanceThresholds(warning: number, critical: number): Promise<void> {
  const client = db();
  must(await client.rpc("set_attendance_thresholds", { p_warning: warning, p_critical: critical }));
}
