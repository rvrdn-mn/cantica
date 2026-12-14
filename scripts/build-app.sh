#!/usr/bin/env bash
# Builds "Cantica.app" into ./build. Usage: scripts/build-app.sh [--open]
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/test.sh # logic checks first

# Universal: one binary for Apple-silicon and Intel Macs.
# Copy each slice out as soon as it is built: newer toolchains put both
# triples in the same output folder, so the second build overwrites the first.
mkdir -p build
BINS=()
for ARCH in arm64 x86_64; do
  swift build -c release --triple "$ARCH-apple-macosx14.0"
  cp "$(swift build -c release --triple "$ARCH-apple-macosx14.0" --show-bin-path)/Cantica" "build/Cantica-$ARCH"
  BINS+=("build/Cantica-$ARCH")
done
BIN="build/Cantica-universal"
lipo -create "${BINS[@]}" -output "$BIN"

APP="build/Cantica.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Cantica"
cp Resources/Info.plist "$APP/Contents/Info.plist"
# App icon: every size macOS asks for, from the one 1024 px master.
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
for S in 16 32 128 256 512; do
  sips -z $S $S Resources/AppIcon.png --out "$ICONSET/icon_${S}x${S}.png" >/dev/null
  sips -z $((S*2)) $((S*2)) Resources/AppIcon.png --out "$ICONSET/icon_${S}x${S}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
# Reads the system Now Playing (any browser); runs inside /usr/bin/perl.
clang -dynamiclib -fobjc-arc -framework Foundation -arch arm64 -arch x86_64 -mmacosx-version-min=14.0 \
  -o "$APP/Contents/Resources/NowPlayingHelper.dylib" Helper/NowPlayingHelper.m
# Ad-hoc signature so macOS remembers the audio/automation permissions, with the
# hardened runtime: no other code can be injected into Cantica to borrow them.
codesign --force --sign - --timestamp=none --options runtime \
  --entitlements Resources/Cantica.entitlements "$APP"
echo "Built: $APP"

if [ "${1:-}" = "--open" ]; then
  pkill -x Cantica 2>/dev/null || true
  open "$APP"
fi
