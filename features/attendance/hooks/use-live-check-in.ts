// The live check-in flow: a member types the code; an executive creates a meeting, opens check-in, and resets or (for a meeting opened
// with the old fixed code) rotates the code. A rotating meeting has no code to show here: the Show check-in screen draws it. The
// old fixed code is shown only on the device that rotated it (the database stores no readable copy), and the form message says
// what the last check-in or opening answered.
import { useState, type FormEvent } from "react";
import { attempt } from "../../../lib/api/attempt";
import { checkInAttendance, createAttendanceSession, openAttendanceSession, resetAttendanceCode, rotateAttendanceCode } from "../../../lib/api/attendance";
import { friendlyError } from "../../../lib/errors";
import { checkInMessage } from "../display";
import { useToast } from "../../../components/ui/toast";
import type { GroupOption } from "../../../lib/db";
import type { AttendanceTab } from "../model";
import type { Exclusive } from "./use-exclusive";

export function useLiveCheckIn({ groups, load, rereadRoster, setTab, exclusive }: {
  groups: GroupOption[];
  load: (silent?: boolean) => Promise<void>;
  rereadRoster: () => void;
  setTab: (tab: AttendanceTab) => void;
  exclusive: Exclusive;
}) {
  const { notify } = useToast();
  const [showNewSession, setShowNewSession] = useState(false);
  const [checkInCode, setCheckInCode] = useState("");
  // The code is kept with the meeting it opens: another meeting's card (another audience or term, reached by the pickers or by Back)
  // never shows it.
  const [live, setLive] = useState<{ sessionId: number; code: string } | null>(null);
  const liveCodeFor = (sessionId: number) => live?.sessionId === sessionId ? live.code : "";
  const [feedback, setFeedback] = useState("");

  async function checkIn(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    await exclusive(async () => {
      setFeedback("");
      const { data: result, error } = await attempt(() => checkInAttendance(checkInCode.replace(/\s/g, "")));
      if (error) setFeedback(error.message);
      else if (!result) return;
      else if (!result.ok) setFeedback(checkInMessage(result, "typed"));
      else { setFeedback(checkInMessage(result)); setCheckInCode(""); notify("Attendance confirmed"); load(); }
    }, "check-in");
  }

  // Opens check-in for a meeting; returns whether it opened.
  async function openCheckIn(sessionId: number, duration: number) {
    setFeedback("");
    const { error } = await attempt(() => openAttendanceSession(sessionId, duration));
    if (error) {
      const message = `Could not open check-in: ${error.message}`;
      setFeedback(message);
      notify(message, "error");
      return;
    }
    setTab("meetings");
    // Opening adds every participant to the meeting. If it is on screen as a
    // draft its roster is empty and nothing else would refresh it.
    rereadRoster();
    notify("Check-in is open");
    await load();
  }

  async function createSession(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    await exclusive(async () => {
      const audience = String(form.get("audience") || "club");
      const subgroupId = audience.startsWith("subgroup:") ? Number(audience.slice("subgroup:".length)) : null;
      const groupName = groups.find((group) => group.id === subgroupId)?.name;
      const { data: created, error } = await attempt(() => createAttendanceSession({
        scope: subgroupId === null ? "club" : "subgroup",
        subgroupId,
        title: subgroupId === null ? "General Body Meeting" : `${groupName || "Subgroup"} rehearsal`,
        startsAt: new Date(String(form.get("starts_at"))).toISOString(),
      }));
      if (error) { notify(friendlyError(error, "The meeting could not be created."), "error"); return; }
      const session = Array.isArray(created) ? created[0] : created;
      if (form.get("open_now") === "on" && session?.id) await openCheckIn(session.id, Number(form.get("duration") || 60));
      setShowNewSession(false);
      notify("Meeting created");
      load();
    }, "create");
  }

  async function openAttendance(sessionId: number) {
    await exclusive(() => openCheckIn(sessionId, 60), `open:${sessionId}`);
  }

  // Replaces the secret of a rotating meeting. Every screen showing the old one fetches the new one at its next pulse.
  async function resetCode(sessionId: number) {
    await exclusive(async () => {
      const { error } = await attempt(() => resetAttendanceCode(sessionId));
      if (error) notify(friendlyError(error, "The code could not be reset."), "error");
      else { notify("The code was reset. Screens showing the old one will update."); load(true); }
    }, "reset");
  }

  async function rotateCode(sessionId: number) {
    await exclusive(async () => {
      const { data: rotated, error } = await attempt(() => rotateAttendanceCode(sessionId));
      if (error) notify(friendlyError(error, "The code could not be changed."), "error");
      else { const result = Array.isArray(rotated) ? rotated[0] : rotated; setLive({ sessionId, code: result?.check_in_code || /* `code` is never returned: see openCheckIn */ (result as { code?: string } | undefined)?.code || "" }); notify("A new code is active"); load(); }
    }, "rotate");
  }

  // Choosing another audience or term forgets the code and the message of the one before.
  function resetLive() {
    setLive(null);
    setFeedback("");
  }

  // Closing or canceling a meeting's check-in: its code is no longer one to share.
  function clearLiveCode() {
    setLive(null);
  }

  return { showNewSession, setShowNewSession, checkInCode, setCheckInCode, liveCodeFor, clearLiveCode, feedback, checkIn, openAttendance, createSession, rotateCode, resetCode, resetLive };
}
