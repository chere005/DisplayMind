#!/bin/sh
# Package dist/DisplayMind.app as a disk image another Mac opens without warnings:
# Developer ID signed, notarized by Apple and stapled, for Apple silicon and Intel Macs.
#
#   tools/dmg.sh                 build both notarized disk images
#   tools/dmg.sh --publish       ...and attach them to the GitHub release for the tag v<version>
#   tools/dmg.sh --publish-only  attach both images already built and checked
#   tools/dmg.sh --unnotarized   build both images for inspection only
#   --dry-run prints what notarizing and publishing would run.
#
# Notarization uses the App Store Connect key named by ASC_KEY_ID and ASC_ISSUER_ID when both are set (the file is
# ~/.appstoreconnect/private_keys/AuthKey_<ASC_KEY_ID>.p8). Else it needs a notarytool keychain profile, which holds an Apple ID's app-specific password and so
# can only be created by its owner:  xcrun notarytool store-credentials DisplayMind --apple-id <id> --team-id <team>
# The profile name is $DISPLAYMIND_NOTARY_PROFILE, else $APPLE_KEYCHAIN_PROFILE, else "DisplayMind".
set -eu
cd "$(dirname "$0")/.."
. tools/mac-builds.sh
PROFILE="${DISPLAYMIND_NOTARY_PROFILE:-${APPLE_KEYCHAIN_PROFILE:-DisplayMind}}"
# Runs notarytool with the App Store Connect key when ASC_KEY_ID and ASC_ISSUER_ID are set, else with the keychain
# profile, which cannot be read while the screen is locked.
notarytool() {
  if [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ]; then
    xcrun notarytool "$@" --key "$HOME/.appstoreconnect/private_keys/AuthKey_$ASC_KEY_ID.p8" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID"
  else
    xcrun notarytool "$@" --keychain-profile "$PROFILE"
  fi
}
NOTARIZE=1
PUBLISH=0
BUILD=1
DRY=0
for A in "$@"; do
  case "$A" in
    --publish) PUBLISH=1 ;;
    --publish-only) PUBLISH=1; BUILD=0 ;;
    --unnotarized) NOTARIZE=0 ;;
    --dry-run) DRY=1 ;;
    --ready) notarytool history >/dev/null 2>&1; exit $? ;;
    *) echo 'usage: tools/dmg.sh [--publish | --publish-only | --unnotarized] [--dry-run] | --ready' >&2; exit 2 ;;
  esac
done
die() { echo "dmg: $*" >&2; exit 1; }
run() { if [ "$DRY" = 1 ]; then printf '+ %s\n' "$*"; else "$@"; fi; }

VERSION=$(cat VERSION)
TAG="v$VERSION"
SUFFIX=""
if [ "$NOTARIZE" = 0 ]; then SUFFIX="-unnotarized"; fi
SILICON="dist/DisplayMind-$VERSION$SUFFIX.dmg"
INTEL="dist/DisplayMind-$VERSION-intel$SUFFIX.dmg"
[ "$NOTARIZE" = 1 ] || [ "$PUBLISH" = 0 ] || die 'an image that is not notarized is never published'

# Submit one file and wait. A rejection prints Apple's log, which names the file and the reason.
notarize() {
  if [ "$DRY" = 1 ]; then printf '+ notarytool submit %s --wait\n' "$1"; return 0; fi
  OUT=$(notarytool submit "$1" --wait 2>&1) || { echo "$OUT" >&2; die "Apple did not accept $1 for notarization"; }
  echo "$OUT" | grep -q 'status: Accepted' || {
    ID=$(echo "$OUT" | sed -n 's/^ *id: *//p' | head -1)
    echo "$OUT" >&2
    [ -z "$ID" ] || notarytool log "$ID" >&2 || true
    die "notarization of $1 was not accepted"
  }
}

# Run in a subshell so each image has a separate staging directory and cleanup.
package_image() (
ARCH=$1
DMG=$2
APP=$(mac_app "$ARCH")
check_mac_app "$APP" "$ARCH"
cmp Resources/Info.plist "$APP/Contents/Info.plist"
if [ "$BUILD" = 1 ]; then
  case "$(codesign -dv "$APP" 2>&1)" in *Signature=adhoc*) die 'the app is ad hoc signed; a Developer ID Application identity is needed' ;; esac
  . tools/signing.sh
  [ "$SIGN_KIND" != "ad hoc" ] || die 'no Developer ID Application identity to sign the image with'

  WORK=$(mktemp -d "${TMPDIR:-/tmp}/DisplayMind-dmg.XXXXXX")
  trap 'rm -rf "$WORK"' EXIT
  if [ "$NOTARIZE" = 1 ]; then
    [ "$DRY" = 1 ] || notarytool history >/dev/null 2>&1 ||
      die "Apple accepts neither ASC_KEY_ID with ASC_ISSUER_ID nor the keychain profile \"$PROFILE\" (a locked screen hides it). Its owner creates it once with:
  xcrun notarytool store-credentials $PROFILE --apple-id <Apple ID> --team-id <team id>"
    # The app first, so the copy inside the image carries its own ticket and opens offline.
    run ditto -c -k --keepParent "$APP" "$WORK/DisplayMind.zip"
    notarize "$WORK/DisplayMind.zip"
    run xcrun stapler staple "$APP"
  fi
  mkdir "$WORK/image"
  ditto "$APP" "$WORK/image/DisplayMind.app"
  # Keep the license visible beside the app. Existing updaters mount this same image unattended.
  cp LICENSE "$WORK/image/LICENSE.txt"
  ln -s /Applications "$WORK/image/Applications"
  rm -f "$DMG"
  hdiutil create -quiet -volname "DisplayMind $VERSION" -srcfolder "$WORK/image" -fs HFS+ -format UDZO -imagekey zlib-level=9 "$DMG"
  codesign --force --sign "$SIGNING_IDENTITY" --timestamp "$DMG"
  if [ "$NOTARIZE" = 1 ]; then
    notarize "$DMG"
    run xcrun stapler staple "$DMG"
  fi
