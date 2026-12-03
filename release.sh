#!/bin/bash
# Builds, notarises and packages DragWatch as a disk image for distribution outside the
# Mac App Store.
#
#   NOTARY_PROFILE=<profile> VERSION=1.0.3 BUILD=4 ./release.sh
#
# NOTARY_PROFILE is the name of a notarytool keychain profile. Create one once with:
#   xcrun notarytool store-credentials <profile> --apple-id <you@example.com> --team-id <TEAMID>
# (it asks for an app-specific password from account.apple.com and stores it in your keychain).
#
# This uploads to Apple's notary service twice: first the app, so the copy inside the disk
# image carries its own ticket and opens offline, then the disk image itself.
#
# Result:
#   build/DragWatch-<version>.dmg   signed, notarised and stapled
#   appcast.xml                     the update feed, pointing at that disk image. The disk
#                                   image's signature is in it, and the feed itself is signed
#                                   too, both with the Sparkle update key in your keychain.
#                                   Do not edit it by hand: any change needs it signed again.
#
# Every release needs a higher BUILD than the last: that number is how installed copies
# tell that an update is newer. Optional release notes go in release-notes/<version>.html.
#
# To publish (the disk image must be downloadable before the feed mentions it):
#   gh release create v<version> build/DragWatch-<version>.dmg --title "DragWatch <version>"
#   git add appcast.xml && git commit -m "Release <version>" && git push
set -euo pipefail
cd "$(dirname "$0")"

: "${NOTARY_PROFILE:?Set NOTARY_PROFILE to a notarytool keychain profile name (see the top of this script)}"
export VERSION="${VERSION:-1.0.3}"
export BUILD="${BUILD:-4}"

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

echo "Writing the update feed…"
SPARKLE_BIN="$(ls -d Vendor/Sparkle-*/bin | tail -1)"
SIGNATURE="$("$SPARKLE_BIN/sign_update" "$DMG")"   # sparkle:edSignature="…" length="…"
case "$SIGNATURE" in *edSignature=*length=*) ;; *) echo "Could not sign the update: $SIGNATURE" >&2; exit 1 ;; esac
MIN_OS="$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' "$APP/Contents/Info.plist")"
REPO_URL="${REPO_URL:-https://github.com/joelyeaton/dragwatch}"
NOTES=""
if [ -f "release-notes/$VERSION.html" ]; then
  NOTES="      <description><![CDATA[$(cat "release-notes/$VERSION.html")]]></description>"
fi
cat > appcast.xml <<FEED
<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>DragWatch</title>
    <link>$REPO_URL</link>
    <item>
      <title>DragWatch $VERSION</title>
      <pubDate>$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S +0000")</pubDate>
      <sparkle:version>$BUILD</sparkle:version>
      <sparkle:shortVersionString>$VERSION</sparkle:shortVersionString>
      <sparkle:minimumSystemVersion>$MIN_OS</sparkle:minimumSystemVersion>
      <link>$REPO_URL/releases/tag/v$VERSION</link>
$NOTES
      <enclosure url="$REPO_URL/releases/download/v$VERSION/DragWatch-$VERSION.dmg" type="application/octet-stream" $SIGNATURE />
    </item>
  </channel>
</rss>
FEED
xmllint --noout appcast.xml
# Installed copies (1.0.2 and later) ignore a feed that is not signed with the update key.
"$SPARKLE_BIN/sign_update" appcast.xml
"$SPARKLE_BIN/sign_update" --verify appcast.xml
xmllint --noout appcast.xml

echo
echo "Release ready: $DMG and appcast.xml"
shasum -a 256 "$DMG"
