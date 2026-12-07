// An executive (e2e-exec-a): everything except the Admin screen.
import { test } from "../support/test.mjs";
import { NAV, navTest, smokeScreen } from "../support/smoke.mjs";

test.use({ role: "executive" });

for (const screen of ["home", "groups", "calendar", "members", "attendance", "recordings", "documents"]) smokeScreen("executive", screen);

navTest("executive", NAV.executive, ["admin"]);
