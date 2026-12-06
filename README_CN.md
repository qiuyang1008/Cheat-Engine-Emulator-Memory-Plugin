# CheatEngine-Emulator-Memory-Plugin (EmuRPM)

[English](./README.md) | **简体中文**

一套面向 **Cheat Engine** 的 `autorun` 插件，用于识别受支持的模拟器，并将模拟器内存映射到 Cheat Engine 中对应的**游戏机原生地址范围**。

应用映射后，用户可以通过游戏机原生地址访问已映射的模拟器内存区域，便于进行数值扫描、多级指针追踪，以及复用 Atmosphère、CWCheat、ARDS、PAR 等格式中的兼容金手指地址。实际可用区域和兼容性取决于模拟器、当前映射配置及金手指格式。

## ✨ 核心亮点

- **安装简单，自动识别**：将插件文件放入 `Cheat Engine/autorun/`，CE 启动时即可加载。附加受支持的模拟器进程后，插件会自动检测对应模拟器；用户可手动应用映射，也可开启附加进程时自动应用。对于已支持的适配器，无需为每款游戏单独维护寻址 CT。
- **游戏机原生地址映射**：将受支持的模拟器内存区域映射到对应的游戏机原生地址范围，便于使用熟悉的地址进行扫描、指针追踪，或配合兼容的主机金手指地址使用。
- **32 位客户机指针支持（`EmuPtr32Mode`）**：帮助 64 位 CE 追踪受支持的 ARM、MIPS 及大端架构下的 32 位客户机指针链。指针处理采用启发式规则，并针对部分常见数值模式设置了保护条件；它并非能够识别所有数据类型的通用机制，也不能保证覆盖所有数据模式。
- **内存访问边界保护（`EmuRPM` / `EmuWPM`）**：读写请求会检查是否超出映射区域边界。64 位 CE 还可在受支持的场景下，临时调整部分只读页面的写入权限。外部写入可能绕过模拟器基于 GPU 页故障的脏页追踪，因此 CPU 侧数值可能已经更新，但 GPU 缓存的贴图或其他画面内容不一定会立即刷新。
- **灵活的映射配置界面**：支持 12–128 个映射槽位、自绘滚动条及经过最高 200% 显示缩放测试的高分屏布局。手动配置可按进程名保存，并可在自动映射与手动调整之间切换。
- **适配器与语言包可扩展**：将新的模拟器适配器或语言文件放入 `autorun/emurpm/adapters/` 或 `autorun/emurpm/lang/`，插件即可自动发现，无需修改核心脚本。
- **内置更新器**：启动时在后台进行非阻塞更新检查，并支持一键增量更新现有文件，以及获取新增的模拟器适配器和语言包；下载源使用 GitHub 与 jsDelivr 作为备用选择。

## 🎮 已支持模拟器

| 模拟器 | 目标平台 | 映射区域（默认启用 / 可选） | 主要特点 |
| :--- | :--- | :--- | :--- |
| **Eden** *(Yuzu 分支)* | Switch（64位） | **默认启用**：`NsMain`、`NsHeap1..K`、`NsAlias1..N`<br>**可选**：`NsSubSdk0..M` | 自动识别 Switch 主内存、堆及别名区域。 |
| **Ryubing** *(Ryujinx)* | Switch（64位） | **默认启用**：`NsMain`、`NsHeap1..K`、`NsAlias1..N`<br>**可选**：`NsSubSdk0..M` | 自动识别 Switch 内存区域，并支持运行过程中管理的内存区域。 |
| **Azahar** *(Citra / Lime3DS)* | 3DS（32位） | **默认启用**：`CtrCode`、`CtrHeap`、`CtrLinear`<br>**可选**：`CtrCRO1..N` | 支持 3DS 代码、堆、线性内存及可选 CRO 区域。 |
| **melonDS** | NDS / DSi（32位） | **默认启用**：`MainRAM (0x02000000)`<br>**可选**：`SharedWRAM`、`ARM7WRAM`、`DTCM`、`CartROM` | 支持 NDS 与 DSi 内存布局，包括 DSi 扩展内存。 |
| **PPSSPP** | PSP（32位） | **默认启用**：`UserRAM (0x08800000)`<br>**可选**：`KernelRAM`、`Scratchpad` | 支持 PSP 用户 RAM，并可选映射内核 RAM 与 Scratchpad。 |
| **Snes9x** *(64位及32位)* | SNES / SFC | **默认启用**：`SnesWRAM (0x7E0000)` + SA-1 `SnesBWRAM (0x400000)` / SuperFX `SnesFxRAM (0x700000)`<br>**可选**：`SnesSRAM`、`SnesROM`、`CX4/OBC1` | 支持 SNES WRAM，以及受支持增强芯片使用的扩展内存。 |
| **Mesen** | SNES / GBA / NES / GB / GBC / SMS / PCE / WS | **默认启用**：对应平台主内存（包括 NES/FDS/MMC5 WRAM、GB HRAM、SA-1/SuperFX、PCE Super CD 与 2MB 街机卡）<br>**可选**：存档 RAM / ROM | 支持多种主机平台的内存映射及部分扩展内存。 |

