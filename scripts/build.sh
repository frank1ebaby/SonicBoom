#!/usr/bin/env bash
# Build build/Sonic Boom.app from app/**/*.swift with swiftc (no Xcode project).
# The one executable is both the window app and, started as `boom`, the CLI.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
APP="$ROOT/build/Sonic Boom.app"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

swiftc -O -parse-as-library \
    -target "$(uname -m)-apple-macos13.0" \
    "$ROOT"/app/*.swift "$ROOT"/app/Speech/*.swift \
    -o "$APP/Contents/MacOS/SonicBoom"

cp "$ROOT/app/Info.plist" "$APP/Contents/Info.plist"
cp "$ROOT/app/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"

codesign --force --sign - "$APP" >/dev/null 2>&1
echo "Built: $APP"
