// How the attendance screens write things: the absence reasons, a count of units, an audience, a date and time.
// Pure and free of React and Supabase so they run under `node --test`. formatDateTime is the attendance screens' own (the
// viewer's time zone, "Date unavailable" for a bad value); lib/format.ts and lib/dates.ts word dates differently on purpose.

// Type-only import: this file is loaded by node's test runner, so it imports nothing at run time.
import type { GroupOption } from "../../lib/db";
import type { AbsenceCategory, AttendanceSession } from "./model";

export const categoryLabels: Record<AbsenceCategory, string> = {
  class_exam: "Class or exam conflict",
  family_emergency: "Family emergency",
  illness: "Illness",
  other_club_event: "Other club meeting or event",
  other: "Other",
};

export function formatUnits(value: number) {
  return Number.isInteger(value) ? String(value) : value.toFixed(1);
}

export function sessionAudience(session: AttendanceSession, groups: GroupOption[]) {
  return session.scope === "club" ? "Club-wide" : `${session.subgroup_name || groups.find((group) => group.id === session.subgroup_id)?.name || "Subgroup"} rehearsal`;
}

export function formatDateTime(value: string | null | undefined) {
  const date = new Date(value || "");
  if (!Number.isFinite(date.getTime())) return "Date unavailable";
  try {
    return new Intl.DateTimeFormat("en-US", { month: "short", day: "numeric", year: "numeric", hour: "numeric", minute: "2-digit" }).format(date);
  } catch {
    return "Date unavailable";
  }
}

// The value of a datetime-local input for "now" in the viewer's time zone.
export function localDateTime() {
  const date = new Date(Date.now() - new Date().getTimezoneOffset() * 60000);
  return date.toISOString().slice(0, 16);
}

// ---------------------------------------------------------------- check-in answers

const minutesText = (minutes: number) => `${minutes} ${minutes === 1 ? "minute" : "minutes"}`;

/** What a check-in answered, as a sentence: "On time" or "Late by 7 minutes", or why it failed. `via` is how the code arrived: the QR link or typed. */
export function checkInMessage(
  result: { ok: true; title: string; status: string; minutes_late: number | null } | { ok: false; reason: string; retry_after_seconds?: number },
  via: "link" | "typed" = "typed",
): string {
  if (result.ok) {
    const minutes = result.minutes_late ?? 0;
    const when = result.status === "tardy" && minutes > 0 ? `Late by ${minutesText(minutes)}` : "On time";
    return `Attendance confirmed for ${result.title}. ${when}.`;
  }
  if (result.reason === "throttled") {
    const wait = Math.max(1, Math.ceil((result.retry_after_seconds ?? 60) / 60));
    return `Too many wrong codes. Try again in ${minutesText(wait)} or ask an officer.`;
  }
  if (result.reason === "invalid") return via === "link" ? "That code has expired. Scan the screen again." : "That code did not work. Check the digits on the screen, or scan it again.";
  return "Check-in did not go through. Ask an officer.";
}
