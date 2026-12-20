#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
. tools/heavy-lock.sh
heavy_lock "DisplayMind macOS build"
MODE="${1:-release}"
case "$MODE" in release|debug) ;; *) echo 'usage: build.sh [release|debug]' >&2; exit 2 ;; esac
# Use the selected developer directory's SDK for both compilers. Without an
# explicit SDK, clang may pick a newer Command Line Tools SDK its linker cannot read.
if [ -z "${SDKROOT:-}" ]; then
  SDKROOT=$(xcrun --sdk macosx --show-sdk-path)
fi
export SDKROOT
. tools/mac-builds.sh
. tools/signing.sh
if [ "$SIGN_KIND" = "ad hoc" ]; then
  set -- --force --sign -
else
  set -- --force --sign "$SIGNING_IDENTITY" --options runtime --timestamp
fi

for ARCH in arm64 x86_64; do
  APP=$(mac_app "$ARCH")
  mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
  xcrun clang -O2 -arch "$ARCH" -mmacosx-version-min=13.0 -Wno-deprecated-declarations -Wno-gnu-folding-constant -I Vendor/displayplacer/src \
    Vendor/displayplacer/src/DisplayPlacer.c Vendor/displayplacer/src/Legacy/v130.c \
    -x objective-c Vendor/displayplacer/src/MonitorPanel.m \
    -F Vendor/displayplacer/src/Headers -F /System/Library/PrivateFrameworks \
    -framework IOKit -framework ApplicationServices -framework DisplayServices \
    -framework CoreDisplay -framework OSD -framework MonitorPanel -framework SkyLight \
    -o "$APP/Contents/MacOS/displayplacer"
  swift build -c "$MODE" --arch "$ARCH" --jobs 4
  BIN=$(swift build -c "$MODE" --arch "$ARCH" --show-bin-path)
  cp "$BIN/DisplayMind" "$APP/Contents/MacOS/DisplayMind"
  mkdir -p "$APP/Contents/Resources/Fonts"
  cp Resources/Fonts/* "$APP/Contents/Resources/Fonts/"
  cp Resources/Info.plist "$APP/Contents/Info.plist"
  cp LICENSE "$APP/Contents/Resources/LICENSE"
  cp Vendor/displayplacer/LICENSE "$APP/Contents/Resources/displayplacer-LICENSE.txt"
  cp Vendor/displayplacer/ORIGIN.md "$APP/Contents/Resources/displayplacer-ORIGIN.md"
  if [ -f Resources/AppIcon.icns ]; then cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"; fi
  cp Resources/MenuBarIcon.pdf "$APP/Contents/Resources/MenuBarIcon.pdf"
  cp assets/logo.png "$APP/Contents/Resources/Logo.png"
  codesign "$@" "$APP/Contents/MacOS/displayplacer"
  codesign "$@" "$APP"
  check_mac_app "$APP" "$ARCH"
  # Invalidate cached Dock and Finder icons after refilling the bundle.
  touch "$APP"
  printf 'Built %s (%s; signed: %s)\n' "$APP" "$ARCH" "$SIGN_KIND"
done
