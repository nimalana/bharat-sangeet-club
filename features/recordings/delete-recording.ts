// Deleting a recording-room recording with everything stored for it: its notation files, its take, then the row (the notes go with
// the row). Storage only lets a file go while its row still exists, so the files always go first, and a refused delete stops the
// whole delete before the row is touched (lib/storage-remove.ts: an empty answer is not a success).
//
// A recording whose take lives in the club archive (`storage_bucket` = "club-archive", a copy of an older club recording) keeps that
// file: it belongs to the club recording that the public concert page and the Club and concert recordings list still use. Only the
// group's copy (the row and its notation) is removed.
import { attempt } from "../../lib/api/attempt";
import { deleteRecordingRow, listRecordingNotes, recordingBucket, removeNotationFile, removeRecordingTake } from "../../lib/api/recordings";
import { friendlyError } from "../../lib/errors";

type DeletableRecording = { id: number; storage_path: string; storage_bucket?: string };
type DeletableNote = { storage_path: string | null };

/** True when the take is the club archive's file, which a delete of this recording leaves in place. */
export const sharesClubArchiveFile = (recording: { storage_bucket?: string }) => recordingBucket(recording) !== "recordings";

/**
 * Deletes the recording and its files. `notes` are the notes on screen; pass null to read them first (the studio does not show them
 * all). Resolves to null when everything is gone, or to the sentence that says what stopped it.
 */
export async function deleteRecordingWithFiles(recording: DeletableRecording, notes: DeletableNote[] | null): Promise<string | null> {
  let attached = notes;
  if (!attached) {
    const read = await attempt(() => listRecordingNotes(recording.id));
    if (read.error) return friendlyError(read.error, "The recording's notation could not be read, so nothing was deleted.");
    attached = read.data;
  }
  for (const note of attached) {
    if (!note.storage_path) continue;
    const problem = await removeNotationFile(note.storage_path);
    if (problem) return problem;
  }
  if (!sharesClubArchiveFile(recording)) {
    const problem = await removeRecordingTake(recording.storage_path);
    if (problem) return problem;
  }
  const { data, error } = await attempt(() => deleteRecordingRow(recording.id));
  if (error || !data?.length) return friendlyError(error, "The recording could not be deleted.");
  return null;
}
