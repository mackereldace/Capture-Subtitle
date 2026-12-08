#!/bin/bash
# 本机安装（源码仓用法）
#   ./install.sh            只装依赖 + 拉电台/歌曲库
#   ./install.sh street     加路人
#   ./install.sh full       加警频（需要 ≥12 GB 空闲）
set -euo pipefail
cd "$(dirname "$0")"
PROFILE="${1:-light}"

echo "== 1/4 Python 依赖 =="
PY="$(command -v python3.13 || command -v python3.12 || command -v python3.11 || command -v python3)"
"$PY" -c 'import sys; assert sys.version_info >= (3,11), "需要 Python 3.11+：brew install python@3.13"'
[ -d venv ] || "$PY" -m venv venv
brew list portaudio >/dev/null 2>&1 || HOMEBREW_NO_AUTO_UPDATE=1 brew install portaudio
./venv/bin/pip install -q -r requirements.txt

echo "== 2/4 识别库（$PROFILE）=="
./venv/bin/python tools/bootstrap.py --profile "$PROFILE" "${@:2}"

echo "== 3/4 原生识别库 =="
cmake -S native -B build/native -DCMAKE_BUILD_TYPE=Release >/dev/null
cmake --build build/native --parallel 4 >/dev/null
cp build/native/compat/libgamesub_compat.dylib vendor/gamesub/ 2>/dev/null || true
cp build/native/stream/libgs_stream_native.dylib vendor/gamesub/ 2>/dev/null || true

echo "== 4/4 浮层与控制台 =="
./hud/build.sh
./panel/build.sh

echo
echo "完成。启动： ./start.sh"
