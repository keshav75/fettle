#!/bin/bash
# Checks move, reopen, put back and delete with the real Trash, using a dummy cache, project and app that it makes.
set -euo pipefail
cd "$(dirname "$0")/.."
swift build --product Fettle
for dummy in "$HOME/Library/Caches/fettle-selftest-dummy" "$HOME/fettle-selftest-project" "$HOME/Applications/Fettle Self Test Dummy.app"; do
  if [ -e "$dummy" ]; then echo "$dummy is in the way. Remove it first." >&2; exit 1; fi
done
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
rmdir "$HOME/fettle-selftest-project" 2>/dev/null || true
[ "$(grep -c ': ok' "$WORK/log.txt")" = 4 ] && ! grep -q FAILED "$WORK/log.txt" && rm -rf "$WORK"
