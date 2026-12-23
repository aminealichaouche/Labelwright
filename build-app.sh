#!/bin/bash
# Build Labelwright.app from source, sandboxed and ad-hoc signed.
# Requires the Xcode command line tools (xcode-select --install). No Apple
# developer account, no downloads beyond what's in this folder.
set -euo pipefail
cd "$(dirname "$0")"

echo "==> Running tests"
swift test

echo "==> Building release binary"
swift build -c release
BIN="$(swift build -c release --show-bin-path)/Labelwright"

APP="build/Labelwright.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/Labelwright"
cp Sources/Labelwright/Resources/Info.plist "$APP/Contents/Info.plist"

echo "==> Signing (ad-hoc) with sandbox entitlements"
codesign --force --sign - --options runtime \
  --entitlements Sources/Labelwright/Resources/Labelwright.entitlements "$APP"

./scripts/verify-offline.sh "$APP"

echo
echo "Built $APP"
echo "Run it with:  open $APP"
echo "Or move it to /Applications."
