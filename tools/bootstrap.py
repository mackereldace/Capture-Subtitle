#!/usr/bin/env python3
"""GTA6 本地化字幕 · 下载器

体积只有几 MB：识别库和源码都从 GitHub 现拉，避免打包 6 GB。

    ./venv/bin/python tools/bootstrap.py --profile light     # 电台+歌曲（约 110MB）
    ./venv/bin/python tools/bootstrap.py --profile street    # 加路人（约 210MB）
    ./venv/bin/python tools/bootstrap.py --profile full      # 加警频（约 2.2GB，还原后 6GB）

依赖先装好：pip install -r requirements.txt
"""
from __future__ import annotations

import argparse
import hashlib
import json
import shutil
import subprocess
import sys
import zipfile
from pathlib import Path

def _root() -> Path:
    import os
    return Path(os.environ.get("GTA6_SUB_DATA") or (Path(__file__).resolve().parent.parent))


ROOT = _root()
GAMESUB = ROOT / "GameSub"

REPO = "liusihang/Veyra-LocalizationPlus"
TAG = "localizationplus-db-2026.12.06"
BASE = f"https://github.com/{REPO}/releases/download/{TAG}"

# 发布页公示的 SHA-256，下载后必须一致
ASSETS = {
    "radio": ("LocalizationPlus-Database-Radio-2026.12.06.zip",
              "bd0354ce552fdc9053495444c6113f36e3a080a5c6e79662582a5a1c473e438b", 44),
    "music": ("LocalizationPlus-Database-Music-2026.12.06.zip",
              "e04c5b6254ad743846d8767e59cca77c48e2b98f21c66d6bc64d442603254269", 62),
    "npc":   ("LocalizationPlus-Database-NPC-2026.12.06.zip",
              "ffcb9cbd7f3548f1867c866df3267e8767f571e00419bdf1a84a4483625679d1", 97),
    "police": ("LocalizationPlus-Database-Police-2026.12.06.zip",
               "f2f26763232c27f572bf8f919bece4caed56fe0682bb09cfff35d0f391a97f3a", 2115),
}

FONT_TAG = "main"
FONT_BASE = f"https://raw.githubusercontent.com/{REPO}/{FONT_TAG}/qml/Veyra/overlay/fonts"
FONTS = {
    "SourceHanSansSC-Regular.otf":
        "f1d8611151880c6c336aabeac4640ef434fa13cbfbf1ffe82d0a71b2a5637256",
    "RobotoCondensed-Regular.ttf":
        "5d4b57bbd49d25520cbd6f9be56053be85a050149e4f41f5ba47cb1463314086",
}

PROFILES = {
    "light": ["radio", "music"],
    "street": ["radio", "music", "npc"],
    "full": ["radio", "music", "npc", "police"],
}

MANIFEST = {
    "version": 1,
    "resources": [
        {"id": "radio", "enabled": True, "revision": "2026-12-04-compact-v1", "backend": "compact",
         "priority": 10, "database": "radio/tracks.sqlite",
         "subtitles": {"zh-Hans": "radio/subtitles.zh-Hans.sqlite",
                       "zh-Hant": "radio/subtitles.zh-Hant.sqlite",
                       "default": "radio/subtitles.zh-Hans.sqlite"},
         "config": "radio/engine.json", "index": "radio/postings.index.json"},
        {"id": "npc", "enabled": True, "revision": "2026-12-05-street-dogwalker-v5-packed-v1",
         "backend": "compact", "priority": 20, "database": "npc/fingerprints.sqlite",
         "subtitles": {"zh-Hans": "npc/subtitles.zh-Hans.sqlite",
                       "default": "npc/subtitles.zh-Hans.sqlite"},
         "config": "npc/engine.json", "conversations": "npc/conversations.json",
         "index": "npc/npc.postings.index.json"},
        {"id": "music", "revision": "2026-12-05-csv-polish-v2-zh-Hans-zh-Hant", "enabled": True,
         "backend": "compact", "database": "music/tracks.sqlite",
         "subtitles": {"zh-Hans": "music/subtitles.zh-Hans.sqlite",
                       "zh-Hant": "music/subtitles.zh-Hant.sqlite",
                       "default": "music/subtitles.zh-Hans.sqlite"},
         "config": "music/engine.json", "priority": 15, "index": "music/postings.index.json"},
        {"id": "police_unified", "backend": "police_unified", "priority": 30, "enabled": True,
         "database": "police/unified.tracks.sqlite", "index": "police/unified.postings.index.json",
         "track_index": "police/unified.track-postings.index.json",
         "templates": "police/unified.dct.templates.json",
         "spectral_templates": "police/unified.spectral.templates.json",
         "subtitles": {"zh-Hans": "police/unified.subtitles.zh-Hans.sqlite",
                       "default": "police/unified.subtitles.zh-Hans.sqlite"},
         "config": "police/unified.engine.json", "police_metadata": "police/police-metadata.sqlite",
         "revision": "abdf3f68be1a23edb69e81da50a23232a8a8ffedee2fe5e638525229b8ddb3f2"},
    ],
}


def say(msg: str) -> None:
    print(msg, flush=True)


def human(n: float) -> str:
    return f"{n/1048576:.0f} MB" if n > 1048576 else f"{n/1024:.0f} KB"


