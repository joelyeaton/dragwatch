#!/bin/bash
# Builds, notarises and packages DragWatch as a disk image for distribution outside the
# Mac App Store.
#
#   NOTARY_PROFILE=<profile> VERSION=1.0.0 BUILD=1 ./release.sh
#
# NOTARY_PROFILE is the name of a notarytool keychain profile. Create one once with:
#   xcrun notarytool store-credentials <profile> --apple-id <you@example.com> --team-id <TEAMID>
# (it asks for an app-specific password from account.apple.com and stores it in your keychain).
#
# This uploads to Apple's notary service twice: first the app, so the copy inside the disk
# image carries its own ticket and opens offline, then the disk image itself.
# Result: build/DragWatch-<version>.dmg, signed, notarised and stapled.
set -euo pipefail
cd "$(dirname "$0")"

: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to a notarytool keychain profile name (see the top of this script)}"
export VERSION="${VERSION:-1.0.0}"
export BUILD="${BUILD:-1}"

APP="build/DragWatch.app"
DMG="build/DragWatch-$VERSION.dmg"

./build.sh
IDENTITY="$(codesign -dvv "$APP" 2>&1 | sed -n 's/^Authority=\(Developer ID Application.*\)$/\1/p' | head -1)"
if [ -z "$IDENTITY" ]; then
  echo "The build is not signed with a Developer ID Application certificate, which a release requires." >&2
  exit 1
fi

notarise() {
  xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait | tee "build/obj/notary.log"
  grep -q "status: Accepted" "build/obj/notary.log" || { echo "Apple did not accept $1." >&2; exit 1; }
}

echo "Notarising the app (usually a few minutes)…"
SUBMIT_ZIP="build/obj/DragWatch-notarize.zip"
ditto -c -k --keepParent "$APP" "$SUBMIT_ZIP"
notarise "$SUBMIT_ZIP"
xcrun stapler staple "$APP"

echo "Building the disk image…"
STAGE="build/obj/dmg"
rm -rf "$STAGE" "$DMG"
mkdir -p "$STAGE"
ditto "$APP" "$STAGE/DragWatch.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname "DragWatch" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov -quiet "$DMG"
codesign --force --timestamp --sign "$IDENTITY" "$DMG"

echo "Notarising the disk image…"
notarise "$DMG"
xcrun stapler staple "$DMG"

xcrun stapler validate "$DMG"
spctl --assess --type open --context context:primary-signature --verbose=2 "$DMG"
spctl --assess --type execute --verbose=2 "$APP"

echo
echo "Release ready: $DMG"
shasum -a 256 "$DMG"
