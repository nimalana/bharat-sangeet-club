// Account flows a person runs on their own, and the administrator's delete of a sign-up (Phase 5, "complete account flows"):
//
//  - My profile has "Delete my account": it swaps the form for a step that says what goes and what stays, needs the word DELETE,
//    calls delete_own_account once, and on success forgets the sign-in on this browser (a local sign-out: the server has ended the
//    sessions already). A refusal (the last administrator, recordings in the library) keeps the step open with the database's words.
//  - A pending sign-up can withdraw itself from its waiting screen, after a confirmation.
//  - An administrator can delete a waiting or declined sign-up from the queue; an executive cannot (no button).
//  - The audit list names the two new actions.
import { fireEvent, screen, waitFor, within } from "@testing-library/react";
import { beforeEach, describe, expect, it } from "vitest";
import { deferred, fail, fake, ok } from "../support/fake-supabase";
import { openPortal, renderPortal } from "../support/portal";
import { adminActionLabels } from "../../features/admin/components/member-access";

const ownRow = { id: "u-me", full_name: "Asha Rao", email: "u-me@x.test", role: "member", phone: "", class_year: "2028", specialty: "Veena", joined_at: "2025-08-01" };
const accountButton = () => screen.getByRole("button", { name: /^Account menu for / });

beforeEach(() => window.localStorage.setItem("bharat-sangeet-profile-step:u-me", "done"));

async function openDeleteStep() {
  fake.from("profiles", "select").reply(ok(ownRow));
  openPortal();
  await screen.findByText(/Welcome back, Asha Rao/);
  fireEvent.click(accountButton());
  fireEvent.click(screen.getByRole("menuitem", { name: "My profile" }));
  fireEvent.click(await screen.findByRole("button", { name: "Delete my account" }));
  return screen.getByRole("dialog", { name: "Delete my account" });
}

describe("Delete my account (My profile)", () => {
  it("swaps the form for the deletion step, which says what goes and what stays; Keep my account brings the form back", async () => {
    const dialog = await openDeleteStep();
    expect(dialog).toHaveTextContent("cannot be undone");
    expect(dialog).toHaveTextContent("Library items and announcements you added stay with the club");
    expect(within(dialog).queryByLabelText(/Preferred name/i)).not.toBeInTheDocument();
    fireEvent.click(within(dialog).getByRole("button", { name: "Keep my account" }));
    expect(await screen.findByRole("dialog", { name: "Contact information" })).toBeInTheDocument();
    expect(fake.rpc("delete_own_account").count).toBe(0);
  });

  it("the delete button stays off until DELETE is typed (any case), and nothing is sent before", async () => {
    const dialog = await openDeleteStep();
    const submit = within(dialog).getByRole("button", { name: "Delete my account" });
    expect(submit).toBeDisabled();
    fireEvent.change(within(dialog).getByLabelText("Type DELETE to confirm"), { target: { value: "delet" } });
    expect(submit).toBeDisabled();
    fireEvent.change(within(dialog).getByLabelText("Type DELETE to confirm"), { target: { value: "delete" } });
    expect(submit).toBeEnabled();
    expect(fake.rpc("delete_own_account").count).toBe(0);
  });

  it("calls delete_own_account once however often it is pressed, then signs this browser out locally and shows the public site", async () => {
    const answer = deferred();
    fake.rpc("delete_own_account").reply(() => answer.promise);
    fake.auth("signOut").reply(() => { fake.emitAuth("SIGNED_OUT", null); return ok(); });
    const dialog = await openDeleteStep();
    fireEvent.change(within(dialog).getByLabelText("Type DELETE to confirm"), { target: { value: "DELETE" } });
    const submit = within(dialog).getByRole("button", { name: /Delete my account|Deleting/ });
    fireEvent.click(submit);
    fireEvent.click(submit);
    await waitFor(() => expect(within(dialog).getByRole("button", { name: "Deleting…" })).toBeDisabled());
    answer.resolve(ok());
    await waitFor(() => expect(fake.callsTo("auth", "auth").some((call) => call.op === "signOut")).toBe(true));
    expect(fake.rpc("delete_own_account").count).toBe(1);
    expect(fake.rpc("delete_own_account").calls[0].payload ?? {}).toEqual({});
    await waitFor(() => expect(screen.queryByRole("dialog")).not.toBeInTheDocument());
    expect(screen.queryByRole("button", { name: /^Account menu for / })).not.toBeInTheDocument();
  });

  it("a refusal keeps the step open with the database's own sentence, and the person stays signed in", async () => {
    const sentence = "You have recordings or notation in the club library, so your account cannot be deleted yet. Delete them first, or ask a club administrator to deactivate your account instead.";
    fake.rpc("delete_own_account").reply(fail(sentence, "23503"));
    const dialog = await openDeleteStep();
    fireEvent.change(within(dialog).getByLabelText("Type DELETE to confirm"), { target: { value: "DELETE" } });
    fireEvent.click(within(dialog).getByRole("button", { name: "Delete my account" }));
    expect(await within(dialog).findByRole("alert")).toHaveTextContent(sentence);
    expect(fake.callsTo("auth").some((call) => call.op === "signOut")).toBe(false);
    expect(within(dialog).getByLabelText("Type DELETE to confirm")).toHaveValue("DELETE");
    expect(accountButton()).toBeInTheDocument();
  });
});

