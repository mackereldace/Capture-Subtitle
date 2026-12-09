#!/bin/bash
# 造一个可以发给别人的整合包
#
#   ./tools/make_kit.sh light            下载版（推荐）：包只有 ~20MB，库由对方用下载器现拉
#   ./tools/make_kit.sh street           同上，多一个路人库
#   ./tools/make_kit.sh full             同上，含警频（对方要下 2.2GB）
#   ./tools/make_kit.sh light --bundle   离线版：把库也打进包里（发大文件时用）
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
PROFILE="${1:-light}"
MODE="${2:-download}"          # download | --bundle
OUT="${3:-$ROOT/dist}"
NAME="SubCap-$PROFILE"
VERSION="${VERSION:-$(cat "$ROOT/VERSION" 2>/dev/null || echo 0.0.0)}"
KIT="$OUT/$NAME"
# 本地有 venv 就用它，CI/干净环境退回系统 python
if [ -x "$ROOT/venv/bin/python" ]; then
  PY="$ROOT/venv/bin/python"
else
  PY="$(command -v python3.13 || command -v python3.12 || command -v python3.11 || command -v python3)"
fi

case "$PROFILE" in
  light)  RES="radio music" ;;
  street) RES="radio music npc" ;;
  full)   RES="radio music npc police" ;;
  *) echo "未知 profile: $PROFILE（light / street / full）"; exit 1 ;;
esac

echo "== 打包 ${NAME}（${RES}，模式 ${MODE}）=="
rm -rf "$KIT"; mkdir -p "$KIT"/{GameSub,hud,tools,wheels,src}

