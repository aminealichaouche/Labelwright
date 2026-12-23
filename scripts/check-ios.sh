#!/bin/bash
# Build the iPhone app (unsigned) and check it has no networking, analytics
# or process APIs, the same checks verify-offline.sh runs on the Mac app.
#
# iOS has no "no network" sandbox switch like macOS, so these checks on the
# source and the compiled binary are the guarantee: there is no code in the
# app that could reach the internet.
#
# Usage: scripts/check-ios.sh
set -uo pipefail
cd "$(dirname "$0")/.."
DD="build/ios-derived"
fail=0

echo "==> Building the iPhone app (unsigned, Release)"
if ! xcodebuild -project iOS/Labelwright.xcodeproj -scheme Labelwright -configuration Release \
     -destination 'generic/platform=iOS' -derivedDataPath "$DD" CODE_SIGNING_ALLOWED=NO \
     build > build/ios-build.log 2>&1; then
  grep -E 'error:' build/ios-build.log | sort -u
  echo "FAIL: build failed (full log: build/ios-build.log)"; exit 1
fi
BIN="$DD/Build/Products/Release-iphoneos/Labelwright.app/Labelwright"
echo "OK:   built $BIN"

echo "==> Searching our source for networking or analytics APIs"
HITS="$(grep -rnE 'URLSession|NSURLConnection|NWConnection|NWPathMonitor|CFSocket|CFStream|socket\(|getaddrinfo|https?://|Analytics|Telemetry|Crashlytics|Sentry|Firebase' \
  Sources/LabelKit Sources/LabelwrightCore Sources/CLzma/clzma.c iOS/Labelwright 2>/dev/null \
  | grep -v 'http://www.apple.com/DTDs/PropertyList-1.0.dtd' || true)"
if [ -n "$HITS" ]; then echo "$HITS"; echo "REVIEW: matches above"; fail=1; else echo "OK:   none found"; fi

echo "==> Searching the built binary's imported functions"
BIN_HITS="$(nm -u "$BIN" 2>/dev/null \
  | grep -iE 'socket|_connect$|getaddrinfo|gethostby|URLSession|NSURL(Connection|Request)|NWConnection|_nw_|CFSocket|CFStream|CFHTTP|SCNetwork|posix_spawn|_system$|popen|execv|_fork$|NSTask|dlopen' || true)"
if [ -n "$BIN_HITS" ]; then
  echo "$BIN_HITS" | sed 's/^/    /'; echo "REVIEW: binary imports the symbols above"; fail=1
else
  echo "OK:   no networking, process-spawning or dynamic-loading imports"
fi

echo "==> Frameworks the binary links"
otool -L "$BIN" | tail -n +2 | awk '{print "    " $1}'
if otool -L "$BIN" | grep -qE 'Network\.framework|CFNetwork'; then
  echo "REVIEW: a networking framework is linked directly"; fail=1
fi

exit $fail
