# SubCap

**macOS 上的离线声纹字幕浮层。** 采集卡或系统音频进，本机指纹匹配，原生透明浮层出字幕——不联网、不改游戏、不需要 Windows。

[![License: GPL-3.0](https://img.shields.io/badge/license-GPL--3.0-blue.svg)](LICENSE)
[![Latest release](https://img.shields.io/github/v/release/mackereldace/Capture-Subtitle?label=release)](https://github.com/mackereldace/Capture-Subtitle/releases/latest)

![警频卡](docs/screenshots/police-card.jpg)

## 它做什么

把 [Veyra-LocalizationPlus](https://github.com/liusihang/Veyra-LocalizationPlus) 的离线音频指纹识别搬到 macOS：

```
采集卡 / 系统音频 ──► SubCapHost ──► 本机指纹匹配 ──► 127.0.0.1:8766/state ──► 透明浮层
```

- **电台 / 播客**：逐句中英双语字幕，带来源标签
- **歌曲歌词**：滚动三行，当前句高亮，可放左右两侧
- **街头路人**：路人对白，前缀淡黄色
- **警频情报**：通缉状态、出警单位、载具、位置、嫌犯外貌与衣着

识别全程在本机完成，除下载识别库外不联网。

## 效果

| 电台字幕 | 歌词 |
|---|---|
| ![字幕](docs/screenshots/subtitles.jpg) | ![歌词](docs/screenshots/lyrics.jpg) |

## 安装

### 方式一：下载应用（推荐）

1. 从 [Releases](https://github.com/mackereldace/Capture-Subtitle/releases/latest) 下载 `SubCap-app.zip`
2. 解压后把 `SubCap.app` 拖进「应用程序」
3. 首次打开：右键 → 打开（应用未做公证，系统会拦一次）
4. 首次启动会提示下载识别库（电台 + 歌曲约 120 MB），下载完自动开始识别

### 方式二：从源码构建

```bash
git clone https://github.com/mackereldace/Capture-Subtitle
cd Capture-Subtitle
brew install portaudio cmake
python3.13 -m venv venv && ./venv/bin/pip install -r requirements.txt
./venv/bin/python tools/bootstrap.py --profile light   # 拉识别库与字体
./hud/build.sh && ./panel/build.sh                     # 编译浮层与控制台
./venv/bin/python host.py                              # 起识别
open hud/build/SubCap.app                              # 开浮层
```

`./tools/build_app.sh` 可以打成单个 `dist/SubCap.app`（含 PyInstaller 封装的识别宿主）。

## 识别库

| profile | 首次下载 | 内容 | CPU / 内存 |
|---|---|---|---|
| `light` | 122 MB | 电台、播客、歌曲 | 1 核 / 200 MB |
| `street` | 219 MB | 加街头路人 | 2.2 核 / 700 MB |
| `full` | 2.4 GB | 加百万级警频索引（还原后约 6 GB） | 2.6 核 / 1.4 GB |

库里没有的语音不会出字——本项目**不做实时机翻**，只显示识别库中已有的翻译。

## 设置要点

菜单栏 **字** → 设置…

- **音频输入**：先在这里选采集卡。插着麦克风时不要选错设备
- **识别库位置**：默认在 `~/Library/Application Support/SubCap`，可以指到外置盘
- **字幕 / 歌词 · 警频**：字号、位置、描边、行距、缩放，改完立刻在浮层上生效
- **布局**：多显示器选择，拖动模式下手动摆放三块内容
- 改动只在点「保存」后落盘，关窗口会提示未保存

## 许可与声明

本项目是 [Veyra-LocalizationPlus](https://github.com/liusihang/Veyra-LocalizationPlus)（fork 自 [Veyra-NRVideo](https://github.com/Likely7/Veyra-NRVideo)）的 macOS 封装，识别层与识别库均来自上游，遵循 **GPL-3.0**。

- 不含游戏本体、游戏音频或任何破解内容
- 不绕过 DRM、不修改主机与游戏进程
- 与 Rockstar Games、Take-Two Interactive 无关联

完整说明见 [项目声明](DECLARATION.md)，开发约定见 [项目纪律](PROJECT_RULES.md)。
