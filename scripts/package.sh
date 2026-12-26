#!/usr/bin/env bash
# Builds a release binary and assembles it into dist/ClaudeMeter.app, then
# ad-hoc signs it and wraps it in a distributable .dmg.
#
# This produces an UNSIGNED (ad-hoc codesign) build — there is no Apple
# Developer ID here. See README.md's "Unsigned builds" section for the
# first-launch steps end users need (xattr -cr / "Open Anyway").
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")/.."

APP_NAME="ClaudeMeter"
RESOURCES_DIR="Resources"
DIST_DIR="dist"
APP_BUNDLE="$DIST_DIR/$APP_NAME.app"

echo "==> Building release binary"
swift build -c release

BUILD_BIN="$(swift build -c release --show-bin-path)/$APP_NAME"
if [ ! -f "$BUILD_BIN" ]; then
    echo "error: built binary not found at $BUILD_BIN" >&2
    exit 1
fi

echo "==> Reading version from $RESOURCES_DIR/Info.plist"
VERSION="$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$RESOURCES_DIR/Info.plist")"

echo "==> Assembling $APP_BUNDLE (version $VERSION)"
rm -rf "$APP_BUNDLE"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"

cp "$BUILD_BIN" "$APP_BUNDLE/Contents/MacOS/$APP_NAME"
cp "$RESOURCES_DIR/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
cp "$RESOURCES_DIR/AppIcon.icns" "$APP_BUNDLE/Contents/Resources/AppIcon.icns"

echo "==> Ad-hoc code signing (no Developer ID available)"
codesign --force --sign - "$APP_BUNDLE"

echo "==> Creating disk image"
# Stage the app next to an /Applications symlink so the mounted image offers
# the familiar drag-to-install layout.
DMG_STAGE="$DIST_DIR/dmg-stage"
rm -rf "$DMG_STAGE"
mkdir -p "$DMG_STAGE"
cp -R "$APP_BUNDLE" "$DMG_STAGE/"
ln -s /Applications "$DMG_STAGE/Applications"

DMG_PATH="$DIST_DIR/${APP_NAME}_${VERSION}_aarch64.dmg"
rm -f "$DMG_PATH"
# `hdiutil create` is deprecated where diskutil can do the job; older macOS
# versions only have hdiutil.
if diskutil image create from --help >/dev/null 2>&1; then
    diskutil image create from --format UDZO --volumeName "$APP_NAME" "$DMG_STAGE" "$DMG_PATH"
else
    hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH"
fi
rm -rf "$DMG_STAGE"

echo "==> Done: $APP_BUNDLE, $DMG_PATH"
