"use client";

import { lazy, Suspense, useEffect, useState } from "react";
import { Button } from "../../../components/ui/button";
import { ErrorBlock } from "../../../components/ui/error-block";
import { useCheckInDisplay } from "../hooks/use-check-in-display";
import { checkinLinkUrl } from "../url-state";

// The QR encoder is loaded here and nowhere else: the Attendance page's first load does not grow.
const QrCode = lazy(() => import("./qr-code"));

// The full-screen "Show check-in" view an officer puts on a projector: the QR code and the six digits under it, a bar that empties over
// the 30 seconds the code is good for, the meeting's title and how many have checked in. Opened from the live meeting card at
// `?page=attendance&display=<meeting>`.
//
// For a screen reader: the digits are NOT in a live region (they would be read out every 30 seconds); "Read code" says the current
// ones once, when it is pressed.
export function CheckInDisplay({ sessionId, onExit }: { sessionId: number; onExit: () => void }) {
  const state = useCheckInDisplay(sessionId);
  const [announcement, setAnnouncement] = useState("");
  const screen = useScreenControls();

  if (state.phase === "loading") return <section className="attendance-display" aria-busy="true"><p role="status">Opening the check-in screen…</p></section>;
  if (state.phase === "failed") return <section className="attendance-display"><ErrorBlock message={state.message} onRetry={state.retry} role="alert" /><Button variant="secondary" onClick={onExit}>Back to attendance</Button></section>;
  if (state.phase === "ended") return <section className="attendance-display"><h1>Check-in has ended</h1><p role="status">This meeting is no longer taking check-ins.</p><Button onClick={onExit}>Back to attendance</Button></section>;

  const { title, code, live, msLeft, periodMs } = state;
  const origin = state.baseUrl.startsWith("https://") || state.baseUrl.startsWith("http://") ? state.baseUrl.replace(/\/+$/, "") : window.location.origin;
  const link = code ? checkinLinkUrl(origin, sessionId, code) : null;
  const spoken = code ? code.split("").join(" ") : "";
  return <section className="attendance-display" aria-labelledby="attendance-display-title">
    <div className="attendance-display-top">
      <Button variant="secondary" onClick={onExit}>Back to attendance</Button>
      <div className="attendance-display-tools">
        {screen.canFullscreen && <Button variant="secondary" onClick={screen.toggleFullscreen} aria-pressed={screen.fullscreen}>{screen.fullscreen ? "Exit full screen" : "Full screen"}</Button>}
        {screen.canWakeLock && <Button variant="secondary" onClick={screen.toggleWakeLock} aria-pressed={screen.awake}>Keep screen on</Button>}
        <Button variant="secondary" disabled={!code} onClick={() => setAnnouncement(`The check-in code is ${spoken}`)}>Read code</Button>
      </div>
    </div>
    <p className="eyebrow">CHECK-IN</p>
    <h1 id="attendance-display-title">{title}</h1>
    <div className="attendance-display-qr">
      {link ? <Suspense fallback={<div className="attendance-qr-placeholder" aria-hidden="true" />}><QrCode value={link} label={`QR code to check in to ${title}`} /></Suspense> : <div className="attendance-qr-placeholder" aria-hidden="true" />}
    </div>
    <p className="attendance-display-code" data-testid="check-in-digits">{code ? `${code.slice(0, 3)} ${code.slice(3)}` : "······"}</p>
    <div className="attendance-display-bar" aria-hidden="true"><span style={{ width: `${Math.max(0, Math.min(100, (msLeft / periodMs) * 100))}%` }} /></div>
    <p className="attendance-display-hint">Scan with your phone camera, or type the six digits on the Attendance page. The code changes every {Math.round(periodMs / 1000)} seconds.</p>
    <p className="attendance-display-count">{live ? `${live.checked_in_count} of ${live.roster_count} checked in` : " "}</p>
    <p className="sr-only" role="status">{announcement}</p>
  </section>;
}

// Full screen and "keep the screen on" where the browser has them (a phone's Safari has neither full screen nor, before 16.4, a wake lock).
function useScreenControls() {
  const [fullscreen, setFullscreen] = useState(false);
  const [awake, setAwake] = useState(false);
  const canFullscreen = typeof document !== "undefined" && !!document.documentElement.requestFullscreen;
  const canWakeLock = typeof navigator !== "undefined" && "wakeLock" in navigator;

  useEffect(() => {
    const onChange = () => setFullscreen(!!document.fullscreenElement);
    document.addEventListener("fullscreenchange", onChange);
    return () => document.removeEventListener("fullscreenchange", onChange);
  }, []);

  // A wake lock is released by the browser whenever the tab is hidden: take it again when the tab is back, while the person wants it.
  useEffect(() => {
    if (!awake) return;
    let lock: WakeLockSentinel | null = null;
    let alive = true;
    const take = async () => {
      try { const next = await navigator.wakeLock.request("screen"); if (alive) lock = next; else void next.release(); } catch { if (alive) setAwake(false); }
    };
    const onVisible = () => { if (document.visibilityState === "visible") void take(); };
    void take();
    document.addEventListener("visibilitychange", onVisible);
    return () => { alive = false; document.removeEventListener("visibilitychange", onVisible); void lock?.release(); };
  }, [awake]);

  // Leaving the screen leaves full screen too.
  useEffect(() => () => { if (document.fullscreenElement) void document.exitFullscreen(); }, []);

  return {
    fullscreen, awake, canFullscreen, canWakeLock,
    toggleFullscreen: () => { void (document.fullscreenElement ? document.exitFullscreen() : document.documentElement.requestFullscreen()).catch(() => undefined); },
    toggleWakeLock: () => setAwake((value) => !value),
  };
}