fi

test -f "$DMG" || die "$DMG does not exist; run tools/dmg.sh first"
hdiutil verify -quiet "$DMG"
codesign --verify --strict "$DMG"
# Also check a previously built image passed via --publish-only.
(
  MOUNT=$(mktemp -d "${RUNNER_TEMP:-/private/tmp}/DisplayMind-check.XXXXXX")
  trap 'rmdir "$MOUNT" 2>/dev/null || true' EXIT
  hdiutil attach -quiet -nobrowse -readonly -noautoopen -mountpoint "$MOUNT" "$DMG" </dev/null
  trap 'hdiutil detach -quiet "$MOUNT" || hdiutil detach -quiet -force "$MOUNT"
        rmdir "$MOUNT" 2>/dev/null || true' EXIT
  check_mac_app "$MOUNT/DisplayMind.app" "$ARCH"
  cmp Resources/Info.plist "$MOUNT/DisplayMind.app/Contents/Info.plist"
  if [ "$NOTARIZE" = 1 ] && [ "$DRY" = 0 ]; then
    xcrun stapler validate -q "$MOUNT/DisplayMind.app" || die "missing notarization ticket on the app in $DMG"
    spctl --assess --type execute "$MOUNT/DisplayMind.app" || die "Gatekeeper does not accept the app in $DMG"
  fi
  RESOURCES="$MOUNT/DisplayMind.app/Contents/Resources"
  cmp LICENSE "$MOUNT/LICENSE.txt"
  cmp LICENSE "$RESOURCES/LICENSE"
  cmp Vendor/displayplacer/LICENSE "$RESOURCES/displayplacer-LICENSE.txt"
)
if [ "$NOTARIZE" = 1 ] && [ "$DRY" = 0 ]; then
  # Gatekeeper's own verdict, as another Mac would reach it.
  xcrun stapler validate -q "$DMG" || die "$DMG has no notarization ticket stapled"
  spctl --assess --type open --context context:primary-signature "$DMG" || die "Gatekeeper does not accept $DMG"
fi
SUM=$(shasum -a 256 "$DMG" | cut -d' ' -f1)
printf '%s  %s\n' "$SUM" "$(basename "$DMG")" > "$DMG.sha256"
printf 'dmg: %s (%s, sha256 %s)\n' "$DMG" "$(du -h "$DMG" | cut -f1 | tr -d ' ')" "$SUM"

)
package_image arm64 "$SILICON"
package_image x86_64 "$INTEL"

if [ "$PUBLISH" = 1 ]; then
  [ "$DRY" = 1 ] || git rev-parse -q --verify "refs/tags/$TAG" >/dev/null || die "tag $TAG does not exist; release with tools/tdtp.sh"
  [ "$DRY" = 1 ] || [ "$(git rev-parse "$TAG^{commit}")" = "$(git rev-parse HEAD)" ] || die "HEAD is not $TAG; the image would not be that release"
  PREVIOUS=$(git tag -l 'v[0-9]*' --sort=-v:refname | grep -v -x "$TAG" | head -1)
  NOTES=$(mktemp "${TMPDIR:-/tmp}/DisplayMind-notes.XXXXXX")
  {
    printf 'DisplayMind supports Apple silicon and Intel Macs running macOS 13 or later. Open the disk image for your Mac and drag DisplayMind to Applications.\n\n'
    printf '| Mac | Disk image | SHA-256 |\n|---|---|---|\n'
    for IMAGE in "$SILICON" "$INTEL"; do
      if [ "$IMAGE" = "$INTEL" ]; then MODEL=Intel; else MODEL='Apple silicon'; fi
      printf '| %s | %s | `%s` |\n' "$MODEL" "$(basename "$IMAGE")" "$(cut -d' ' -f1 "$IMAGE.sha256")"
    done
    if [ -n "$PREVIOUS" ]; then
      printf '\n'
      git log --format='- %s' "$PREVIOUS..$TAG" -- Sources Tests Resources tools README.md || true
    fi
  } > "$NOTES"
  set -- "$SILICON" "$SILICON.sha256" "$INTEL" "$INTEL.sha256"
  if [ "$DRY" = 0 ] && gh release view "$TAG" >/dev/null 2>&1; then
    run gh release upload "$TAG" "$@" --clobber
  else
    run gh release create "$TAG" "$@" --verify-tag --title "DisplayMind $VERSION" --notes-file "$NOTES"
  fi
  rm -f "$NOTES"
  [ "$DRY" = 1 ] || printf 'dmg: published with release %s\n' "$TAG"
fi