# 1) 代码
cp host.py "$KIT/"
cp -R vendor/gamesub "$KIT/src/"
cp vendor/gamesub/*.dylib "$KIT/src/gamesub/" 2>/dev/null || true
cp tools/bootstrap.py tools/doctor.py tools/fake_state.py "$KIT/tools/" 2>/dev/null || true

# 2) 识别库
if [ "$MODE" = "--bundle" ]; then
  for r in $RES; do cp -R "GameSub/$r" "$KIT/GameSub/$r"; done
  cp GameSub/prepare-ready.txt "$KIT/GameSub/" 2>/dev/null || true
  "$PY" - "$KIT" $RES <<'PYEOF'
import json, sys
from pathlib import Path
kit = Path(sys.argv[1]); wanted = set(sys.argv[2:])
src = json.loads(Path('GameSub/resources.json').read_text('utf-8'))
rows, kept = [], []
for row in src['resources']:
    rid = row['id']; short = 'police' if rid.startswith('police') else rid
    if short in wanted:
        rows.append(dict(row, enabled=True)); kept.append(rid)
(kit / 'GameSub/resources.json').write_text(
    json.dumps(dict(src, resources=rows), ensure_ascii=False, indent=2), encoding='utf-8')
print('  保留资源:', ', '.join(kept))
PYEOF
else
  echo "  下载版：库不打包，由对方运行 tools/bootstrap.py 现拉"
fi

# 3) 浮层 app（字体由下载器现拉）
cp -R hud/build/SubCap.app "$KIT/hud/"
mkdir -p "$KIT/hud/fonts"

# 4) 依赖：下载版走 PyPI（几秒），--bundle 才带离线 wheel
if [ "$MODE" = "--bundle" ]; then
  echo "  导出 wheel…"
  "$PY" -m pip download -q -d "$KIT/wheels" \
    "numpy>=1.26" "scipy>=1.16" "soundfile>=0.13" "sounddevice>=0.5" \
    "srt>=3.5" "webvtt-py>=0.5" "psutil>=6" "numba" "zstandard" \
    "setuptools" "wheel" 2>/dev/null || true
else
  rmdir "$KIT/wheels" 2>/dev/null || true
fi

printf "numpy>=1.26\nscipy>=1.16\nsoundfile>=0.13\nsounddevice>=0.5\nsrt>=3.5\nwebvtt-py>=0.5\npsutil>=6\nnumba\nzstandard\n" > "$KIT/requirements.txt"

# 5) 脚本
cat > "$KIT/安装.command" <<'EOS'
#!/bin/bash
# 首次使用：装 Python 依赖（需要联网，pip 走 PyPI）
set -e
cd "$(dirname "$0")"
PY="$(command -v python3.13 || command -v python3.12 || command -v python3.11 || command -v python3)"
"$PY" -c 'import sys; assert sys.version_info >= (3,11), "需要 Python 3.11+；先执行：brew install python@3.13"'
[ -d venv ] || "$PY" -m venv venv
if [ -d wheels ]; then
  ./venv/bin/pip install -q --no-index --find-links wheels -r requirements.txt
else
  ./venv/bin/pip install -q -r requirements.txt
fi
echo
echo "依赖装好了。下一步双击「下载识别库.command」。"
read -n 1 -s -r -p "按任意键关闭…"
EOS
chmod +x "$KIT/安装.command"

cat > "$KIT/下载识别库.command" <<EOS
#!/bin/bash
cd "\$(dirname "\$0")"
[ -x venv/bin/python ] || { echo "先双击「安装.command」"; read -n 1 -s -r -p "按任意键关闭…"; exit 1; }
./venv/bin/python tools/bootstrap.py --profile $PROFILE "\$@"
read -n 1 -s -r -p "按任意键关闭…"
EOS
chmod +x "$KIT/下载识别库.command"

cat > "$KIT/启动.command" <<'EOS'
#!/bin/bash
cd "$(dirname "$0")"
KIT="$(pwd)"
[ -x venv/bin/python ] || { echo "先双击「安装.command」"; exit 1; }
[ -f GameSub/resources.json ] || { echo "还没下载识别库：双击「下载识别库.command」"; exit 1; }

# 让浮层认这个目录：宿主按脚本目录找库，浮层默认去 ~/Library/Application Support，
# 不写这一行两边就会各找各的（表现为「设置里说还没有识别库」）
CONF="$HOME/Library/Application Support/SubCap/config.json"
mkdir -p "$(dirname "$CONF")"
printf '{"dataRoot":"%s"}\n' "$KIT" > "$CONF"

mkdir -p logs
nohup ./venv/bin/python host.py --port 8766 > logs/host.log 2>&1 &
sleep 3
open hud/SubCap.app
echo "已启动：浮层在菜单栏（字幕图标）；日志 logs/host.log"
read -n 1 -s -r -p "按任意键关闭本窗口（识别继续跑）…"
EOS
chmod +x "$KIT/启动.command"

cat > "$KIT/README.txt" <<EOT
SubCap v${VERSION} —— macOS 离线声纹字幕浮层（安装包生成器版）

一、需要
  · macOS 13+，Apple Silicon（包内浮层是 arm64 构建；Intel 需自行编译）
  · 联网装 Python 依赖：Homebrew Python 3.11+  →  brew install python@3.13
  · HDMI 采集卡（或任何 macOS 认得的音频输入设备）

二、四步
  1. 双击「安装.command」        pip 装依赖（需要对 PyPI 联网，约 1 分钟）
  2. 双击「下载识别库.command」   从上游 Releases 拉识别库并校验 SHA-256
                                light 约 120 MB / street 约 220 MB / full 约 2.4 GB
  3. 双击「启动.command」        起识别（host.py）+ 开浮层（hud/SubCap.app）
                                 会把 ~/Library/Application Support/SubCap/config.json
                                 指向本目录，浮层和宿主才认同一个识别库
     首次若提示「无法打开，因为无法验证开发者」：右键 SubCap.app → 打开 → 再点「打开」
     （包内浮层是 ad-hoc 签名、未公证，系统会拦一次，只需这一次）
  4. 菜单栏字幕图标 → 设置…      先做下面「第一次校准」

三、第一次校准（设置 → 数据）
  · 采集设备：选你的采集卡，不要选麦克风
  · 获取权限：麦克风、识别库两个「获取权限」各点一次（系统会弹授权窗）
  · 字体：本包不含思源黑体（OFL 授权，体积 16 MB，由下载器/手动导入）
          「导入字体…」可一次选多个 .otf/.ttf；也可在「中文字体 / 英文字体」里
          直接指定系统里已装的字体
  · 点底栏「保存」才落盘

四、命令行校准（可选）
  ./venv/bin/python host.py --list-devices     看采集卡编号
  ./venv/bin/python host.py --device 2         看电平是否 -40 ~ -10 dB
  游戏内：对白音量 10、其余 5；主机声音输出 Linear PCM

五、库从哪来
  全部来自开源项目 liusihang/Veyra-LocalizationPlus 的 Releases，
  下载器按发布页公示的 SHA-256 逐个校验，不一致就中止。
  想加路人/警频：重新跑「下载识别库.command」并加参数 --profile street / full

六、许可
  SubCap 本体 GPL-3.0；识别层与识别库来自上游（同样 GPL-3.0）。
  不含游戏本体、游戏音频或破解内容；不绕过 DRM、不修改主机。
  思源黑体（Source Han Sans）为 Adobe 版权字体，SIL OFL 1.1 授权。
EOT

echo "== 压缩 =="
( cd "$OUT" && rm -f "$NAME.zip" && zip -qr "$NAME.zip" "$NAME" )
du -sh "$KIT" "$OUT/$NAME.zip"
echo "完成：$OUT/$NAME.zip"
