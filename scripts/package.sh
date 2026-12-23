#!/bin/bash
# Builds Fettle.app and a zip for GitHub Releases. Works on Apple silicon and Intel.
# Usage: scripts/package.sh [version] [output folder, default dist]
# No Apple Developer account needed: the app is signed "ad hoc", so macOS asks people to allow it once.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:-0.1.0}"
OUT="${2:-dist}"
APP="$OUT/Fettle.app"
BUILD=(swift build -c release --arch arm64 --arch x86_64 --scratch-path .build-release)

"${BUILD[@]}" --product Fettle
BIN="$("${BUILD[@]}" --show-bin-path)"

if pgrep -f "$(cd "$OUT" 2>/dev/null && pwd)/Fettle.app/Contents/MacOS/Fettle" >/dev/null; then
  echo "Fettle is open from $OUT. Quit it first." >&2
  exit 1
fi
rm -rf "$APP" "$OUT/Fettle-$VERSION.zip" "$OUT/Fettle-$VERSION.zip.sha256"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Fettle" "$APP/Contents/MacOS/Fettle"
strip -Sx "$APP/Contents/MacOS/Fettle"

ICONS="$(mktemp -d)/Fettle.iconset"
mkdir -p "$ICONS"
swift scripts/icon.swift "$ICONS/icon_512x512@2x.png"
for size in 16 32 128 256 512; do
  sips -z $size $size "$ICONS/icon_512x512@2x.png" --out "$ICONS/icon_${size}x${size}.png" >/dev/null
  [ $size = 512 ] || sips -z $((size * 2)) $((size * 2)) "$ICONS/icon_512x512@2x.png" --out "$ICONS/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONS" -o "$APP/Contents/Resources/Fettle.icns"
cp LICENSE "$APP/Contents/Resources/LICENSE"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>io.github.keshav75.fettle</string>
  <key>CFBundleName</key><string>Fettle</string>
  <key>CFBundleExecutable</key><string>Fettle</string>
  <key>CFBundleIconFile</key><string>Fettle</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>${VERSION%%-*}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>Free software under the GNU GPL v3.</string>
</dict></plist>
PLIST

codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
(cd "$OUT" && ditto -c -k --keepParent Fettle.app "Fettle-$VERSION.zip" && shasum -a 256 "Fettle-$VERSION.zip" > "Fettle-$VERSION.zip.sha256")
echo "Made $APP and $OUT/Fettle-$VERSION.zip"
