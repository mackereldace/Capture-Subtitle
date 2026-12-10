#!/usr/bin/env python3
"""GTA6 本地化增强字幕 · macOS 宿主

采集卡音频 → 离线音频指纹匹配（LocalizationPlus / GameSub 四库）→ /state JSON → HUD 浮层。

不依赖 Veyra 的预览窗口，也不需要它的 VASR 二进制协议：
这里直接把 PCM 窗口喂给上游的 MultiEngine（multi.py），状态通过本地 HTTP 暴露给浮层。
"""
from __future__ import annotations

import argparse
import collections
import json
import os
import signal
import sys
import threading
import time
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

HERE = Path(__file__).resolve().parent
def data_root() -> Path:
    """数据根：app 内运行时用 ~/Library/Application Support/SubCap；否则用脚本目录。"""
    env = os.environ.get('GTA6_SUB_DATA')
    if env:
        return Path(env).expanduser()
    if os.environ.get('GTA6_SUB_BUNDLED') == '1':
        return Path.home() / 'Library' / 'Application Support' / 'SubCap'
    return HERE


ROOT = data_root()
DEFAULT_RESOURCES = ROOT / 'GameSub' / 'resources.json' 
for candidate in (HERE / 'src' / 'veyra' / 'scripts' / 'gamesub' / 'python',
                  HERE / 'src',
                  HERE / 'vendor'):
    if (candidate / 'gamesub').is_dir():
        sys.path.insert(0, str(candidate))
        break

import numpy as np  # noqa: E402


# ────────────────────────────── 设备 ──────────────────────────────

def list_devices() -> list[tuple[int, str, str, int, int]]:
    from gamesub.live import devices
    return devices()


def device_name(index) -> str:
    for i, name, host, rate, channels in list_devices():
        if i == index:
            return f'{name}（{rate} Hz / {channels}ch / {host}）'
    return str(index)


def pick_device(spec: str | None) -> int:
    devices = list_devices()
    if not devices:
        raise SystemExit('没有可用的录音设备：请确认采集卡已连接、系统已授权麦克风权限')
    if spec is None or spec == '':
        # 不猜设备：没指定就用系统默认输入
        import sounddevice as sd
        index = int(sd.default.device[0])
        print(f'[host] 未指定设备，使用系统默认输入 {index}: {device_name(index)}', flush=True)
        return index
    elif spec.lstrip('-').isdigit():
        index = int(spec)
    else:
        lowered = spec.lower()
        for i, name, host, rate, channels in devices:
            if lowered in str(name).lower():
                index = i
                break
        else:
            raise SystemExit(f'找不到名字包含 {spec!r} 的录音设备，用 --list-devices 看列表')
    print(f'[host] 采集设备 {index}: {device_name(index)}', flush=True)
    return index


# ────────────────────────────── 采集 ──────────────────────────────

class Feed:
    """sounddevice 输入流 + 环形块队列。回调里只拷贝，不做指纹/不做 SQLite。"""

    def __init__(self, device: int, cfg):
        self.device = device
        self.cfg = cfg
        self.blocks: collections.deque = collections.deque()
        self.cond = threading.Condition()
        self.stream = None
        self.rate = 0
        self.ns = 0            # 队列里的样本数
        self.seq = 0           # 累计收到的样本数
        self.epoch = 0         # 时间线断点计数
        self.last_end = 0.0
        self.drops = 0
        self.level_db = -100.0

    def start(self):
        from gamesub.audio import AudioInput
        self._input = AudioInput(self.device)
        self._input.__enter__()
        self.rate = self._input.rate
        self._input.start(self._callback)
        self.stream = self._input.stream

    def _callback(self, data, frames, time_info, status):
        from gamesub.live import capture_end_time
        begin = time.monotonic()
        end = capture_end_time(time_info, frames, self.rate, begin)
        with self.cond:
            if status or (self.last_end and abs(end - self.last_end - frames / self.rate) > .12):
                self.blocks.clear()
                self.ns = 0
                self.epoch += 1
                self.drops += 1
            self.last_end = end
            self.seq += frames
            self.blocks.append(np.array(data, dtype='float32', copy=True))
            self.ns += frames
            window = round(self.rate * self.cfg.window)
            while self.blocks and self.ns - len(self.blocks[0]) >= window:
                self.ns -= len(self.blocks[0])
                self.blocks.popleft()
            self.cond.notify()

    def take(self):
        """阻塞到攒够一个 interval 的窗口，返回 (samples, end, epoch) 或 None。"""
        c = self.cfg
        interval = round(self.rate * c.interval)
        warmup = round(self.rate * c.warmup)
        window = round(self.rate * c.window)
        with self.cond:
            self.cond.wait_for(lambda: (self.seq >= interval and self.ns >= warmup)
                               or self.epoch != self._epoch, timeout=.4)
            if self.epoch != self._epoch:
                self._epoch = self.epoch
                self._consumed = self.seq
                return 'reset', None, None
            if self.seq - self._consumed < interval or self.ns < warmup:
                return None, None, None
            parts = list(self.blocks)
            end = self.last_end
            self._consumed = self.seq
        samples = np.concatenate(parts)[-window:]
        rms = float(np.sqrt(np.mean(np.square(samples, dtype='float64')))) if samples.size else 0.0
        self.level_db = 20 * np.log10(rms) if rms > 1e-9 else -100.0
        return 'ok', samples, end

    _epoch = 0
    _consumed = 0

    def active(self):
        return bool(self.stream and self.stream.active)

    def close(self):
        try:
            self._input.__exit__(None, None, None)
        except Exception:
            pass


