#!/bin/bash
# 一键起停：识别宿主（按进程拆开，绕开 GIL）+ 透明字幕浮层
#
#   ./start.sh              默认：8766=电台/歌曲/路人，8767=警频（两个进程，各占一个 GIL）
#   ./start.sh SAV2503      指定采集卡（名字片段或设备号；设备号重启后会变，建议用名字）
#   SINGLE=1 ./start.sh     单进程跑四库（省内存，警频吞吐掉到 ~2 Hz）
#   SCENE=radio,music ./start.sh   只认某几类声音（单进程，最省 CPU）
#   SCENE=police ./start.sh        只认警频
#   ./start.sh stop|status|restart|devices|doctor
DIR="$(cd "$(dirname "$0")" && pwd)"
cd "$DIR"
P_MAIN="${P_MAIN:-8766}"
P_POLICE="${P_POLICE:-8767}"
LOG="$DIR/logs/host.log"
mkdir -p logs

hosts_running() { pgrep -f "python.*host.py" | wc -l | tr -d ' '; }

start() {
  local dev=()
  [ -n "${1:-}" ] && dev=(--device "$1")
  [ "$(hosts_running)" != "0" ] && { echo "已有 host 在跑（先 ./start.sh stop）"; return 0; }

  if [ -n "${SCENE:-}" ]; then
    nohup ./venv/bin/python host.py --port "$P_MAIN" --only "$SCENE" "${dev[@]}" > "$LOG" 2>&1 &
    sleep 3
    [ "$(hosts_running)" = "0" ] && { echo "启动失败，看 logs/host.log："; tail -20 "$LOG"; return 1; }
    ./hud/run.sh start "$P_MAIN"
    echo; echo "场景 ${SCENE}  识别 http://127.0.0.1:$P_MAIN/state"
    echo "状态页：open http://127.0.0.1:$P_MAIN/"
    return 0
  fi

  if [ "${SINGLE:-0}" = "1" ]; then
    nohup ./venv/bin/python host.py --port "$P_MAIN" "${dev[@]}" > "$LOG" 2>&1 &
    sleep 3
    [ "$(hosts_running)" = "0" ] && { echo "启动失败，看 logs/host.log："; tail -20 "$LOG"; return 1; }
    ./hud/run.sh start "$P_MAIN"
  else
    nohup ./venv/bin/python host.py --port "$P_MAIN" --only radio,music,npc "${dev[@]}" > "$LOG" 2>&1 &
    nohup ./venv/bin/python host.py --port "$P_POLICE" --only police "${dev[@]}" > "$DIR/logs/police.log" 2>&1 &
    sleep 4
    [ "$(hosts_running)" = "0" ] && { echo "启动失败，看 logs/"; tail -20 "$LOG"; return 1; }
    ./hud/run.sh start "$P_MAIN,$P_POLICE"
  fi

  echo
  echo "识别：http://127.0.0.1:$P_MAIN/state   ${SINGLE:+}"
  [ "${SINGLE:-0}" = "1" ] || echo "警频：http://127.0.0.1:$P_POLICE/state"
  echo "状态页（浏览器/OBS 浏览器源）：open http://127.0.0.1:$P_MAIN/"
}

case "${1:-start}" in
  start)   start "${2:-}" ;;
  stop)
           if ! pgrep -f "host.py" >/dev/null; then
             echo "host 本来没在跑"
           else
             pkill -TERM -f "host.py" 2>/dev/null
             # 警频进程关闭 2 GB 情报库要一两秒，等它自己退；超时才强杀
             for _ in $(seq 1 20); do pgrep -f "host.py" >/dev/null || break; sleep 0.5; done
             if pgrep -f "host.py" >/dev/null; then
               pkill -KILL -f "host.py" 2>/dev/null; echo "host 已强制停止"
             else
               echo "host 已停止"
             fi
           fi
           ./hud/run.sh stop ;;
  status)
           echo "host 进程数：$(hosts_running)"
           for port in "$P_MAIN" "$P_POLICE"; do
             printf '  %s → ' "$port"
             curl -s --max-time 1 "http://127.0.0.1:$port/state" \
               | ./venv/bin/python -c "import json,sys
try:
  d=json.load(sys.stdin)
  print(d['state'], '%.0fdB'%d['level_db'], {k.removesuffix('_unified'):v['processed'] for k,v in d['diagnostics'].items()})
except Exception: print('无响应')"
           done
           ./hud/run.sh status ;;
  restart) stop_host_only=1; pkill -TERM -f "host.py" 2>/dev/null; sleep 2; start "${2:-}" ;;
  devices) ./venv/bin/python host.py --list-devices ;;
  doctor)  ./venv/bin/python tools/doctor.py ;;
  *)       start "$1" ;;
esac
