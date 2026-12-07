// The notation a saved draft already has, for the studio that finishes it: read when the studio opens, read again after a note was
// changed or deleted, and signed when a file note is opened. Nothing is read for a new recording (no draft).
import { useCallback, useEffect, useState } from "react";
import { attempt } from "../../../lib/api/attempt";
import { createNotationUrl, listRecordingNotes } from "../../../lib/api/recordings";
import { createRequestGate } from "../../../lib/request-gate";
import type { PreviewFile } from "../../../components/ui/preview-dialog";
import type { Recording, RecordingNote } from "../model";

export function useDraftNotes(draft: Recording | null) {
  const [notes, setNotes] = useState<RecordingNote[]>([]);
  const [state, setState] = useState<"loading" | "ready" | "failed">(draft ? "loading" : "ready");
  const [gate] = useState(createRequestGate);
  const draftId = draft?.id ?? null;

  const load = useCallback(async () => {
    if (draftId === null) return;
    const isCurrent = gate.begin();
    const { data, error } = await attempt(() => listRecordingNotes(draftId));
    if (!isCurrent()) return;
    if (error) { setState((current) => (current === "ready" ? current : "failed")); return; }
    setNotes((data || []) as RecordingNote[]);
    setState("ready");
  }, [draftId, gate]);

  // The loader synchronizes remote Supabase state into this client component.
  // eslint-disable-next-line react-hooks/set-state-in-effect
  useEffect(() => { void load(); }, [load]);

  const retry = () => { setState("loading"); void load(); };

  async function sign(note: RecordingNote): Promise<PreviewFile> {
    const signed = note.storage_path ? await createNotationUrl(note.storage_path) : null;
    if (!signed) throw new Error("");
    return { url: signed, mime: note.mime_type || "", name: note.title };
  }

  return { notes, state, load, retry, sign };
}
