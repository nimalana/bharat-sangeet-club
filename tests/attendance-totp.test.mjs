import assert from "node:assert/strict";
import test from "node:test";
import { secretFromBase64, serverOffsetMs, totpCode, totpCounter, totpMsLeft } from "../features/attendance/totp.ts";

// The RFC 6238 vectors the database suite (95_attendance_checkin_code) uses: browser and database must agree.
const SECRET = new TextEncoder().encode("12345678901234567890");

test("RFC 6238 vectors, 6 digits", async () => {
  assert.equal(await totpCode(SECRET, totpCounter(59 * 1000)), "287082");
  assert.equal(await totpCode(SECRET, totpCounter(1111111109 * 1000)), "081804");
  assert.equal(await totpCode(SECRET, totpCounter(1234567890 * 1000)), "005924");
});

test("the counter changes exactly at the 30 second boundary", () => {
  assert.equal(totpCounter(29_999), 0);
  assert.equal(totpCounter(30_000), 1);
  assert.equal(totpMsLeft(29_000), 1000);
  assert.equal(totpMsLeft(30_000), 30_000);
});

test("a base64 secret decodes to the same bytes", () => {
  assert.deepEqual([...secretFromBase64(Buffer.from(SECRET).toString("base64"))], [...SECRET]);
  assert.throws(() => secretFromBase64("***"));
});

test("the server offset is server time minus local time, and 0 for a bad value", () => {
  assert.equal(serverOffsetMs("2026-12-07T00:00:05Z", Date.parse("2026-12-07T00:00:00Z")), 5000);
  assert.equal(serverOffsetMs("not a date", 1000), 0);
});