class FileFeed:
    """离线回放：把录音当成采集卡喂进同一条链路，用于验收与调参。"""

    def __init__(self, path: str, cfg, speed: float = 1.0):
        import soundfile as sf
        self.path, self.cfg, self.speed = path, cfg, max(0.01, speed)
        self.info = sf.info(path)
        self.rate = int(self.info.samplerate)
        self.drops = 0
        self.level_db = -100.0
        self._pos = 0

    def start(self):
        import soundfile as sf
        self._sf = sf
        self._file = sf.SoundFile(self.path)
        self._t0 = time.monotonic()

    def active(self):
        return True

    def take(self):
        c = self.cfg
        window = round(self.rate * c.window)
        interval = round(self.rate * c.interval)
        import soundfile as sf
        chunk = self._file.read(interval, dtype='float32', always_2d=True)
        if not len(chunk) or self._file.tell() >= len(self._file):
            return 'eof', None, None
        self._pos += len(chunk)
        target = self._t0 + self._pos / self.rate / self.speed
        delay = target - time.monotonic()
        if delay > 0:
            time.sleep(delay)
        # 用一个 6s 左右的回溯窗口，行为与实时采集一致
        back = max(0, self._file.tell() - window)
        self._file.seek(back)
        samples = self._file.read(window, dtype='float32', always_2d=True)
        self._file.seek(self._pos)
        rms = float(np.sqrt(np.mean(np.square(samples, dtype='float64')))) if samples.size else 0.0
        self.level_db = 20 * np.log10(rms) if rms > 1e-9 else -100.0
        return 'ok', samples, self._t0 + self._pos / self.rate / self.speed

    def close(self):
        try:
            self._file.close()
        except Exception:
            pass


# ────────────────────────────── 状态 ──────────────────────────────

PAGE = """<!doctype html><html lang="zh-CN"><meta charset="utf-8"><title>GTA6 本地化字幕</title>
<style>
html,body{margin:0;height:100%;background:#101014;color:#f4f4f4;font-family:'PingFang SC','Microsoft YaHei UI',sans-serif}
#wrap{position:absolute;inset:0;pointer-events:none}
#cap{position:absolute;left:8%;right:8%;bottom:6%;text-align:center;font-size:min(3.1vh,1.75vw);line-height:1.25;
text-shadow:0 2px 6px #000,0 0 2px #000;white-space:pre-line}
#cap .src{display:block;font-size:.78em;color:#cfd4dd;margin-top:.25em}
#cap .tag{color:#f38dbd;margin-right:.4em}
#lyric{position:absolute;left:6%;right:6%;bottom:20%;text-align:center;color:#ffe9a8;font-size:min(2.6vh,1.45vw)}
#lyric .next{opacity:.55;display:block;font-size:.85em}
#police{position:absolute;right:2.4%;top:8%;width:min(26vw,340px);font-size:min(1.75vh,1vw);text-align:left;
background:rgba(12,16,26,.62);border-left:3px solid #4da3ff;border-radius:4px;padding:.7em .8em;display:none}
#police h4{margin:0 0 .35em;font-size:1em;color:#8fc3ff;font-weight:600;letter-spacing:.02em}
#police div{white-space:pre-line;line-height:1.4}
#hud{position:absolute;left:1.4%;top:1.2%;font:11px/1.4 ui-monospace,monospace;color:#6f7684}
</style>
<div id="wrap">
  <div id="police"><h4>警频</h4><div id="pbody"></div></div>
  <div id="lyric"><span id="lnow"></span><span class="next" id="lnext"></span></div>
  <div id="cap"><div id="cline"></div><div class="src" id="csrc"></div></div>
  <div id="hud"></div>
</div>
<script>
const $=id=>document.getElementById(id);
async function tick(){
 try{
  const r=await fetch('/state',{cache:'no-store',signal:AbortSignal.timeout(900)});
  const s=await r.json(); render(s);
 }catch(e){ }
 finally{ setTimeout(tick,120); }
}
function render(s){
 const caps=s.captions||[];
 const zh=caps.map(c=>((c.label||'')+(c.zh||''))).filter(Boolean).join('\\n');
 const src=caps.map(c=>c.src||'').filter(Boolean).join('\\n');
 $('cline').textContent=zh; $('csrc').textContent=(zh&&src&&src!==zh)?src:'';
 const m=s.music||{}; $('lnow').textContent=m.line||''; $('lnext').textContent=m.next||'';
 const p=s.police&&s.police.lines&&s.police.lines.length;
 $('police').style.display=p?'block':'none'; $('pbody').textContent=p?s.police.lines.join('\\n'):'';
 $('hud').textContent=`${s.state}  ${(s.level_db??-100).toFixed(0)}dB  drops=${s.drops||0}  ${s.error||''}`;
}
tick();
</script></html>"""


