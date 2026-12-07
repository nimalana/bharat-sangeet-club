"use client";

import { Button } from "../../../components/ui/button";
import type { AttendanceSession } from "../model";

// The meeting whose check-in is open: how many have checked in and what an executive can do with it.
// A rotating meeting (the usual one) shows no code here: Show check-in opens the full-screen QR view, Reset code replaces the secret
// (a screen was photographed or left unattended), then Close and Cancel. A meeting opened with the old fixed code keeps the old card
// (the code, shown only on the device that opened or rotated it, and Rotate code) until it closes.
export function LiveSessionCard({ session, liveCode, saving, rotating = false, resetting = false, onShow, onReset, onRotate, onClose, onCancel }: {
  session: AttendanceSession;
  liveCode: string;
  /** Some write is running (the three buttons are off). */
  saving: boolean;
  /** The code is being rotated (that button is busy). */
  rotating?: boolean;
  /** The code is being reset (that button is busy). */
  resetting?: boolean;
  onShow: () => void;
  onReset: () => void;
  onRotate: () => void;
  onClose: () => void;
  onCancel: () => void;
}) {
  const count = <p>{session.live?.checked_in_count ?? 0} of {session.live?.roster_count ?? 0} checked in</p>;
  if (session.code_mode === "rotating") {
    return <div className="attendance-live"><div><p className="eyebrow">LIVE NOW</p><h2>{session.title}</h2>{count}</div><div className="attendance-live-code"><small>CHECK-IN</small><span>Show the QR code on a screen. It changes every 30 seconds.</span></div><div className="attendance-live-actions"><Button onClick={onShow} disabled={saving}>Show check-in</Button><Button variant="secondary" onClick={onReset} disabled={saving} pending={resetting}>Reset code</Button><Button variant="secondary" onClick={onClose} disabled={saving}>Close attendance</Button><Button variant="danger" onClick={onCancel} disabled={saving}>Cancel meeting</Button></div></div>;
  }
  return <div className="attendance-live"><div><p className="eyebrow">LIVE NOW</p><h2>{session.title}</h2><p>{session.live?.checked_in_count ?? 0} of {session.live?.roster_count ?? 0} checked in</p></div><div className="attendance-live-code"><small>CHECK-IN CODE</small><strong>{liveCode || "Hidden after reload"}</strong><span>{liveCode ? "Share this with members" : "Rotate the code to display a new one"}</span></div><div className="attendance-live-actions"><Button variant="secondary" onClick={() => onRotate()} disabled={saving} pending={rotating}>Rotate code</Button><Button onClick={onClose} disabled={saving}>Close attendance</Button><Button variant="danger" onClick={onCancel} disabled={saving}>Cancel meeting</Button></div></div>;
}