def sha256(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def download(url: str, dest: Path, expect: str, expect_mb: int, proxy: str | None) -> None:
    if dest.exists() and dest.stat().st_size > 1024 and sha256(dest) == expect:
        say(f"  已存在且校验通过：{dest.name}")
        return
    tmp = dest.with_suffix(dest.suffix + ".part")
    cmd = ["curl", "-L", "--fail", "--retry", "5", "--retry-all-errors", "-C", "-",
           "--progress-bar", "-o", str(tmp)]
    if proxy:
        cmd += ["-x", proxy]
    cmd.append(url)
    say(f"  下载 {dest.name}（约 {expect_mb} MB）…")
    if subprocess.call(cmd) != 0:
        raise SystemExit(f"下载失败：{url}\n（网络问题可加 --proxy http://127.0.0.1:7890）")
    got = sha256(tmp)
    if got != expect:
        tmp.unlink(missing_ok=True)
        raise SystemExit(f"校验不一致：{dest.name}\n  期望 {expect}\n  实际 {got}")
    tmp.replace(dest)


def extract(zip_path: Path) -> None:
    GAMESUB.mkdir(parents=True, exist_ok=True)
    with zipfile.ZipFile(zip_path) as zf:
        names = zf.namelist()
        prefix = "GameSub/" if all(n.startswith("GameSub/") for n in names) else ""
        for member in names:
            target = GAMESUB / member[len(prefix):]
            if member.endswith("/"):
                target.mkdir(parents=True, exist_ok=True)
                continue
            target.parent.mkdir(parents=True, exist_ok=True)
            with zf.open(member) as src, target.open("wb") as dst:
                shutil.copyfileobj(src, dst)
    # 警频包把资源藏在 .distribution，需要搬到根目录
    nested = GAMESUB / "GameSub"
    if nested.is_dir():
        for item in nested.iterdir():
            shutil.move(str(item), str(GAMESUB / item.name))
        nested.rmdir()


def fetch_fonts(proxy: str | None) -> None:
    """字体也在上游仓库里，一并现拉，省掉 17 MB 包体。"""
    target = ROOT / "hud" / "fonts"
    target.mkdir(parents=True, exist_ok=True)
    for name, digest in FONTS.items():
        dest = target / name
        if dest.exists() and sha256(dest) == digest:
            continue
        url = f"{FONT_BASE}/{name}"
        tmp = dest.with_suffix(dest.suffix + ".part")
        cmd = ["curl", "-L", "--fail", "--retry", "3", "-o", str(tmp)]
        if proxy:
            cmd += ["-x", proxy]
        cmd.append(url)
        say(f"  下载字体 {name} …")
        if subprocess.call(cmd) != 0 or sha256(tmp) != digest:
            tmp.unlink(missing_ok=True)
            say(f"  ! 字体下载失败，浮层会退回系统字体：{name}")
            continue
        tmp.replace(dest)


def write_manifest(profile: str) -> None:
    chosen = set(PROFILES[profile])
    rows = []
    for row in MANIFEST["resources"]:
        short = "police" if row["id"].startswith("police") else row["id"]
        row = dict(row, enabled=short in chosen)
        rows.append(row)
    (GAMESUB / "resources.json").write_text(
        json.dumps(dict(MANIFEST, resources=rows), ensure_ascii=False, indent=2), encoding="utf-8")


def prepare_police() -> None:
    if (GAMESUB / "prepare-ready.txt").exists():
        say("  警频资源已还原过，跳过")
        return
    say("  还原警频资源（解压 + 重建索引，几分钟，需要 ≥12 GB 空闲）…")
    env = dict(PYTHONPATH=str(ROOT / "src"))
    rc = subprocess.call([sys.executable, "-m", "gamesub.prepare_resources", str(GAMESUB)], env=env)
    if rc != 0:
        raise SystemExit("警频资源还原失败：确认 GameSub/.distribution 存在且磁盘够大")


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description="下载 GTA6 字幕识别库")
    ap.add_argument("--profile", default="light", choices=sorted(PROFILES))
    ap.add_argument("--proxy", default=None, help="例如 http://127.0.0.1:7890")
    ap.add_argument("--keep-zip", action="store_true", help="下载的 zip 留在 downloads/ 里")
    args = ap.parse_args(argv)

    global ROOT, GAMESUB
    ROOT = _root(); GAMESUB = ROOT / "GameSub"
    wanted = PROFILES[args.profile]
    total = sum(ASSETS[name][2] for name in wanted)
    say(f"配置：{args.profile} → {', '.join(wanted)}（下载约 {total} MB）")

    cache = ROOT / "downloads"
    cache.mkdir(exist_ok=True)
    for name in wanted:
        filename, digest, mb = ASSETS[name]
        dest = cache / filename
        download(f"{BASE}/{filename}", dest, digest, mb, args.proxy)
        extract(dest)
        if not args.keep_zip:
            dest.unlink(missing_ok=True)

    fetch_fonts(args.proxy)

    if "police" in wanted:
        prepare_police()

    write_manifest(args.profile)
    say("\n完成。启动：")
    say("  ./venv/bin/python host.py            # 识别")
    say("  open hud/build/SubCap.app              # 浮层")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