class StateServer:
    def __init__(self, state: dict, host='127.0.0.1', port=8766):
        outer = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                path = self.path.partition('?')[0]
                if path == '/state':
                    body, kind = json.dumps(outer.state(), ensure_ascii=False, allow_nan=False).encode(), 'application/json'
                elif path in ('/', '/hud'):
                    body, kind = PAGE.encode(), 'text/html'
                else:
                    self.send_error(404)
                    return
                self.send_response(200)
                self.send_header('Content-Type', kind + '; charset=utf-8')
                self.send_header('Cache-Control', 'no-store')
                self.send_header('Content-Length', str(len(body)))
                self.end_headers()
                try:
                    self.wfile.write(body)
                except (BrokenPipeError, ConnectionResetError):
                    pass

            def log_message(self, *a):
                pass

        self._state = state
        self.http = ThreadingHTTPServer((host, port), Handler)
        self.http.daemon_threads = True
        threading.Thread(target=self.http.serve_forever, kwargs={'poll_interval': .1}, daemon=True).start()

    def state(self):
        try:
            return self._state()
        except Exception as exc:  # 状态函数出错不能拖死 HTTP 线程
            return {'ok': False, 'error': f'{type(exc).__name__}: {exc}'}

    def close(self):
        self.http.shutdown()
        self.http.server_close()


# ────────────────────────────── 会话 ──────────────────────────────

def _filter_manifest(path: Path, only: str | None) -> Path | None:
    """--only 时生成一份临时清单，其余资源保持不动。"""
    if not only:
        return None
    aliases = {'police': 'police_unified', 'police_unified': 'police_unified'}
    wanted = {aliases.get(w.strip(), w.strip()) for w in only.split(',') if w.strip()}
    document = json.loads(path.read_text('utf-8'))
    kept = []
    for row in document.get('resources', []):
        rid = row.get('id', '')
        row['enabled'] = aliases.get(rid, rid) in wanted
        kept.append(row)
    import tempfile
    fd, name = tempfile.mkstemp(prefix='.resources-', suffix='.json', dir=str(path.parent))
    with os.fdopen(fd, 'w', encoding='utf-8') as out:
        json.dump(dict(document, resources=kept), out, ensure_ascii=False, indent=2)
    return Path(name)


TEMP_MANIFEST_TTL = 3600


def _sweep_temp_manifests(directory: Path, keep: Path | None = None) -> None:
    """清掉上次被 kill / 异常退出留下的临时清单，别让库里越积越多。"""
    try:
        entries = list(directory.glob('.resources-*.json'))
    except OSError:
        return
    now = time.time()
    for path in entries:
        if keep is not None and path == keep:
            continue
        try:
            if now - path.stat().st_mtime > TEMP_MANIFEST_TTL:
                path.unlink()
        except OSError:
            pass


