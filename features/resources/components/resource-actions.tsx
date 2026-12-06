"use client";

import { useEffect, useState, type FormEvent } from "react";
import { deleteResource, deleteResourceTree, listMoveDestinations, listResourceTreeFiles, moveResource, removeResourceFile, resourcesAvailable, setResourceArchived, setResourcePinned, setResourceVisibility, updateResourceDetails } from "../../../lib/api/resources";
import type { Tables } from "../../../lib/db";
import { ApiError } from "../../../lib/errors";
import { useAsyncAction } from "../../../lib/hooks/use-async-action";
import { Button } from "../../../components/ui/button";
import { ConfirmDialog } from "../../../components/ui/confirm-dialog";
import { Dialog } from "../../../components/ui/dialog";
import { Input } from "../../../components/ui/input";
import { Textarea } from "../../../components/ui/textarea";
import { useToast } from "../../../components/ui/toast";
import { moveOptions, type MoveFolder, type MoveOption } from "../model";

export type ManagedResource = Pick<Tables<"resources">, "id" | "node_kind" | "title" | "description" | "parent_id" | "subgroup_id" | "visibility"
  | "storage_bucket" | "storage_path" | "external_url" | "status" | "is_pinned">;

type Pending = "edit" | "move" | "visibility" | "archive" | "restore" | "delete" | null;
type Visibility = "members" | "executives";

// A write that matched no row is not an error for the database, but nothing was written: it is shown as a refusal. The empty
// message makes friendlyError answer with the action's own fallback sentence.
function requireRows(rows: unknown[]) {
  if (!rows.length) throw new ApiError("");
}

