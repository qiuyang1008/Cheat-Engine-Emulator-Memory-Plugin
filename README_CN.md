<p align="center">
  <a href="README.md">English</a> · <strong>简体中文</strong>
</p>

<p align="center">
  <img src="assets/icon.svg" width="112" height="112" alt="EmuRPM 图标">
</p>

<h1 id="emurpm-模拟器内存映射插件" align="center">EmuRPM · 模拟器内存映射插件</h1>

<h3 align="center">
  让模拟器游戏修改比 PC 游戏还简单，<br>
  全自动内存寻址，零门槛秒上手。
</h3>

<p align="center">
  <a href="https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/releases/latest"><img src="https://img.shields.io/github/v/release/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin?display_name=tag&sort=semver&color=ea7233" alt="最新版本"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue" alt="GPL-3.0 许可证"></a>
  <img src="https://img.shields.io/badge/platform-Cheat%20Engine%20%7C%20Windows-5b6ee1" alt="Cheat Engine · Windows">
  <img src="https://img.shields.io/badge/emulators-Switch%20%C2%B7%203DS%20%C2%B7%20NDS%20%C2%B7%20PSP%20%C2%B7%20SNES%20%C2%B7%20NES-7c3aed" alt="支持 Switch、3DS、NDS、PSP、SNES 和 NES 模拟器">
</p>

<p align="center">
  <a href="https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki">使用文档</a> ·
  <a href="https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/releases/latest">下载</a> ·
  <a href="#-核心功能">核心功能</a> ·
  <a href="#-已支持模拟器">已支持模拟器</a> ·
  <a href="#-安装步骤">安装步骤</a> ·
  <a href="#-快速开始">快速开始</a>
</p>

EmuRPM 是一款让**模拟器内存用起来和 PC 游戏一样简单**的 Cheat Engine（CE）插件。打开模拟器、附加 CE、点一下菜单——EmuRPM 自动找到游戏内存，并把熟悉的游戏机原生地址交给你，直接扫描和修改就行。

不需要写 Lua 脚本，不需要手动填基址，也不用每次重启游戏都重新做一张修改表。

## 📚 文档入口

- **[项目 Wiki](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki)**：安装、使用手册、内存映射、虚拟模块、扫描、地址兼容性及故障排查。
- **[Releases 发布页](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/releases)**：各版本更新说明、历史版本及安装包下载。
- **[开发者中心 Developer Center](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Developer-Guide)**：开发文档、接口说明及贡献指引。
  - [开发者指南](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Developer-Guide)
  - [内部架构概览](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Architecture-Overview)
  - [适配器开发](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Adapter-Development)
  - [语言包开发](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Language-Pack-Development)
  - [贡献指南](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Contributing-Guide)

## ❤️ 项目初衷

任天堂游戏陪伴了我的童年，也留下了许多至今难忘的快乐。模拟器让这些经典作品跨越时间与硬件的限制，在今天依然能够被重新体验，也让一代代玩家有机会重温那些珍贵的回忆。EmuRPM 希望为复古游戏社区贡献一份力量，让经典游戏的内存探索与研究更加便捷。期待更多玩家和开发者加入，一起完善工具、分享经验，让复古游戏的乐趣持续传承。

## ✨ 核心功能

### 🎮 复古主机：搜一次，地址永远不变

在经典固定布局主机上，EmuRPM 让 Cheat Engine 直接使用游戏机自己的内存地址。这次搜到的地址，下次启动游戏还是同一个——可以随手记下来、发给朋友，或者照着现成的攻略直接填。任何人都能秒上手。

- **地址永远不会变**：SNES 的 WRAM 永远是 `0x7E0000`，NES 内置 RAM 永远是 `0x0000`，GBA 和 NDS 主 RAM 永远是 `0x02000000`，PSP 用户 RAM 永远是 `0x08800000`。重启游戏或模拟器，地址纹丝不动。
- **结果可以直接分享**：因为这是游戏机地址，不是每次随机变化的 Windows 地址，对所有人都通用。不用重建指针链，也不会遇到「怎么地址又变了」。
- **现成金手指直接抄**：Atmosphère（`[040]`、`[041]`、`[042]`）、CWCheat、ARDS 风格和 PAR 风格金手指里的地址，只要布局对应，就能直接填进 Cheat Engine 使用。（仅地址布局兼容，EmuRPM 不会翻译金手指指令或条件。）