class Session:
    def __init__(self, resources, args, filtered=None):
        from gamesub.multi import MultiEngine
        from gamesub.resources import load_resources, capture_config
        self.args = args
        self.issues: list = []
        self._temp_manifest = filtered
        self.resources = load_resources(filtered or resources, args.language, issues=self.issues)
        from dataclasses import replace
        self.cfg = capture_config(self.resources)
        if args.interval:
            self.cfg = replace(self.cfg, interval=float(args.interval))
        self.engine = MultiEngine(self.resources, args.npc_mode)
        self.engine.offset = args.offset_ms / 1000.0
        self.error = ''
        self._police_caption_hold: dict = {}     # audio_id -> (caption, expires_at)
        self._police_card_hold = None            # (card, expires_at)
        self.started = time.monotonic()
        self.feed = None

    # 状态快照：给 HUD 用的稳定 JSON
    def snapshot(self):
        now = time.monotonic()
        raw = self.engine.snapshot(now)
        caps = []
        for c in raw.get('captions') or []:
            zh, src = c.get('translated_text') or '', c.get('source_text') or ''
            if self.args.captions == 'zh' and zh:
                src = ''
            elif self.args.captions == 'source':
                zh = ''
            if not (zh or src):
                continue
            channel = c.get('channel', '')
            if channel == 'music' or (c.get('source_kind') or '') == 'music':
                continue          # 歌曲走歌词栏，不要重复出现在字幕块
            label = (c.get('radio_label') or c.get('podcast_label')
                     or SOURCE_LABEL.get(channel) or SOURCE_LABEL.get(c.get('source_kind') or '', ''))
            item = {
                'channel': channel,
                'audio_id': c.get('audio_id', ''),
                'zh': zh, 'src': src,
                'speaker': c.get('speaker') or '',
                'label': label,
                'kind': c.get('source_kind') or '',
                'size': c.get('caption_size'),
                'position': c.get('caption_position'),
            }
            caps.append(item)
            if channel.startswith('police') or item['kind'] == 'police':
                # 警频播报短、字幕窗口更短，按住一段时间再放掉
                self._police_caption_hold[item['audio_id'] or item['zh']] = (item, now + POLICE_CAPTION_HOLD)
        # 已经离开引擎输出的警频字幕，继续顶一段时间
        still = {c['audio_id'] or c['zh'] for c in caps}
        for key, (item, expires) in list(self._police_caption_hold.items()):
            if key in still:
                self._police_caption_hold[key] = (item, now + POLICE_CAPTION_HOLD)
                continue
            if expires > now:
                caps.append(item)
            else:
                self._police_caption_hold.pop(key, None)

        music = raw.get('music') or {}
        line, line_src, upcoming, upcoming_src = music_lines(music)
        police = raw.get('police_status') or {}
        card = police_card(police)
        police_texts = [(c.get('label') or '警频') + (c.get('zh') or c.get('src') or '')
                        for c in caps if (c.get('channel') == 'police_unified'
                                          or (c.get('label') or '').startswith('警频'))]
        log_police(card, police.get('raw') if isinstance(police.get('raw'), dict) else police,
                   lines=police_lines(police), captions=police_texts)
        if card and card.get('state') and card.get('state') != 'clear':
            self._police_card_hold = (card, now + POLICE_CARD_HOLD)
        elif self._police_card_hold and self._police_card_hold[1] > now:
            card = self._police_card_hold[0]      # 通缉没结束但这一帧没事实，沿用上一张
        else:
            self._police_card_hold = None
            card = card if card.get('state') not in ('clear',) else {}
        return {
            'ok': not self.error,
            'state': raw.get('state', 'SEARCHING'),
            'uptime': round(now - self.started, 1),
            'level_db': round(float(getattr(self.feed, 'level_db', -100.0)), 1),
            'drops': int(getattr(self.feed, 'drops', 0)),
            'error': self.error,
            'issues': self.issues,
            'provider_error': raw.get('provider_error') or '',
            'captions': caps,
            'music': {'line': line, 'line_src': line_src, 'next': upcoming, 'next_src': upcoming_src,
                      'title': music.get('title') or '', 'artist': music.get('artist') or '',
                      'audio_id': music.get('audio_id') or '', 'raw': music},
            'police': {'lines': police_lines(police), 'card': card, 'raw': police},
            'diagnostics': raw.get('diagnostics') or {},
        }

    def run(self):
        if self.args.file:
            self.feed = FileFeed(self.args.file, self.cfg, self.args.speed)
        else:
            device = pick_device(self.args.device)
            self.feed = Feed(device, self.cfg)
        self.feed.start()
        window = round(self.feed.rate * self.cfg.window)
        print(f'[host] 输入 {self.feed.rate} Hz，窗口 {self.cfg.window:.2f}s / 步进 {self.cfg.interval:.3f}s，'
              f'资源 {[r.id for r in self.resources]}', flush=True)
        while True:
            kind, samples, end = self.feed.take()
            if kind == 'reset':
                self.engine.reset()
                continue
            if kind == 'eof':
                break
            if kind != 'ok':
                if not self.feed.active() and not isinstance(self.feed, FileFeed):
                    raise RuntimeError('音频设备已停止')
                continue
            if samples.ndim == 1:
                samples = samples[:, None]
            try:
                self.engine.submit(samples, self.feed.rate, end, 0)
            except Exception as exc:
                self.error = f'{type(exc).__name__}: {exc}'
                print(traceback.format_exc(), file=sys.stderr, flush=True)
                time.sleep(.5)

    def close(self):
        if self._temp_manifest is not None:
            try:
                self._temp_manifest.unlink()
            except OSError:
                pass
        if self.feed is not None:
            self.feed.close()
        try:
            self.engine.close()
        except Exception:
            pass


