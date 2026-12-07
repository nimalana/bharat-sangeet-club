// Moving a library item and deleting a folder with everything in it (features/resources/components/resource-actions.tsx), the
// "Manage" button beside each row a person manages (resource-list.tsx), and the "Move to" choices (model.ts moveOptions).
// The database side is supabase/tests/79_resource_move_and_tree_delete.test.sql.
import { fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { ResourceActions, type ManagedResource } from "../../features/resources/components/resource-actions";
import { ResourceList } from "../../features/resources/components/resource-list";
import { moveOptions, type MoveFolder } from "../../features/resources/model";
import type { ResourceItem } from "../../features/resources/types";
import { FILE_NOT_DELETED } from "../../lib/storage-remove";
import { notifySpy } from "../support/helpers";
import { fail, fake, ok } from "../support/fake-supabase";

const FOLDER: ManagedResource = {
  id: 10, node_kind: "folder", title: "Fall concert", description: "", parent_id: null, subgroup_id: 3, visibility: "members",
  storage_bucket: null, storage_path: null, external_url: null, status: "ready", is_pinned: false,
};
const SPACES = [{ id: null, name: "Club-wide" }, { id: 3, name: "Veena" }, { id: 4, name: "Vocal" }];
const folder = (id: number, title: string, over: Partial<MoveFolder> = {}): MoveFolder => ({ id, title, parent_id: null, subgroup_id: 3, visibility: "members", ...over });

function renderActions(item: Partial<ManagedResource> = {}, props: { childCount?: number; isExecutive?: boolean; canWrite?: (subgroupId: number | null, visibility: "members" | "executives") => boolean } = {}) {
  const notify = notifySpy();
  const onChanged = vi.fn();
  const onRemoved = vi.fn();
  render(<ResourceActions item={{ ...FOLDER, ...item }} canManage isExecutive={props.isExecutive ?? true} childCount={props.childCount ?? 0}
    spaces={SPACES} canWriteFolder={props.canWrite ?? (() => true)} onChanged={onChanged} onRemoved={onRemoved} />);
  return { notify, onChanged, onRemoved };
}

async function confirm(title: string, button: string) {
  const dialog = await screen.findByRole("dialog", { name: title });
  fireEvent.click(within(dialog).getByRole("button", { name: button }));
}

describe("the Move to choices", () => {
  const item = { id: 10, node_kind: "folder", parent_id: null, subgroup_id: 3, visibility: "members" as const };

  it("lists each space's top level and its folders as a path, without the item, what is inside it, or where it already is", () => {
    const folders = [folder(10, "Fall concert"), folder(11, "Programmes", { parent_id: 10 }), folder(20, "Rehearsals"), folder(21, "Week 1", { parent_id: 20 }), folder(30, "Club docs", { subgroup_id: null })];
    const options = moveOptions(item, folders, SPACES, () => true);
    expect(options.map((option) => option.label)).toEqual([
      "Club-wide (top level)", "Club-wide / Club docs",
      // Week 1 is left out: the folder brings a subfolder with it, which would be a fourth level there.
      "Veena / Rehearsals",
      "Vocal (top level)",
    ]);
    expect(options.find((option) => option.label === "Vocal (top level)")).toMatchObject({ parentId: null, subgroupId: 4 });
    expect(options.find((option) => option.label === "Veena / Rehearsals")).toMatchObject({ parentId: 20, subgroupId: 3 });
    expect(moveOptions({ ...item, id: 99, node_kind: "link" }, folders, SPACES, () => true).map((option) => option.label)).toContain("Veena / Rehearsals / Week 1");
  });

  it("leaves out folders the person may not add to", () => {
    const folders = [folder(20, "Rehearsals"), folder(30, "Club docs", { subgroup_id: null }), folder(31, "Board", { subgroup_id: null, visibility: "executives" })];
    const managerOfVeena = (subgroupId: number | null, visibility: string) => subgroupId === 3 && visibility === "members";
    expect(moveOptions({ ...item, id: 99, node_kind: "link" }, folders, SPACES, managerOfVeena).map((option) => option.label)).toEqual(["Veena / Rehearsals"]);
  });

  it("leaves out folders that would make the tree more than three folder levels deep", () => {
    const folders = [folder(10, "Fall concert"), folder(11, "Inner", { parent_id: 10 }), folder(20, "A"), folder(21, "B", { parent_id: 20 }), folder(22, "C", { parent_id: 21 })];
    // A folder two levels tall fits only at the top level or directly inside a top-level folder.
    expect(moveOptions(item, folders, SPACES, () => true).map((option) => option.label)).toEqual(["Club-wide (top level)", "Veena / A", "Vocal (top level)"]);
    // A link fits anywhere, the third level included.
    expect(moveOptions({ ...item, id: 99, node_kind: "link" }, folders, SPACES, () => true).map((option) => option.label)).toContain("Veena / A / B / C");
  });
});

describe("moving an item", () => {
  it("offers the folders it can go to and sends the chosen one; the details are read again", async () => {
    fake.from("resources", "select").reply(ok([folder(10, "Fall concert"), folder(20, "Rehearsals")]));
    fake.rpc("move_resource").reply(ok(1));
    const { onChanged, notify } = renderActions();
    fireEvent.click(screen.getByRole("button", { name: "Move" }));
    const select = await screen.findByLabelText(/Move .Fall concert. to/);
    await waitFor(() => expect(within(select).getByRole("option", { name: "Veena / Rehearsals" })).toBeInTheDocument());
    const read = fake.from("resources", "select").calls[0];
    expect(read.used("eq", "node_kind", "folder")).toBe(true);
    expect(read.used("eq", "status", "ready")).toBe(true);
    fireEvent.change(select, { target: { value: "folder:20" } });
    fireEvent.click(within(screen.getByRole("dialog", { name: "Move folder" })).getByRole("button", { name: "Move" }));
    await waitFor(() => expect(onChanged).toHaveBeenCalledTimes(1));
    expect(fake.rpc("move_resource").calls[0].payload).toEqual({ p_resource_id: 10, p_new_parent_id: 20 });
    expect(notify.find("Moved to Veena / Rehearsals")).toBeTruthy();
  });

  it("to the top level of another space, sending the space and no folder", async () => {
    fake.from("resources", "select").reply(ok([]));
    fake.rpc("move_resource").reply(ok(1));
    renderActions({ node_kind: "link", external_url: "https://example.org" });
    fireEvent.click(screen.getByRole("button", { name: "Move" }));
    const select = await screen.findByLabelText(/Move .Fall concert. to/);
    await waitFor(() => expect(within(select).getByRole("option", { name: "Vocal (top level)" })).toBeInTheDocument());
    fireEvent.change(select, { target: { value: "top:4" } });
    fireEvent.click(within(screen.getByRole("dialog", { name: "Move link" })).getByRole("button", { name: "Move" }));
    await waitFor(() => expect(fake.rpc("move_resource").count).toBe(1));
    expect(fake.rpc("move_resource").calls[0].payload).toEqual({ p_resource_id: 10, p_subgroup_id: 4 });
  });

  it("says when the move changes who can see it", async () => {
    fake.from("resources", "select").reply(ok([folder(31, "Board", { subgroup_id: null, visibility: "executives" })]));
    renderActions();
    fireEvent.click(screen.getByRole("button", { name: "Move" }));
    const select = await screen.findByLabelText(/Move .Fall concert. to/);
    await waitFor(() => expect(within(select).getByRole("option", { name: "Club-wide / Board" })).toBeInTheDocument());
    fireEvent.change(select, { target: { value: "folder:31" } });
    expect(screen.getByText(/members will no longer see this/)).toBeInTheDocument();
  });

  it("a refused move is shown and nothing is reported as done", async () => {
    fake.from("resources", "select").reply(ok([folder(20, "Rehearsals")]));
    fake.rpc("move_resource").reply(fail("You do not have permission to add to that folder", "42501"));
    const { onChanged, notify } = renderActions();
    fireEvent.click(screen.getByRole("button", { name: "Move" }));
    const select = await screen.findByLabelText(/Move .Fall concert. to/);
    await waitFor(() => expect(within(select).getByRole("option", { name: "Veena / Rehearsals" })).toBeInTheDocument());
    fireEvent.change(select, { target: { value: "folder:20" } });
    fireEvent.click(within(screen.getByRole("dialog", { name: "Move folder" })).getByRole("button", { name: "Move" }));
    await waitFor(() => expect(notify.find("You do not have permission to add to that folder").tone).toBe("error"));
    expect(onChanged).not.toHaveBeenCalled();
  });

  it("an archived item is not offered Move", () => {
    renderActions({ status: "archived" });
    expect(screen.queryByRole("button", { name: "Move" })).not.toBeInTheDocument();
  });
});

describe("deleting a folder with everything in it", () => {
  it("deletes every stored file inside, then the rows, in that order", async () => {
    fake.rpc("list_resource_tree_files").reply(ok([{ id: 11, storage_bucket: "club-resources", storage_path: "u/a.pdf" }, { id: 12, storage_bucket: "club-resources", storage_path: "u/b.pdf" }]));
    fake.storage("club-resources", "remove").reply((call) => ok(call.args[0] as string[]));
    fake.rpc("delete_resource_tree").reply(ok(4));
    const { onRemoved, notify } = renderActions({}, { childCount: 3 });
    fireEvent.click(screen.getByRole("button", { name: "Delete" }));
    await confirm("Delete this folder and everything in it?", "Delete everything");
    await waitFor(() => expect(onRemoved).toHaveBeenCalledTimes(1));
    expect(fake.storage("club-resources", "remove").calls.map((call) => call.args[0])).toEqual([["u/a.pdf"], ["u/b.pdf"]]);
    expect(fake.rpc("delete_resource_tree").calls[0].payload).toEqual({ p_resource_id: 10 });
    expect(fake.storage("club-resources", "remove").calls[1].seq).toBeLessThan(fake.rpc("delete_resource_tree").calls[0].seq);
    expect(notify.find("The folder was deleted")).toBeTruthy();
  });

  it("a file that cannot be deleted stops it before any row goes, and says how far it got", async () => {
    fake.rpc("list_resource_tree_files").reply(ok([{ id: 11, storage_bucket: "club-resources", storage_path: "u/a.pdf" }, { id: 12, storage_bucket: "club-resources", storage_path: "u/b.pdf" }]));
    fake.storage("club-resources", "remove").replyOnce((call) => ok(call.args[0] as string[]));
    fake.storage("club-resources", "remove").reply(ok([]));
    fake.storage("club-resources", "createSignedUrl").reply(ok({ signedUrl: "https://x/still-there" }));
    const { onRemoved, notify } = renderActions({}, { childCount: 3 });
    fireEvent.click(screen.getByRole("button", { name: "Delete" }));
    await confirm("Delete this folder and everything in it?", "Delete everything");
    await waitFor(() => expect(notify.find(`${FILE_NOT_DELETED} 1 of 2 files inside were deleted; nothing else was removed. Try again.`).tone).toBe("error"));
    expect(fake.rpc("delete_resource_tree").count).toBe(0);
    expect(onRemoved).not.toHaveBeenCalled();
  });

  it("an empty folder goes the same way, with the plain question", async () => {
    fake.rpc("list_resource_tree_files").reply(ok([]));
    fake.rpc("delete_resource_tree").reply(ok(1));
    const { onRemoved } = renderActions({}, { childCount: 0 });
    fireEvent.click(screen.getByRole("button", { name: "Delete" }));
    await confirm("Delete this folder?", "Delete");
    await waitFor(() => expect(onRemoved).toHaveBeenCalledTimes(1));
    expect(fake.storage("*", "remove").count).toBe(0);
  });

  it("a group manager is offered Move and Archive, not Delete, and is told who can delete", () => {
    renderActions({}, { isExecutive: false });
    expect(screen.getByRole("button", { name: "Move" })).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Archive" })).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Delete" })).not.toBeInTheDocument();
    expect(screen.getByText(/Only executives can permanently delete/)).toBeInTheDocument();
  });
});

