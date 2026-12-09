#!/bin/bash
# 构建 SubCap.app（菜单栏常驻、无 Dock 图标的浮层应用）
set -e
cd "$(dirname "$0")"
APP="build/SubCap.app"
VERSION="${VERSION:-$(cat ../VERSION 2>/dev/null || echo 0.0.0)}"
rm -rf build
mkdir -p "$APP/Contents/MacOS"
swiftc -O -o "$APP/Contents/MacOS/SubCap" SubCapHUD.swift
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>SubCap</string>
  <key>CFBundleDisplayName</key><string>GTA6 字幕浮层</string>
  <key>CFBundleIdentifier</key><string>com.mackerel.subcap.dev</string>
  <key>CFBundleExecutable</key><string>SubCap</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>需要读取采集卡的音频，用来识别台词并显示字幕。</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST
codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
echo "构建完成: $(pwd)/$APP"
