"use client";

import type { User } from "@supabase/supabase-js";
import { useRef, useState, type FormEvent } from "react";
import { attempt } from "../../../lib/api/attempt";
import { insertRecordingNote, removeAbandonedNotationFile, uploadNotationFile } from "../../../lib/api/recordings";
import { friendlyError } from "../../../lib/errors";
import { useAsyncAction } from "../../../lib/hooks/use-async-action";
import { Button } from "../../../components/ui/button";
import { Dialog } from "../../../components/ui/dialog";
import { Input } from "../../../components/ui/input";
import { Textarea } from "../../../components/ui/textarea";
import { useToast } from "../../../components/ui/toast";
import { UploadProgress, type UploadItem } from "../../../components/ui/upload-progress";

/**
 * Adds notation to a recording that is already saved: a text (lyrics, swara, bols, rehearsal notes) or a file (PDF, document, image).
 * The file goes up first under the person's own folder; when its note cannot be written, the file no note refers to is removed again
 * (and the person is told if it stays). A form: a click beside it keeps what was typed, nothing closes it while it saves, a failure
 * keeps everything where it is.
 */
export function AddNotationDialog({ recordingId, user, onClose, onAdded }: { recordingId: number; user: User; onClose: () => void; onAdded: () => void | Promise<void> }) {
  const { notify } = useToast();
  const { pending: saving, run } = useAsyncAction(notify, { exclusive: true });
  const [kind, setKind] = useState<"text" | "file">("text");
  const [upload, setUpload] = useState<UploadItem | null>(null);
  const [problem, setProblem] = useState("");
  const formRef = useRef<HTMLFormElement>(null);

  async function store(form: FormData) {
    setProblem("");
    const title = String(form.get("title") || "").trim();
    const body = String(form.get("body") || "").trim();
    const file = form.get("file") as File | null;
    if (kind === "text" && !body) { setProblem("Write the notation first."); return; }
    if (kind === "file" && !file?.size) { setProblem("Choose a file to attach."); return; }
    let storagePath: string | null = null;
    if (kind === "file" && file) {
      setUpload({ id: "notation", name: file.name, status: "uploading", loaded: 0, total: file.size });
      const sent = await attempt(() => uploadNotationFile(user.id, file, ({ loaded, total }) => setUpload((row) => (row ? { ...row, status: "uploading", loaded, total } : row))));
      if (sent.error) { setUpload((row) => (row ? { ...row, status: "failed" } : row)); setProblem(friendlyError(sent.error, "The file could not be uploaded.")); return; }
      storagePath = sent.data;
      setUpload((row) => (row ? { ...row, status: "done" } : row));
    }
    const saved = await attempt(() => insertRecordingNote({
      recordingId, title: title || (kind === "file" && file ? file.name : "Notation"), noteType: kind, body: kind === "text" ? body : "",
      storagePath, mimeType: kind === "file" && file ? file.type || null : null, uploadedBy: user.id,
    }));
    if (saved.error) {
      const leftover = storagePath ? await removeAbandonedNotationFile(storagePath) : null;
      if (storagePath) setUpload((row) => (row ? { ...row, status: "failed" } : row));
      setProblem(`${friendlyError(saved.error, "The notation could not be added.")}${leftover ? " The uploaded file could not be removed from storage; an administrator may need to clean up." : ""}`);
      return;
    }
    notify("Notation added");
    await onAdded();
    onClose();
  }

  function submit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    const form = new FormData(event.currentTarget);
    void run(() => store(form), { fallback: "The notation could not be added." });
  }
  const retry = () => { if (formRef.current) void run(() => store(new FormData(formRef.current!)), { fallback: "The notation could not be added." }); };

  return <Dialog open onClose={onClose} dismissible={!saving} closeOnBackdrop={false} className="max-w-[560px]">
    <h2 className="m-0 text-2xl">Add notation</h2>
    <form ref={formRef} className="mt-4 grid gap-3" onSubmit={submit}>
      <fieldset className="flex flex-wrap gap-4 border-0 p-0 text-sm">
        <legend className="sr-only">What to add</legend>
        <label className="flex items-center gap-2"><input type="radio" name="kind" value="text" checked={kind === "text"} onChange={() => setKind("text")} disabled={saving} /> Text</label>
        <label className="flex items-center gap-2"><input type="radio" name="kind" value="file" checked={kind === "file"} onChange={() => setKind("file")} disabled={saving} /> File</label>
      </fieldset>
      <label className="grid gap-1 text-sm font-semibold" htmlFor="add-notation-title">Title<Input id="add-notation-title" name="title" maxLength={200} placeholder={kind === "file" ? "Defaults to the file's name" : "Notation"} /></label>
      {kind === "text"
        ? <label className="grid gap-1 text-sm font-semibold" htmlFor="add-notation-body">Notation<Textarea id="add-notation-body" name="body" rows={8} maxLength={20000} placeholder="Lyrics, sahitya, swara, sargam, bols, or rehearsal notes" /></label>
        : <label className="grid gap-1 text-sm font-semibold" htmlFor="add-notation-file">File<input id="add-notation-file" name="file" type="file" accept=".pdf,.doc,.docx,.txt,.png,.jpg,.jpeg" /></label>}
      <UploadProgress items={upload ? [upload] : []} label="File being uploaded" onRetry={saving ? undefined : retry} />
      {problem && <p className="action-feedback error m-0" role="alert">{problem}</p>}
      <div className="mt-3 flex flex-wrap justify-end gap-2">
        <Button type="button" variant="secondary" onClick={onClose} disabled={saving}>Cancel</Button>
        <Button type="submit" disabled={saving}>{saving ? "Saving…" : "Add notation"}</Button>
      </div>
    </form>
  </Dialog>;
}
