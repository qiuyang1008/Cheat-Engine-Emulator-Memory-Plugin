# CheatEngine-Emulator-Memory-Plugin (EmuRPM)

**English** | [简体中文](./README_CN.md)

A drop-in **Cheat Engine** `autorun` plugin suite for **emulator memory virtualization & zero-AOB auto-addressing**.

Instead of scanning random, ever-changing PC host addresses, this plugin maps emulator guest memory directly to each console's **native OS virtual addresses** — making **Cheat Engine scans, multi-level pointers, and console cheat codes (Atmosphère, CWCheat, ARDS, PAR)** work **1:1 seamlessly**.

## ✨ Key Features
- **Zero-Config Plugin Architecture**: Drop into `Cheat Engine/autorun/`. Automatically detects attached emulators with zero manual `.ct` addressing scripts.
- **Native Virtual Addresses & Cheat Code Compatibility**: Addresses in Cheat Engine directly match native console memory maps and cheat formats (`[040]/[041]/[042]` Atmosphère, `CW+...` CWCheat, `02xxxxxx` ARDS, `7E/7F/40/70` SNES PAR, etc.).
- **Heuristic 32-bit Pointer Purification (`EmuPtr32Mode`)**: Dereferences 32-bit guest multi-level pointers in 64-bit Cheat Engine (separate ARM LE, MIPS LE + mirror stripping, and Big-Endian `bswap` modes). Bulk scans are unaffected; guards exact integer Doubles (≤ 2²¹) and specific Float bit patterns (`2.0f / -0.0f / -2.0f`), plus handles tail 4-byte pointers at region boundaries (e.g., GBA `0x03007FFC`).
- **Boundary-Safe Hooks & Read-Only Write-Through (`EmuRPM` / `EmuWPM`)**: Enforces strict `[addr, addr + size)` region-boundary checks on both 64-bit and 32-bit hooks with per-thread native bypass (`EmuBypassTid` via `gs:[48]`/`fs:[24]`); 64-bit Cheat Engine additionally supports whitelisted minimal elevation (`0x02→0x04`, `0x20→0x40` with RWX fallback), pre-restore check, and `EmuWpmRestoreFailCount` diagnostics. External writes bypass emulator GPU page-fault dirty-tracking (CPU gameplay values take effect normally; GPU-cached textures may not redraw immediately).
- **Dynamic 12–128 Region High-DPI UI**: Smooth custom-scrollbar UI tested at up to 200% DPI, per-process persistent manual profiles (for unsupported emulators), and one-click `Auto Address` switching between full auto and manual override.
- **Hot-Pluggable Languages & Adapters**: Drop any new `*.lua` into `autorun/emurpm/adapters/` or `autorun/emurpm/lang/` to auto-register without editing core code.
- **Built-in Updater**: Non-blocking startup check + one-click incremental updates (updates existing files and fetches newly supported emulators/languages) with GitHub + jsDelivr dual-source fallback.

## 🎮 Supported Emulators

