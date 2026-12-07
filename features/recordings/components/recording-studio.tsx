"use client";

import type { User } from "@supabase/supabase-js";
import { useState } from "react";
import { ConfirmDialog } from "../../../components/ui/confirm-dialog";
import { Dialog } from "../../../components/ui/dialog";
import { IconButton } from "../../../components/ui/icon-button";
import { PreviewDialog } from "../../../components/ui/preview-dialog";
import { useToast } from "../../../components/ui/toast";
import { useAsyncAction } from "../../../lib/hooks/use-async-action";
import { deleteRecordingWithFiles } from "../delete-recording";
import { useDraftNotes } from "../hooks/use-draft-notes";
import { useRecordingFields } from "../hooks/use-recording-fields";
import { useRecordingMedia } from "../hooks/use-recording-media";
import { useRecordingSave } from "../hooks/use-recording-save";
import type { Group, Recording, RecordingNote } from "../model";
import { RecordingNotes } from "./recording-notes";
import { StudioCapture } from "./studio-capture";
import { StudioForm } from "./studio-form";

/**
 * Capture or upload a take, describe it, attach notation, and save it as a draft or publish it to the subgroup. It is a form: a click beside
 * it does not close it (what was typed would be lost), and while a save is on its way (the files going up) nothing closes it.
 * A saved draft also shows the notation it already has (each note can be edited or deleted) and can be deleted with everything stored for it.
 */
export function RecordingStudioDialog({ user, groups, draft, onClose, onSaved }: { user: User; groups: Group[]; draft: Recording | null; onClose: () => void; onSaved: () => Promise<void> }) {
  const { notify } = useToast();
  const media = useRecordingMedia(draft);
  const fields = useRecordingFields(draft, groups);
  const { saving, save, uploads, retry } = useRecordingSave({ user, draft, fields, file: media.file, mediaKind: media.mediaKind, recordingSeconds: media.recordingSeconds, onSaved });
  const draftNotes = useDraftNotes(draft);
  const [confirmingDelete, setConfirmingDelete] = useState(false);
  const [previewing, setPreviewing] = useState<RecordingNote | null>(null);
  const removal = useAsyncAction(notify, { exclusive: true });
  const busy = saving || removal.pending;

  function deleteDraft() {
    if (!draft) return Promise.resolve();
    return removal.run(async () => {
      // The notes are read again here: the list on screen may not be complete (it failed, or someone added one meanwhile).
      const problem = await deleteRecordingWithFiles(draft, null);
      if (problem) { notify(problem, "error"); return; }
      setConfirmingDelete(false);
      notify("Draft deleted");
      await onSaved();
    }, { fallback: "The draft could not be deleted." });
  }

  const existingNotes = draft ? <RecordingNotes notes={draftNotes.notes} notesState={draftNotes.state} onRetry={draftNotes.retry} user={user} canManage={false} onOpenNote={setPreviewing} onChanged={draftNotes.load} /> : undefined;

  return <Dialog open onClose={onClose} className="recording-studio-dialog" dismissible={!busy} closeOnBackdrop={false}><div className="studio-heading"><div><p className="eyebrow">{draft ? "RETURN TO DRAFT" : "NEW SUBGROUP RECORDING"}</p><h2>{draft ? "Finish this recording" : "Recording studio"}</h2><p>{draft ? "Review your take, add notes, and publish it when the subgroup is ready to hear it." : "Capture a rehearsal or upload a take without leaving the subgroup workspace."}</p></div><IconButton onClick={onClose} aria-label="Close recording studio" disabled={busy}>×</IconButton></div>
    <div className="studio-layout">
      <StudioCapture media={media} draft={draft} />
      <StudioForm fields={fields} groups={groups} saving={busy} canSave={Boolean(media.file || draft)} uploads={uploads} onRetry={retry} onSave={(status) => void save(status)}
        onDelete={draft ? () => setConfirmingDelete(true) : undefined} existingNotes={existingNotes} />
    </div>
    <ConfirmDialog open={confirmingDelete} title="Delete this draft?" confirmLabel="Delete draft" danger busy={removal.pending} onConfirm={deleteDraft} onCancel={() => setConfirmingDelete(false)}>
      &ldquo;{draft?.title}&rdquo;, its take and its notation will be permanently deleted. This cannot be undone.
    </ConfirmDialog>
    <PreviewDialog open={previewing !== null} onClose={() => setPreviewing(null)} title={previewing?.title ?? ""} load={() => (previewing ? draftNotes.sign(previewing) : Promise.reject(new Error("")))} />
  </Dialog>;
}
