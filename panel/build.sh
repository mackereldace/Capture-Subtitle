#!/bin/bash
# 构建 GTA6 字幕控制台.app（普通窗口应用，Dock 里能点到）
set -e
cd "$(dirname "$0")"
APP="build/SubCapPanel.app"
VERSION="${VERSION:-$(cat ../VERSION 2>/dev/null || echo 0.0.0)}"
rm -rf build
mkdir -p "$APP/Contents/MacOS"
swiftc -O -parse-as-library -o "$APP/Contents/MacOS/SubCapPanel" SubCapPanel.swift
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>GTA6 字幕控制台</string>
  <key>CFBundleDisplayName</key><string>GTA6 字幕控制台</string>
  <key>CFBundleIdentifier</key><string>com.mackerel.gta6sub.panel</string>
  <key>CFBundleExecutable</key><string>SubCapPanel</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "构建完成: $(pwd)/$APP"
