// The parts of recordings that were missing a change or a delete path: deleting a draft from the studio, the old take of a draft whose file
// was replaced, removing a group's copy of a club recording, adding notation to a recording that is already saved, and the Edit and
// Remove of a group's Dates tab. Everything runs for real against the fake client.
import { act, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { RecordingWorkspace } from "../../features/recordings/components/recording-workspace";
import { RecordingManageBar, type ManagedNote, type ManagedRecording } from "../../features/recordings/components/recording-manage";
import { AddNotationDialog } from "../../features/recordings/components/add-notation-dialog";
import { GroupDates } from "../../features/groups/components/group-dates";
import { setCacheOwner } from "../../lib/cache";
import { notifySpy, userOf } from "../support/helpers";
import { fail, fake, ok } from "../support/fake-supabase";
import { routeUploadsToFakeClient } from "./content-uploads";

beforeEach(() => { routeUploadsToFakeClient(); });

vi.mock("wavesurfer.js", () => ({
  default: { create: () => ({ on() {}, destroy() {}, getDuration: () => 0, getCurrentTime: () => 0, setTime() {}, setPlaybackRate() {}, playPause() {} }) },
}));
vi.mock("tone", () => ({
  start: async () => {},
  Transport: { clear() {}, stop() {}, start() {}, scheduleRepeat: () => 1 },
  Synth: class { volume = { value: 0 }; toDestination() { return this; } triggerAttackRelease() {} triggerRelease() {} dispose() {} },
}));

const GROUPS = [{ id: 7, name: "Hindustani Vocal", description: "" }];
const MEMBERSHIPS = [{ subgroup_id: 7, status: "active" }];
const rec = (id: number, title: string, over: Record<string, unknown> = {}) => ({
  id, title, description: "", subgroup_id: 7, uploaded_by: "u-me", storage_path: `u-me/take-${id}.mp3`, mime_type: "audio/mpeg", media_kind: "audio",
  status: "published", audience: "subgroup", recording_kind: "practice", event_date: null, raga: null, tala: null, sruthi: null, tempo: null,
  duration_seconds: 95, created_at: "2026-10-01T00:00:00Z", updated_at: "2026-10-01T00:00:00Z", published_at: "2026-10-01T00:00:00Z", ...over,
});
const removed = (path: string) => ok([{ name: path }]);
const inDialog = (heading: string) => within((screen.getByRole("heading", { name: heading }).closest('[role="dialog"]')) as HTMLElement);

function renderRecordings() {
  const notify = notifySpy();
  setCacheOwner("u-me");
  render(<RecordingWorkspace user={userOf("u-me")} groups={GROUPS} memberships={MEMBERSHIPS} canManage={false} onDataChanged={vi.fn()} />);
  return { notify };
}
async function openDraft(over: Record<string, unknown> = {}) {
  fake.from("recordings", "select").reply(ok([rec(5, "Half done", { status: "draft", published_at: null, ...over })], { count: 1 }));
  const rendered = renderRecordings();
  fireEvent.click(screen.getByRole("tab", { name: "My drafts" }));
  fireEvent.click(await screen.findByRole("button", { name: /Half done/ }));
  await screen.findByRole("heading", { name: "Finish this recording" });
  return rendered;
}

// ---------------------------------------------------------------------------------------------------------------
// A draft in the studio
// ---------------------------------------------------------------------------------------------------------------

describe("a draft: its notation, and deleting it", () => {
  it("the studio shows the notation the draft already has, with its own Edit and Delete", async () => {
    fake.from("recording_notes", "select").reply(ok([{ id: 9, recording_id: 5, title: "Sahitya", note_type: "text", body: "pallavi", storage_path: null, mime_type: null, uploaded_by: "u-me", created_at: "2026-10-02T00:00:00Z" }]));
    await openDraft();
    const studio = inDialog("Finish this recording");
    expect(await studio.findByText("Sahitya")).toBeInTheDocument();
    expect(studio.getByRole("button", { name: "Edit" })).toBeInTheDocument();
    expect(studio.getByLabelText("Add notation text")).toBeInTheDocument();
  });

  it("a new recording has no Delete draft", async () => {
    fake.from("recordings", "select").reply(ok([], { count: 0 }));
    renderRecordings();
    fireEvent.click(await screen.findByRole("button", { name: "＋ New recording" }));
    await screen.findByRole("heading", { name: "Recording studio" });
    expect(screen.queryByRole("button", { name: "Delete draft" })).not.toBeInTheDocument();
  });

  it("Delete draft asks first, then removes the notation files, the take and the row, in that order, and closes", async () => {
    fake.from("recording_notes", "select").reply(ok([{ id: 9, recording_id: 5, title: "sargam.pdf", note_type: "file", body: "", storage_path: "u-me/sargam.pdf", mime_type: "application/pdf", uploaded_by: "u-me", created_at: "2026-10-02T00:00:00Z" }]));
    fake.storage("recording-notations", "remove").reply(removed("u-me/sargam.pdf"));
    fake.storage("recordings", "remove").reply(removed("u-me/take-5.mp3"));
    fake.from("recordings", "delete").reply(ok([{ id: 5 }]));
    const { notify } = await openDraft();
    fireEvent.click(inDialog("Finish this recording").getByRole("button", { name: "Delete draft" }));
    const question = screen.getByRole("dialog", { name: "Delete this draft?" });
    expect(question).toHaveTextContent("“Half done”, its take and its notation will be permanently deleted.");
    expect(fake.from("recordings", "delete").count).toBe(0);
    fireEvent.click(within(question).getByRole("button", { name: "Delete draft" }));
    await waitFor(() => expect(notify.find("Draft deleted")).toBeTruthy());
    const notation = fake.storage("recording-notations", "remove").calls[0];
    const take = fake.storage("recordings", "remove").calls[0];
    const row = fake.from("recordings", "delete").calls[0];
    expect(notation.args[0]).toEqual(["u-me/sargam.pdf"]);
    expect(take.args[0]).toEqual(["u-me/take-5.mp3"]);
    expect(row.used("eq", "id", 5)).toBe(true);
    expect(notation.seq).toBeLessThan(take.seq);
    expect(take.seq).toBeLessThan(row.seq);
    await waitFor(() => expect(screen.queryByRole("heading", { name: "Finish this recording" })).not.toBeInTheDocument());
  });

  it("a take storage refuses to delete stops the delete before the row, says so, and keeps the studio open", async () => {
    fake.from("recording_notes", "select").reply(ok([]));
    fake.storage("recordings", "remove").reply(ok([]));
    fake.storage("recordings", "createSignedUrl").reply(ok({ signedUrl: "https://files.test/still-there" }));
    const { notify } = await openDraft();
    fireEvent.click(inDialog("Finish this recording").getByRole("button", { name: "Delete draft" }));
    fireEvent.click(within(screen.getByRole("dialog", { name: "Delete this draft?" })).getByRole("button", { name: "Delete draft" }));
    await waitFor(() => expect(notify.toasts().some((toast) => toast.tone === "error")).toBe(true));
    expect(fake.from("recordings", "delete").count).toBe(0);
    expect(screen.getByRole("heading", { name: "Finish this recording" })).toBeInTheDocument();
  });

  it("replacing a draft's take saves the new file, moves it to the recordings bucket, then removes the old take", async () => {
    fake.from("recording_notes", "select").reply(ok([]));
    fake.from("recordings", "update").reply(ok([{ id: 5 }]));
    fake.storage("recordings", "remove").reply(removed("u-me/take-5.mp3"));
    const { notify } = await openDraft();
    const studio = inDialog("Finish this recording");
    fireEvent.click(await studio.findByRole("button", { name: "Replace file" }));
    fireEvent.change(document.querySelector('.recording-studio-dialog input[type="file"]:not([name])')!, { target: { files: [new File(["new"], "better.mp3", { type: "audio/mpeg" })] } });
    await studio.findByText("better.mp3");
    fireEvent.click(studio.getByRole("button", { name: "Save draft" }));
    await waitFor(() => expect(notify.find("Draft saved")).toBeTruthy());
    const upload = fake.storage("recordings", "upload").calls[0];
    const update = fake.from("recordings", "update").calls[0];
    const old = fake.storage("recordings", "remove").calls[0];
    expect(update.payload).toMatchObject({ storage_path: upload.args[0], storage_bucket: "recordings" });
    expect(old.args[0]).toEqual(["u-me/take-5.mp3"]);
    expect(update.seq).toBeLessThan(old.seq);
  });

  it("a draft that keeps its take removes nothing", async () => {
    fake.from("recording_notes", "select").reply(ok([]));
    fake.from("recordings", "update").reply(ok([{ id: 5 }]));
    const { notify } = await openDraft();
    fireEvent.click(inDialog("Finish this recording").getByRole("button", { name: "Save draft" }));
    await waitFor(() => expect(notify.find("Draft saved")).toBeTruthy());
    expect(fake.storage("recordings", "remove").count).toBe(0);
    expect(fake.from("recordings", "update").calls[0].payload).not.toHaveProperty("storage_bucket");
  });
});

// ---------------------------------------------------------------------------------------------------------------
// A group's copy of a club recording
// ---------------------------------------------------------------------------------------------------------------

const SHARED: ManagedRecording = {
  id: 2, title: "Spring concert", description: "", uploaded_by: "u-me", storage_path: "u-1/spring.mp4", storage_bucket: "club-archive", status: "published",
  recording_kind: "performance", raga: null, tala: null, sruthi: null, tempo: null,
};
const SHARED_NOTE: ManagedNote = { id: 3, recording_id: 2, title: "Program", note_type: "file", body: "", storage_path: "u-me/program.pdf", mime_type: "application/pdf", uploaded_by: "u-me" };

describe("a group's copy of a club recording", () => {
  it("offers Remove from group, which removes the copy and its notation but never the club archive's file", async () => {
    fake.storage("recording-notations", "remove").reply(removed("u-me/program.pdf"));
    fake.from("recordings", "delete").reply(ok([{ id: 2 }]));
    const notify = notifySpy();
    const onRemoved = vi.fn();
    render(<RecordingManageBar recording={SHARED} user={userOf("u-me")} canManage={false} notes={[SHARED_NOTE]} onChanged={vi.fn()} onRemoved={onRemoved} />);
    expect(screen.queryByRole("button", { name: "Delete" })).not.toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Remove from group" }));
    const question = screen.getByRole("dialog", { name: "Remove this recording from the group?" });
    expect(question).toHaveTextContent("The file itself stays in Club and concert recordings");
    fireEvent.click(within(question).getByRole("button", { name: "Remove from group" }));
    await waitFor(() => expect(onRemoved).toHaveBeenCalledTimes(1));
    expect(notify.toasts()).toEqual([{ message: "Removed from the group", tone: undefined }]);
    expect(fake.storage("club-archive", "remove").count).toBe(0);
    expect(fake.storage("recordings", "remove").count).toBe(0);
    expect(fake.storage("recording-notations", "remove").calls[0].args[0]).toEqual(["u-me/program.pdf"]);
    expect(fake.from("recordings", "delete").calls[0].used("eq", "id", 2)).toBe(true);
  });

  it("a row the database did not delete is said, and the screen is not told it went", async () => {
    fake.from("recordings", "delete").reply(ok([]));
    const notify = notifySpy();
    const onRemoved = vi.fn();
    render(<RecordingManageBar recording={SHARED} user={userOf("u-me")} canManage={false} notes={[]} onChanged={vi.fn()} onRemoved={onRemoved} />);
    fireEvent.click(screen.getByRole("button", { name: "Remove from group" }));
    fireEvent.click(within(screen.getByRole("dialog")).getByRole("button", { name: "Remove from group" }));
    await waitFor(() => expect(notify.toasts()).toEqual([{ message: "The recording could not be deleted.", tone: "error" }]));
    expect(onRemoved).not.toHaveBeenCalled();
  });
});

// ---------------------------------------------------------------------------------------------------------------
// Adding notation to a saved recording
// ---------------------------------------------------------------------------------------------------------------

describe("adding notation to a saved recording", () => {
  function renderAdd() {
    const notify = notifySpy();
    const onAdded = vi.fn();
    const onClose = vi.fn();
    render(<AddNotationDialog recordingId={12} user={userOf("u-me")} onClose={onClose} onAdded={onAdded} />);
    return { notify, onAdded, onClose, dialog: screen.getByRole("dialog") };
  }

  it("the published recording's window offers Add notation, and a member who is not its maker gets it too", async () => {
    fake.from("recordings", "select").reply(ok([rec(1, "Varnam take", { uploaded_by: "someone-else" })], { count: 1 }));
    fake.from("recording_notes", "select").reply(ok([]));
    renderRecordings();
    fireEvent.click(await screen.findByRole("button", { name: /Varnam take/ }));
    fireEvent.click(await screen.findByRole("button", { name: "＋ Add notation" }));
    expect(await screen.findByRole("heading", { name: "Add notation" })).toBeInTheDocument();
  });

  it("a text is saved on the recording, trimmed, under the title given; the list is read again and the dialog closes", async () => {
    fake.from("recording_notes", "insert").reply(ok(null));
    const { notify, onAdded, onClose, dialog } = renderAdd();
    fireEvent.change(within(dialog).getByLabelText("Title"), { target: { value: " Sahitya " } });
    fireEvent.change(within(dialog).getByLabelText("Notation"), { target: { value: "  pallavi  " } });
    fireEvent.click(within(dialog).getByRole("button", { name: "Add notation" }));
    await waitFor(() => expect(onClose).toHaveBeenCalled());
    expect(onAdded).toHaveBeenCalledTimes(1);
    expect(notify.toasts()).toEqual([{ message: "Notation added", tone: undefined }]);
    expect(fake.from("recording_notes", "insert").calls[0].payload).toEqual({ recording_id: 12, title: "Sahitya", note_type: "text", body: "pallavi", storage_path: null, mime_type: null, uploaded_by: "u-me" });
  });

  it("an empty text is not sent", async () => {
    const { dialog, onClose } = renderAdd();
    fireEvent.click(within(dialog).getByRole("button", { name: "Add notation" }));
    expect(await within(dialog).findByRole("alert")).toHaveTextContent("Write the notation first.");
    expect(fake.from("recording_notes", "insert").count).toBe(0);
    expect(onClose).not.toHaveBeenCalled();
  });

  it("a file goes up under the person's folder first; its note is named after the file when no title is given", async () => {
    fake.from("recording_notes", "insert").reply(ok(null));
    const { dialog, onClose } = renderAdd();
    fireEvent.click(within(dialog).getByLabelText("File", { selector: 'input[type="radio"]' }));
    fireEvent.change(within(dialog).getByLabelText("File", { selector: 'input[type="file"]' }), { target: { files: [new File(["pdf"], "sargam.pdf", { type: "application/pdf" })] } });
    fireEvent.click(within(dialog).getByRole("button", { name: "Add notation" }));
    await waitFor(() => expect(onClose).toHaveBeenCalled());
    const stored = fake.storage("recording-notations", "upload").calls[0].args[0] as string;
    expect(stored).toMatch(/^u-me\/.+-sargam\.pdf$/);
    expect(fake.from("recording_notes", "insert").calls[0].payload).toMatchObject({ title: "sargam.pdf", note_type: "file", body: "", storage_path: stored, mime_type: "application/pdf" });
  });

  it("a note the database refuses removes the file it just uploaded, says why and keeps the dialog open", async () => {
    fake.from("recording_notes", "insert").reply(fail("Only members of this group may add notation"));
    fake.storage("recording-notations", "remove").reply((call) => ok((call.args[0] as string[]).map((name) => ({ name }))));
    const { dialog, onClose, onAdded } = renderAdd();
    fireEvent.click(within(dialog).getByLabelText("File", { selector: 'input[type="radio"]' }));
    fireEvent.change(within(dialog).getByLabelText("File", { selector: 'input[type="file"]' }), { target: { files: [new File(["pdf"], "sargam.pdf", { type: "application/pdf" })] } });
    fireEvent.click(within(dialog).getByRole("button", { name: "Add notation" }));
    expect(await within(dialog).findByRole("alert")).toHaveTextContent("Only members of this group may add notation");
    const stored = fake.storage("recording-notations", "upload").calls[0].args[0] as string;
    expect(fake.storage("recording-notations", "remove").calls[0].args[0]).toEqual([stored]);
    expect(onClose).not.toHaveBeenCalled();
    expect(onAdded).not.toHaveBeenCalled();
  });
});

// ---------------------------------------------------------------------------------------------------------------
// A group's Dates tab
// ---------------------------------------------------------------------------------------------------------------

describe("a group's Dates tab", () => {
  const date = { id: 3, title: "Diwali concert", description: "", starts_at: "2099-11-01T23:00:00Z", location: "Hill Hall", created_at: "2026-10-01T00:00:00Z", subgroup_id: 7 };

  it("a member sees the dates with no Edit or Remove", async () => {
    fake.from("events", "select").reply(ok([date]));
    setCacheOwner("u-me");
    render(<GroupDates userId="u-me" group={{ id: 7, name: "Hindustani Vocal" }} />);
    expect(await screen.findByText("Diwali concert")).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Edit Diwali concert" })).not.toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Remove Diwali concert" })).not.toBeInTheDocument();
  });

  it("a manager's Edit and Remove hand the date to the calendar's own form and question, and a change reads the list again", async () => {
    fake.from("events", "select").reply(ok([date]));
    setCacheOwner("u-me");
    const onEdit = vi.fn();
    const onRemove = vi.fn(async () => true);
    const { rerender } = render(<GroupDates userId="u-me" group={{ id: 7, name: "Hindustani Vocal" }} manage={{ onEdit, onRemove, version: 0 }} />);
    fireEvent.click(await screen.findByRole("button", { name: "Edit Diwali concert" }));
    expect(onEdit).toHaveBeenCalledWith(expect.objectContaining({ id: 3 }));
    fireEvent.click(screen.getByRole("button", { name: "Remove Diwali concert" }));
    expect(onRemove).toHaveBeenCalledWith(3, "Diwali concert");
    const reads = fake.from("events", "select").count;
    fake.from("events", "select").reply(ok([]));
    await act(async () => { rerender(<GroupDates userId="u-me" group={{ id: 7, name: "Hindustani Vocal" }} manage={{ onEdit, onRemove, version: 1 }} />); });
    await waitFor(() => expect(fake.from("events", "select").count).toBe(reads + 1));
    expect(await screen.findByText("No upcoming dates for Hindustani Vocal yet.")).toBeInTheDocument();
  });
});