POLICE_LOG = None          # 惰性初始化：<data>/police.log
POLICE_LOG_MAX = 256 * 1024
_last_police_signature = None


LOGGING = os.environ.get('SUBCAP_LOG') == '1'      # 浮层里「记录调试日志」开关


def log_police(card: dict, raw: dict, lines=None, captions=None) -> None:
    """警频状态每次变化写一行，便于事后核对卡片为何出现/消失（仅调试日志开启时）。"""
    if not LOGGING:
        return
    global POLICE_LOG, _last_police_signature
    rows = card.get('rows') or []
    lines = [str(x) for x in (lines or []) if str(x).strip()]
    captions = [str(x) for x in (captions or []) if str(x).strip()]
    signature = (card.get('state'), card.get('visual'), card.get('intel'),
                 tuple((r.get('label'), r.get('value')) for r in rows), tuple(lines), tuple(captions))
    if signature == _last_police_signature:
        return
    _last_police_signature = signature
    if POLICE_LOG is None:
        POLICE_LOG = data_root() / 'police.log'
    try:
        if POLICE_LOG.exists() and POLICE_LOG.stat().st_size > POLICE_LOG_MAX:
            rotated = POLICE_LOG.with_suffix('.log.1')
            if rotated.exists():
                rotated.unlink()
            POLICE_LOG.rename(rotated)          # 轮转不丢：旧内容进 police.log.1
        stamp = time.strftime('%H:%M:%S')
        keys = ','.join(sorted(k for k in raw.keys() if not k.startswith('_'))) if isinstance(raw, dict) else ''
        line = f'{stamp} state={card.get("state") or "-"} visual={card.get("visual") or "-"} ' \
               f'intel={card.get("intel")} age={card.get("ageSeconds")} rows={len(rows)} keys=[{keys}]\n'
        for r in rows:
            line += f'         · {r.get("label")}: {r.get("value")}\n'
        for text in lines[:4]:
            line += f'         » {text[:120]}\n'
        for text in captions[:3]:
            line += f'         ❝ {text[:160]}\n'
        with POLICE_LOG.open('a', encoding='utf-8') as fh:
            fh.write(line)
    except Exception:
        pass


POLICE_CAPTION_HOLD = 3.5      # 警频字幕最短停留（秒）
POLICE_CARD_HOLD = 180.0   # 无新事实时的保持时间（秒）；静默期间浮层自己会降低亮度

SOURCE_LABEL = {'radio': '电台:', 'podcast': '播客:', 'npc': '路人:',
                'police': '警频:', 'police_unified': '警频:', 'music': ''}

POLICE_STAGE = {'requested': '已请求', 'ordered': '已下令', 'authorized': '已批准',
                'dispatched': '已派出', 'en_route': '前往中', 'arriving': '即将到场',
                'expected': '预计到场', 'on_scene': '已到场', 'on_scene_reported': '已到场',
                'deploying': '部署中', 'withdrawing': '撤离中', 'withdrawn': '已撤离',
                'returning': '返程', 'refueling': '补给中', 'unavailable': '不可用',
                'reported': '通报',
                'searching': '搜索中', 'pursuit': '追捕中', 'pursuing': '追捕中',
                'holding': '待命', 'clear': '已解除', 'cleared': '已解除'}
POLICE_PHASE = {'heat': '通缉：热度上升', 'heat_unknown': '通缉：热度上升',
                'wanted': '通缉中', 'pursuit': '追捕中',
                'search': '搜索中', 'clear': '通缉解除',
                'visual_lost': '失去目标', 'lost': '失去目标',
                'reported': '已报案', 'responding': '出警中',
                'unknown': '警情未知'}


