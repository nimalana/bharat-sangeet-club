// The check-in screens of the rotating-code plan (chunk G): the link card a member sees after scanning the QR code, the live meeting card
// for a rotating meeting, and the full-screen Show check-in view. The database side (check_in_attendance_v2, get_attendance_display,
// reset_attendance_code) is chunk B's; these tests run against the fake client with the contract the plan gives those functions.
import { fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import { describe, expect, it, vi } from "vitest";
import { AttendancePage } from "../../features/attendance/components/attendance-page";
import { totpCode } from "../../features/attendance/totp";
import { setCacheOwner } from "../../lib/cache";
import { expectNoSeriousViolations } from "../support/a11y";
import { advance, CHECKED_IN, notifySpy, userOf } from "../support/helpers";
import { fake, ok, type Call } from "../support/fake-supabase";

const session = (id: number, over: Record<string, unknown> = {}) => ({
  id, scope: "club", subgroup_id: null, subgroup_name: null, title: `Meeting ${id}`, starts_at: "2026-10-01T23:00:00Z", status: "open",
  opened_at: null, closes_at: null, closed_at: null, canceled_at: null, code_expires_at: null, created_at: "2026-09-01T00:00:00Z",
  counts_toward_metrics: true, live: { roster_count: 57, checked_in_count: 42, version: "v1" }, ...over,
});
const BASE = { terms: ["2026-fall"], term: "2026-fall", view_term: "2026-fall", summary_term: "2026-fall", profiles: [] };
const SECRET = new TextEncoder().encode("12345678901234567890");
const DISPLAY = { secret: btoa("12345678901234567890"), period_seconds: 30, digits: 6, server_now: "1970-01-01T00:00:31Z", closes_at: "2026-12-07T01:00:00Z", title: "General Body Meeting", check_in_url_base: "https://club.test" };
const pulseOf = (version: number, open = true) => ({
  sessions: open ? [{ id: 5, status: "open", closes_at: null, code_expires_at: null, live: { roster_count: 57, checked_in_count: 42, version: "v1" }, my_record: null, code_version: version }] : [],
  pending_excuses: 0,
});

function renderAt(search: string, role: "member" | "executive", meetings: unknown[] = [session(5, { code_mode: "rotating" })]) {
  window.history.replaceState({}, "", `/${search}`);
  fake.rpc("get_attendance_overview").reply((call: Call) => ok({ ...BASE, list_limit: (call.payload as { p_list_limit?: number }).p_list_limit ?? 100, sessions: meetings }));
  fake.rpc("get_attendance_roster").reply(ok({ session_id: 5, version: "r1", rows: [] }));
  const notify = notifySpy();
  setCacheOwner("u-me");
  const view = render(<AttendancePage user={userOf("u-me")} role={role} groups={[]} initialScope="all" />);
  return { notify, ...view };
}
// The card's own button: the page has a second "Check in" (the typed-code form).
const tapCheckIn = async () => within(await screen.findByRole("region", { name: /^Check in to/ })).getByRole("button", { name: "Check in" });
const query = () => new URLSearchParams(window.location.search);

describe("the QR link card", () => {
  it("is read once, taken out of the address, and sends nothing until the tap", async () => {
    renderAt("?page=attendance&scope=club&checkin=5-123456", "member");
    expect(await screen.findByRole("heading", { name: "Check in to Meeting 5?" })).toBeInTheDocument();
    expect(query().get("checkin")).toBeNull();
    expect(query().get("page")).toBe("attendance");
    expect(query().get("scope")).toBe("club");
    expect(fake.rpc("check_in_attendance_v2").count).toBe(0);
  });

  it("one tap sends the code with the meeting, and the card says 'On time'", async () => {
    fake.rpc("check_in_attendance_v2").reply(ok({ ...CHECKED_IN, session_id: 5, title: "Meeting 5" }));
    const { notify } = renderAt("?page=attendance&checkin=5-123456", "member");
    fireEvent.click(await tapCheckIn());
    expect(await screen.findByText("Attendance confirmed for Meeting 5. On time.")).toBeInTheDocument();
    expect(fake.rpc("check_in_attendance_v2").calls.map((call) => call.payload)).toEqual([{ p_code: "123456", p_session_id: 5 }]);
    expect(notify.find("Attendance confirmed")).toBeTruthy();
    fireEvent.click(screen.getByRole("button", { name: "Done" }));
    expect(screen.queryByRole("heading", { name: /Check in to/ })).not.toBeInTheDocument();
  });

  it("says how late a late check-in was", async () => {
    fake.rpc("check_in_attendance_v2").reply(ok({ ok: true, session_id: 5, title: "Meeting 5", status: "tardy", minutes_late: 7 }));
    renderAt("?page=attendance&checkin=5-123456", "member");
    fireEvent.click(await tapCheckIn());
    expect(await screen.findByText("Attendance confirmed for Meeting 5. Late by 7 minutes.")).toBeInTheDocument();
  });

  it("an expired code says to scan the screen again; too many wrong codes says how long to wait", async () => {
    fake.rpc("check_in_attendance_v2").replyOnce(ok({ ok: false, reason: "invalid" })).reply(ok({ ok: false, reason: "throttled", retry_after_seconds: 230 }));
    renderAt("?page=attendance&checkin=5-123456", "member");
    fireEvent.click(await tapCheckIn());
    const status = await screen.findByText("That code has expired. Scan the screen again.");
    expect(status).toHaveAttribute("role", "status");
    fireEvent.click(screen.getByRole("button", { name: "Close" }));
    expect(screen.queryByText("That code has expired. Scan the screen again.")).not.toBeInTheDocument();
  });

  it("a throttled answer names the wait in minutes", async () => {
    fake.rpc("check_in_attendance_v2").reply(ok({ ok: false, reason: "throttled", retry_after_seconds: 230 }));
    renderAt("?page=attendance&checkin=5-123456", "member");
    fireEvent.click(await tapCheckIn());
    expect(await screen.findByText("Too many wrong codes. Try again in 4 minutes or ask an officer.")).toBeInTheDocument();
  });

  it("a refusal the database raises (not on the roster) is shown in its own sentence", async () => {
    fake.rpc("check_in_attendance_v2").reply({ data: null, error: { message: "You are not on this meeting's roster.", code: "P0001" }, status: 400 } as never);
    renderAt("?page=attendance&checkin=5-123456", "member");
    fireEvent.click(await tapCheckIn());
    expect(await screen.findByText(/not on this meeting's roster/)).toBeInTheDocument();
  });

  it("a link of the wrong shape shows no card, and is still taken out of the address", async () => {
    renderAt("?page=attendance&checkin=5-12", "member");
    await screen.findByRole("heading", { name: "Enter the meeting code" });
    expect(screen.queryByRole("heading", { name: /Check in to/ })).not.toBeInTheDocument();
    expect(query().get("checkin")).toBeNull();
  });

  it("passes axe, before and after the tap", async () => {
    fake.rpc("check_in_attendance_v2").reply(ok(CHECKED_IN));
    const { container } = renderAt("?page=attendance&checkin=5-123456", "member");
    fireEvent.click(await tapCheckIn().then(async (button) => { await expectNoSeriousViolations(container); return button; }));
    await screen.findByText(/Attendance confirmed/);
    await expectNoSeriousViolations(container);
  });
});

describe("the live meeting card", () => {
  it("a rotating meeting shows no code: Show check-in, Reset code, Close and Cancel", async () => {
    renderAt("?page=attendance", "executive");
    const live = (await screen.findByText("LIVE NOW")).closest(".attendance-live") as HTMLElement;
    expect(within(live).getAllByRole("button").map((button) => button.textContent)).toEqual(["Show check-in", "Reset code", "Close attendance", "Cancel meeting"]);
    expect(within(live).queryByText("CHECK-IN CODE")).not.toBeInTheDocument();
    expect(within(live).queryByText("Rotate code")).not.toBeInTheDocument();
  });

  it("Show check-in opens the display for that meeting, in the address", async () => {
    fake.rpc("get_attendance_pulse").reply(ok(pulseOf(1)));
    fake.rpc("get_attendance_display").reply(ok(DISPLAY));
    renderAt("?page=attendance", "executive");
    fireEvent.click(await screen.findByRole("button", { name: "Show check-in" }));
    await waitFor(() => expect(query().get("display")).toBe("5"));
    expect(await screen.findByRole("heading", { name: "General Body Meeting" })).toBeInTheDocument();
  });

  it("Reset code replaces the secret of that meeting", async () => {
    fake.rpc("reset_attendance_code").reply(ok(null));
    const { notify } = renderAt("?page=attendance", "executive");
    fireEvent.click(await screen.findByRole("button", { name: "Reset code" }));
    await waitFor(() => expect(fake.rpc("reset_attendance_code").calls.map((call) => call.payload)).toEqual([{ p_session_id: 5 }]));
    await waitFor(() => expect(notify.find(/code was reset/)).toBeTruthy());
  });

  it("a meeting opened with the old fixed code keeps the old card until it closes", async () => {
    renderAt("?page=attendance", "executive", [session(5, { code_mode: "fixed" })]);
    expect(await screen.findByText("Hidden after reload")).toBeInTheDocument();
    expect(screen.getByRole("button", { name: "Rotate code" })).toBeInTheDocument();
    expect(screen.queryByRole("button", { name: "Show check-in" })).not.toBeInTheDocument();
  });
});

describe("the Show check-in screen", () => {
  const digits = () => screen.getByTestId("check-in-digits").textContent;
  const spaced = (code: string) => `${code.slice(0, 3)} ${code.slice(3)}`;

  async function openDisplay() {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-12-07T00:00:00Z"));
    fake.rpc("get_attendance_pulse").reply(ok(pulseOf(1)));
    fake.rpc("get_attendance_display").reply(ok(DISPLAY));
    const view = renderAt("?page=attendance&display=5", "executive");
    await advance(50);
    // The code is computed with Web Crypto, which answers on a real thread: wait for it, not for the fake clock.
    await codeIs("287 082");
    return view;
  }
  // The server's clock reads 31 s past 1970 (window 1, 29 s left): the code is the RFC 6238 vector 287082.
  const codeIs = (expected: string) => vi.waitFor(() => expect(digits()).toBe(expected), { timeout: 3000, interval: 5 });

  it("draws the code of the server's clock, not the page's, and the QR link carries it", async () => {
    await openDisplay();
    const qr = await vi.waitFor(() => { const element = document.querySelector("svg.attendance-qr"); expect(element).not.toBeNull(); return element!; });
    expect(qr.getAttribute("data-url")).toBe("https://club.test/?page=attendance&checkin=5-287082");
    expect(screen.getByText("42 of 57 checked in")).toBeInTheDocument();
  });

  it("changes the code at the 30 second boundary and not before", async () => {
    await openDisplay();
    await advance(28_500);
    expect(digits()).toBe("287 082");
    await advance(1_500);
    await codeIs(spaced(await totpCode(SECRET, 2)));
    expect(digits()).not.toBe("287 082");
  });

  it("keeps the digits out of any live region, and Read code says them once", async () => {
    await openDisplay();
    expect(screen.getByTestId("check-in-digits").closest("[aria-live],[role=status],[role=alert]")).toBeNull();
    const speech = document.querySelector("p.sr-only[role=status]") as HTMLElement;
    expect(speech).toHaveTextContent("");
    fireEvent.click(screen.getByRole("button", { name: "Read code" }));
    expect(speech).toHaveTextContent("The check-in code is 2 8 7 0 8 2");
  });

  it("fetches the secret again when an officer resets the code", async () => {
    await openDisplay();
    expect(fake.rpc("get_attendance_display").count).toBe(1);
    fake.rpc("get_attendance_pulse").reply(ok(pulseOf(2)));
    await advance(10_000);
    expect(fake.rpc("get_attendance_display").count).toBe(2);
  });

  it("ends when the meeting is no longer open, and Back returns to the Attendance page", async () => {
    await openDisplay();
    fake.rpc("get_attendance_pulse").reply(ok(pulseOf(1, false)));
    await advance(10_000);
    expect(screen.getByRole("heading", { name: "Check-in has ended" })).toBeInTheDocument();
    fireEvent.click(screen.getByRole("button", { name: "Back to attendance" }));
    await advance(50);
    expect(query().get("display")).toBeNull();
    expect(screen.getByText("LIVE NOW")).toBeInTheDocument();
  });

  it("passes axe", async () => {
    const { container } = await openDisplay();
    vi.useRealTimers();
    await expectNoSeriousViolations(container);
  });

  it("a member who opens the address gets the usual page, not the secret", async () => {
    renderAt("?page=attendance&display=5", "member");
    expect(await screen.findByRole("heading", { name: "Enter the meeting code" })).toBeInTheDocument();
    expect(fake.rpc("get_attendance_display").count).toBe(0);
  });
});
