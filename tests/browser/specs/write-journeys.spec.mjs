// The main journeys, each once, as the role that does it. A journey consumes the fixture it needs (a check-in code can be used once, a
// resource can be deleted once), so each runs against a fresh setup; the setup creates one fixture per journey.
//
// This file is named to sort LAST: Playwright runs files in name order, and every screen test (and every screenshot) must see the
// fixtures before a journey has deleted or approved anything. E2E_JOURNEYS=0 leaves these out (see playwright.config.mjs),
// which is what keeps a set of kept fixtures (E2E_KEEP=1) reusable for screenshots and timings (E2E_REUSE=1).
import { test, expect } from "../support/test.mjs";
import { fx } from "../support/smoke.mjs";
import { openScreen } from "../support/screens.mjs";
import { storageHasObject } from "../support/api.mjs";
import { wav } from "../../../scripts/e2e/lib/fixtures.mjs";

const mark = (text) => `[e2e] BR ${text} ${fx().run}`;
const toast = (page) => page.locator(".toast");

test.describe("member", () => {
  test.use({ role: "member" });

  test("member checks in to the open attendance session with its code", async ({ page }) => {
    const { titles, ids } = fx();
    await openScreen(page, "attendance");
    const mine = page.locator(".member-history article", { hasText: titles.sessionOpen });
    await expect(mine).toBeVisible();
    await expect(mine).toContainText("open");
    await page.getByLabel("Attendance code").fill(ids.checkInCode);
    await page.getByRole("button", { name: "Check in" }).click();
    await expect(toast(page)).toHaveText(/Attendance confirmed/);
    await expect(page.getByText("You are checked in. Your attendance is confirmed.")).toBeVisible();
    // The history now shows the meeting as attended.
    await expect(mine).toContainText(/present/i);
  });

  test("member uploads a recording, publishes it with a notation text note, and the note is there when it is opened", async ({ page }) => {
    const title = mark("Journey take");
    const notation = mark("Journey notation");
    await openScreen(page, "recordings");
    await expect(page.getByRole("heading", { level: 1, name: "Recordings" })).toBeVisible();
    await page.getByRole("button", { name: /New recording/ }).click();
    const studio = page.getByRole("dialog");
    await studio.locator("input[type=file]").first().setInputFiles({ name: "journey-take.wav", mimeType: "audio/wav", buffer: wav(0.5) });
    await expect(studio.getByText("journey-take.wav")).toBeVisible();
    await studio.getByLabel("Title").fill(title);
    await studio.getByLabel("Notation text").fill(notation);
    await studio.getByRole("button", { name: "Publish to subgroup" }).click();
    await expect(toast(page)).toHaveText(/Published to your subgroup/);
    const card = page.locator(".recording-card", { hasText: title });
    await expect(card).toBeVisible();
    await card.click();
    const detail = page.getByRole("dialog");
    await expect(detail.getByRole("heading", { name: title })).toBeVisible();
    await expect(detail.locator(".notation-item", { hasText: notation })).toBeVisible();
  });
});

test.describe("group manager", () => {
  test.use({ role: "manager" });

  test("group manager approves a join request and the member appears in the group", async ({ page }) => {
    const { titles } = fx();
    await openScreen(page, "groups");
    await page.getByRole("button", { name: new RegExp(titles.groupA.replace(/[[\]]/g, "\\$&")) }).click();
    // The requests are on the group's Requests tab, the members on its Roster tab (Phase 3.2).
    await page.getByRole("tab", { name: /^Requests/ }).click();
    const people = page.getByRole("region", { name: `People in ${titles.groupA}` });
    const request = people.locator("li, article, div", { hasText: "E2E No History" }).filter({ has: page.getByRole("button", { name: "Approve" }) }).last();
    await expect(request).toBeVisible();
    await request.getByRole("button", { name: "Approve" }).click();
    await expect(toast(page)).toHaveText(new RegExp(`E2E No History joined ${titles.groupA.replace(/[[\]]/g, "\\$&")}`));
    // Their request is gone (the other waiting request, hist's, keeps its button) and they are listed among the members.
    await expect(people.getByRole("button", { name: "Approve" })).toHaveCount(1);
    await expect(people.locator("li, article, div", { hasText: "E2E With History" }).filter({ has: page.getByRole("button", { name: "Approve" }) }).last()).toBeVisible();
    await page.getByRole("tab", { name: "Roster" }).click();
    await expect(people.getByText("E2E No History")).toBeVisible();
  });
});

test.describe("executive", () => {
  test.use({ role: "executive" });

  test("executive deletes a resource: the file is removed from storage first, then the library no longer lists it", async ({ page, guard }) => {
    const { titles, ids } = fx();
    await openScreen(page, "documents");
    await page.getByRole("button", { name: new RegExp(titles.fileToDelete.replace(/[[\]]/g, "\\$&")) }).click();
    const detail = page.getByRole("dialog", { name: titles.fileToDelete });
    await expect(detail).toBeVisible();
    expect(await storageHasObject(page, "club-resources", ids.fileToDeletePath), "the file before the delete").toBe(true);
    await detail.getByRole("button", { name: "Delete", exact: true }).click();
    // The confirmation is rendered inside the detail panel, so both dialogs contain its text: take the confirmation itself.
    const confirm = page.locator("#confirm-dialog-title", { hasText: "Delete this file?" }).locator("xpath=..");
    // Once the row is gone nobody can read the orphaned object any more (the storage policy needs the row), so "the file is not
    // there afterwards" cannot be asked of storage. What proves it is storage's own answer to the delete: it lists the object it removed.
    const storageAnswer = page.waitForResponse((response) => response.request().method() === "DELETE" && /\/storage\/v1\/object\/club-resources(\?|$)/.test(response.url()));
    await confirm.getByRole("button", { name: "Delete", exact: true }).click();
    const answer = await storageAnswer;
    expect(answer.status(), "storage's answer to the delete").toBe(200);
    expect((await answer.json()).map((object) => object.name), "the objects storage says it removed").toContain(ids.fileToDeletePath);
    await expect(toast(page)).toHaveText(/The file was deleted/);
    await expect(page.getByRole("button", { name: new RegExp(titles.fileToDelete.replace(/[[\]]/g, "\\$&")) })).toHaveCount(0);
    // Storage first, then the row (the policy only allows the file's delete while the row exists).
    const fileCall = guard.requests.find((r) => r.method === "DELETE" && /\/storage\/v1\/object\/club-resources(\?|$)/.test(r.url));
    const rowCall = guard.requests.find((r) => r.method === "DELETE" && /\/rest\/v1\/resources\?/.test(r.url));
    expect(fileCall && rowCall, "both deletes were sent").toBeTruthy();
    expect(fileCall.started, "the file's delete leaves before the row's").toBeLessThanOrEqual(rowCall.started);
  });
});