def music_lines(music: dict) -> tuple[str, str, str, str]:
    """music 快照里是 cues + current_index，没有现成的 line 字段。

    返回 (当前中文, 当前原文, 下一句中文, 下一句原文)。
    """
    if not isinstance(music, dict):
        return '', '', '', ''
    cues = music.get('cues') or []
    index = music.get('current_index', -1)

    def pair(cue):
        if not cue:
            return '', ''
        return (cue.get('translation') or '').strip(), (cue.get('original') or '').strip()

    current = next((c for c in cues if c.get('index') == index), None)
    later = [c for c in cues if (c.get('index') or 0) > (index if index is not None else -1)]
    zh, en = pair(current)
    next_zh, next_en = pair(later[0] if later else None)
    if not zh and not next_zh and cues:
        next_zh, next_en = pair(cues[0])
    return zh, en, next_zh, next_en


POLICE_COLORS = {
    'black': '#1C1C1E', 'white': '#FAFAFA', 'silver': '#D2D6DE', 'grey': '#9A9EA6', 'gray': '#9A9EA6',
    'red': '#F28B86', 'dark red': '#D69594', 'bright red': '#FF9E8F', 'orange': '#F2AD71',
    'yellow': '#E8D17A', 'gold': '#DFC384', 'green': '#8FCF9A', 'blue': '#8FB4F2',
    'brown': '#C8A68A', 'beige': '#DED0B5', 'pink': '#F0A2C5', 'purple': '#C6A7EB', 'khaki': '#C8B887',
}


IDENTITY_KEYS = [('gender', '性别'), ('sex', '性别'), ('age', '年龄'),
                 ('height', '身高'), ('build', '体型'), ('race', '族裔')]
GARMENT_KEYS = [('headgear', '头部'), ('top', '上衣'), ('bottom', '裤子'), ('fullBody', '全身')]


def _police_age(raw: dict) -> int:
    """最近一次事实更新到现在多少秒（引擎与本进程同一个 monotonic 时钟）。"""
    stamps = []
    for key in ('wantedPhase', 'majorEvent', 'displayLocation', 'location', 'visual'):
        item = raw.get(key)
        if isinstance(item, dict):
            value = item.get('updatedAt')
            if isinstance(value, (int, float)):
                stamps.append(float(value))
    for item in raw.get('deployments') or []:
        if isinstance(item, dict) and isinstance(item.get('updatedAt'), (int, float)):
            stamps.append(float(item['updatedAt']))
    if not stamps:
        return -1
    return max(0, int(time.monotonic() - max(stamps)))


def _clothing_text(clothing) -> str:
    parts = []
    rows = clothing if isinstance(clothing, list) else [clothing]
    for person in rows:
        if not isinstance(person, dict):
            continue
        garments = person.get('parts') if isinstance(person.get('parts'), dict) else person
        for key, label in GARMENT_KEYS:
            item = garments.get(key) if isinstance(garments, dict) else None
            if isinstance(item, dict):
                colour = item.get('color') or item.get('colour') or ''
                desc = item.get('description') or item.get('type') or ''
                text = f'{colour}{desc}' if colour and colour not in str(desc) else str(desc)
            elif isinstance(item, str):
                text = item
            else:
                continue
            if text:
                parts.append(text)
    return ' · '.join(parts[:3])


