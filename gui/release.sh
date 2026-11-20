#!/bin/bash
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
PYTHON=${AG_BUILD_PYTHON:-python3}
APP="$ROOT/dist/AG unlock.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/runtime" "$ROOT/build/AG.iconset"
"$PYTHON" -m PyInstaller --noconfirm --clean --onefile --name ag-engine --distpath "$APP/Contents/Resources/runtime" --workpath "$ROOT/build/engine" --specpath "$ROOT/build" "$ROOT/ag_dns.py"
"$PYTHON" -m PyInstaller --noconfirm --clean --onefile --name ag-bridge --paths "$ROOT" --distpath "$APP/Contents/Resources/runtime" --workpath "$ROOT/build/bridge" --specpath "$ROOT/build" "$ROOT/gui/bridge.py"
swift "$ROOT/gui/make_icon.swift" "$ROOT/build/AG.iconset"
for SIZE in 16 32 128 256 512; do
 sips -z "$SIZE" "$SIZE" "$ROOT/build/AG.iconset/icon_512x512@2x.png" --out "$ROOT/build/AG.iconset/icon_${SIZE}x${SIZE}.png" >/dev/null
 DOUBLE=$((SIZE * 2))
 if [ "$SIZE" != 512 ]; then
  sips -z "$DOUBLE" "$DOUBLE" "$ROOT/build/AG.iconset/icon_512x512@2x.png" --out "$ROOT/build/AG.iconset/icon_${SIZE}x${SIZE}@2x.png" >/dev/null
 fi
done
iconutil -c icns "$ROOT/build/AG.iconset" -o "$APP/Contents/Resources/AG.icns"
cp "$ROOT/build/AG.iconset/icon_512x512@2x.png" "$ROOT/gui/assets/AG-unlock.png"
swiftc -target "$(uname -m)-apple-macos13.0" -O -parse-as-library "$ROOT/gui/App.swift" -o "$APP/Contents/MacOS/AntigravityDNS" -framework SwiftUI -framework AppKit
printf '' > "$APP/Contents/Resources/project.txt"
printf '' > "$APP/Contents/Resources/python.txt"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>AntigravityDNS</string>
<key>CFBundleIdentifier</key><string>local.antigravity.dns</string>
<key>CFBundleName</key><string>AG unlock</string>
<key>CFBundleVersion</key><string>1.1.0</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
/usr/libexec/PlistBuddy -c 'Set :CFBundleName AG unlock' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleVersion 1.1.0' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleShortVersionString string 1.1.0' "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Add :CFBundleIconFile string AG.icns' "$APP/Contents/Info.plist"
codesign --force --sign - "$APP"
mkdir -p "$ROOT/build/dmg"
ditto "$APP" "$ROOT/build/dmg/AG unlock.app"
ln -sfn /Applications "$ROOT/build/dmg/Applications"
hdiutil create -volname 'AG unlock' -srcfolder "$ROOT/build/dmg" -ov -format UDZO "$ROOT/dist/AG-unlock-1.1.0-macos-arm64.dmg"
