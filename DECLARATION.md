# 项目声明

## 一、我们是什么

本项目是 **[liusihang/Veyra-LocalizationPlus](https://github.com/liusihang/Veyra-LocalizationPlus)** 的 **macOS 浮层版本**。

- 上游（fork 自 [Likely7/Veyra-NRVideo](https://github.com/Likely7/Veyra-NRVideo)）提供识别引擎 `scripts/gamesub/python` 与离线识别库
- 我们做的只有 macOS 这一侧：音频采集进程、原生透明浮层、设置面板、识别库下载器
- 识别层与识别库**原样使用，未做算法改造**；字幕与翻译内容的版权归上游及其贡献者

## 二、许可

| 对象 | 许可 | 说明 |
|---|---|---|
| 上游识别层 `vendor/gamesub` | **GPL-3.0** | 原样引入，随附 `LICENSE-GPL-3.0.txt` |
| 本项目代码 | **GPL-3.0** | 与 GPL 代码组合分发，采用同一许可 |
| 识别数据库 | 上游发布 | 不随本仓库分发，由下载器从上游 Releases 获取并校验 SHA-256 |
| 思源黑体 / Roboto | OFL 1.1 / Apache 2.0 | 运行时获取，不打包进仓库 |

再分发本项目（含修改版）请遵守 GPL-3.0：保留版权声明、提供对应源码、同样以 GPL-3.0 分发。

上游未对本项目背书，本项目与上游维护者无隶属关系。

## 三、不做什么

- 不含游戏本体、游戏音频或任何破解内容
- 不绕过 DRM、不修改主机、不干预游戏进程；音频来自采集卡或系统音频设备
- 不做实时机器翻译，只显示识别库中已有的翻译
- 不收集、不上传用户数据，识别全程在本机完成

## 四、商标与免责

Grand Theft Auto、Rockstar Games 等名称与标识归其各自所有者。本项目为非官方、非商业的第三方工具，与 Rockstar Games、Take-Two Interactive 无关联、未获授权或背书。

本项目按「现状」提供，不附带任何担保，使用后果由使用者自行承担。

## 五、反馈

- 本项目的问题（浮层、排版、崩溃）：附 `host.log` 与复现步骤
- 识别引擎或识别库本身的问题：提交到[上游仓库](https://github.com/liusihang/Veyra-LocalizationPlus)
