<p align="center">
  <strong>English</strong> · <a href="README_CN.md">简体中文</a>
</p>

<p align="center">
  <img src="assets/icon.svg" width="112" height="112" alt="EmuRPM app icon">
</p>

<h1 id="emurpm" align="center">EmuRPM</h1>

<h3 align="center">
  Cheat in emulator games even easier than PC games —<br>
  auto memory mapping, zero setup, ready in seconds.
</h3>

<p align="center">
  <a href="https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/releases/latest"><img src="https://img.shields.io/github/v/release/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin?display_name=tag&sort=semver&color=ea7233" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue" alt="GPL-3.0 License"></a>
  <img src="https://img.shields.io/badge/platform-Cheat%20Engine%20%7C%20Windows-5b6ee1" alt="Cheat Engine on Windows">
  <img src="https://img.shields.io/badge/emulators-Switch%20%C2%B7%203DS%20%C2%B7%20NDS%20%C2%B7%20PSP%20%C2%B7%20SNES%20%C2%B7%20NES-7c3aed" alt="Switch, 3DS, NDS, PSP, SNES and NES emulators">
</p>

<p align="center">
  <a href="https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki">Documentation</a> ·
  <a href="https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/releases/latest">Downloads</a> ·
  <a href="#-key-features">Features</a> ·
  <a href="#-supported-emulators">Emulators</a> ·
  <a href="#-installation">Installation</a> ·
  <a href="#-quick-start">Quick Start</a>
</p>

EmuRPM is a **Cheat Engine (CE) plugin that makes emulator memory work just like PC memory**. Start your emulator, attach Cheat Engine, click once — EmuRPM finds the game's memory for you and gives you the familiar console addresses to scan and edit.

No Lua scripting. No manual base addresses. No rebuilding your cheat table every time you restart the game.

## 📚 Documentation

- **[Project Wiki](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki)** — installation, user guide, memory mapping, virtual modules, scanning, address compatibility, and troubleshooting.
- **[Releases](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/releases)** — release notes, version history, and downloadable packages.
- **[Developer Center](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Developer-Guide)** — developer documentation and contribution guidance.
  - [Developer Guide](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Developer-Guide)
  - [Architecture Overview](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Architecture-Overview)
  - [Adapter Development](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Adapter-Development)
  - [Language Pack Development](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Language-Pack-Development)
  - [Contributing Guide](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Contributing-Guide)

## ❤️ Why EmuRPM

Some of my happiest childhood memories are tied to playing Nintendo games. Emulators give classic games a second life, allowing players to revisit the experiences and memories that made them special. EmuRPM is my contribution to that community: a tool intended to make exploring and working with retro-game memory more approachable. I hope more players and developers will join in, improve the tools we share, and help preserve the enjoyment of retro games for the next generation.

## ✨ Key Features

### 🎮 Retro consoles: find an address once, keep it forever

On classic fixed-layout consoles, EmuRPM gives Cheat Engine the console's own memory addresses. The address you find is the same address every time you start the game — write it down, share it with a friend, or follow any existing guide. Anyone can pick it up in seconds.

- **Addresses that never move** — SNES WRAM is always `0x7E0000`, NES internal RAM is always `0x0000`, GBA and NDS main RAM is always `0x02000000`, PSP user RAM is always `0x08800000`. Restart the game or the emulator: the address is unchanged.
- **Shareable results** — because the address is the console's address rather than a random Windows address, it means the same thing for everyone. No pointer chains to rebuild, no "why did my address change?".
- **Bring your own cheat codes** — familiar console addresses from Atmosphère (`[040]`, `[041]`, `[042]`), CWCheat, ARDS-style and PAR-style codes can be used directly in Cheat Engine wherever the layout matches. *(Address layouts only — EmuRPM does not translate cheat commands or conditions.)*

### 🚀 Zero-setup, automatic mapping

- **Attach, click, done** — EmuRPM detects the emulator, finds the game's memory regions automatically, and maps them into Cheat Engine. Nothing to configure for supported emulators.
- **Works even when memory moves** — instead of a hard-coded base address, adapters read the emulator's own runtime structures (including Switch kernel page tables) on every launch, so relocated memory is still found.
- **One click back to normal** — `Restore Native Memory Mode` returns Cheat Engine to ordinary PC memory access whenever you want.
- **Anything else? Map it yourself** — a visual mapping editor with saved per-process profiles covers unsupported emulators and extra memory regions.

### 🧩 Switch virtual modules: pointer scans that survive restarts

- **Module-relative addresses** — on Switch (Eden / Ryubing), register mapped regions as Cheat Engine modules and use addresses like `NsMain+01CC0760` instead of host addresses that change every launch.
- **Rescan instead of re-scanning** — pointer-scan results recorded relative to a virtual module can be rescanned after restarting the game or Windows, and even carried between Eden and Ryubing.
- **Simple on/off categories** — `Main`, `Heap`, `Alias`, `SubSdk`, `Sdk`; only `Main` is on by default, and toggling takes effect immediately. Every registered module also gets an `XEnd` end-address symbol.

### 🔢 Built for retro and big-endian games