### 🚀 零门槛，全自动映射

- **附加、点一下，搞定**：EmuRPM 自动识别模拟器、找到游戏内存区域并映射进 Cheat Engine，受支持的模拟器不需要任何配置。
- **内存搬了也能找到**：适配器不靠写死的基址，而是每次启动都读取模拟器自身的运行时结构（Switch 还支持内核页表），内存换了位置照样能定位。
- **一键恢复原样**：随时用 `Restore Native Memory Mode` 取消映射，让 CE 回到普通 PC 内存访问。
- **其他模拟器也能用**：图形化映射编辑器支持保存按进程区分的手动方案，未内置支持的模拟器或额外内存区域也能自己映射。

### 🧩 Switch 虚拟模块：重启后指针扫描还能接着用

- **模块相对地址**：在 Switch（Eden / Ryubing）上，可以把映射区域注册为 CE 原生模块，用 `NsMain+01CC0760` 这样的地址，不再依赖每次启动都会变化的宿主机地址。
- **重扫而不是重搜**：记录为模块相对形式的指针扫描结果，重启游戏或 Windows 后仍可重新解析，甚至可以在 Eden 与 Ryubing 之间接着用。
- **五类开关，即点即生效**：`Main`、`Heap`、`Alias`、`SubSdk`、`Sdk`，默认只开 `Main`；每个注册的模块还会自动获得 `XEnd` 终址符号。

### 🔢 专为复古与大端主机准备的扫描能力

- **六种额外数值类型**：`3 Bytes`（8/16 位 RPG 常见）、大端整数、`Float Big Endian` 和 `Double Big Endian`（大端 3D 主机常用）。
- **`All` 类型搜索扩展**：让 CE 的 `All` 类型真正包含 1 字节、2 字节和自定义类型，复古数值不再被悄悄漏掉；默认关闭，停用后自动还原。
- **Fast Scan 自动处理**：8/16 位游戏经常把数值放在非对齐地址，适配器会在需要时关闭 Fast Scan，避免漏扫。
- **32 位指针支持**：在 64 位 CE 中也能追踪旧式 32 位主机指针，无需手动换算。

### 🛠️ 界面友好，还能自己扩展

- **清爽的现代界面**：高分屏映射窗口支持 12–128 个区域、解析结果点击复制、附加进程自动应用、手动方案保存。
- **中英双语**：跟随 CE 界面或 Windows 语言，也可以手动选择。
- **内置更新器**：检查更新不会擅自改动文件，只有你确认后才下载安装，并校验每个文件。
- **可扩展**：适配器和语言包都是普通 Lua 文件；现有脚本也可以通过 `EmuBase*` / `EmuAddr*` 全局变量直接驱动映射。

## 🎮 已支持模拟器

| 模拟器 | 平台 | 你能得到什么 |
| :--- | :--- | :--- |
| [Eden](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Eden) / [Ryubing](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Ryubing) | Nintendo Switch | 主内存、堆、别名区，可选 SubSDK 与 SDK；CE 原生虚拟模块；内核页表解析 |
| [Azahar](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Azahar) | Nintendo 3DS | 代码、堆、线性内存，可选 CRO 模块 |
| [melonDS](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-melonDS) | Nintendo DS / DSi | 主 RAM（NDS 4 MB / DSi 16 MB）、Shared WRAM、ARM7 WRAM、DTCM、卡带 ROM |
| [PPSSPP](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-PPSSPP) | PlayStation Portable | 用户 RAM，可选 Kernel RAM / Scratchpad，CWCheat 别名 |
| [Snes9x](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Snes9x) | Super Nintendo / SFC | WRAM、SA-1 / SuperFX 内存、存档 RAM、ROM、CX4 / OBC1 |
| [Mesen](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Mesen) | NES、SNES、GBA、GB/GBC、SMS/GG、PCE、WonderSwan | 当前核心的 RAM、存档 RAM、ROM 及扩展内存 |

