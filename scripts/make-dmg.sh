#!/usr/bin/env bash
# Packs build/Cantica.app into build/Cantica.dmg: the app
# and an Applications shortcut side by side on a background that says to drag
# one onto the other. Run scripts/build-app.sh first.
set -euo pipefail
cd "$(dirname "$0")/.."

APP="build/Cantica.app"
[ -d "$APP" ] || { echo "Build the app first: scripts/build-app.sh"; exit 1; }
VER="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")"
NAME="Cantica $VER"
DMG="build/Cantica.dmg"
STAGE="$(mktemp -d "${TMPDIR:-/tmp}/cantica-dmg.XXXXXX")"
RW="$STAGE.rw.dmg"
cleanup() { hdiutil detach "/Volumes/$NAME" -quiet 2>/dev/null || true; rm -rf "$STAGE" "$RW"; }
trap cleanup EXIT

cp -R "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
mkdir "$STAGE/.background"
# One TIFF holding both resolutions, so the background is sharp on Retina.
tiffutil -cathidpicheck Resources/dmg-background.png Resources/dmg-background@2x.png -out "$STAGE/.background/background.tiff" >/dev/null
cp "$APP/Contents/Resources/AppIcon.icns" "$STAGE/.VolumeIcon.icns"

hdiutil detach "/Volumes/$NAME" -quiet 2>/dev/null || true
hdiutil create -volname "$NAME" -srcfolder "$STAGE" -fs HFS+ -format UDRW -ov "$RW" >/dev/null
hdiutil attach "$RW" -noautoopen -quiet
SetFile -a C "/Volumes/$NAME" 2>/dev/null || true # use the custom volume icon

# Window layout. Needs Finder automation once; if that's refused the DMG still
# works, just without the arranged window.
osascript <<OSA || echo "Note: Finder layout skipped (allow Terminal to control Finder for the arranged window)."
tell application "Finder"
  tell disk "$NAME"
    open
    set current view of container window to icon view
    set toolbar visible of container window to false
    set statusbar visible of container window to false
    set the bounds of container window to {200, 120, 840, 548}
    set opts to the icon view options of container window
    set arrangement of opts to not arranged
    set icon size of opts to 112
    set text size of opts to 13
    set background picture of opts to file ".background:background.tiff"
    set position of item "Cantica.app" of container window to {170, 195}
    set position of item "Applications" of container window to {470, 195}
    update without registering applications
    delay 1
    close
  end tell
end tell
OSA

sync
hdiutil detach "/Volumes/$NAME" -quiet
rm -f "$DMG"
hdiutil convert "$RW" -format UDZO -imagekey zlib-level=9 -o "$DMG" >/dev/null
echo "Built: $DMG"
# Checksum for the release page, so people can check their download.
( cd build && shasum -a 256 Cantica.dmg > Cantica.dmg.sha256 )
echo "SHA-256: $(cut -d' ' -f1 build/Cantica.dmg.sha256)  (saved to build/Cantica.dmg.sha256)"