// Everything a manager can do to one library item. `canManage` mirrors the
// database rule (executives, or a group's leaders and managers for that
// group's member-visible items); the database enforces it either way.
export function ResourceActions({ item, canManage, isExecutive, childCount, spaces = [], canWriteFolder, onChanged, onRemoved }: {
  item: ManagedResource; canManage: boolean; isExecutive: boolean; childCount: number;
  /** The spaces an item can be moved between, and whether the person may add to a folder of a space and audience (Move). */
  spaces?: Array<{ id: number | null; name: string }>;
  canWriteFolder?: (subgroupId: number | null, visibility: Visibility) => boolean;
  onChanged: () => void | Promise<void>; onRemoved: () => void | Promise<void>;
}) {
  const { notify } = useToast();
  const [pending, setPending] = useState<Pending>(null);
  // The "Move to" picker: the folders it can offer, read when it opens.
  const [moveState, setMoveState] = useState<{ loading: boolean; error: string; options: MoveOption[]; folders: MoveFolder[] }>({ loading: false, error: "", options: [], folders: [] });
  const [moveTarget, setMoveTarget] = useState("");
  // How far a folder delete has got: the stored files are deleted one by one before the rows.
  const [deleteProgress, setDeleteProgress] = useState<{ done: number; total: number } | null>(null);
  useEffect(() => {
    if (pending !== "move" || !canWriteFolder || !resourcesAvailable()) return;
    let cancelled = false;
    listMoveDestinations().then((folders) => {
      if (cancelled) return;
      setMoveState({ loading: false, error: "", options: moveOptions(item, folders, spaces, canWriteFolder), folders });
    }, () => { if (!cancelled) setMoveState({ loading: false, error: "The folders could not be loaded. Close this and try again.", options: [], folders: [] }); });
    return () => { cancelled = true; };
  // Read once each time the picker opens.
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [pending]);
  // One change at a time: a second press that lands before the buttons are disabled sends nothing.
  const { pending: busy, run } = useAsyncAction(notify, { exclusive: true });
  if (!canManage) return null;
  const noun = item.node_kind === "folder" ? "folder" : item.node_kind === "link" ? "link" : "file";
  const unfinished = item.status === "failed" || item.status === "pending_upload";
  const nextVisibility = item.visibility === "members" ? "executives" : "members";

  async function saveEdit(event: FormEvent<HTMLFormElement>) {
    event.preventDefault();
    if (!resourcesAvailable()) return;
    const form = new FormData(event.currentTarget);
    const details: { title: string; description: string; external_url?: string } = { title: String(form.get("title") || "").trim(), description: String(form.get("description") || "").trim() };
    if (item.node_kind === "link") {
      const raw = String(form.get("external_url") || "").trim();
      const url = /^https?:\/\//i.test(raw) ? raw : `https://${raw}`;
      try { new URL(url); } catch { notify("Enter a complete web address."); return; }
      details.external_url = url;
    }
    const done = await run(async () => requireRows(await updateResourceDetails(item.id, details)), { fallback: "You do not have permission to edit this resource.", success: "Resource updated" });
    if (!done.ok) return;
    setPending(null); await onChanged();
  }

  async function togglePin() {
    if (!resourcesAvailable()) return;
    const done = await run(async () => requireRows(await setResourcePinned(item.id, !item.is_pinned)), { fallback: "You do not have permission to pin this resource.", success: item.is_pinned ? "Unpinned" : "Pinned to the top" });
    if (done.ok) await onChanged();
  }

  async function changeVisibility() {
    if (!resourcesAvailable()) return;
    const done = await run(() => setResourceVisibility(item.id, nextVisibility), { fallback: "Visibility could not be changed.", success: nextVisibility === "executives" ? "Now visible to executives only" : "Now visible to members" });
    if (!done.ok) return;
    setPending(null); await onChanged();
  }

  // The picker starts empty each time it opens; the folders it offers are read by the effect above.
  function openMove() {
    setMoveState({ loading: true, error: "", options: [], folders: [] });
    setMoveTarget("");
    setPending("move");
  }

  const chosenMove = moveState.options.find((option) => option.key === moveTarget) ?? null;
  const moveVisibility: Visibility | null = chosenMove?.parentId ? moveState.folders.find((folder) => folder.id === chosenMove.parentId)?.visibility ?? null : null;

  async function move() {
    if (!resourcesAvailable() || !chosenMove) return;
    const done = await run(() => moveResource(item.id, { parentId: chosenMove.parentId, subgroupId: chosenMove.subgroupId }), { fallback: `The ${noun} could not be moved.`, success: `Moved to ${chosenMove.label}` });
    if (!done.ok) return;
    setPending(null); await onChanged();
  }

  async function setArchived(archived: boolean) {
    if (!resourcesAvailable()) return;
    const done = await run(() => setResourceArchived(item.id, archived), { fallback: "That change could not be saved.", success: archived ? `The ${noun} was archived` : `The ${noun} was restored` });
    if (!done.ok) return;
    setPending(null); await onRemoved();
  }

  async function deleteForGood() {
    if (!resourcesAvailable()) return;
    const done = await run(async () => {
      if (item.node_kind === "folder" && !unfinished) {
        // A folder and everything in it: every stored file first (storage allows it only while the rows exist), then the rows.
        // A file that cannot be deleted stops it before any row goes, so it can be tried again.
        const files = await listResourceTreeFiles(item.id);
        setDeleteProgress({ done: 0, total: files.length });
        for (const [index, file] of files.entries()) {
          const problem = await removeResourceFile(file.storage_bucket, file.storage_path);
          if (problem) return files.length > 1 ? `${problem} ${index} of ${files.length} files inside were deleted; nothing else was removed. Try again.` : problem;
          setDeleteProgress({ done: index + 1, total: files.length });
        }
        await deleteResourceTree(item.id);
        return null;
      }
      if (item.node_kind === "file" && item.storage_path) {
        // File first: storage only allows the delete while the row exists.
        const bucket = item.storage_bucket || "club-resources";
        // An empty answer from storage is a refused delete, not a success (see lib/storage-remove.ts).
        const problem = await removeResourceFile(bucket, item.storage_path);
        if (problem) return problem;
      }
      requireRows(await deleteResource(item.id));
      return null;
    }, { fallback: `The ${noun} could not be deleted.` });
    setDeleteProgress(null);
    if (!done.ok) return;
    if (done.value) { notify(done.value, "error"); return; }
    setPending(null); notify(unfinished ? "Upload discarded" : `The ${noun} was deleted`); await onRemoved();
  }

  const canDelete = unfinished || isExecutive;
  const canMove = Boolean(canWriteFolder) && item.status === "ready";
  const folderWithContents = item.node_kind === "folder" && childCount > 0;

  return <div className="mt-5 border-t border-[var(--line)] pt-4">
    <p className="m-0 mb-2 text-xs uppercase tracking-wide text-[#4c5f6b]">Manage this {noun}</p>
    <div className="flex flex-wrap gap-2">
      {unfinished ? <Button variant="danger" size="sm" disabled={busy} onClick={() => setPending("delete")}>Discard upload</Button> : <>
        <Button variant="secondary" size="sm" disabled={busy} onClick={() => setPending("edit")}>{item.node_kind === "folder" ? "Rename" : "Edit"}</Button>
        {canMove && <Button variant="secondary" size="sm" disabled={busy} onClick={openMove}>Move</Button>}
        {item.status === "ready" && <Button variant="secondary" size="sm" disabled={busy} onClick={() => void togglePin()}>{item.is_pinned ? "Unpin" : "Pin"}</Button>}
        {isExecutive && item.parent_id === null && item.status === "ready" && <Button variant="secondary" size="sm" disabled={busy} onClick={() => setPending("visibility")}>{item.visibility === "members" ? "Limit to executives" : "Share with members"}</Button>}
        {item.status === "archived"
          ? <Button variant="secondary" size="sm" disabled={busy} onClick={() => setPending("restore")}>Restore</Button>
          : <Button variant="secondary" size="sm" disabled={busy} onClick={() => setPending("archive")}>Archive</Button>}
        {canDelete && <Button variant="danger" size="sm" disabled={busy} onClick={() => setPending("delete")}>Delete</Button>}
      </>}
    </div>
    {isExecutive && item.parent_id !== null && !unfinished && <p className="m-0 mt-2 text-xs text-[#4c5f6b]">Visibility follows the top-level folder this {noun} is in.</p>}
    {!isExecutive && !unfinished && <p className="m-0 mt-2 text-xs text-[#4c5f6b]">Only executives can permanently delete. Archive hides it from members and can be undone.</p>}

    {/* A form: a click beside it keeps what was typed, and nothing closes it while the change is saved. */}
    <Dialog open={pending === "edit"} onClose={() => setPending(null)} dismissible={!busy} closeOnBackdrop={false} className="max-w-[520px]">
      <h2 className="m-0 text-2xl">{item.node_kind === "folder" ? "Rename folder" : `Edit ${noun}`}</h2>
      <form className="mt-4 grid gap-3" onSubmit={saveEdit}>
        <label className="grid gap-1 text-sm font-semibold" htmlFor="resource-edit-title">Name<Input id="resource-edit-title" name="title" defaultValue={item.title} required maxLength={160} /></label>
        {item.node_kind === "link" && <label className="grid gap-1 text-sm font-semibold" htmlFor="resource-edit-url">Web address<Input id="resource-edit-url" name="external_url" defaultValue={item.external_url || ""} required inputMode="url" maxLength={2048} /></label>}
        <label className="grid gap-1 text-sm font-semibold" htmlFor="resource-edit-description">Description<Textarea id="resource-edit-description" name="description" defaultValue={item.description || ""} rows={3} maxLength={1000} /></label>
        <div className="mt-3 flex flex-wrap justify-end gap-2">
          <Button type="button" variant="secondary" onClick={() => setPending(null)} disabled={busy}>Cancel</Button>
          <Button type="submit" disabled={busy}>{busy ? "Saving…" : "Save changes"}</Button>
        </div>
      </form>
    </Dialog>

    {/* Move: a form, like Edit, so a click beside it keeps the choice. */}
    <Dialog open={pending === "move"} onClose={() => setPending(null)} dismissible={!busy} closeOnBackdrop={false} className="max-w-[520px]">
      <h2 className="m-0 text-2xl">Move {noun}</h2>
      <form className="mt-4 grid gap-3" onSubmit={(event) => { event.preventDefault(); void move(); }}>
        <label className="grid gap-1 text-sm font-semibold" htmlFor="resource-move-target">Move &ldquo;{item.title}&rdquo; to
          <select id="resource-move-target" className="min-h-10 border border-[var(--line)] bg-white px-2 text-sm font-normal" value={moveTarget} onChange={(event) => setMoveTarget(event.target.value)} disabled={moveState.loading || busy} required>
            <option value="">{moveState.loading ? "Loading folders…" : moveState.options.length ? "Choose a folder" : "No other folder you can move it to"}</option>
            {moveState.options.map((option) => <option key={option.key} value={option.key}>{option.label}</option>)}
          </select>
        </label>
        {moveState.error && <p role="alert" className="m-0 text-sm text-[#9b1c1c]">{moveState.error}</p>}
        {item.node_kind === "folder" && childCount > 0 && <p className="m-0 text-sm text-[#4c5f6b]">Everything inside the folder moves with it.</p>}
        {moveVisibility && moveVisibility !== item.visibility && <p className="m-0 text-sm text-[#4c5f6b]">{moveVisibility === "executives" ? "That folder is for executives only: members will no longer see this." : "That folder is shared with members: members will be able to see this."}</p>}
        <div className="mt-3 flex flex-wrap justify-end gap-2">
          <Button type="button" variant="secondary" onClick={() => setPending(null)} disabled={busy}>Cancel</Button>
          <Button type="submit" disabled={busy || !chosenMove}>{busy ? "Moving…" : "Move"}</Button>
        </div>
      </form>
    </Dialog>

    <ConfirmDialog open={pending === "visibility"} title={nextVisibility === "executives" ? "Limit to executives only?" : "Share with members?"} confirmLabel={nextVisibility === "executives" ? "Limit to executives" : "Share with members"} busy={busy} onConfirm={changeVisibility} onCancel={() => setPending(null)}>
      {nextVisibility === "executives" ? "Members will no longer see" : "Members will be able to see"} this {noun}{item.node_kind === "folder" && childCount > 0 ? " and everything inside it" : ""}.
    </ConfirmDialog>
    <ConfirmDialog open={pending === "archive"} title={`Archive this ${noun}?`} confirmLabel="Archive" busy={busy} onConfirm={() => setArchived(true)} onCancel={() => setPending(null)}>
      It is hidden from members{item.node_kind === "folder" && childCount > 0 ? ", along with everything inside it" : ""}. Nothing is deleted, and you can restore it from Show archived.
    </ConfirmDialog>
    <ConfirmDialog open={pending === "restore"} title={`Restore this ${noun}?`} confirmLabel="Restore" busy={busy} onConfirm={() => setArchived(false)} onCancel={() => setPending(null)}>
      It becomes visible again to everyone who could see it before.
    </ConfirmDialog>
    <ConfirmDialog open={pending === "delete"} title={unfinished ? "Discard this upload?" : folderWithContents ? "Delete this folder and everything in it?" : `Delete this ${noun}?`} confirmLabel={unfinished ? "Discard" : folderWithContents ? "Delete everything" : "Delete"} danger busy={busy} onConfirm={deleteForGood} onCancel={() => setPending(null)}>
      {unfinished ? "The unfinished upload is removed from the library." : folderWithContents
        ? <>&ldquo;{item.title}&rdquo; and every folder, file and link inside it will be permanently deleted, including archived items. This cannot be undone. Archive it instead if you might want it back.{deleteProgress && deleteProgress.total > 0 ? <span className="mt-2 block" role="status">Deleting files: {deleteProgress.done} of {deleteProgress.total}</span> : null}</>
        : <>&ldquo;{item.title}&rdquo; will be permanently deleted. This cannot be undone. Archive it instead if you might want it back.</>}
    </ConfirmDialog>
  </div>;
}
