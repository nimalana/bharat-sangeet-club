import assert from "node:assert/strict";
import test from "node:test";
import { checkinLinkUrl, parseCheckinLink } from "../features/attendance/url-state.ts";

test("a valid check-in link is read as the meeting and the code", () => {
  assert.deepEqual(parseCheckinLink("14-482913"), { sessionId: 14, code: "482913" });
  assert.deepEqual(parseCheckinLink("7-005924"), { sessionId: 7, code: "005924" });
});

test("anything of another shape is not a check-in link", () => {
  for (const raw of ["", "14", "14-", "-482913", "0-482913", "014-482913", "14-48291", "14-4829131", "14-48291a", "x-482913", "14-482913-1", "99999999999999999-123456", " 14-482913"]) {
    assert.equal(parseCheckinLink(raw), undefined, raw);
  }
});

test("the link a QR code carries is the one the page reads", () => {
  const url = new URL(checkinLinkUrl("https://club.test", 14, "482913"));
  assert.equal(url.searchParams.get("page"), "attendance");
  assert.deepEqual(parseCheckinLink(url.searchParams.get("checkin") ?? ""), { sessionId: 14, code: "482913" });
});
