#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
APP_NAME="PanicButton"
BUILD_DIR="$ROOT_DIR/build"
APP_BUNDLE="$BUILD_DIR/$APP_NAME.app"
CONTENTS_DIR="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS_DIR/MacOS"
RESOURCES_DIR="$CONTENTS_DIR/Resources"

echo "Building $APP_NAME (release)..."
cd "$ROOT_DIR"
swift build -c release "$@"

BINARY_PATH="$(swift build -c release "$@" --show-bin-path)/$APP_NAME"
if [[ ! -f "$BINARY_PATH" ]]; then
    echo "Error: Built binary not found at $BINARY_PATH" >&2
    exit 1
fi

echo "Assembling $APP_BUNDLE..."
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$RESOURCES_DIR"
cp "$BINARY_PATH" "$MACOS_DIR/$APP_NAME"
cp "$ROOT_DIR/Resources/Info.plist" "$CONTENTS_DIR/Info.plist"
cp "$ROOT_DIR/Resources/AppIcon.icns" "$RESOURCES_DIR/AppIcon.icns"
cp "$ROOT_DIR/Resources/easter_egg.wav" "$RESOURCES_DIR/easter_egg.wav"
cp "$ROOT_DIR/Resources/new_record.mp3" "$RESOURCES_DIR/new_record.mp3"
cp "$ROOT_DIR/Resources/fail_aww.mp3" "$RESOURCES_DIR/fail_aww.mp3"
chmod +x "$MACOS_DIR/$APP_NAME"

echo "Ad-hoc signing $APP_BUNDLE..."
codesign --force --deep --sign - "$APP_BUNDLE"

echo "Done! Launch with: open \"$APP_BUNDLE\""