describe("the Manage button beside a row", () => {
  const row = (id: number, title: string, node_kind = "folder") => ({ id, title, node_kind, media_kind: null, description: null, parent_id: null, subgroup_id: null, visibility: "members", storage_bucket: null, storage_path: null, external_url: null, original_filename: null, mime_type: null, byte_size: null, checksum_sha256: null, event_id: null, occurred_on: null, season_label: null, status: "ready", is_pinned: false, import_id: null, created_by: "u", created_at: "2026-09-01T00:00:00Z", updated_at: "2026-09-01T00:00:00Z" }) as unknown as ResourceItem;
  const base = { loading: false, loadError: "", hasMore: false, loadingMore: false, search: "", showArchived: false, folderId: null, canAdd: true, display: "list" as const, tab: "all" as const, onRetry: vi.fn(), onClearSearch: vi.fn(), onAddFirst: vi.fn(), onShowMore: vi.fn() };

  it("is shown only on rows the person manages; it opens the item's controls, while the row itself still opens the folder", () => {
    const onOpenItem = vi.fn();
    const onManageItem = vi.fn();
    render(<ResourceList {...base} items={[row(1, "Fall concert"), row(2, "Board papers")]} onOpenItem={onOpenItem} canManageItem={(item) => item.id === 1} onManageItem={onManageItem} />);
    fireEvent.click(screen.getByRole("button", { name: "Manage Fall concert" }));
    expect(onManageItem).toHaveBeenCalledWith(expect.objectContaining({ id: 1 }));
    expect(onOpenItem).not.toHaveBeenCalled();
    expect(screen.queryByRole("button", { name: "Manage Board papers" })).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: /^Fall concert/ }));
    expect(onOpenItem).toHaveBeenCalledWith(expect.objectContaining({ id: 1 }));
  });
});
