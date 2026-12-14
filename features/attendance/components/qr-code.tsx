"use client";

import qrcode from "qrcode-generator";
import { useMemo } from "react";

// A QR code drawn as one inline SVG path (no image, no canvas: the page's CSP needs no change). Loaded only by the Show check-in
// screen, through React.lazy, so the encoder (qrcode-generator, MIT, no dependencies) is not in the portal's first load.
// `data-url` holds the text the code carries: the browser tests read the link from it, and it is the one thing a person without a
// camera could be handed. The 4-module quiet zone the QR standard asks for is part of the picture.
const QUIET_ZONE = 4;

export default function QrCode({ value, label }: { value: string; label: string }) {
  const { size, path } = useMemo(() => {
    const code = qrcode(0, "M");
    code.addData(value);
    code.make();
    const count = code.getModuleCount();
    let d = "";
    for (let row = 0; row < count; row += 1) for (let col = 0; col < count; col += 1) if (code.isDark(row, col)) d += `M${col + QUIET_ZONE} ${row + QUIET_ZONE}h1v1h-1z`;
    return { size: count + QUIET_ZONE * 2, path: d };
  }, [value]);
  return <svg className="attendance-qr" role="img" aria-label={label} data-url={value} viewBox={`0 0 ${size} ${size}`} shapeRendering="crispEdges" xmlns="http://www.w3.org/2000/svg">
    <rect width={size} height={size} fill="#fff" />
    <path d={path} fill="#000" />
  </svg>;
}
