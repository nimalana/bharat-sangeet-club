// The Show check-in screen's data: the meeting's secret (fetched once, and again when an officer resets the code), the server's clock
// offset, the code for the current 30-second window (computed here with Web Crypto: no network between pulses), and the count of
// people checked in from the same 10-second pulse the Attendance page uses. The screen ends when the pulse no longer lists the
// meeting as open (closed or canceled from another device).
import { useCallback, useEffect, useRef, useState } from "react";
import { attempt } from "../../../lib/api/attempt";
import { getAttendanceDisplay, getAttendancePulse, type AttendanceDisplay } from "../../../lib/api/attendance";
import { friendlyError } from "../../../lib/errors";
import { usePolling } from "../../../lib/hooks/use-polling";
import type { Pulse, SessionLive } from "../model";
import { secretFromBase64, serverOffsetMs, totpCode, totpCounter, totpMsLeft } from "../totp";

const POLL_MS = 10000;
const TICK_MS = 250;
// The pulse for every audience: the display is opened for one meeting, whatever view the Attendance page was on.
const ALL_VIEWS = { p_scope: "all", p_subgroup_id: null, p_term_key: null } as const;

export type CheckInDisplayState =
  | { phase: "loading" }
  | { phase: "failed"; message: string }
  | { phase: "ended" }
  | { phase: "ready"; title: string; baseUrl: string; code: string | null; msLeft: number; periodMs: number; live: SessionLive | null };

export function useCheckInDisplay(sessionId: number): CheckInDisplayState & { retry: () => void } {
  const [display, setDisplay] = useState<{ data: AttendanceDisplay; secret: Uint8Array } | null>(null);
  const [failure, setFailure] = useState<string | null>(null);
  const [ended, setEnded] = useState(false);
  const [live, setLive] = useState<SessionLive | null>(null);
  const [code, setCode] = useState<{ counter: number; value: string } | null>(null);
  const [now, setNow] = useState(() => Date.now());
  const offset = useRef(0);
  const codeVersion = useRef<string | number | null | undefined>(undefined);
  const request = useRef(0);

  const readPulse = useCallback(async (): Promise<"missing" | "reset" | "same" | "failed"> => {
    const { data, error } = await attempt(() => getAttendancePulse(ALL_VIEWS));
    if (error || !data) return "failed";
    const reply = data as Pulse;
    const session = reply.sessions.find((item) => item.id === sessionId && item.status === "open");
    if (!session) return "missing";
    if (reply.server_now) offset.current = serverOffsetMs(reply.server_now, Date.now());
    setLive(session.live);
    const before = codeVersion.current;
    codeVersion.current = session.code_version;
    return before !== undefined && session.code_version !== undefined && before !== session.code_version ? "reset" : "same";
  }, [sessionId]);

  // The pulse first and the secret second: a reset that lands between the two is caught by the next pulse, not missed.
  const loadDisplay = useCallback(async () => {
    const mine = ++request.current;
    setFailure(null);
    const pulse = await readPulse();
    if (mine !== request.current) return;
    if (pulse === "missing") { setEnded(true); return; }
    const { data, error } = await attempt(() => getAttendanceDisplay(sessionId));
    if (mine !== request.current) return;
    if (error || !data) { setFailure(friendlyError(error, "The check-in screen could not be opened.")); return; }
    let secret: Uint8Array;
    try { secret = secretFromBase64(data.secret); } catch { setFailure("The check-in screen could not be opened."); return; }
    offset.current = serverOffsetMs(data.server_now, Date.now());
    setCode(null);
    setDisplay({ data, secret });
  }, [readPulse, sessionId]);

  useEffect(() => {
    // The first read of the secret starts as the screen opens; its answers arrive after, so nothing is set while the effect runs.
    // eslint-disable-next-line react-hooks/set-state-in-effect
    void loadDisplay();
    return () => { request.current += 1; };
  }, [loadDisplay]);

  const pulse = useCallback(async () => {
    const mine = request.current;
    const result = await readPulse();
    if (mine !== request.current) return;
    if (result === "missing") setEnded(true);
    else if (result === "reset") void loadDisplay();
  }, [loadDisplay, readPulse]);
  usePolling(pulse, POLL_MS, display !== null && !ended);

  // The clock: every quarter second the bar moves, and when the window changes the new code is computed.
  const periodSeconds = display?.data.period_seconds ?? 30;
  const digits = display?.data.digits ?? 6;
  useEffect(() => {
    if (!display || ended) return;
    let alive = true;
    const lastCounter = { current: -1 };
    const tick = async () => {
      const moment = Date.now() + offset.current;
      setNow(moment);
      const counter = totpCounter(moment, periodSeconds);
      if (counter === lastCounter.current) return;
      lastCounter.current = counter;
      const value = await totpCode(display.secret, counter, digits);
      if (alive && lastCounter.current === counter) setCode({ counter, value });
    };
    void tick();
    const timer = window.setInterval(tick, TICK_MS);
    return () => { alive = false; window.clearInterval(timer); };
  }, [display, ended, periodSeconds, digits]);

  if (ended) return { phase: "ended", retry: loadDisplay };
  if (failure) return { phase: "failed", message: failure, retry: loadDisplay };
  if (!display) return { phase: "loading", retry: loadDisplay };
  // A code that belongs to a window that has passed is not shown (the next one is on its way).
  const current = code && code.counter === totpCounter(now, periodSeconds) ? code.value : null;
  const base = display.data.check_in_url_base;
  return { phase: "ready", title: display.data.title, baseUrl: base, code: current, msLeft: totpMsLeft(now, periodSeconds), periodMs: periodSeconds * 1000, live, retry: loadDisplay };
}
