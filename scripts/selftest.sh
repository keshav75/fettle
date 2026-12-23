#!/bin/bash
# Checks move, reopen, put back and delete with the real Trash, using a dummy folder and a packaged debug build.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --product Fettle
WORK="$(mktemp -d)"
APP="$WORK/Fettle Self Test.app"
mkdir -p "$APP/Contents/MacOS"
cp "$(swift build --show-bin-path)/Fettle" "$APP/Contents/MacOS/Fettle"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>CFBundleIdentifier</key><string>io.github.keshav75.fettle.selftest</string>
<key>CFBundleExecutable</key><string>Fettle</string><key>CFBundlePackageType</key><string>APPL</string></dict></plist>
PLIST
codesign --force --sign - "$APP" 2>/dev/null
for _ in 1 2; do open -gnW --env FETTLE_SELFTEST="$WORK" "$APP"; done
cat "$WORK/log.txt"
[ "$(grep -c ': ok' "$WORK/log.txt")" = 3 ] && ! grep -q FAILED "$WORK/log.txt" && rm -rf "$WORK"