*注：为兼容旧版 `.ct` 表，`Mesen` 将 `SnesWRAM`、`GameRAM` 等符号注册为宿主机地址。其他适配器注册的是游戏机原生客户机虚拟地址；对应的宿主机地址通过 `+Host` 后缀符号提供。*

## 📦 安装步骤

1. 前往 **[Releases 发布页](https://github.com/qiuyang1008/CheatEngine-Emulator-Memory-Plugin/releases)** 下载最新版 ZIP，将解压得到的 `emurpm.lua` 和 `emurpm` 文件夹直接放入 `Cheat Engine/autorun/`。*（如果通过 `Code → Download ZIP` 下载，请将压缩包内 `autorun/` 文件夹中的内容复制到 `Cheat Engine/autorun/`。）*
2. 确认目录结构如下：

```text
Cheat Engine/autorun/
├── emurpm.lua
└── emurpm/
    ├── updater.lua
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

3. 重启 **Cheat Engine**，顶部菜单栏将出现 **`Emulator Memory`**。

## 🚀 使用方式

1. 打开模拟器，并在 CE 中附加（Attach）该模拟器进程。
2. 点击 **`Emulator Memory` → `Apply Emu Mapping [Ready: <Emulator>]`**，应用已检测到的映射。如需在附加进程时自动应用映射，可在 **`Configure Memory Mapping`** 中勾选 **`Auto-apply mapping on process attach`**。
3. 扫描数值、追踪多级指针，或输入受支持的游戏机原生地址。
4. 如需调整映射区域或启用可选区域（例如 `NsSubSdk`、`CtrCRO`、`SnesROM`），打开 **`Configure Memory Mapping`** 修改配置并点击 **`Apply`**。此操作会将当前模拟器的映射切换为手动模式。点击 **`Auto Address`** 后再次点击 **`Apply`**，即可恢复自动识别配置。
5. 对于尚未内置支持的模拟器，选择 **`Apply Emu Mapping [Manual Setup]`**。手动配置会按进程名保存，供后续使用。
6. 默认关闭控制台调试日志。如需查看诊断输出，可在 **`About & Updates`** 中启用 **`Enable Debug Log`**。

## 🤝 反馈与贡献

- 如发现问题或希望支持其他模拟器，欢迎提交 **[Issue](https://github.com/qiuyang1008/CheatEngine-Emulator-Memory-Plugin/issues)**。
- 欢迎贡献语言包和模拟器适配器：分别将单个 `.lua` 文件放入 `autorun/emurpm/lang/` 或 `autorun/emurpm/adapters/` 即可。

## 🙏 致谢

本项目的核心 API Hook 思路（`ReadProcessMemory` / `WriteProcessMemory` / `VirtualQueryEx`）基于 Cheat Engine 作者 **Dark Byte** 的原版 [`emurpm.lua`](https://github.com/cheat-engine/cheat-engine/blob/master/Cheat%20Engine/bin/autorun/emurpm.lua) 进行重构和扩展。感谢 Dark Byte 创建 Cheat Engine，并开创模拟器内存映射这一实现方向。

## 📄 开源协议

本项目基于 **GNU General Public License v3.0（GPL-3.0）** 开源。作者：**Riki**。