def police_card(police: dict) -> dict:
    """浮层用的结构化警频数据（情报版）。"""
    raw = police.get('raw') if isinstance(police.get('raw'), dict) else police
    if not isinstance(raw, dict) or not raw:
        return {}
    phase = raw.get('wantedPhase') if isinstance(raw.get('wantedPhase'), dict) else {}
    state = phase.get('state') or ''
    # 与上游 HUD.md 一致：撤回不隐藏，按搜索状态显示
    labels = {'heat': '通缉中', 'wanted': '通缉中', 'heat_unknown': '通缉中',
              'pursuit': '追捕中',                 # 上游 heat→wanted 的下一步
              'search': '搜索中', 'clear': '搜索中',
              'visual_lost': '失去目标', 'lost': '失去目标',
              'reported': '已报案', 'responding': '出警中',
              'unknown': '警情未知'}
    if state == 'clear':
        state = 'search'                      # 撤回作为搜索状态显示
    state_label = labels.get(state, state)
    visual = raw.get('visual') if isinstance(raw.get('visual'), dict) else {}
    visual_state = str(visual.get('state') or '')

    rows, slots = [], {}

    vehicle = raw.get('vehicle') or raw.get('mobility')
    if isinstance(vehicle, dict):
        bits = [str(vehicle.get(k)) for k in ('color', 'colour', 'model', 'name') if vehicle.get(k)]
        plate = vehicle.get('plate')
        value = ' '.join(bits)
        if plate:
            value = f'{value} / {plate}' if value else str(plate)
        if value:
            colour = str(vehicle.get('color') or vehicle.get('colour') or '').lower()
            rows.append({'kind': 'vehicle', 'label': '载具', 'value': value,
                         'color': POLICE_COLORS.get(colour, '')})
            slots['vehicle'] = True

    identity = raw.get('identity') if isinstance(raw.get('identity'), dict) else {}
    identity_bits = [str(identity[key]) for key, _ in IDENTITY_KEYS if identity.get(key)]
    appearance = raw.get('appearance') if isinstance(raw.get('appearance'), dict) else {}
    if appearance.get('description') and not identity_bits:
        identity_bits.append(str(appearance['description']))
    if identity_bits:
        rows.append({'kind': 'suspect', 'label': '嫌犯', 'value': ' · '.join(identity_bits[:3])})
        slots['suspect'] = True

    clothing = raw.get('clothing')
    clothes = _clothing_text(clothing) if clothing else ''
    if clothes:
        rows.append({'kind': 'clothing', 'label': '衣着', 'value': clothes})
        slots['clothing'] = True

    for key in ('displayLocation', 'location', 'knownLocation'):
        loc = raw.get(key)
        if isinstance(loc, dict) and loc.get('place'):
            rows.append({'kind': 'location', 'label': '位置', 'value': str(loc['place'])})
            slots['location'] = True
            break

    deployments = [d for d in (raw.get('deployments') or []) if isinstance(d, dict)]
    if deployments:
        ground = [d for d in deployments if str(d.get('unit') or '').find('空中') < 0]
        air = [d for d in deployments if str(d.get('unit') or '').find('空中') >= 0]
        on_scene = sum(1 for d in deployments
                       if str(d.get('stage') or '') in ('on_scene', 'on_scene_reported'))
        value = f'{len(ground) or len(deployments)} 队 · 到场 {on_scene}'
        if air:
            value += f' · 空中 {len(air)}'
            slots['support'] = True
        stages = [str(d.get('stage') or 'unknown') for d in deployments]
        rows.append({'kind': 'units', 'label': '警力', 'value': value,
                     'dots': [on_scene, max(0, len(deployments) - on_scene)],
                     'stages': stages, 'air': len(air)})
        slots['units'] = True

    event = raw.get('majorEvent')
    if isinstance(event, dict) and event.get('label'):
        rows.append({'kind': 'event', 'label': '事件', 'value': str(event['label'])})
        slots['event'] = True

    if visual_state:
        slots['visual'] = True
    age = _police_age(raw)
    if age >= 0:
        slots['time'] = True

    if not state and rows:
        state = 'police'                 # 有情报但引擎没给阶段
        state_label = '警频'
    elif not state:
        return {}

    return {'state': state, 'stateLabel': state_label, 'visual': visual_state,
            'ageSeconds': age, 'intel': {'filled': len(slots), 'total': 9}, 'rows': rows[:6]}


def police_lines(police: dict) -> list[str]:
    """把 GameSub 的 police_status 压成几行可读文本。

    真实结构（实测）：wantedPhase/majorEvent/deployments/location/displayLocation/wantedStyle。
    """
    """把警频状态压成几行可读文本；键名随上游版本变化，这里做防御式提取。"""
    raw = police.get('raw') if isinstance(police.get('raw'), dict) else police
    if not isinstance(raw, dict) or not raw:
        return []
    out: list[str] = []
    phase = raw.get('wantedPhase')
    if isinstance(phase, dict) and phase.get('state'):
        out.append(POLICE_PHASE.get(phase['state'], f"通缉：{phase['state']}"))
    event = raw.get('majorEvent')
    if isinstance(event, dict) and event.get('label'):
        out.append(f"事件：{event['label']}")
    deployments = raw.get('deployments')
    if isinstance(deployments, list):
        for item in deployments[:3]:
            if not isinstance(item, dict):
                continue
            unit = item.get('unit') or '警力'
            stage = POLICE_STAGE.get(item.get('stage'), item.get('stage') or '')
            out.append(f"{unit}：{stage}" if stage else str(unit))
    for key in ('displayLocation', 'location', 'knownLocation'):
        loc = raw.get(key)
        if isinstance(loc, dict) and loc.get('place'):
            out.append(f"位置：{loc['place']}")
            break
    style = raw.get('wantedStyle')
    if isinstance(style, dict) and style.get('traitsKnown'):
        out.append('特征：已确认')
    return out[:6]


def _watch_parent() -> None:
    """打包成 app 时，父进程（浮层）退出后自己也退出，避免孤儿进程占着 8766。"""
    own = os.getppid()
    while True:
        time.sleep(2)
        if os.getppid() != own:
            os._exit(0)


