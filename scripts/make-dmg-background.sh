#!/bin/sh
# Builds Support/DMG/background.png (660x420) and background@2x.png (1320x840)
# from Support/DMG/background.svg with macOS system tools only (AppKit renders the SVG).
# Optional: pass a PNG path as $1 to also write a review preview with mock icons
# (app icon and Applications folder with Finder labels, dark). Not committed.
#
# Usage (from the repository root): sh scripts/make-dmg-background.sh [preview.png]
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SVG="$ROOT/Support/DMG/background.svg"
OUT="$ROOT/Support/DMG"
PREVIEW="${1:-}"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/make-dmg-background.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

cat > "$WORK/render.swift" <<'SWIFT'
import AppKit

let args = CommandLine.arguments
let svgURL = URL(fileURLWithPath: args[1])
let outDir = URL(fileURLWithPath: args[2], isDirectory: true)
let iconURL = URL(fileURLWithPath: args[3])
let preview = args.count > 4 ? URL(fileURLWithPath: args[4]) : nil

guard let image = NSImage(contentsOf: svgURL) else {
    FileHandle.standardError.write(Data("cannot load \(svgURL.path)\n".utf8))
    exit(1)
}

/// Draws into an sRGB bitmap of exact pixel size; `rep.size` stays in pixels so the file is 1:1.
func bitmap(_ w: Int, _ h: Int, _ draw: () -> Void) throws -> NSBitmapImageRep {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: w, pixelsHigh: h,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )?.retagging(with: .sRGB) else { throw CocoaError(.fileWriteUnknown) }
    rep.size = NSSize(width: w, height: h)
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    draw()
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    return rep
}

func write(_ rep: NSBitmapImageRep, to url: URL) throws {
    guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: url)
}

/// Point size stays 660x420, so the @2x file carries 144 dpi like Finder expects.
func background(_ scale: Int) throws -> NSBitmapImageRep {
    let rep = try bitmap(660 * scale, 420 * scale) {
        image.draw(in: NSRect(x: 0, y: 0, width: 660 * scale, height: 420 * scale),
                   from: .zero, operation: .sourceOver, fraction: 1)
    }
    rep.size = NSSize(width: 660, height: 420)
    return rep
}

try write(background(1), to: outDir.appendingPathComponent("background.png"))
try write(background(2), to: outDir.appendingPathComponent("background@2x.png"))

if let preview, let icon = NSImage(contentsOf: iconURL) {
    let H = 840
    func rect(_ cx: Double, _ cy: Double, _ s: Double) -> NSRect {
        NSRect(x: (cx - s / 2) * 2, y: Double(H) - (cy + s / 2) * 2, width: s * 2, height: s * 2)
    }
    let rep = try bitmap(1320, 840) {
        image.draw(in: NSRect(x: 0, y: 0, width: 1320, height: 840))
        icon.draw(in: rect(170, 200, 128))
        let f = rect(490, 205, 112)
        NSColor(red: 0.30, green: 0.62, blue: 0.95, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: f.minX, y: f.minY, width: f.width, height: f.height * 0.82), xRadius: 22, yRadius: 22).fill()
        NSColor(red: 0.22, green: 0.50, blue: 0.85, alpha: 1).setFill()
        NSBezierPath(roundedRect: NSRect(x: f.minX, y: f.minY + f.height * 0.70, width: f.width * 0.42, height: f.height * 0.2), xRadius: 14, yRadius: 14).fill()
        for (x, t) in [(170.0, "MeatProxyIDE"), (490.0, "Applications")] {
            let s = NSAttributedString(string: t, attributes: [.font: NSFont.systemFont(ofSize: 26), .foregroundColor: NSColor.white])
            let sz = s.size()
            s.draw(at: NSPoint(x: x * 2 - sz.width / 2, y: Double(H) - 281 * 2 - sz.height / 2))
        }
    }
    try write(rep, to: preview)
}
SWIFT

swift "$WORK/render.swift" "$SVG" "$OUT" "$ROOT/Support/AppIcon.svg" ${PREVIEW:+"$PREVIEW"}
echo "Wrote $OUT/background.png and $OUT/background@2x.png"
