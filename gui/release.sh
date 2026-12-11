#!/bin/bash
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
VERSION="${VERSION:-$(cat "$ROOT/VERSION" 2>/dev/null || echo 2.1.0)}"
APP="$ROOT/dist/AG unlock.app"
rm -rf "$APP" "$ROOT/build/dmg" "$ROOT/build/AG.iconset"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$ROOT/build/AG.iconset"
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
swiftc -target "$(uname -m)-apple-macos13.0" -O -parse-as-library \
  "$ROOT/gui/DNSWire.swift" "$ROOT/gui/Engine.swift" "$ROOT/gui/App.swift" \
  -o "$APP/Contents/MacOS/AntigravityDNS" -framework SwiftUI -framework AppKit
swiftc -target "$(uname -m)-apple-macos13.0" -O "$ROOT/gui/HostsHelper.swift" \
  -o "$APP/Contents/Resources/ag-unlock-hosts"
chmod +x "$APP/Contents/Resources/ag-unlock-hosts"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>AntigravityDNS</string>
<key>CFBundleIdentifier</key><string>local.antigravity.dns</string>
<key>CFBundleName</key><string>AG unlock</string>
<key>CFBundleVersion</key><string>${VERSION}</string>
<key>CFBundleShortVersionString</key><string>${VERSION}</string>
<key>CFBundleIconFile</key><string>AG.icns</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
mkdir -p "$ROOT/build/dmg"
ditto "$APP" "$ROOT/build/dmg/AG unlock.app"
ln -sfn /Applications "$ROOT/build/dmg/Applications"
DMG_NAME="AG-unlock-${VERSION}-macos-arm64.dmg"
hdiutil create -volname 'AG unlock' -srcfolder "$ROOT/build/dmg" -ov -format UDZO "$ROOT/dist/$DMG_NAME"
(cd "$ROOT/dist" && shasum -a 256 "$DMG_NAME" > SHA256SUMS-macos.txt)
