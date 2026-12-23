#!/bin/bash
# Build a signed iPhone archive ready to upload to TestFlight.
#
#   scripts/archive-ios.sh            # checks, then archives into build/
#   scripts/archive-ios.sh --open     # same, then opens it in Xcode Organizer
#   scripts/archive-ios.sh --upload   # same, then uploads it to App Store Connect
#                                     # (TestFlight) with the account Xcode is
#                                     # signed in to
#
# Team and bundle ID come from iOS/Signing.local.xcconfig (not committed).
# Signing is automatic: Xcode uses the developer account it's signed in to,
# registers the bundle ID if needed, and creates the provisioning profile.
# The build number is the date and time (e.g. 20261124.1730), so every
# upload is unique and nothing needs bumping by hand.
set -euo pipefail
cd "$(dirname "$0")/.."

if [ ! -f iOS/Signing.local.xcconfig ]; then
  echo "Missing iOS/Signing.local.xcconfig. Create it with:"
  echo "  DEVELOPMENT_TEAM = YOURTEAMID"
  echo "  PRODUCT_BUNDLE_IDENTIFIER = com.example.labelwright"
  exit 1
fi

echo "==> Privacy check (no networking or analytics code in the app)"
./scripts/check-ios.sh > build/ios-check.log 2>&1 || { cat build/ios-check.log; echo "Stopping: privacy check failed."; exit 1; }
grep -E '^(OK|REVIEW|FAIL)' build/ios-check.log

BUILD_NUMBER="$(date +%Y%m%d.%H%M)"
VERSION="$(xcodebuild -project iOS/Labelwright.xcodeproj -scheme Labelwright -configuration Release \
  -showBuildSettings -destination 'generic/platform=iOS' 2>/dev/null | awk '/ MARKETING_VERSION =/{print $3; exit}')"
ARCHIVE="build/Labelwright-${VERSION}-${BUILD_NUMBER}.xcarchive"

echo "==> Archiving Labelwright ${VERSION} (${BUILD_NUMBER})"
if ! xcodebuild -project iOS/Labelwright.xcodeproj -scheme Labelwright -configuration Release \
     -destination 'generic/platform=iOS' -archivePath "$ARCHIVE" \
     -allowProvisioningUpdates CURRENT_PROJECT_VERSION="$BUILD_NUMBER" \
     archive > build/ios-archive.log 2>&1; then
  grep -E 'error:' build/ios-archive.log | sort -u
  echo "FAIL: archive failed (full log: build/ios-archive.log)"
  exit 1
fi

APP="$ARCHIVE/Products/Applications/Labelwright.app"
echo "==> Checking the archive"
codesign --verify --strict "$APP" && echo "OK:   signature valid"
codesign -dv "$APP" 2>&1 | grep -E '^(Identifier|TeamIdentifier)=' | sed 's/^/      /'
[ -f "$APP/embedded.mobileprovision" ] && echo "OK:   provisioning profile embedded"
plutil -p "$APP/Info.plist" | grep -E 'CFBundleShortVersionString|CFBundleVersion"' | sed 's/^ */      /'

echo
echo "Archive: $ARCHIVE"

if [ "${1:-}" = "--upload" ]; then
  TEAM="$(awk -F'= *' '/^DEVELOPMENT_TEAM/{print $2}' iOS/Signing.local.xcconfig | tr -d ' ')"
  OPTS="build/ExportOptions-upload.plist"
  # uploadSymbols=false: no debug symbols sent to Apple (only used for crash
  # reports, which this app doesn't need).
  cat > "$OPTS" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>method</key><string>app-store-connect</string>
	<key>destination</key><string>upload</string>
	<key>teamID</key><string>${TEAM}</string>
	<key>signingStyle</key><string>automatic</string>
	<key>uploadSymbols</key><false/>
	<key>manageAppVersionAndBuildNumber</key><false/>
</dict>
</plist>
PLIST
  echo "==> Uploading to App Store Connect (TestFlight)"
  if xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportOptionsPlist "$OPTS" \
       -exportPath "build/upload" -allowProvisioningUpdates > build/ios-upload.log 2>&1; then
    grep -iE 'upload|succeeded' build/ios-upload.log | tail -3
    echo "OK:   uploaded. It appears in TestFlight after Apple finishes processing (usually 5-15 minutes)."
  else
    grep -iE 'error' build/ios-upload.log | sort -u | head -20
    echo "FAIL: upload failed (full log: build/ios-upload.log)"
    exit 1
  fi
elif [ "${1:-}" = "--open" ]; then
  open "$ARCHIVE"
else
  echo "Upload:  scripts/archive-ios.sh --upload, or Xcode Organizer → Distribute App"
fi
