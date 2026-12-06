# CheatEngine-Emulator-Memory-Plugin (EmuRPM)

**English** | [简体中文](./README_CN.md)

A **Cheat Engine** `autorun` plugin suite for detecting supported emulators and mapping their memory into Cheat Engine using **console-native address ranges**.

Once a mapping is applied, supported emulator memory regions can be accessed through their console-native addresses. This can simplify value scanning, multi-level pointer tracing, and reuse of cheat addresses from formats such as Atmosphère, CWCheat, ARDS, and PAR. Available regions and compatibility depend on the emulator, the selected mapping, and the cheat format.

## ✨ Key Features

- **Easy `autorun` Setup**: Place the plugin files in `Cheat Engine/autorun/`. Cheat Engine loads the plugin on startup, and the plugin detects supported emulators when you attach to their processes. You can apply a mapping manually or enable automatic application on process attach. No per-game address script is required for supported adapters.
- **Console-Native Address Mapping**: Maps supported emulator memory regions to their corresponding console address ranges, making it easier to use familiar addresses when scanning memory, tracing pointers, or working with compatible console cheat codes.
- **32-bit Guest Pointer Support (`EmuPtr32Mode`)**: Helps 64-bit Cheat Engine follow 32-bit guest pointer chains on supported ARM, MIPS, and big-endian layouts. Pointer normalization is heuristic and includes safeguards for selected common numeric patterns; it is not a type-aware detector and may not cover every data pattern.
- **Boundary-Checked Memory Access (`EmuRPM` / `EmuWPM`)**: Checks read and write requests against mapped-region boundaries. On 64-bit Cheat Engine, selected read-only pages can also use a temporary write-permission change where supported. External writes may bypass an emulator's GPU page-fault dirty tracking, so CPU-side values may update while GPU-cached textures or other visuals do not refresh immediately.
- **Flexible Mapping UI**: Supports 12–128 region slots, a custom scrollbar, and high-DPI layouts tested at up to 200% display scaling. Manual profiles can be saved per process name, and you can switch between automatic mapping and manual overrides.
- **Extendable Adapters and Languages**: Add an emulator adapter or language file under `autorun/emurpm/adapters/` or `autorun/emurpm/lang/`. The plugin discovers these files without requiring changes to the core script.
- **Built-in Updater**: Performs a non-blocking startup update check and supports one-click incremental updates for existing files and newly added adapters or language packs, with GitHub and jsDelivr as alternative download sources.

## 🎮 Supported Emulators

| Emulator | Platform | Mapped Regions (Enabled by default / Optional) | Highlights |
| :--- | :--- | :--- | :--- |
| **Eden** *(Yuzu forks)* | Switch (64-bit) | **Enabled**: `NsMain`, `NsHeap1..K`, `NsAlias1..N`<br>**Optional**: `NsSubSdk0..M` | Detects Switch main memory, heap, and alias regions. |
| **Ryubing** *(Ryujinx)* | Switch (64-bit) | **Enabled**: `NsMain`, `NsHeap1..K`, `NsAlias1..N`<br>**Optional**: `NsSubSdk0..M` | Detects Switch memory regions, including runtime-managed regions. |
| **Azahar** *(Citra / Lime3DS)* | 3DS (32-bit) | **Enabled**: `CtrCode`, `CtrHeap`, `CtrLinear`<br>**Optional**: `CtrCRO1..N` | Supports 3DS code, heap, linear, and optional CRO regions. |
| **melonDS** | NDS / DSi (32-bit) | **Enabled**: `MainRAM (0x02000000)`<br>**Optional**: `SharedWRAM`, `ARM7WRAM`, `DTCM`, `CartROM` | Supports NDS and DSi memory layouts, including extended DSi RAM. |
| **PPSSPP** | PSP (32-bit) | **Enabled**: `UserRAM (0x08800000)`<br>**Optional**: `KernelRAM`, `Scratchpad` | Supports PSP user RAM, with optional kernel and scratchpad regions. |
| **Snes9x** *(64 & 32-bit)* | SNES / SFC | **Enabled**: `SnesWRAM (0x7E0000)` + SA-1 `SnesBWRAM (0x400000)` / SuperFX `SnesFxRAM (0x700000)`<br>**Optional**: `SnesSRAM`, `SnesROM`, `CX4/OBC1` | Supports SNES WRAM and memory used by supported enhancement chips. |
| **Mesen** | SNES / GBA / NES / GB / GBC / SMS / PCE / WS | **Enabled**: Platform main RAM (including NES/FDS/MMC5 WRAM, GB HRAM, SA-1/SuperFX, PCE Super CD and 2MB Arcade Card)<br>**Optional**: Save RAM / ROM | Supports memory mapping across multiple console systems and selected expansion memory. |

*Note: `Mesen` registers host-address symbols (`SnesWRAM`, `GameRAM`, etc.) for compatibility with legacy `.ct` tables. The other adapters register console-native guest virtual addresses; corresponding host addresses are provided through `+Host` symbols.*

## 📦 Installation

1. Download the latest ZIP from **[Releases](https://github.com/qiuyang1008/CheatEngine-Emulator-Memory-Plugin/releases)** and extract `emurpm.lua` and the `emurpm` folder directly into `Cheat Engine/autorun/`. *(If you use `Code → Download ZIP`, copy the contents of its `autorun/` folder into `Cheat Engine/autorun/`.)*
2. Make sure the directory layout looks like this:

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

3. Restart **Cheat Engine**. The **`Emulator Memory`** menu will appear in the top menu bar.

## 🚀 Quick Start

1. Open an emulator and attach Cheat Engine to its process.
2. Select **`Emulator Memory` → `Apply Emu Mapping [Ready: <Emulator>]`** to apply the detected mapping. To apply mappings automatically when attaching to a process, enable **`Auto-apply mapping on process attach`** in **`Configure Memory Mapping`**.
3. Scan values, trace multi-level pointers, or enter supported console-native addresses.
4. To adjust mapped regions or enable optional regions (such as `NsSubSdk`, `CtrCRO`, or `SnesROM`), open **`Configure Memory Mapping`**, make your changes, and click **`Apply`**. This switches the mapping to manual mode for the current emulator. Select **`Auto Address`** and click **`Apply`** again to return to automatic detection.
5. For an unsupported emulator, select **`Apply Emu Mapping [Manual Setup]`**. The manual profile is saved by process name for future use.
6. Console logging is silent by default. To view diagnostic output, enable **`Enable Debug Log`** in **`About & Updates`**.

## 🤝 Contributing & Feedback

- Found a bug or want support for another emulator? Please open an **[Issue](https://github.com/qiuyang1008/CheatEngine-Emulator-Memory-Plugin/issues)**.
- Contributions are welcome. A new language pack or emulator adapter can be added as a single `.lua` file under `autorun/emurpm/lang/` or `autorun/emurpm/adapters/`.

## 🙏 Acknowledgments

The core API-hooking approach (`ReadProcessMemory` / `WriteProcessMemory` / `VirtualQueryEx`) is based on the original [`emurpm.lua`](https://github.com/cheat-engine/cheat-engine/blob/master/Cheat%20Engine/bin/autorun/emurpm.lua) by **Dark Byte (Cheat Engine)** and has been substantially reworked and extended for this plugin suite. Special thanks to Dark Byte for creating Cheat Engine and pioneering emulator memory remapping.

## 📄 License

Licensed under **GNU General Public License v3.0 (GPL-3.0)**. Author: **Riki**.
