#!/bin/bash
# 组装一个能直接双击的「GTA6 字幕.app」
#   ./tools/build_app.sh            用已有的 PyInstaller 产物（若没有就先构建）
#   ./tools/build_app.sh --rebuild  强制重新打包宿主
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
APP="$ROOT/dist/SubCap.app"
VERSION="${VERSION:-$(cat "$ROOT/VERSION" 2>/dev/null || echo 0.0.0)}"
HOST_SRC="$ROOT/dist/pyi/SubCapHost"

NEED_REBUILD=0
[ "${1:-}" = "--rebuild" ] && NEED_REBUILD=1
if [ ! -x "$HOST_SRC/SubCapHost" ]; then NEED_REBUILD=1; fi
if [ "$NEED_REBUILD" = "0" ]; then
  # host.py 或 vendor/ 比产物新 → 必须重打，否则跑的是旧宿主
  if [ "$ROOT/host.py" -nt "$HOST_SRC/SubCapHost" ]; then NEED_REBUILD=1; fi
  if [ -n "$(find "$ROOT/vendor" -newer "$HOST_SRC/SubCapHost" -print -quit 2>/dev/null)" ]; then NEED_REBUILD=1; fi
fi
if [ "$NEED_REBUILD" = "1" ]; then
  echo "== 打包识别宿主（PyInstaller，约 1 分钟）=="
  rm -rf build/pyi dist/pyi
  PYI="$ROOT/venv/bin/pyinstaller"
  [ -x "$PYI" ] || PYI="$ROOT/.venv-ci/bin/pyinstaller"
  [ -x "$PYI" ] || PYI="$(command -v pyinstaller || true)"
  [ -n "$PYI" ] && [ -x "$PYI" ] || { echo "找不到 pyinstaller：先在 venv 或 .venv-ci 里装 pip install pyinstaller"; exit 1; }
  "$PYI" --noconfirm --clean --name SubCapHost --onedir \
    --paths vendor --add-data "vendor/gamesub:gamesub" \
    --add-binary "vendor/gamesub/libgamesub_compat.dylib:." \
    --add-binary "vendor/gamesub/libgs_stream_native.dylib:." \
    --add-data "tools/bootstrap.py:tools" \
    --collect-submodules gamesub --hidden-import numba \
    --hidden-import scipy.signal --hidden-import scipy.ndimage \
    --distpath dist/pyi --workpath build/pyi host.py >/dev/null
fi

echo "== 编译浮层 =="
./hud/build.sh >/dev/null

echo "== 组装 app =="
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/host" "$APP/Contents/Resources/fonts"
cp hud/build/SubCap.app/Contents/MacOS/SubCap "$APP/Contents/MacOS/SubCap"
cp -R "$HOST_SRC"/* "$APP/Contents/Resources/host/"
cp "$ROOT/hud/icon.icns" "$APP/Contents/Resources/AppIcon.icns"
cp "$ROOT/hud/menubar.png" "$APP/Contents/Resources/MenuBarIcon.png"
for f in SourceHanSansSC-Regular.otf RobotoCondensed-Regular.ttf OFL-SourceHanSans.txt OFL-RobotoCondensed.txt; do
  cp "hud/fonts/$f" "$APP/Contents/Resources/fonts/" 2>/dev/null || true
done

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>SubCap</string>
  <key>CFBundleDisplayName</key><string>SubCap</string>
  <key>CFBundleIdentifier</key><string>com.mackerel.subcap</string>
  <key>CFBundleExecutable</key><string>SubCap</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>LSUIElement</key><true/>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSMicrophoneUsageDescription</key><string>需要读取采集卡的音频，用来识别台词并显示字幕。</string>
  <key>NSAudioCaptureUsageDescription</key><string>需要读取采集卡的音频，用来识别台词并显示字幕。</string>
  <key>NSAppTransportSecurity</key><dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict></plist>
PLIST

codesign --force --deep --sign - "$APP" >/dev/null 2>&1 || true
du -sh "$APP"
echo "完成：$APP"
