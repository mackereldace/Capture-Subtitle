# Capture Subtitle · macOS

把 [Veyra-LocalizationPlus](https://github.com/liusihang/Veyra-LocalizationPlus) 的离线音频指纹识别搬到 macOS：
**采集卡音频 → 本机指纹匹配 → 独立透明字幕浮层**，不装 Windows、不跑 Veyra、不需要联网。

> Capture Subtitle 是 [Veyra-LocalizationPlus](https://github.com/liusihang/Veyra-LocalizationPlus)（fork 自 [Veyra-NRVideo](https://github.com/Likely7/Veyra-NRVideo)）的 macOS 浮层版本，遵循上游 GPL-3.0 许可。详见[项目声明](DECLARATION.md)。

```
HDMI 采集卡 ──► host.py ──► GameSub 指纹匹配 ──► 127.0.0.1:8766/state ──► SubCap.app
```

## 特点

- **不修改游戏本体**，不碰主机，采集卡/本地音频流即可驱动
- **完全离线**：声纹匹配在本地跑，不占显卡、不需要联网
- **独立浮层**：原生 NSWindow，叠在任何播放器/采集预览上，点击穿透
- **字幕、歌词、警频卡**三类显示，排版对齐上游（思源黑体/Roboto Condensed、1920×1080 设计画布）
- 可拖动排版 + 设置面板 + 控制台，全部实时生效

## 安装（macOS 13+）

准备：`brew install python@3.13`，一块能被 macOS 认到的采集卡。

```bash
git clone --depth 1 https://github.com/<you>/<repo>.git gta6-locsync
cd gta6-locsync
python3.13 -m venv venv && ./venv/bin/pip install -r requirements.txt
./venv/bin/python tools/bootstrap.py --profile light   # 拉识别库（约 120MB，校验 SHA-256）
./hud/build.sh                                          # 编译浮层
./venv/bin/python host.py                              # 起识别
open hud/build/SubCap.app                          # 开浮层
```

库里没有的语音场景不会出字，这是刻意的：不做实时机翻，只显示**库里已有的**翻译。

## 三档配置

| profile | 首次下载 | CPU / 内存 | 内容 |
|---|---|---|---|
| `light` | 122 MB | 1 核 / 200 MB | 电台、播客、歌曲歌词 |
| `street` | 219 MB | 2.2 核 / 700 MB | 加街头路人 |
| `full` | 2.4 GB | 2.6 核 / 1.4 GB | 加百万级警频索引 |

## 目录

| 路径 | 作用 |
|---|---|
| `host.py` | 采集 → 匹配 → HTTP 状态；含离线回放、设备列举、自检 |
| `hud/` | 浮层（Swift）：字幕/歌词/警频卡、设置面板、拖动排版 |
| `panel/` | 控制台（SwiftUI）：开关、场景、采集卡选择 |
| `tools/bootstrap.py` | 从上游 Releases 拉库 + 字体，逐个校验 SHA-256 |
| `tools/make_kit.sh` | 打「发给别人」的安装包（下载版 1.1MB / 离线版） |
| `vendor/gamesub/` | 上游识别层，GPL-3.0，原样 vendored |

## 声明

本项目是 [Veyra-LocalizationPlus](https://github.com/liusihang/Veyra-LocalizationPlus) 的 macOS 构建与前端，
识别层与数据库均来自上游，遵循上游的 GPL-3.0 许可。完整说明见 [项目声明](DECLARATION.md)。

## 许可

GPL-3.0。上游代码归属见 [NOTICE](NOTICE)。本项目与 Rockstar Games 无关，
不含游戏本体、不提供破解；识别库只含指纹、字幕与元数据，不含游戏原始音频。
