"use client";

import { useEffect, useRef } from "react";
import { Button } from "../../../components/ui/button";
import type { CheckInLinkOutcome } from "../hooks/use-check-in-link";

// What a member sees after scanning the QR code: "Check in to General Body Meeting?" and one button. Nothing is sent until the tap, so a
// link opened by accident (a preview, a shared screenshot) checks nobody in. The answer replaces the question in the same card and is
// spoken from a live region that is in the page before there is anything to say; the focus moves to the button that closes it.
export function CheckInLinkCard({ title, outcome, pending, saving, onConfirm, onDismiss }: {
  /** The meeting's name; null when the page does not know the meeting (the code is checked against it all the same). */
  title: string | null;
  outcome: CheckInLinkOutcome | null;
  /** THIS check-in is the write that is running. */
  pending: boolean;
  /** Some write is running (the button is off). */
  saving: boolean;
  onConfirm: () => void;
  onDismiss: () => void;
}) {
  const primary = useRef<HTMLButtonElement>(null);
  useEffect(() => { primary.current?.focus(); }, [outcome]);
  const name = title ?? "this meeting";
  return <section className="attendance-link-card" aria-labelledby="attendance-link-title">
    <div>
      <p className="eyebrow">CHECK-IN LINK</p>
      <h2 id="attendance-link-title">{outcome ? (outcome.ok ? "You are checked in" : "Check-in did not go through") : `Check in to ${name}?`}</h2>
      {!outcome && <p>Tap Check in to confirm you are at this meeting.</p>}
      <p role="status" className={outcome ? `attendance-feedback ${outcome.ok ? "success" : "error"}` : "sr-only"}>{outcome?.message}</p>
    </div>
    <div className="attendance-link-actions">
      {outcome
        ? <Button ref={primary} onClick={onDismiss}>{outcome.ok ? "Done" : "Close"}</Button>
        : <><Button ref={primary} onClick={onConfirm} disabled={saving} pending={pending}>{pending ? "Checking…" : "Check in"}</Button><Button variant="secondary" onClick={onDismiss} disabled={saving}>Not now</Button></>}
    </div>
  </section>;
}
