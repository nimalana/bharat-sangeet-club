"use client";

import { useRef, useState, type FormEvent } from "react";
import { Button } from "../../../components/ui/button";
import { Input } from "../../../components/ui/input";
import { useToast } from "../../../components/ui/toast";
import { deleteOwnAccount } from "../../../lib/api/auth";
import { useAsyncAction } from "../../../lib/hooks/use-async-action";

/** What has to be typed before the account is deleted: a deliberate act, not a slip of the finger on the wrong button. */
const DELETE_WORD = "DELETE";

/**
 * The "Delete my account" step of My profile, shown in place of the form (one dialog, so focus and Escape behave as they do for the form).
 * It says what goes and what stays, asks for the word DELETE, and calls delete_own_account. The database decides and says why it refuses
 * (the last administrator, recordings in the library, a deactivated account); a refusal keeps this open and the person stays signed in.
 * On success the browser forgets the sign-in and the shell shows the public site.
 */
export function DeleteAccountStep({ onBack, onDeleted }: { onBack: () => void; onDeleted?: () => void }) {
  const { notify } = useToast();
  const { pending, error, run } = useAsyncAction(notify, { exclusive: true });
  const [typed, setTyped] = useState("");
  const field = useRef<HTMLInputElement>(null);
  const confirmed = typed.trim().toUpperCase() === DELETE_WORD;

  async function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!confirmed) { field.current?.focus(); return; }
    const outcome = await run(() => deleteOwnAccount(), { fallback: "Your account could not be deleted." });
    if (outcome.ok) onDeleted?.();
  }

  return <form onSubmit={submit} aria-describedby="delete-account-text">
    <div id="delete-account-text" className="text-sm leading-relaxed text-[#4c5f6b]">
      <p className="mt-0">This removes your sign-in, your profile, your group memberships and your attendance for good, and signs you out everywhere. It cannot be undone.</p>
      <p>Library items and announcements you added stay with the club. If you have recordings or notation in the library, delete them first or ask an administrator to deactivate your account instead.</p>
    </div>
    <label htmlFor="delete-account-word" className="mt-4 block text-sm font-semibold">Type {DELETE_WORD} to confirm</label>
    <Input id="delete-account-word" ref={field} className="mt-1" autoComplete="off" autoCapitalize="characters" spellCheck={false} value={typed} onChange={(event) => setTyped(event.target.value)} disabled={pending} aria-invalid={error ? true : undefined} aria-describedby={error ? "delete-account-error" : undefined} />
    {error && <p id="delete-account-error" className="action-feedback error" role="alert">{error}</p>}
    <div className="mt-6 flex flex-wrap justify-end gap-2">
      <Button variant="secondary" onClick={onBack} disabled={pending}>Keep my account</Button>
      <Button type="submit" variant="danger" disabled={!confirmed} pending={pending}>{pending ? "Deleting…" : "Delete my account"}</Button>
    </div>
  </form>;
}
