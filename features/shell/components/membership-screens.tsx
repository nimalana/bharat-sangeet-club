"use client";

import { useState } from "react";
import { Button } from "../../../components/ui/button";
import { ConfirmDialog } from "../../../components/ui/confirm-dialog";
import { deleteOwnAccount } from "../../../lib/api/auth";
import { friendlyError, toApiError } from "../../../lib/errors";

// What a person sees who signed in but is not a member yet. Neither screen asks the database for anything: the shell
// learned the status from get_portal_bootstrap, and until an executive approves the sign-up every other request would be refused.

/**
 * A new sign-up waits here until a club executive approves it. "Check again" asks get_portal_bootstrap once more.
 * "Withdraw sign-up" (after a confirmation) deletes the waiting account, takes it off the executives' queue and signs out: for someone who
 * signed in with the wrong Google account, or changed their mind. The one request this screen makes besides the bootstrap.
 */
export function PendingScreen({ onCheckAgain, onSignOut }: { onCheckAgain: () => void; onSignOut: () => void }) {
  const [asking, setAsking] = useState(false);
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState("");
  async function withdraw() {
    if (busy) return;
    setBusy(true); setError("");
    try {
      await deleteOwnAccount();
      // The browser has forgotten the sign-in; the shell hears it and shows the public site.
    } catch (caught) {
      setError(friendlyError(toApiError(caught), "Your sign-up could not be withdrawn."));
      setAsking(false);
    } finally { setBusy(false); }
  }
  return <main className="loading-screen">
    <h2>Welcome to Bharat Sangeet</h2>
    <p>Your sign-up is waiting for approval by a club executive.</p>
    <p>You can open the member portal as soon as it is approved. Check again after an executive has told you it is done.</p>
    <div className="flex flex-wrap justify-center gap-2"><Button onClick={onCheckAgain}>Check again</Button><Button variant="secondary" onClick={onSignOut}>Sign out</Button><Button variant="danger" onClick={() => setAsking(true)}>Withdraw sign-up</Button></div>
    {error && <p className="action-feedback error" role="alert">{error}</p>}
    <ConfirmDialog open={asking} title="Withdraw your sign-up?" confirmLabel="Withdraw sign-up" danger busy={busy} onConfirm={() => void withdraw()} onCancel={() => setAsking(false)}>
      Your request is taken off the executives&apos; list and this sign-in is removed. You can sign up again later with the same Google account.
    </ConfirmDialog>
  </main>;
}

/** A sign-up an executive declined. It can be approved again later, so nothing here is final for the person either. */
export function RejectedScreen({ onSignOut }: { onSignOut: () => void }) {
  return <main className="loading-screen">
    <h2>Your sign-up was not approved</h2>
    <p>A club executive did not approve this sign-up, so this account cannot open the member portal. If you think this is a mistake, contact a club executive.</p>
    <Button variant="secondary" onClick={onSignOut}>Sign out</Button>
  </main>;
}