- **Six extra value types** — `3 Bytes` (common in 8/16-bit RPGs), big-endian integers, `Float Big Endian` and `Double Big Endian` for big-endian 3D consoles.
- **`Expand 'All' Scan`** — makes Cheat Engine's `All` type actually cover 1-byte, 2-byte and custom types, so retro values are not silently missed. Off by default; restored automatically when you stop.
- **Automatic Fast Scan handling** — 8/16-bit games often store values at unaligned addresses; adapters disable Fast Scan where needed so scans do not miss results.
- **32-bit pointer support** — legacy 32-bit console pointers can be followed in 64-bit Cheat Engine without manual conversion.

### 🛠️ Friendly, flexible, and extensible

- **Clear, modern interface** — high-DPI mapping window with 12–128 regions, click-to-copy resolved values, auto-apply on attach, and saved manual profiles.
- **English and 简体中文** — follows the Cheat Engine / Windows language or can be chosen manually.
- **Built-in updater** — checks for updates without touching files until you confirm, and validates every downloaded file.
- **Extensible** — add adapters and language packs as plain Lua files, or drive mappings from existing scripts with `EmuBase*` / `EmuAddr*` globals.

## 🎮 Supported Emulators

| Emulator | Platform | What you get |
| :--- | :--- | :--- |
| [Eden](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Eden) / [Ryubing](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Ryubing) | Nintendo Switch | Main memory, heap, alias, optional SubSDK and SDK; CE-native virtual modules; kernel page-table resolution |
| [Azahar](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Azahar) | Nintendo 3DS | Code, heap, linear memory, optional CRO modules |
| [melonDS](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/melonDS) | Nintendo DS / DSi | Main RAM (4 MB NDS / 16 MB DSi), Shared WRAM, ARM7 WRAM, DTCM, cart ROM |
| [PPSSPP](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/PPSSPP) | PlayStation Portable | User RAM, optional Kernel RAM / Scratchpad, CWCheat aliases |
| [Snes9x](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Snes9x) | Super Nintendo / SFC | WRAM, SA-1 / SuperFX memory, save RAM, ROM, CX4 / OBC1 |
| [Mesen](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Mesen) | NES, SNES, GBA, GB/GBC, SMS/GG, PCE, WonderSwan | Active core's RAM, save RAM, ROM and expansion memory |

Region names, detection details and adapter notes live in the **[Supported Emulators](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Supported-Emulators)** wiki page.

## 📦 Installation

1. Download the latest ZIP from **[Releases](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/releases)**.
2. Copy `emurpm.lua` and the `emurpm` folder into `Cheat Engine/autorun/`.
3. Restart **Cheat Engine** — an **`Emulator Memory`** menu appears in the top menu bar.

> **Upgrading:** v3.0.x–v3.2.x can update inside Cheat Engine via **`Emulator Memory → About & Updates → Check for Updates`**. v2.x or earlier needs a one-time manual overwrite with the latest Release ZIP.

Expected directory layout:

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

## 🚀 Quick Start

1. Start your emulator and load a game, then attach Cheat Engine to the emulator process.
2. Choose **`Emulator Memory` → `Apply Emu Mapping [Ready: <Emulator>]`**.
3. Scan and edit memory as usual — the addresses you see are console-native addresses.
4. On Switch, optionally enable **`Virtual Modules:`** categories in **`Configure Memory Mapping`** to use module-relative addresses or rescan pointer paths.
5. When finished, choose **`Emulator Memory` → `Restore Native Memory Mode`**.

New to the plugin? The **[Getting Started guide](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Getting-Started)** walks through everything step by step.

## ⚠️ Compatibility Notes

- EmuRPM maps emulator memory; it does not emulate a console CPU/GPU or run console cheat engines.
- Cheat-code compatibility means address layouts only. Format-specific commands, conditions, button activators, encryption and code handlers are not converted.
- Automatic detection depends on each emulator build's internal structures; major upstream changes may require an adapter update.
- Optional regions depend on the game; confirm the region is enabled before using its address.
- Writes are best-effort: external writes may bypass emulator bookkeeping (for example GPU dirty-page tracking), so a value change may not refresh the picture immediately.
- Virtual modules and module-relative pointer rescanning are currently Switch-only (Eden / Ryubing); `.PTR` reuse depends on pointer-chain and module-layout stability.

## 🤝 Contributing & Feedback

- **Bug reports:** use the [Bug Report / Issue form](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/issues/new/choose) and include the relevant CE, EmuRPM, and emulator versions when possible.
- **Adapter requests:** use the same [Issue form selector](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/issues/new/choose) and select **Adapter Request**.
- **Feature ideas:** submit a [Feature Request](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/issues/new/choose) with the use case and expected behavior.
- **Code contributions:** read the [Contributing Guide](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Contributing-Guide), then open a [Pull Request](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/pulls).

## 🙏 Acknowledgments

The core API-hooking foundation (`ReadProcessMemory`, `WriteProcessMemory`, `VirtualQueryEx`, and `VirtualProtectEx`) is based on the original [`emurpm.lua`](https://github.com/cheat-engine/cheat-engine/blob/master/Cheat%20Engine/bin/autorun/emurpm.lua) by **Dark Byte (Cheat Engine)** and has been substantially reworked and extended for this plugin suite. Thanks to Dark Byte for creating Cheat Engine and the original emulator memory-remapping implementation.

## 📄 License

Licensed under **GNU General Public License v3.0 (GPL-3.0)**. Author: **Riki**.

<p align="center">
  <img src="assets/banner.svg" alt="EmuRPM banner" width="100%">
</p>
