#!/bin/sh
# Builds a compressed DMG from an .app bundle with macOS system tools only
# (hdiutil, tiffutil, osascript/Finder, chflags).
#
# Volume: app, Applications symlink, hidden .background/background.tiff
# (Support/DMG/background.png + background@2x.png merged by tiffutil -cathidpicheck).
# Finder window: 660x420 pt content, no toolbar/statusbar/sidebar, 128 pt icons,
# app centred at (170,200), Applications at (490,200).
#
# The layout is written through Finder (AppleScript), so it needs a logged-in GUI session and
# the "Automation" permission for the calling process to control Finder (System Settings >
# Privacy & Security > Automation). Without it the script fails; DMG_SKIP_LAYOUT=1 builds a
# plain DMG without background and layout.
#
# Usage (from the repository root): sh scripts/make-dmg.sh [APP [OUTPUT.dmg [VOLUME_NAME]]]
#        sh scripts/make-dmg.sh --preflight   (only check that the DMG can be built; no files written)
#   defaults: build/MeatProxyIDE.app  build/MeatProxyIDE-<version>.dmg  MeatProxyIDE
set -eu

ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP=${1:-$ROOT/build/MeatProxyIDE.app}
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$ROOT/Support/Info.plist")
OUT=${2:-$ROOT/build/MeatProxyIDE-$VERSION.dmg}
VOL=${3:-MeatProxyIDE}
BG1="$ROOT/Support/DMG/background.png"
BG2="$ROOT/Support/DMG/background@2x.png"

# Layout contract (points).
WIN_W=660; WIN_H=420
WIN_X=200; WIN_Y=120
TITLEBAR=28   # Finder window bounds include the title bar; content area is WIN_W x WIN_H
ICON_SIZE=128
APP_X=170; APP_Y=200
APPS_X=490; APPS_Y=200

if [ "${1:-}" = "--preflight" ]; then
    # A mounted volume of the same name blocks every build, with or without layout.
    if [ -e "/Volumes/$VOL" ]; then
        echo "make-dmg: /Volumes/$VOL is already mounted; eject it first" >&2
        exit 1
    fi
    [ "${DMG_SKIP_LAYOUT:-0}" = 1 ] && exit 0
    for f in "$BG1" "$BG2"; do
        [ -f "$f" ] || { echo "make-dmg: missing $f (run: make dmg-background)" >&2; exit 1; }
    done
    if ! osascript -e 'tell application "Finder" to get name of startup disk' >/dev/null 2>&1; then
        cat >&2 <<MSG
make-dmg: cannot control Finder, so the DMG window layout cannot be written.
  Allow it in System Settings > Privacy & Security > Automation (this terminal/app > Finder)
  and run from a logged-in GUI session, or build a plain DMG without background and layout:
  DMG_SKIP_LAYOUT=1 make ...
MSG
        exit 1
    fi
    exit 0
fi

[ -d "$APP" ] || { echo "make-dmg: no app bundle at $APP (run make app)" >&2; exit 1; }
APP_NAME=$(basename "$APP")
MOUNT="/Volumes/$VOL"
if [ -e "$MOUNT" ]; then
    echo "make-dmg: $MOUNT is already mounted; eject it first" >&2
    exit 1
fi

WORK=$(mktemp -d "${TMPDIR:-/tmp}/make-dmg.XXXXXX")
DEVICE=""
cleanup() {
    if [ -n "$DEVICE" ]; then hdiutil detach "$DEVICE" -force >/dev/null 2>&1 || true; fi
    rm -rf "$WORK"
}
trap cleanup EXIT

STAGE="$WORK/stage"
mkdir -p "$STAGE" "$(dirname "$OUT")"
ditto "$APP" "$STAGE/$APP_NAME"
ln -s /Applications "$STAGE/Applications"

if [ "${DMG_SKIP_LAYOUT:-0}" != 1 ]; then
    for f in "$BG1" "$BG2"; do
        [ -f "$f" ] || { echo "make-dmg: missing $f (run: make dmg-background)" >&2; exit 1; }
    done
    mkdir "$STAGE/.background"
    tiffutil -cathidpicheck "$BG1" "$BG2" -out "$STAGE/.background/background.tiff"
fi

RW="$WORK/rw.dmg"
hdiutil create -srcfolder "$STAGE" -volname "$VOL" -fs HFS+ -format UDRW -ov "$RW" >/dev/null
DEVICE=$(hdiutil attach "$RW" -readwrite -noverify -noautoopen | awk '/\/Volumes\//{print $1; exit}')
[ -d "$MOUNT" ] || { echo "make-dmg: mount point $MOUNT not found" >&2; exit 1; }

if [ "${DMG_SKIP_LAYOUT:-0}" != 1 ]; then
    chflags hidden "$MOUNT/.background"
    osascript <<OSA
tell application "Finder"
    tell disk "$VOL"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set sidebar width of container window to 0
        set the bounds of container window to {$WIN_X, $WIN_Y, $((WIN_X + WIN_W)), $((WIN_Y + WIN_H + TITLEBAR))}
        set opts to the icon view options of container window
        set arrangement of opts to not arranged
        set icon size of opts to $ICON_SIZE
        set text size of opts to 13
        set background picture of opts to file ".background:background.tiff"
        set position of item "$APP_NAME" of container window to {$APP_X, $APP_Y}
        set position of item "Applications" of container window to {$APPS_X, $APPS_Y}
        update without registering applications
        delay 2
        close
    end tell
end tell
OSA
    # Finder writes .DS_Store lazily; wait until it is on the volume.
    i=0
    while [ ! -f "$MOUNT/.DS_Store" ] && [ $i -lt 20 ]; do sleep 1; i=$((i + 1)); done
    [ -f "$MOUNT/.DS_Store" ] || { echo "make-dmg: Finder did not write .DS_Store" >&2; exit 1; }
fi

sync
hdiutil detach "$DEVICE" >/dev/null 2>&1 || { sleep 3; hdiutil detach "$DEVICE" -force >/dev/null; }
DEVICE=""

rm -f "$OUT"
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$OUT" >/dev/null
echo "Built $OUT"
