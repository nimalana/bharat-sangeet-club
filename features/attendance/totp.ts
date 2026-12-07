// The rotating check-in code (Wave 2 of the attendance plan), computed in the browser the way the database computes it
// (private.attendance_totp): RFC 6238 with HMAC-SHA1, 30-second windows, 6 digits. The Show check-in screen holds the meeting's
// secret and the server's clock offset and turns them into the code, so it needs no network between pulses.
// Free of React and Supabase so it runs under `node --test` (tests/attendance-totp.test.mjs, with the same RFC vectors as the database suite).

const TOTP_PERIOD_SECONDS = 30;
const TOTP_DIGITS = 6;

/** The window a moment falls in: floor(seconds since 1970 / 30). */
export function totpCounter(epochMs: number, periodSeconds = TOTP_PERIOD_SECONDS): number {
  return Math.floor(epochMs / 1000 / periodSeconds);
}

/** Milliseconds left in the window `epochMs` falls in (1 to period * 1000). */
export function totpMsLeft(epochMs: number, periodSeconds = TOTP_PERIOD_SECONDS): number {
  const period = periodSeconds * 1000;
  return period - (epochMs % period);
}

/** The bytes of a base64 text (what get_attendance_display sends the secret as). Throws on text that is not base64. */
export function secretFromBase64(text: string): Uint8Array {
  const binary = atob(text.trim());
  const bytes = new Uint8Array(binary.length);
  for (let i = 0; i < binary.length; i += 1) bytes[i] = binary.charCodeAt(i);
  return bytes;
}

/** The code for one window: HMAC-SHA1 of the 8-byte big-endian counter, dynamic truncation, modulo 10^digits, zero-padded. */
export async function totpCode(secret: Uint8Array, counter: number, digits = TOTP_DIGITS): Promise<string> {
  const message = new ArrayBuffer(8);
  const view = new DataView(message);
  view.setUint32(0, Math.floor(counter / 2 ** 32));
  view.setUint32(4, counter >>> 0);
  const key = await crypto.subtle.importKey("raw", secret as BufferSource, { name: "HMAC", hash: "SHA-1" }, false, ["sign"]);
  const mac = new DataView(await crypto.subtle.sign("HMAC", key, message));
  const offset = mac.getUint8(19) & 0x0f;
  const binary = mac.getUint32(offset) & 0x7fffffff;
  return String(binary % 10 ** digits).padStart(digits, "0");
}

/** What the page's clock must be shifted by to read the server's: server time at the response, minus the local time then. */
export function serverOffsetMs(serverNowIso: string, localNowMs: number): number {
  const server = Date.parse(serverNowIso);
  return Number.isFinite(server) ? server - localNowMs : 0;
}
