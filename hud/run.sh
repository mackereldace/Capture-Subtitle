#!/bin/bash
# 字幕浮层的启动/停止/状态
#   ./hud/run.sh start [端口]    默认 8766
#   ./hud/run.sh stop|status|restart
DIR="$(cd "$(dirname "$0")" && pwd)"
APP="$DIR/build/SubCap.app/Contents/MacOS/SubCap"
PORT="${2:-8766}"

start() {
  pkill -f "MacOS/SubCap" 2>/dev/null
  for _ in $(seq 1 20); do pgrep -f "MacOS/SubCap" >/dev/null || break; sleep 0.2; done
  pgrep -f "MacOS/SubCap" >/dev/null && pkill -KILL -f "MacOS/SubCap" 2>/dev/null
  sleep 0.3
  [ -x "$APP" ] || { echo "还没构建：先跑 $DIR/build.sh"; exit 1; }
  nohup "$APP" "$PORT" > "$DIR/hud.log" 2>&1 &
  sleep 0.8
  pgrep -f "MacOS/SubCap" >/dev/null && echo "字幕浮层已启动（菜单栏有个「字」）端口 $PORT" \
    || { echo "启动失败："; tail -5 "$DIR/hud.log"; exit 1; }
}

case "${1:-start}" in
  start) start "$@" ;;
  stop) pkill -f "MacOS/SubCap" 2>/dev/null && echo "已停止" || echo "本来没在跑" ;;
  status) pgrep -f "MacOS/SubCap" >/dev/null && echo "运行中" || echo "未运行" ;;
  restart) pkill -f "MacOS/SubCap" 2>/dev/null; sleep 0.4; start "$@" ;;
  *) echo "用法: $0 start [端口]|stop|status|restart" ;;
esac
