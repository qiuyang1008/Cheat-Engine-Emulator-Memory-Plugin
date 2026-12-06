# CheatEngine-Emulator-Memory-Plugin (EmuRPM)

[English](#english) | [简体中文](#简体中文)

---

<a id="english"></a>
## English

A drop-in **Cheat Engine** `autorun` plugin suite for **emulator memory virtualization & zero-AOB auto-addressing**.

Instead of scanning random, ever-changing PC host addresses, this plugin maps emulator guest memory directly to each console's **native OS virtual addresses** — making **Cheat Engine scans, multi-level pointers, and console cheat codes (Atmosphère, CWCheat, ARDS, PAR)** work **1:1 seamlessly**.

### ✨ Key Features
- **Zero-Config Plugin Architecture**: Drop into `Cheat Engine/autorun/`. Automatically detects attached emulators with zero manual `.ct` addressing scripts.
- **Native Virtual Addresses & Cheat Code Compatibility**: Addresses in Cheat Engine directly match native console memory maps and cheat formats (`[040]/[041]/[042]` Atmosphère, `CW+...` CWCheat, `02xxxxxx` ARDS, `7E/7F/40/70` SNES PAR, etc.).
- **Smart 32-bit Pointer Purification (`EmuPtr32Mode`)**: Seamlessly dereferences 32-bit guest multi-level pointers in 64-bit Cheat Engine (with distinct ARM LE, MIPS LE + mirror stripping, and Big-Endian `bswap` modes, zero collateral damage to Doubles/Floats).
- **Read-Only Page Write-Through (`EmuWPM`)**: Safely modifies values on `PAGE_READONLY` / GPU-tracked guest pages via whitelisted temporary `PAGE_EXECUTE_READWRITE` elevation and restore.
- **Dynamic 12–128 Region High-DPI UI**: Smooth custom scrollbar UI tested at up to 200% DPI, per-process persistent manual profiles (for unsupported emulators), and one-click `Auto Address` switching between auto & manual override.
- **Hot-Pluggable Languages & Adapters**: Drop any new `*.lua` into `autorun/emurpm/adapters/` or `autorun/emurpm/lang/` to auto-register.
- **Built-in Updater**: Silent startup check + one-click incremental updates (updates existing files and fetches newly supported emulators/languages) with GitHub + jsDelivr dual-source fallback.

### 🎮 Supported Emulators

| Emulator | Platform | Mapped Regions (Default Active / Standby) | Highlights |
| :--- | :--- | :--- | :--- |
| **Eden** *(Yuzu forks)* | Switch (64-bit) | **Active**: `NsMain`, `NsHeap1..K`, `NsAlias1..N`<br>**Standby**: `NsSubSdk0..M` | Fastmem `MOD0`/`DT_RELA` auto-resolution, Unity/UE auto heap-gap merge, 4KB VQE hole-punching |
| **Ryubing** *(Ryujinx)* | Switch (64-bit) | **Active**: `NsMain`, `NsHeap1..K`, `NsAlias1..N`<br>**Standby**: `NsSubSdk0..M` | Embedded x64 ASM ultra-fast scanner, PPTC-safe engine detection, monotonic interval lock |
| **Azahar** *(Citra / Lime3DS)* | 3DS (32-bit) | **Active**: `CtrCode`, `CtrHeap`, `CtrLinear`<br>**Standby**: `CtrCRO1..N` | 8MB `PageTable` fingerprinting, Vulkan zero-page bridge, FCRAM anti-ghosting clipping |
| **melonDS** | NDS / DSi (32-bit) | **Active**: `MainRAM (0x02000000)`<br>**Standby**: `SharedWRAM`, `ARM7WRAM`, `DTCM`, `CartROM` | Header + Nintendo Logo / CRC16 detection, unified `0x10DC000` JIT pool, DSi 16MB support |
| **PPSSPP** | PSP (32-bit) | **Active**: `UserRAM (0x08800000)`<br>**Standby**: `KernelRAM`, `Scratchpad` | `0xB118` API + topology fallback, 32/64MB anti-mirror check, `CW` symbol + MIPS mirror pointer stripping |
| **Snes9x** *(64 & 32-bit)* | SNES / SFC | **Active**: `SnesWRAM (0x7E0000)` + SA-1 `SnesBWRAM (0x400000)` / SuperFX `SnesFxRAM (0x700000)`<br>**Standby**: `SnesSRAM`, `SnesROM`, `CX4/OBC1` | Version-independent `Map[4096]` static anchor, 3-Byte type & FastScan OFF auto-guard |
| **Mesen** | SNES / GBA / NES / GB / GBC / SMS / PCE / WS | **Active**: Platform Main RAM (+ NES/FDS/MMC5 WRAM, GB HRAM, SA-1/SuperFX, PCE Super CD & Arcade 2MB)<br>**Standby**: Save RAM / ROM | Dynamic `MesenCore.dll` export analysis, 7-console hardware-size fingerprinting |

### 📦 Installation
1. Download this repository (**Code → Download ZIP**).
2. Copy the `autorun` folder (containing `emurpm.lua` and the `emurpm/` subfolder) into your **Cheat Engine** installation directory so it merges into `Cheat Engine/autorun/`:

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

3. Restart **Cheat Engine**. You will see **`Emulator Memory`** in the top menu bar.

### 🚀 Quick Start
1. Open your emulator and attach Cheat Engine to it.
2. Click **`Emulator Memory` → `Apply Emu Mapping [Ready: <Emulator>]`** (or check **`Auto-apply mapping on process attach`** in `Configure Memory Mapping` for hands-free activation).
3. Scan values, trace multi-level pointers, or enter console cheat addresses directly!
4. For unsupported emulators, click **`Apply Emu Mapping [Manual Setup]`** — manual configurations are automatically saved per process name.

---

<a id="简体中文"></a>
## 简体中文

一套面向 **Cheat Engine** 的 `autorun` 模拟器自动寻址与原生内存虚拟化插件套件。

告别每次重启模拟器都乱跳的宿主机内存地址——本插件将模拟器的客户机内存按**游戏机原生虚拟地址**直接映射到 CE 中，让 **CE 常规扫描、多级指针追踪与各平台金手指地址（大气层 / CWCheat / ARDS / PAR）实现 1:1 无缝通用**。

### ✨ 核心亮点
- **零配置插件化运行**：放进 `Cheat Engine/autorun/` 即自动加载，附加模拟器后自动识别，无需再手动打开/勾选各类寻址 CT 表。
- **原生虚拟地址，与金手指 1:1 通用**：Switch 大气层三基址（`[040] NsMain` / `[041] NsHeap` / `[042] NsAlias`）、PSP `CW+偏移`、NDS `02xxxxxx`、3DS `00/08/14/30`、SFC `7E/7F/40/70` 全部零心算直连。
- **零误伤 32 位多级指针净化 (`EmuPtr32Mode`)**：64 位 CE 无缝解析 32 位主机多级指针，按主机架构细分为 ARM 小端、MIPS 小端+镜像剥离、大端 `bswap` 模式，不误伤浮点与双精度数。
- **只读页安全穿透写入 (`EmuWPM`)**：针对 Switch GPU 写追踪只读页与只读静态常量，支持白名单校验临时提权写入并自动还原保护属性。
- **高分屏防留白 UI + 手动配置按进程记忆**：支持 12~128 槽位自绘滑块滚动（200% DPI 实测无错位）；未内置支持的模拟器支持按进程名自动记忆手动配置；随时可在“全自动 / 模拟器手动微调 / 纯手动”间无缝切换。
- **中英双语自动适配 & 热插拔扩展**：自动跟随 CE / Windows 语言（默认英文兜底），支持在菜单即时切换；新模拟器或新语言包丢进 `adapters/` 或 `lang/` 目录即可自动识别。
- **内置一键更新器**：启动静默后台检查（不卡顿、不私自覆盖），支持**存量文件更新**与**新增模拟器/语言包增量拉取**（GitHub + jsDelivr 双源容灾）。

### 📦 安装步骤
1. 点击页面右上角绿色按钮 **`Code` → `Download ZIP`** 下载压缩包并解压。
2. 将压缩包内的 `autorun` 文件夹合并复制到你的 **Cheat Engine 安装目录**（确保 `emurpm.lua` 与 `emurpm` 文件夹位于 `Cheat Engine/autorun/` 下）。
3. 重启 **Cheat Engine**，顶部菜单栏会出现 **`Emulator Memory`**。

### 🚀 使用方式
1. 打开模拟器并在 CE 中附加（Attach）该模拟器进程。
2. 点击顶部菜单 **`Emulator Memory` → `应用模拟映射 [待生效: 模拟器名]`** 即可开始自动寻址与映射。
   - 如希望每次附加自动生效，打开 `配置模拟映射关系` 勾选 **`附加进程时自动应用映射`** 即可。
3. 需要微调区域或勾选待命区（如 `NsSubSdk`、`CtrCRO`、`SnesROM`）时，在配置窗口修改后点 **`应用映射`** 即切为 `[模拟器·手动]`；想恢复全自动只需点顶部的 **`自动寻址`** 再点 **`应用映射`**。
4. 如需排查问题查看控制台日志，可在 **`关于与更新`** 弹窗中勾选 **`输出调试日志`**（默认静默关闭）。

---

### 🤝 Contributing / 反馈与贡献
- Found a bug or want a new emulator supported? Please open an **[Issue](https://github.com/qiuyang1008/CheatEngine-Emulator-Memory-Plugin/issues)**.
- Adding a new language or emulator adapter only requires dropping a single `.lua` file into `autorun/emurpm/lang/` or `autorun/emurpm/adapters/`.

### 📄 License
Licensed under **GNU General Public License v3.0 (GPL-3.0)** — Author: **Riki**.