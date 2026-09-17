#!/bin/bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SOURCE_EXECUTABLE="TaskReminder"
APP_DISPLAY_NAME="TaskReminder Reliable"
APP_EXECUTABLE="TaskReminderReliable"
BUNDLE_IDENTIFIER="com.taskreminder.mac.reliable"
VERSION="1.3.0"
BUILD_NUMBER="8"
OUTPUT_DIR="$SCRIPT_DIR/release/Release 5 Long-Term Planner"
APP_BUNDLE="$OUTPUT_DIR/$APP_DISPLAY_NAME.app"
DMG_PATH="$OUTPUT_DIR/TaskReminder-Reliable-$VERSION-$BUILD_NUMBER.dmg"
STAGING_DIR="$OUTPUT_DIR/.TaskReminderReliable-dmg-staging"

if [[ -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

export CLANG_MODULE_CACHE_PATH="$SCRIPT_DIR/.build/module-cache"
export SWIFTPM_MODULECACHE_OVERRIDE="$SCRIPT_DIR/.build/module-cache"

cd "$SCRIPT_DIR"
xcrun swift build -c release --disable-sandbox
BIN_DIR="$(xcrun swift build -c release --show-bin-path --disable-sandbox)"

# These targets are deliberately confined to this script's dedicated release directory.
rm -rf "$APP_BUNDLE" "$STAGING_DIR" "$DMG_PATH"
mkdir -p "$APP_BUNDLE/Contents/MacOS" "$APP_BUNDLE/Contents/Resources"
cp "$BIN_DIR/$SOURCE_EXECUTABLE" "$APP_BUNDLE/Contents/MacOS/$APP_EXECUTABLE"
cp "$SCRIPT_DIR/TaskReminder/App/Info.plist" "$APP_BUNDLE/Contents/Info.plist"
chmod +x "$APP_BUNDLE/Contents/MacOS/$APP_EXECUTABLE"

plutil -replace CFBundleDisplayName -string "$APP_DISPLAY_NAME" "$APP_BUNDLE/Contents/Info.plist"
plutil -replace CFBundleName -string "$APP_DISPLAY_NAME" "$APP_BUNDLE/Contents/Info.plist"
plutil -replace CFBundleExecutable -string "$APP_EXECUTABLE" "$APP_BUNDLE/Contents/Info.plist"
plutil -replace CFBundleIdentifier -string "$BUNDLE_IDENTIFIER" "$APP_BUNDLE/Contents/Info.plist"
plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP_BUNDLE/Contents/Info.plist"
plutil -replace CFBundleVersion -string "$BUILD_NUMBER" "$APP_BUNDLE/Contents/Info.plist"

codesign --force --deep --sign - "$APP_BUNDLE"
codesign --verify --deep --strict "$APP_BUNDLE"
plutil -lint "$APP_BUNDLE/Contents/Info.plist"

mkdir -p "$STAGING_DIR"
ditto "$APP_BUNDLE" "$STAGING_DIR/$APP_DISPLAY_NAME.app"
ln -s /Applications "$STAGING_DIR/Applications"
hdiutil create \
    -volname "$APP_DISPLAY_NAME" \
    -srcfolder "$STAGING_DIR" \
    -ov \
    -format UDZO \
    "$DMG_PATH"
rm -rf "$STAGING_DIR"

echo "App: $APP_BUNDLE"
echo "DMG: $DMG_PATH"
