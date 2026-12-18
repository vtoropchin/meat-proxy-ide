#!/bin/sh
# Generates the temporary DMG background: Support/DMG/background.png (660x420) and
# background@2x.png (1320x840), flat dark with a subtle arrow between the icon slots.
# The final design replaces both files; this script is only the fallback source.
#
# Usage (from the repository root): sh scripts/make-dmg-placeholder.sh
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
OUT="$ROOT/Support/DMG"
WORK=$(mktemp -d "${TMPDIR:-/tmp}/dmg-bg.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$OUT"

cat > "$WORK/render.swift" <<'SWIFT'
import AppKit

let out = CommandLine.arguments[1]

func render(scale: Int, to path: String) throws {
    let w = 660 * scale, h = 420 * scale
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h, bitsPerSample: 8,
        samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )?.retagging(with: .sRGB) else { throw CocoaError(.fileWriteUnknown) }
    // 72 dpi at 1x, 144 dpi at 2x: pixel size / point size gives the DPI Finder reads.
    rep.size = NSSize(width: 660, height: 420)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    NSColor(srgbRed: 0.09, green: 0.10, blue: 0.12, alpha: 1).setFill()
    NSRect(x: 0, y: 0, width: 660, height: 420).fill()
    // Arrow between app (170,200) and Applications (490,200); AppKit origin is bottom-left.
    NSColor(srgbRed: 1, green: 1, blue: 1, alpha: 0.28).setStroke()
    let arrow = NSBezierPath()
    arrow.lineWidth = 3
    arrow.lineCapStyle = .round
    arrow.lineJoinStyle = .round
    arrow.move(to: NSPoint(x: 260, y: 220)); arrow.line(to: NSPoint(x: 400, y: 220))
    arrow.move(to: NSPoint(x: 385, y: 235)); arrow.line(to: NSPoint(x: 400, y: 220))
    arrow.line(to: NSPoint(x: 385, y: 205))
    arrow.stroke()
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: URL(fileURLWithPath: path))
}

try render(scale: 1, to: out + "/background.png")
try render(scale: 2, to: out + "/background@2x.png")
SWIFT

swift "$WORK/render.swift" "$OUT"
echo "Wrote $OUT/background.png and $OUT/background@2x.png"
