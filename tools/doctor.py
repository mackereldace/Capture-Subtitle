#!/usr/bin/env python3
"""体检：确认这套东西现在能不能出字幕。用法：./start.sh doctor"""
import json
import os
import socket
import sqlite3
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
OK, BAD, WARN = '\033[32m✓\033[0m', '\033[31m✗\033[0m', '\033[33m!\033[0m'
problems = 0


def say(mark, title, detail=''):
    global problems
    if mark is BAD:
        problems += 1
    print(f'  {mark} {title}' + (f'  {detail}' if detail else ''))


print('环境')
say(OK if (ROOT / 'venv/bin/python').exists() else BAD, 'Python 环境', str(ROOT / 'venv'))
dylibs = list((ROOT / 'src/veyra/scripts/gamesub/python/gamesub').glob('*.dylib'))
say(OK if len(dylibs) >= 2 else WARN, '原生识别库', ', '.join(d.name for d in dylibs) or '缺（会退到纯 Python，慢）')

print('数据')
manifest = ROOT / 'GameSub/resources.json'
if not manifest.exists():
    say(BAD, '资源清单', '缺 GameSub/resources.json')
else:
    rows = json.loads(manifest.read_text('utf-8'))['resources']
    say(OK, '资源清单', f'{len(rows)} 项：' + ', '.join(r["id"] for r in rows))
    for row in rows:
        db = ROOT / 'GameSub' / row['database']
        if not db.exists():
            say(BAD, f'  {row["id"]} 数据库', f'缺 {row["database"]}')
            continue
        try:
            with sqlite3.connect(db.as_uri() + '?mode=ro', uri=True) as conn:
                n = conn.execute('select count(*) from tracks').fetchone()[0]
            extra = ''
            if row.get('police_metadata'):
                meta = ROOT / 'GameSub' / row['police_metadata']
                extra = f'，情报库 {meta.stat().st_size // 1048576} MB' if meta.exists() else '，情报库缺'
            say(OK, f'  {row["id"]} 数据库', f'{n} 条轨{extra}')
        except Exception as exc:
            say(BAD, f'  {row["id"]} 数据库', f'{type(exc).__name__}: {exc}')
    say(OK if (ROOT / 'GameSub/prepare-ready.txt').exists() else BAD, '警频资源已还原',
        'prepare-ready.txt' if (ROOT / 'GameSub/prepare-ready.txt').exists() else '缺：跑 install.sh')

print('采集卡')
try:
    out = subprocess.run(['./venv/bin/python', 'host.py', '--list-devices'], cwd=ROOT,
                         capture_output=True, text=True, timeout=30).stdout
    card = [line for line in out.splitlines() if 'SAV2503' in line]
    say(OK if card else BAD, 'SAV2503 Audio', card[0] if card else '没找到（检查 HDMI 采集卡）')
    if card:
        print('    设备号会随重启变化，所以用名字启动：./start.sh SAV2503')
except Exception as exc:
    say(BAD, '设备枚举', f'{type(exc).__name__}: {exc}')

print('运行状态')
for port in (8766, 8767):
    try:
        with socket.create_connection(('127.0.0.1', port), timeout=0.5):
            say(OK, f'端口 {port}', '已被 host 占用（正常）')
    except OSError:
        say(WARN, f'端口 {port}', '空闲（host 没在跑）')
try:
    import urllib.request
    with urllib.request.urlopen('http://127.0.0.1:8766/state', timeout=1) as r:
        state = json.load(r)
    level = state['level_db']
    say(OK if level > -70 else WARN, '当前电平', f'{level:.0f} dB' + ('' if level > -70 else '（没声音：游戏没开或 HDMI 静音）'))
    counts = {k.removesuffix('_unified'): v.get('processed', 0) for k, v in state['diagnostics'].items()}
    say(OK, '已处理窗口', json.dumps(counts, ensure_ascii=False))
except Exception:
    say(WARN, '宿主未运行', '先 ./start.sh')

hud = subprocess.run(['pgrep', '-f', 'MacOS/SubCap'], capture_output=True).returncode == 0
say(OK if hud else WARN, '字幕浮层', '在跑' if hud else '没跑（./hud/run.sh start）')

print()
print('体检通过，可以直接用。' if problems == 0 else f'有 {problems} 项必检不过，按上面 ✗ 处理。')
sys.exit(1 if problems else 0)
