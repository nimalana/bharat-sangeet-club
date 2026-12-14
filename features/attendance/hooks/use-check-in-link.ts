// The QR link, from the member's side: `?page=attendance&checkin=<meeting>-<code>`. The page reads the parameter once, takes it out of
// the address (history.replaceState: a reload, a bookmark or a screenshot of the address bar does not carry a code), and shows a card
// that asks "Check in to <meeting>?". One tap sends the code with the meeting. The card then says "On time" or "Late by 7 minutes",
// or why not.
import { useEffect, useState } from "react";
import { attempt } from "../../../lib/api/attempt";
import { checkInAttendance } from "../../../lib/api/attendance";
import { friendlyError } from "../../../lib/errors";
import { useToast } from "../../../components/ui/toast";
import { checkInMessage } from "../display";
import { parseCheckinLink } from "../url-state";
import type { Exclusive } from "./use-exclusive";

export type CheckInLink = { sessionId: number; code: string };
/** What the card shows after the tap: the sentence, and whether it is a success. */
export type CheckInLinkOutcome = { ok: boolean; message: string };

/** Reads `checkin` from the address and removes it (and only it) from there. Returns the link, or null when there is none or it is not valid. */
function takeCheckinLink(): CheckInLink | null {
  const params = new URLSearchParams(window.location.search);
  const raw = params.get("checkin");
  if (raw === null) return null;
  params.delete("checkin");
  const query = params.toString();
  window.history.replaceState(window.history.state, "", `${window.location.pathname}${query ? `?${query}` : ""}${window.location.hash}`);
  return parseCheckinLink(raw) ?? null;
}

export function useCheckInLink({ exclusive, load }: { exclusive: Exclusive; load: (silent?: boolean) => Promise<void> }) {
  const { notify } = useToast();
  const [link, setLink] = useState<CheckInLink | null>(null);
  const [outcome, setOutcome] = useState<CheckInLinkOutcome | null>(null);

  // Read after the first render (the server and the first client render know no address), once.
  useEffect(() => {
    const taken = takeCheckinLink();
    // eslint-disable-next-line react-hooks/set-state-in-effect
    if (taken) setLink(taken);
  }, []);

  async function confirm() {
    if (!link) return;
    await exclusive(async () => {
      const { data, error } = await attempt(() => checkInAttendance(link.code, link.sessionId));
      if (error) { setOutcome({ ok: false, message: friendlyError(error, "Check-in did not go through. Ask an officer.") }); return; }
      if (!data) return;
      setOutcome({ ok: data.ok, message: checkInMessage(data, "link") });
      if (data.ok) { notify("Attendance confirmed"); load(true); }
    }, "link-check-in");
  }

  return { link, outcome, confirm, dismiss: () => { setLink(null); setOutcome(null); } };
}