const pendingAnswer = { profile: { full_name: "New Person", role: "member", status: "pending" }, groups: [], memberships: [], announcements: [], events: [], archive: [], resource_count: 0 };

describe("Withdraw sign-up (the waiting screen)", () => {
  async function openPending() {
    fake.signIn({ id: "u-new" });
    fake.rpc("get_portal_bootstrap").reply(ok(pendingAnswer));
    renderPortal();
    await screen.findByText("Your sign-up is waiting for approval by a club executive.");
  }

  it("asks first; Cancel sends nothing", async () => {
    await openPending();
    fireEvent.click(screen.getByRole("button", { name: "Withdraw sign-up" }));
    const dialog = screen.getByRole("dialog", { name: "Withdraw your sign-up?" });
    fireEvent.click(within(dialog).getByRole("button", { name: "Cancel" }));
    expect(fake.rpc("delete_own_account").count).toBe(0);
  });

  it("withdraws with delete_own_account and signs this browser out", async () => {
    fake.rpc("delete_own_account").reply(ok());
    await openPending();
    fireEvent.click(screen.getByRole("button", { name: "Withdraw sign-up" }));
    fireEvent.click(within(screen.getByRole("dialog", { name: "Withdraw your sign-up?" })).getByRole("button", { name: "Withdraw sign-up" }));
    await waitFor(() => expect(fake.callsTo("auth").some((call) => call.op === "signOut")).toBe(true));
    expect(fake.rpc("delete_own_account").count).toBe(1);
  });

  it("a refusal is said on the screen and the person stays on it", async () => {
    fake.rpc("delete_own_account").reply(fail("This account cannot be deleted from here. Ask a club administrator.", "42501"));
    await openPending();
    fireEvent.click(screen.getByRole("button", { name: "Withdraw sign-up" }));
    fireEvent.click(within(screen.getByRole("dialog", { name: "Withdraw your sign-up?" })).getByRole("button", { name: "Withdraw sign-up" }));
    expect(await screen.findByRole("alert")).toHaveTextContent("This account cannot be deleted from here. Ask a club administrator.");
    expect(screen.getByText("Your sign-up is waiting for approval by a club executive.")).toBeInTheDocument();
    expect(fake.callsTo("auth").some((call) => call.op === "signOut")).toBe(false);
  });
});

const request = (id: string, name: string, over: Record<string, unknown> = {}) => ({ member_id: id, full_name: name, email: `${id}@x.test`, status: "pending", requested_at: "2026-10-01T12:00:00Z", decided_at: null, decided_by_name: null, reason: "", ...over });

describe("Delete a sign-up (the queue)", () => {
  async function openQueue(role: "executive" | "admin") {
    fake.rpc("list_pending_members").reply(ok([request("u-1", "Bala Menon"), request("u-3", "Dev Nair", { status: "rejected", decided_at: "2026-10-03T12:00:00Z" })]));
    openPortal({ role, page: "signups", boot: { pending_signups: 1 } });
    await screen.findByRole("heading", { level: 1, name: "Sign-up requests" });
    await screen.findByText("Bala Menon");
  }

  it("an executive has no Delete", async () => {
    await openQueue("executive");
    expect(screen.queryByRole("button", { name: /^Delete / })).not.toBeInTheDocument();
  });

  it("an administrator deletes a waiting or a declined sign-up with admin_delete_member, after a confirmation, and the queue is read again", async () => {
    fake.rpc("admin_delete_member").reply(ok());
    await openQueue("admin");
    expect(screen.getByRole("button", { name: "Delete Dev Nair" })).toBeInTheDocument();
    const reads = fake.rpc("list_pending_members").count;
    fireEvent.click(screen.getByRole("button", { name: "Delete Bala Menon" }));
    const dialog = screen.getByRole("dialog", { name: "Delete Bala Menon's sign-up?" });
    fireEvent.click(within(dialog).getByRole("button", { name: "Delete sign-up" }));
    await waitFor(() => expect(fake.rpc("admin_delete_member").count).toBe(1));
    expect(fake.rpc("admin_delete_member").calls[0].payload).toEqual({ p_target_id: "u-1" });
    await waitFor(() => expect(fake.rpc("list_pending_members").count).toBeGreaterThan(reads));
    expect(await screen.findByText(/Bala Menon's sign-up was deleted/, { selector: ".toast" })).toHaveClass("success");
  });
});

describe("the audit list", () => {
  it("names the two self-service actions", () => {
    expect(adminActionLabels.account_deleted).toBe("Deleted own account");
    expect(adminActionLabels.signup_withdrawn).toBe("Sign-up withdrawn");
  });
});
