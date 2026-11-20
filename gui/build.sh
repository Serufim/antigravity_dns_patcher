#!/bin/bash
set -eu
ROOT=$(cd "$(dirname "$0")/.." && pwd)
APP="$ROOT/Antigravity DNS.app"
PYTHON=$(command -v python3)
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
swiftc -target "$(uname -m)-apple-macos13.0" -O -parse-as-library "$ROOT/gui/App.swift" -o "$APP/Contents/MacOS/AntigravityDNS" -framework SwiftUI -framework AppKit
printf '%s' "$ROOT" > "$APP/Contents/Resources/project.txt"
printf '%s' "$PYTHON" > "$APP/Contents/Resources/python.txt"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>AntigravityDNS</string>
<key>CFBundleIdentifier</key><string>local.antigravity.dns</string>
<key>CFBundleName</key><string>Antigravity DNS</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSMinimumSystemVersion</key><string>13.0</string>
<key>NSHighResolutionCapable</key><true/>
</dict></plist>
PLIST
codesign --force --sign - "$APP"
