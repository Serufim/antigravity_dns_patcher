#!/bin/bash
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
VERSION="${VERSION:-$(cat "$ROOT/VERSION" 2>/dev/null || echo 2.1.0)}"
APP="$ROOT/Antigravity DNS.app"
rm -rf "$APP/Contents/Resources/runtime" "$APP/Contents/Resources/project.txt" "$APP/Contents/Resources/python.txt"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -target "$(uname -m)-apple-macos13.0" -O -parse-as-library \
  "$ROOT/gui/DNSWire.swift" "$ROOT/gui/Engine.swift" "$ROOT/gui/App.swift" \
  -o "$APP/Contents/MacOS/AntigravityDNS" -framework SwiftUI -framework AppKit
swiftc -target "$(uname -m)-apple-macos13.0" -O "$ROOT/gui/HostsHelper.swift" \
  -o "$APP/Contents/Resources/ag-unlock-hosts"
chmod +x "$APP/Contents/Resources/ag-unlock-hosts"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>AntigravityDNS</string>
<key>CFBundleIdentifier</key><string>local.antigravity.dns</string>
<key>CFBundleName</key><string>Antigravity DNS</string>
<key>CFBundleVersion</key><string>${VERSION}</string>
<key>CFBundleShortVersionString</key><string>${VERSION}</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
