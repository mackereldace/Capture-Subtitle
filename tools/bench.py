#!/usr/bin/env python3
"""吞吐基准：起 host → 采样 /state → 报每路实际处理频率。"""
import json, os, signal, subprocess, sys, time, urllib.request

RUNS = [
    ("全四库 interval=0.125", ["--interval", "0.125"]),
    ("全四库 interval=0.25",  ["--interval", "0.25"]),
    ("仅 police",             ["--interval", "0.25", "--only", "police"]),
    ("radio+music+npc",       ["--interval", "0.25", "--only", "radio,music,npc"]),
]
SECONDS = float(os.environ.get("SECONDS", "20"))

def probe(port):
    with urllib.request.urlopen(f"http://127.0.0.1:{port}/state", timeout=2) as r:
        return json.load(r)

for label, extra in RUNS:
    port = "8788"
    proc = subprocess.Popen(["./venv/bin/python", "host.py", "--device", "1", "--port", port, *extra],
                            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    time.sleep(6)
    try:
        a = probe(port); t0 = time.time()
        cpu0 = subprocess.run(["ps", "-o", "%cpu=", "-p", str(proc.pid)], capture_output=True, text=True).stdout.strip()
        time.sleep(SECONDS)
        b = probe(port); dt = time.time() - t0
        cpu = subprocess.run(["ps", "-o", "%cpu=,rss=", "-p", str(proc.pid)], capture_output=True, text=True).stdout.split()
        rows = []
        for k, v in b["diagnostics"].items():
            n0 = a["diagnostics"].get(k, {}).get("processed", 0)
            rows.append(f"{k}={(v.get('processed',0)-n0)/dt:.2f}Hz(替换{v.get('replaced',0)})")
        print(f"{label:26} cpu={cpu[0] if cpu else '?'}% rss={int(cpu[1])//1024 if len(cpu)>1 else '?'}MB  " + "  ".join(rows))
    finally:
        proc.send_signal(signal.SIGTERM); proc.wait(timeout=10)