def _open_session(args) -> Session:
    """--only 的临时清单在这里统一收尾：建不起来就地删，建成了交给 Session.close。"""
    manifest = _filter_manifest(Path(args.resources), args.only)
    _sweep_temp_manifests(Path(args.resources).parent, keep=manifest)
    try:
        return Session(Path(args.resources), args, filtered=manifest)
    except BaseException:
        if manifest is not None:
            manifest.unlink(missing_ok=True)
        raise


def main(argv=None):
    p = argparse.ArgumentParser(prog='gta6-sub-host', description='采集卡音频 → 离线指纹匹配 → 字幕状态服务')
    p.add_argument('--resources', default=str(DEFAULT_RESOURCES))
    p.add_argument('--device', default=None, help='录音设备编号或名字片段；缺省自动找采集卡')
    p.add_argument('--file', default=None, help='离线回放一个录音文件（验收/调参）')
    p.add_argument('--speed', type=float, default=1.0, help='回放倍速')
    p.add_argument('--language', default='zh-Hans', choices=('zh-Hans', 'zh-Hant'))
    p.add_argument('--captions', default='bilingual', choices=('bilingual', 'zh', 'source'))
    p.add_argument('--npc-mode', default='precision', choices=('precision', 'completion'))
    p.add_argument('--only', default=None,
                   help='只启用部分资源，逗号分隔：radio,music,npc,police（省 CPU / 专攻一类声音）')
    p.add_argument('--interval', type=float, default=None,
                   help='采集步进秒数（默认由资源决定：有 NPC 时 0.125，否则 0.5）；放大会省 CPU')
    p.add_argument('--offset-ms', type=int, default=0, help='字幕提前量，正值提前')
    p.add_argument('--host', default='127.0.0.1')
    p.add_argument('--port', type=int, default=8766)
    p.add_argument('--json', action='store_true', help='把状态按 NDJSON 打到 stdout')
    p.add_argument('--list-devices', action='store_true')
    p.add_argument('--download', nargs='?', const='light', default=None,
                   choices=('light', 'street', 'full'), help='下载/补齐识别库后退出')
    p.add_argument('--proxy', default=None)
    p.add_argument('--selftest', action='store_true', help='只验证资源/原生库/引擎可用')
    args = p.parse_args(argv)

    if args.download:
        sys.path.insert(0, str(HERE / 'tools'))
        import bootstrap
        os.environ.setdefault('GTA6_SUB_DATA', str(ROOT))
        return bootstrap.main(['--profile', args.download] + (['--proxy', args.proxy] if args.proxy else []))

    if args.list_devices:
        for index, name, host, rate, channels in list_devices():
            print(f'{index}\t{rate} Hz\t{channels}ch\t{host}\t{name}')
        return 0

    if args.selftest:
        s = _open_session(args)
        n = sum(len(r.__dict__) for r in s.resources)
        print(json.dumps({'resources': [{'id': r.id, 'backend': r.backend, 'priority': r.priority}
                                        for r in s.resources],
                          'window': s.cfg.window, 'interval': s.cfg.interval}, ensure_ascii=False))
        s.close()
        return 0

    if os.environ.get('GTA6_SUB_PARENT_WATCH') == '1':
        threading.Thread(target=_watch_parent, daemon=True).start()

    s = _open_session(args)
    server = StateServer(s.snapshot, args.host, args.port)
    print(f'[host] 状态：http://{args.host}:{server.http.server_port}/state   浏览视图：http://{args.host}:{server.http.server_port}/', flush=True)

    stop = threading.Event()

    def shutdown(*_):
        stop.set()
        s.close()
        server.close()
        raise SystemExit(0)

    signal.signal(signal.SIGINT, shutdown)
    signal.signal(signal.SIGTERM, shutdown)

    def pump():
        last = None
        while not stop.is_set():
            time.sleep(.1)
            if not args.json:
                continue
            try:
                state = s.snapshot()
            except Exception:
                continue
            line = json.dumps({'state': state['state'], 'captions': state['captions'],
                               'level_db': state['level_db']}, ensure_ascii=False)
            if line != last:
                last = line
                print(line, flush=True)

    threading.Thread(target=pump, daemon=True).start()
    try:
        s.run()
    except SystemExit:
        raise
    except Exception as exc:
        print(f'[host] 致命错误：{type(exc).__name__}: {exc}', file=sys.stderr, flush=True)
        s.error = f'{type(exc).__name__}: {exc}'
        return 1
    finally:
        s.close()
        server.close()
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