| Emulator | Platform | Mapped Regions (Default Active / Standby) | Highlights |
| :--- | :--- | :--- | :--- |
| **Eden** *(Yuzu forks)* | Switch (64-bit) | **Active**: `NsMain`, `NsHeap1..K`, `NsAlias1..N`<br>**Standby**: `NsSubSdk0..M` | Fastmem `MOD0`/`DT_RELA` auto-resolution, Unity/UE auto heap-gap merge, 4KB VQE hole-punching |
| **Ryubing** *(Ryujinx)* | Switch (64-bit) | **Active**: `NsMain`, `NsHeap1..K`, `NsAlias1..N`<br>**Standby**: `NsSubSdk0..M` | Embedded x64 ASM ultra-fast scanner, PPTC-safe engine detection, monotonic interval lock |
| **Azahar** *(Citra / Lime3DS)* | 3DS (32-bit) | **Active**: `CtrCode`, `CtrHeap`, `CtrLinear`<br>**Standby**: `CtrCRO1..N` | 8MB `PageTable` fingerprinting, Vulkan zero-page bridge, FCRAM anti-ghosting clipping |
| **melonDS** | NDS / DSi (32-bit) | **Active**: `MainRAM (0x02000000)`<br>**Standby**: `SharedWRAM`, `ARM7WRAM`, `DTCM`, `CartROM` | Header + Nintendo Logo / CRC16 detection, unified `0x10DC000` JIT pool, DSi 16MB support |
| **PPSSPP** | PSP (32-bit) | **Active**: `UserRAM (0x08800000)`<br>**Standby**: `KernelRAM`, `Scratchpad` | `0xB118` API + topology fallback, 32/64MB anti-mirror check, `CW` symbol + MIPS mirror pointer stripping |
| **Snes9x** *(64 & 32-bit)* | SNES / SFC | **Active**: `SnesWRAM (0x7E0000)` + SA-1 `SnesBWRAM (0x400000)` / SuperFX `SnesFxRAM (0x700000)`<br>**Standby**: `SnesSRAM`, `SnesROM`, `CX4/OBC1` | Version-independent `Map[4096]` static anchor, 3-Byte type & FastScan OFF auto-guard |
| **Mesen** | SNES / GBA / NES / GB / GBC / SMS / PCE / WS | **Active**: Platform Main RAM (+ NES/FDS/MMC5 WRAM, GB HRAM, SA-1/SuperFX, PCE Super CD & Arcade 2MB)<br>**Standby**: Save RAM / ROM | Dynamic `MesenCore.dll` export analysis, 7-console hardware-size fingerprinting |

*Note: `Mesen` registers host-address symbols (`SnesWRAM`, `GameRAM`, etc.) for legacy `.ct` compatibility, whereas modern adapters register native guest virtual addresses (`+ *Host` for host addresses).*

## 📦 Installation
1. Download the latest release ZIP from **[Releases](https://github.com/qiuyang1008/CheatEngine-Emulator-Memory-Plugin/releases)** and extract `emurpm.lua` + the `emurpm` folder **directly into `Cheat Engine/autorun/`** *(if you downloaded via `Code → Download ZIP`, copy the contents inside its `autorun/` folder into `Cheat Engine/autorun/`)*.
2. Make sure your directory layout looks like this:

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

## 🚀 Quick Start
1. Open your emulator and attach Cheat Engine to its process.
2. Click **`Emulator Memory` → `Apply Emu Mapping [Ready: <Emulator>]`** (or enable **`Auto-apply mapping on process attach`** in `Configure Memory Mapping` for automatic activation).
3. Scan values, trace multi-level pointers, or enter native console cheat addresses directly.
4. Need to tweak regions or enable standby modules (e.g., `NsSubSdk`, `CtrCRO`, `SnesROM`)? Edit in `Configure Memory Mapping` and click **`Apply`** to enter `[<Emulator>·Manual]` mode; click **`Auto Address`** then **`Apply`** anytime to return to full auto mode.
5. For unsupported emulators, click **`Apply Emu Mapping [Manual Setup]`** — manual profiles are saved automatically per process name.
6. Console logging is silent by default; enable **`Enable Debug Log`** inside **`About & Updates`** whenever you want verbose diagnostic output.

## 🤝 Contributing & Feedback
- Found a bug or want a new emulator supported? Please open an **[Issue](https://github.com/qiuyang1008/CheatEngine-Emulator-Memory-Plugin/issues)**.
- Adding a new language or emulator adapter only requires dropping a single `.lua` file into `autorun/emurpm/lang/` or `autorun/emurpm/adapters/`.

## 🙏 Acknowledgments
The core API-hooking foundation (`ReadProcessMemory` / `WriteProcessMemory` / `VirtualQueryEx`) is built upon and extensively rewritten from the original [`emurpm.lua`](https://github.com/cheat-engine/cheat-engine/blob/master/Cheat%20Engine/bin/autorun/emurpm.lua) by **Dark Byte (Cheat Engine)**. Special thanks to Dark Byte for creating Cheat Engine and pioneering emulator memory remapping.

## 📄 License
Licensed under **GNU General Public License v3.0 (GPL-3.0)** — Author: **Riki**.
