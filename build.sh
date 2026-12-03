#!/bin/bash
# Builds build/DragWatch.app as a universal (Apple silicon + Intel) app and signs it.
#
#   ./build.sh
#
# Signing: uses the first "Developer ID Application" certificate in your keychain, with the
# hardened runtime and a secure timestamp (what notarisation requires). With no such
# certificate it falls back to an ad-hoc signature, which runs locally but cannot be shipped.
#
# Override any of these from the environment:
#   VERSION=1.0.1 BUILD=7 ./build.sh
#   SIGN_IDENTITY="Developer ID Application: Example (TEAMID)" ./build.sh
#   SIGN_IDENTITY=- ./build.sh        # force ad-hoc
set -euo pipefail
cd "$(dirname "$0")"

APP_NAME="DragWatch"
BUNDLE_ID="${BUNDLE_ID:-com.yeatonstudios.dragwatch}"
VERSION="${VERSION:-1.0.0}"
BUILD="${BUILD:-1}"
MIN_OS="13.0"
SIGN_IDENTITY="${SIGN_IDENTITY:-}"

APP="build/$APP_NAME.app"
OBJ="build/obj"
rm -rf "$APP" "$OBJ"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$OBJ"

# --- Compile for both architectures and merge
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$arch-apple-macos$MIN_OS" Sources/*.swift -o "$OBJ/$APP_NAME-$arch"
done
lipo -create "$OBJ/$APP_NAME-arm64" "$OBJ/$APP_NAME-x86_64" -output "$APP/Contents/MacOS/$APP_NAME"

# --- Icon (regenerate the artwork with: swift tools/make-icon.swift Resources/AppIcon-1024.png)
ICONSET="$OBJ/AppIcon.iconset"
mkdir -p "$ICONSET"
for spec in "16 icon_16x16" "32 icon_16x16@2x" "32 icon_32x32" "64 icon_32x32@2x" "128 icon_128x128" \
            "256 icon_128x128@2x" "256 icon_256x256" "512 icon_256x256@2x" "512 icon_512x512" "1024 icon_512x512@2x"; do
  set -- $spec
  sips -z "$1" "$1" Resources/AppIcon-1024.png --out "$ICONSET/$2.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

# --- Info.plist
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
  <key>LSMinimumSystemVersion</key><string>$MIN_OS</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# --- Sign
if [ -z "$SIGN_IDENTITY" ]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Developer ID Application/ {print $2; exit}')"
fi
if [ -n "$SIGN_IDENTITY" ] && [ "$SIGN_IDENTITY" != "-" ]; then
  codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" --identifier "$BUNDLE_ID" "$APP"
  echo "Signed with a Developer ID certificate (hardened runtime, timestamped)."
else
  codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
  echo "Signed ad-hoc: fine for this Mac, not for distribution."
fi
codesign --verify --strict "$APP"
echo "Built $APP ($VERSION, build $BUILD, $(lipo -archs "$APP/Contents/MacOS/$APP_NAME"))"
