#!/usr/bin/env python3
"""假状态服务：给浮层做视觉验收，不跑识别引擎。
   ./tools/fake_state.py [port]    然后 hud/run.sh start
"""
import json
import sys
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1]) if len(sys.argv) > 1 else 8799

SAMPLE = {
    "ok": True, "state": "LOCKED", "uptime": 12.0, "level_db": -28.4, "drops": 0,
    "error": "", "issues": [], "provider_error": "",
    "captions": [{
        "channel": "radio", "audio_id": "radio:VF_Radio_Chakra", "zh": "各位听众晚上好，这里是维斯塔电台。",
        "src": "Good evening, Leonida. You're listening to Vesta Radio.",
        "speaker": "DJ", "label": "电台:", "kind": "radio", "size": 1, "position": 0,
    }],
    "music": {"line": "And the city lights don't fade for us", "next": "we keep driving till the morning comes",
              "title": "Neon Overdrive", "artist": "The Vice Collective"},
    "police": {"lines": ["单位 7-Adam-12 · 追捕中", "车辆：黑色 Infernus / 无牌", "位置：Vice Beach 南向 3 号出口", "支援：空中 1 号已升起"], "raw": {}},
    "diagnostics": {},
}


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        body = json.dumps(SAMPLE, ensure_ascii=False).encode()
        self.send_response(200)
        self.send_header('Content-Type', 'application/json; charset=utf-8')
        self.send_header('Content-Length', str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *a):
        pass


print(f'fake state on http://127.0.0.1:{PORT}/state', flush=True)
ThreadingHTTPServer(('127.0.0.1', PORT), Handler).serve_forever()
