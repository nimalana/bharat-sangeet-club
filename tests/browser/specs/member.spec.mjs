// A plain member (e2e-member1: member of group A, no management rights anywhere).
import { test, expect } from "../support/test.mjs";
import { NAV, navTest, smokeScreen } from "../support/smoke.mjs";
import { openScreen } from "../support/screens.mjs";

test.use({ role: "member" });

for (const screen of ["home", "groups", "calendar", "members", "attendance", "recordings", "documents", "finances"]) smokeScreen("member", screen);
navTest("member", NAV.member, ["admin"]);

// Phase 3.2 (P3-06): the step after a first sign-in. The other tests start with the answer already given (support/test.mjs), so this one
// asks for the account as it is on its first visit: no phone, class year or voice/instrument, and no answer remembered in this browser.
test.describe("first visit", () => {
  test.use({ profileStep: "due" });

  test("a member with no contact details is asked once to complete the profile, and Skip for now means it does not come back", async ({ page }) => {
    await openScreen(page, "home");
    const step = page.getByRole("dialog", { name: "Complete your profile" });
    await expect(step).toBeVisible();
    await expect(step.getByLabel("Preferred name")).toHaveValue("E2E Member One");
    await step.getByRole("button", { name: "Skip for now" }).click();
    await expect(step).toHaveCount(0);
    await expect(page.getByRole("heading", { level: 1, name: /Welcome back/ })).toBeVisible();
    await page.reload();
    await expect(page.getByRole("heading", { level: 1, name: /Welcome back/ })).toBeVisible();
    await expect(page.getByRole("dialog", { name: "Complete your profile" })).toHaveCount(0);
  });
});
