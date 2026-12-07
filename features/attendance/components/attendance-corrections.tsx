"use client";

import { useState, type FormEvent } from "react";
import { attempt } from "../../../lib/api/attempt";
import { clearAttendanceStatus, deleteAttendanceSession, renameAttendanceSession, setAttendanceThresholds, updateAttendanceSession, voidAttendanceSession, withdrawAttendanceExcuse } from "../../../lib/api/attendance";
import { friendlyError } from "../../../lib/errors";
import { toLocalInputValue } from "../../../lib/format";
import { Button } from "../../../components/ui/button";
import { ConfirmDialog } from "../../../components/ui/confirm-dialog";
import { Dialog } from "../../../components/ui/dialog";
import { Input } from "../../../components/ui/input";
import { Textarea } from "../../../components/ui/textarea";
import { useToast } from "../../../components/ui/toast";
import { useExclusive } from "../hooks/use-exclusive";

type CorrectableSession = { id: number; title: string; starts_at: string; status: "draft" | "open" | "closed" | "canceled"; cancel_reason?: string | null };
type Done = () => void | Promise<void>;

// Edit or delete a meeting that has not opened, rename one that has opened or
// closed (only the title: its time decides lateness and the term), or void a
// closed one that should never have counted.
export function SessionCorrections({ session, onChanged }: { session: CorrectableSession; onChanged: Done }) {
  const { notify } = useToast();
  const [dialog, setDialog] = useState<"edit" | "rename" | "delete" | "void" | null>(null);
  // One request at a time: a second press while one runs is dropped (and every button of the dialog shows it).
  const { saving: busy, exclusive } = useExclusive();
  const [reason, setReason] = useState("");

  // Runs the request behind a dialog. A failure keeps the dialog open with what was typed; a success closes it, says so and reads again.
  async function change(call: () => Promise<unknown>, success: string) {
    let changed = false;
    await exclusive(async () => {
      const { error } = await attempt(call);
      if (error) { notify(friendlyError(error, "That change could not be saved."), "error"); return; }
      setDialog(null); setReason(""); notify(success, "success"); changed = true;
    });
    if (changed) await onChanged();
  }

  async function saveEdit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    const startsAt = new Date(String(form.get("starts_at") || ""));
    if (Number.isNaN(startsAt.getTime())) { notify("Choose when the meeting starts."); return; }
    await change(() => updateAttendanceSession({ sessionId: session.id, title: String(form.get("title") || "").trim(), startsAt: startsAt.toISOString() }), "Meeting updated");
  }
  async function saveRename(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const title = String(new FormData(event.currentTarget).get("title") || "").trim();
    if (!title) { notify("Give the meeting a title."); return; }
    if (title === session.title) { setDialog(null); return; }
    await change(() => renameAttendanceSession(session.id, title), "Meeting renamed");
  }
  async function remove() {
    await change(() => deleteAttendanceSession(session.id), "Meeting deleted");
  }
  async function voidSession(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    await change(() => voidAttendanceSession(session.id, reason.trim()), "Meeting voided. It no longer counts toward attendance.");
  }

  if (session.status === "canceled") return session.cancel_reason ? <p className="m-0 text-sm text-[#4c5f6b]">Voided: {session.cancel_reason}</p> : null;

  return <>
    {session.status === "draft" && <><Button type="button" variant="secondary" size="sm" onClick={() => setDialog("edit")}>Edit</Button><Button type="button" variant="danger" size="sm" onClick={() => setDialog("delete")}>Delete</Button></>}
    {(session.status === "open" || session.status === "closed") && <Button type="button" variant="secondary" size="sm" onClick={() => setDialog("rename")}>Rename</Button>}
    {session.status === "closed" && <Button type="button" variant="secondary" size="sm" onClick={() => setDialog("void")}>Void meeting</Button>}

    <Dialog open={dialog === "edit"} onClose={() => setDialog(null)} dismissible={!busy} closeOnBackdrop={false} labelledBy="session-edit-heading" className="max-w-[480px]">
      <h2 id="session-edit-heading" className="m-0 text-2xl">Edit meeting</h2>
      <form className="mt-4 grid gap-3" onSubmit={saveEdit}>
        <label className="grid gap-1 text-sm font-semibold" htmlFor="session-edit-title">Title<Input id="session-edit-title" name="title" defaultValue={session.title} required maxLength={160} /></label>
        <label className="grid gap-1 text-sm font-semibold" htmlFor="session-edit-start">Starts<Input id="session-edit-start" name="starts_at" type="datetime-local" defaultValue={toLocalInputValue(session.starts_at)} required /></label>
        <div className="mt-3 flex flex-wrap justify-end gap-2">
          <Button type="button" variant="secondary" onClick={() => setDialog(null)} disabled={busy}>Cancel</Button>
          <Button type="submit" pending={busy}>{busy ? "Saving…" : "Save changes"}</Button>
        </div>
      </form>
    </Dialog>

    <Dialog open={dialog === "rename"} onClose={() => setDialog(null)} dismissible={!busy} closeOnBackdrop={false} labelledBy="session-rename-heading" describedBy="session-rename-text" className="max-w-[480px]">
      <h2 id="session-rename-heading" className="m-0 text-2xl">Rename meeting</h2>
      <p id="session-rename-text" className="mt-3 text-sm leading-relaxed text-[#4c5f6b]">Only the title changes. The meeting has already opened, so its time, check-ins and marks stay as they are.</p>
      <form className="mt-3 grid gap-3" onSubmit={saveRename}>
        <label className="grid gap-1 text-sm font-semibold" htmlFor="session-rename-title">Title<Input id="session-rename-title" name="title" defaultValue={session.title} required maxLength={160} /></label>
        <div className="mt-3 flex flex-wrap justify-end gap-2">
          <Button type="button" variant="secondary" onClick={() => setDialog(null)} disabled={busy}>Cancel</Button>
          <Button type="submit" pending={busy}>{busy ? "Saving…" : "Save title"}</Button>
        </div>
      </form>
    </Dialog>

    <ConfirmDialog open={dialog === "delete"} title="Delete this meeting?" confirmLabel="Delete meeting" danger busy={busy} onConfirm={remove} onCancel={() => setDialog(null)}>
      &ldquo;{session.title}&rdquo; has not opened for check-in, so nothing else is affected.
    </ConfirmDialog>

    <Dialog open={dialog === "void"} onClose={() => setDialog(null)} dismissible={!busy} closeOnBackdrop={false} labelledBy="session-void-heading" describedBy="session-void-text" className="max-w-[500px]">
      <h2 id="session-void-heading" className="m-0 text-2xl">Void this meeting?</h2>
      <p id="session-void-text" className="mt-3 text-sm leading-relaxed text-[#4c5f6b]">Use this when a meeting was recorded by mistake. It stops counting toward everyone&apos;s attendance, its open remediation items are waived and waiting absence forms are closed. The marks stay on file. This cannot be reversed.</p>
      <form className="mt-3 grid gap-3" onSubmit={voidSession}>
        <label className="grid gap-1 text-sm font-semibold" htmlFor="session-void-reason">Reason<Textarea id="session-void-reason" rows={3} maxLength={500} required minLength={3} value={reason} onChange={(event) => setReason(event.target.value)} placeholder="Created twice, wrong date…" /></label>
        <div className="mt-3 flex flex-wrap justify-end gap-2">
          <Button type="button" variant="secondary" onClick={() => setDialog(null)} disabled={busy}>Keep meeting</Button>
          <Button type="submit" variant="danger" pending={busy} disabled={reason.trim().length < 3}>{busy ? "Working…" : "Void meeting"}</Button>
        </div>
      </form>
    </Dialog>
  </>;
}