区域名称、识别细节和各适配器说明见 Wiki 的[已支持模拟器](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Supported-Emulators)页面。

## 📦 安装步骤

1. 前往 **[Releases 发布页](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/releases)** 下载最新版 ZIP。
2. 将 `emurpm.lua` 和 `emurpm` 文件夹复制到 `Cheat Engine/autorun/`。
3. 重启 **Cheat Engine**，顶部菜单栏会出现 **`Emulator Memory`**。

> **升级说明：** v3.0.x–v3.2.x 可在 CE 顶部菜单通过 **`Emulator Memory → 关于与更新 → 检查更新`** 直接在线升级。v2.x 及更早版本需用最新 Release ZIP 手动覆盖一次。

目录结构示例：

```text
Cheat Engine/autorun/
├── emurpm.lua
└── emurpm/
    ├── updater.lua
    ├── core/
    │   ├── i18n.lua
    │   ├── hooks.lua
    │   ├── types.lua
    │   ├── mapper.lua
    │   └── ui.lua
    ├── lang/
    │   ├── en.lua
    │   └── zh_cn.lua
    └── adapters/
        ├── azahar.lua
        ├── eden.lua
        ├── melonds.lua
        ├── mesen.lua
        ├── ppsspp.lua
        ├── ryubing.lua
        └── snes9x.lua
```

## 🚀 快速开始

1. 启动模拟器并载入游戏，然后在 Cheat Engine 中附加模拟器进程。
2. 点击 **`Emulator Memory` → `Apply Emu Mapping [Ready: <Emulator>]`**。
3. 像平时一样扫描和修改内存——你看到的就是游戏机原生地址。
4. 使用 Switch 时，可在 **`Configure Memory Mapping`** 的 **`Virtual Modules:`** 中按需启用类别，使用模块相对地址或重扫指针路径。
5. 用完后选择 **`Emulator Memory` → `Restore Native Memory Mode`**，即可恢复 CE 原生内存访问。

第一次使用？可以跟着 **[快速开始指南](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Getting-Started)** 一步步操作。

## ⚠️ 兼容性说明

- EmuRPM 只负责映射模拟器内存，不模拟主机 CPU/GPU，也不执行主机金手指引擎。
- 金手指兼容仅指地址布局兼容，格式专属的指令、条件、按键激活、加密和代码处理器不会被转换。
- 自动识别依赖各模拟器构建版本的内部结构，上游大幅改动时可能需要更新适配器。
- 可选内存区域取决于具体游戏，使用地址前请确认对应区域已启用。
- 写入是尽力而为：外部写入可能绕过模拟器内部维护（例如 GPU 脏页追踪），数值变了画面不一定立刻刷新。
- 虚拟模块与模块相对指针重扫目前仅支持 Switch（Eden / Ryubing）；`.PTR` 复用取决于指针链与模块布局是否稳定。

## 🤝 反馈与贡献

- **问题反馈**：使用 [Bug Report / 问题报告表单](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/issues/new/choose)，尽量提供 CE、EmuRPM 和模拟器版本及复现步骤。
- **请求新增模拟器**：在 [Issue 模板选择页](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/issues/new/choose) 中选择 **Adapter Request**。
- **功能建议**：通过 [Feature Request](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/issues/new/choose) 描述使用场景、当前问题和期望行为。
- **参与代码贡献**：先阅读[贡献指南](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Contributing-Guide)，然后通过 [Pull Requests](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/pulls) 提交修改。

## 🙏 致谢

本项目的核心 API Hook 思路（`ReadProcessMemory`、`WriteProcessMemory`、`VirtualQueryEx` 和 `VirtualProtectEx`）基于 Cheat Engine 作者 **Dark Byte** 的原版 [`emurpm.lua`](https://github.com/cheat-engine/cheat-engine/blob/master/Cheat%20Engine/bin/autorun/emurpm.lua) 进行重构和扩展。感谢 Dark Byte 创建 Cheat Engine 及原始模拟器内存映射实现。

## 📄 开源协议

本项目基于 **GNU General Public License v3.0（GPL-3.0）** 开源。作者：**Riki**。

<p align="center">
  <img src="assets/banner.svg" alt="EmuRPM 横幅" width="100%">
</p>
