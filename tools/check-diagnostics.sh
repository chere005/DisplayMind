#!/bin/sh
# Check the actual helpers without changing the live display layout. The disposable copies are
# background agents from launch and never register a normal GUI application with the Dock.
set -eu
cd "$(dirname "$0")/.."
. tools/mac-builds.sh
WORK=$(mktemp -d "${TMPDIR:-/tmp}/DisplayMind-diagnostics.XXXXXX")
trap 'rm -rf "$WORK"' EXIT

for ARCH in arm64 x86_64; do
  APP=$(mac_app "$ARCH")
  check_mac_app "$APP" "$ARCH"
  if [ "$ARCH" != "$(uname -m)" ]; then
    # Only run a second process when this Mac already has Rosetta installed.
    if [ "$ARCH" != x86_64 ] || [ ! -x /Library/Apple/usr/libexec/oah/runtime ]; then continue; fi
  fi
  COPY="$WORK/$ARCH/DisplayMind.app"
  mkdir "$WORK/$ARCH"
  ditto "$APP" "$COPY"
  plutil -insert LSUIElement -bool YES "$COPY/Contents/Info.plist"
  codesign --force --sign - "$COPY"
  check_mac_app "$COPY" "$ARCH"
  printf 'Read-only diagnostics for %s\n' "$ARCH"
  "$COPY/Contents/MacOS/DisplayMind" --diagnostics
done
