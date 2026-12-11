#!/bin/sh
# Builds Support/AppIcon.icns from Support/AppIcon.svg with macOS system tools only:
# a Swift script (AppKit renders the SVG) draws every iconset size, iconutil packs the icns.
# Also writes build/AppIcon-preview.png (1024x1024) for review; build/ is not committed.
#
# Usage (from the repository root): sh scripts/make-icon.sh   (or: make icon)
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
SVG="$ROOT/Support/AppIcon.svg"
ICNS="$ROOT/Support/AppIcon.icns"
PREVIEW="$ROOT/build/AppIcon-preview.png"

WORK=$(mktemp -d "${TMPDIR:-/tmp}/make-icon.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
ICONSET="$WORK/AppIcon.iconset"
mkdir -p "$ICONSET" "$ROOT/build"

cat > "$WORK/render.swift" <<'SWIFT'
import AppKit

let args = CommandLine.arguments
let svgURL = URL(fileURLWithPath: args[1])
let iconset = URL(fileURLWithPath: args[2], isDirectory: true)
let preview = URL(fileURLWithPath: args[3])

guard let image = NSImage(contentsOf: svgURL) else {
    FileHandle.standardError.write(Data("cannot load \(svgURL.path)\n".utf8))
    exit(1)
}

/// Renders the image into a square sRGB bitmap of `pixels` and writes a PNG.
func render(_ pixels: Int, to url: URL) throws {
    guard let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
    )?.retagging(with: .sRGB) else { throw CocoaError(.fileWriteUnknown) }
    rep.size = NSSize(width: pixels, height: pixels)
    NSGraphicsContext.saveGraphicsState()
    let context = NSGraphicsContext(bitmapImageRep: rep)!
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    NSColor.clear.set()
    NSRect(x: 0, y: 0, width: pixels, height: pixels).fill()
    image.draw(in: NSRect(x: 0, y: 0, width: pixels, height: pixels),
               from: .zero, operation: .sourceOver, fraction: 1)
    context.flushGraphics()
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else {
        throw CocoaError(.fileWriteUnknown)
    }
    try png.write(to: url)
}

for base in [16, 32, 128, 256, 512] {
    try render(base, to: iconset.appendingPathComponent("icon_\(base)x\(base).png"))
    try render(base * 2, to: iconset.appendingPathComponent("icon_\(base)x\(base)@2x.png"))
}
try render(1024, to: preview)
SWIFT

swift "$WORK/render.swift" "$SVG" "$ICONSET" "$PREVIEW"
iconutil --convert icns --output "$ICNS" "$ICONSET"
echo "Wrote $ICNS"
echo "Preview $PREVIEW"