// Returns a member to "pending" when they were marked by mistake.
export function ClearMarkButton({ sessionId, memberId, memberName, onChanged }: { sessionId: number; memberId: string; memberName: string; onChanged: Done }) {
  const { notify } = useToast();
  const [open, setOpen] = useState(false);
  const { saving: busy, exclusive } = useExclusive();
  async function clear() {
    let changed = false;
    await exclusive(async () => {
      const { error } = await attempt(() => clearAttendanceStatus(sessionId, memberId));
      if (error) { notify(friendlyError(error, "The mark could not be cleared."), "error"); return; }
      setOpen(false); notify("Mark cleared"); changed = true;
    });
    if (changed) await onChanged();
  }
  return <>
    <Button type="button" variant="ghost" size="sm" onClick={() => setOpen(true)} aria-label={`Clear attendance mark for ${memberName}`}>Clear</Button>
    <ConfirmDialog open={open} title={`Clear the mark for ${memberName}?`} confirmLabel="Clear mark" busy={busy} onConfirm={clear} onCancel={() => setOpen(false)}>
      They go back to pending for this meeting and any open remediation from this mark is removed. The change is kept in the audit trail.
    </ConfirmDialog>
  </>;
}

export function ThresholdSettings({ warning, critical, onChanged }: { warning: number; critical: number; onChanged: Done }) {
  const { notify } = useToast();
  const [open, setOpen] = useState(false);
  const { saving: busy, exclusive } = useExclusive();
  async function save(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    const nextWarning = Number(form.get("warning"));
    const nextCritical = Number(form.get("critical"));
    if (!Number.isInteger(nextWarning) || !Number.isInteger(nextCritical) || nextWarning < 1 || nextCritical <= nextWarning) { notify("The review level must be higher than the warning level."); return; }
    let changed = false;
    await exclusive(async () => {
      const { error } = await attempt(() => setAttendanceThresholds(nextWarning, nextCritical));
      if (error) { notify(friendlyError(error, "Thresholds could not be saved."), "error"); return; }
      setOpen(false); notify("Attendance thresholds updated"); changed = true;
    });
    if (changed) await onChanged();
  }
  return <>
    <Button type="button" variant="ghost" size="sm" onClick={() => setOpen(true)}>Change thresholds</Button>
    <Dialog open={open} onClose={() => setOpen(false)} dismissible={!busy} closeOnBackdrop={false} labelledBy="threshold-heading" describedBy="threshold-text" className="max-w-[460px]">
      <h2 id="threshold-heading" className="m-0 text-2xl">Attendance thresholds</h2>
      <p id="threshold-text" className="mt-3 text-sm leading-relaxed text-[#4c5f6b]">Unexcused units in a term before a member is flagged.</p>
      <form className="mt-3 grid gap-3" onSubmit={save}>
        <label className="grid gap-1 text-sm font-semibold" htmlFor="threshold-warning">Warning at<Input id="threshold-warning" name="warning" type="number" min={1} max={49} step={1} defaultValue={warning} required /></label>
        <label className="grid gap-1 text-sm font-semibold" htmlFor="threshold-critical">Review at<Input id="threshold-critical" name="critical" type="number" min={2} max={50} step={1} defaultValue={critical} required /></label>
        <div className="mt-3 flex flex-wrap justify-end gap-2">
          <Button type="button" variant="secondary" onClick={() => setOpen(false)} disabled={busy}>Cancel</Button>
          <Button type="submit" pending={busy}>{busy ? "Saving…" : "Save thresholds"}</Button>
        </div>
      </form>
    </Dialog>
  </>;
}

export function WithdrawExcuseButton({ excuseId, onChanged }: { excuseId: number; onChanged: Done }) {
  const { notify } = useToast();
  const [open, setOpen] = useState(false);
  const { saving: busy, exclusive } = useExclusive();
  async function withdraw() {
    let changed = false;
    await exclusive(async () => {
      const { error } = await attempt(() => withdrawAttendanceExcuse(excuseId));
      if (error) { notify(friendlyError(error, "The form could not be withdrawn."), "error"); return; }
      setOpen(false); notify("Absence form withdrawn"); changed = true;
    });
    if (changed) await onChanged();
  }
  return <>
    <Button type="button" variant="ghost" size="sm" onClick={() => setOpen(true)}>Withdraw</Button>
    <ConfirmDialog open={open} title="Withdraw this absence form?" confirmLabel="Withdraw" busy={busy} onConfirm={withdraw} onCancel={() => setOpen(false)}>
      Executives will no longer review it. You can submit a new form for the same meeting later.
    </ConfirmDialog>
  </>;
}
