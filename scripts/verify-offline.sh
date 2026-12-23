#!/bin/bash
# Check that Labelwright cannot reach the network and has no telemetry code.
# Usage: scripts/verify-offline.sh build/Labelwright.app
set -uo pipefail
cd "$(dirname "$0")/.."
APP="${1:-build/Labelwright.app}"
fail=0

echo "==> Entitlements granted to $APP"
ENT="$(codesign -d --entitlements - --xml "$APP" 2>/dev/null | plutil -convert xml1 -o - - 2>/dev/null)"
echo "$ENT" | grep -o 'com\.apple\.security\.[a-z.-]*' | sed 's/^/    /'
if ! echo "$ENT" | grep -q 'com.apple.security.app-sandbox'; then
  echo "FAIL: app is not sandboxed"; fail=1
fi
if echo "$ENT" | grep -q 'com.apple.security.network'; then
  echo "FAIL: app has a network entitlement"; fail=1
else
  echo "OK:   sandboxed with no network entitlement (macOS blocks all connections)"
fi

echo "==> Frameworks the binary links"
otool -L "$APP/Contents/MacOS/Labelwright" | tail -n +2 | awk '{print "    " $1}'
if otool -L "$APP/Contents/MacOS/Labelwright" | grep -qE 'Network\.framework|CFNetwork'; then
  echo "NOTE: a networking framework is linked (can come in via system frameworks); the sandbox still blocks use."
fi

echo "==> Searching our source for networking or analytics APIs"
HITS="$(grep -rnE 'URLSession|NSURLConnection|NWConnection|NWPathMonitor|CFSocket|CFStream|socket\(|getaddrinfo|https?://|Analytics|Telemetry|Crashlytics|Sentry|Firebase' \
  Sources/LabelKit Sources/LabelwrightCore Sources/Labelwright Sources/CLzma/clzma.c iOS/Labelwright 2>/dev/null \
  | grep -v 'http://www.apple.com/DTDs/PropertyList-1.0.dtd' || true)"
if [ -n "$HITS" ]; then
  echo "$HITS"; echo "REVIEW: matches above"; fail=1
else
  echo "OK:   none found"
fi

# Check what the compiled binary actually imports, not just the source.
# (dlsym/fopen are expected: Swift's back-deployment shims and the compiler's
# OS-version check, which reads SystemVersion.plist.)
echo "==> Searching the built binary's imported functions for networking or process APIs"
BIN_HITS="$(nm -u "$APP/Contents/MacOS/Labelwright" 2>/dev/null \
  | grep -iE 'socket|_connect$|getaddrinfo|gethostby|URLSession|NSURL(Connection|Request)|NWConnection|_nw_|CFSocket|CFStream|CFHTTP|SCNetwork|posix_spawn|_system$|popen|execv|_fork$|NSTask|dlopen' || true)"
if [ -n "$BIN_HITS" ]; then
  echo "$BIN_HITS" | sed 's/^/    /'; echo "REVIEW: binary imports the symbols above"; fail=1
else
  echo "OK:   no networking, process-spawning or dynamic-loading imports"
fi

exit $fail
