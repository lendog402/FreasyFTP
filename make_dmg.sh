#!/bin/bash
#
# make_dmg.sh
# Builds FreasyFTP (Release) and packages it into a distributable
# .dmg disk image placed in dist/.
#
# Usage:  ./make_dmg.sh
#
# Note: the app inside is NOT signed or notarized. On another Mac, macOS
# will show a Gatekeeper warning ("unidentified developer") until the
# recipient right-clicks -> Open the first time. Removing that warning
# requires an Apple Developer ID to sign and notarize the app.

set -euo pipefail

# Always operate from the directory the script lives in.
cd "$(dirname "$0")"

APP_NAME="FreasyFTP"
CONFIGURATION="Release"

BUILD_DIR="$(pwd)/build"
DIST_DIR="$(pwd)/dist"
STAGING_DIR="$(pwd)/.dmg_staging"

APP_BUNDLE="$BUILD_DIR/Build/Products/$CONFIGURATION/$APP_NAME.app"

# --- 1. Build -------------------------------------------------------------
echo "==> Building $APP_NAME ($CONFIGURATION)…"
xcodebuild \
    -project "$APP_NAME.xcodeproj" \
    -scheme "$APP_NAME" \
    -configuration "$CONFIGURATION" \
    -derivedDataPath "$BUILD_DIR" \
    clean build

if [ ! -d "$APP_BUNDLE" ]; then
    echo "error: build did not produce an app bundle at $APP_BUNDLE" >&2
    exit 1
fi

# --- 2. Work out a versioned file name (if the project defines one) -----------
# The version lives in the bundle's Info.plist under Contents/. Read it with
# plutil, which prints only the value. Guard against picking up error text by
# only accepting a clean version string (no spaces or path separators).
VERSION=""
PLIST="$APP_BUNDLE/Contents/Info.plist"
if [ -f "$PLIST" ]; then
    VERSION="$(plutil -extract CFBundleShortVersionString raw "$PLIST" 2>/dev/null || true)"
fi
case "$VERSION" in
    ""|*/*|*" "*) VERSION="" ;;
esac

if [ -n "$VERSION" ]; then
    DMG_NAME="$APP_NAME-$VERSION.dmg"
else
    DMG_NAME="$APP_NAME.dmg"
fi

# --- 3. Stage what goes in the DMG -----------------------------------------
echo "==> Staging…"
rm -rf "$STAGING_DIR"
mkdir -p "$STAGING_DIR"
cp -R "$APP_BUNDLE" "$STAGING_DIR/"
ln -s /Applications "$STAGING_DIR/Applications"

# --- 4. Create the disk image ------------------------------------------------
echo "==> Creating disk image…"
mkdir -p "$DIST_DIR"
DMG_PATH="$DIST_DIR/$DMG_NAME"
rm -f "$DMG_PATH"
hdiutil create \
    -volname "$APP_NAME" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH" >/dev/null

if [ ! -f "$DMG_PATH" ]; then
    echo "error: disk image was not created at $DMG_PATH" >&2
    exit 1
fi

# --- 5. Clean up staging ---------------------------------------------------
rm -rf "$STAGING_DIR"

echo ""
echo "==> Done!"
echo "    DMG: $DMG_PATH"
