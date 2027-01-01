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
  <a href="https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/releases/latest"><img src="https://img.shields.io/github/v/release/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin?display_name=tag&sort=semver" alt="Latest release"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue" alt="GPL-3.0 License"></a>
  <img src="https://img.shields.io/badge/platform-Cheat%20Engine%20%7C%20Windows-5b6ee1" alt="Cheat Engine on Windows">
  <img src="https://img.shields.io/badge/emulators-Switch%20%C2%B7%203DS%20%C2%B7%20NDS%20%C2%B7%20PSP%20%C2%B7%20SNES-7c3aed" alt="Switch, 3DS, NDS, PSP and SNES emulators">
  <img src="https://img.shields.io/badge/Lua-CE%20autorun-FFB003" alt="Lua, Cheat Engine autorun">
</p>

<p align="center">
  <a href="https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki">Documentation</a> ·
  <a href="https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/releases/latest">Downloads</a> ·
  <a href="#-key-features">Features</a> ·
  <a href="#-supported-emulators">Emulators</a> ·
  <a href="#-installation">Installation</a> ·
  <a href="#-quick-start">Quick Start</a>
</p>

EmuRPM is a **Cheat Engine (CE) `autorun` plugin suite for emulator memory discovery and address mapping**. It identifies supported emulator processes, resolves their game-memory regions, and exposes those regions in Cheat Engine through the corresponding console-native virtual address layout.

Emulators may relocate memory arenas, split or merge allocations, and change internal layouts between builds. EmuRPM adapters therefore use emulator-specific runtime structures, memory-region topology, API queries, and structural signatures to locate memory instead of relying solely on a user-maintained host base address or a per-game pointer chain.

Users can scan values, browse mapped memory, trace pointers, use compatible console address ranges, or define Guest-to-Host mappings in Cheat Engine.

## 📚 Documentation

- **[Project Wiki](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki)** — installation, user guide, memory mapping, scanning, address compatibility, and troubleshooting.
- **[Developer Center](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Developer-Guide)** — developer documentation and contribution guidance.
  - [Developer Guide](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Developer-Guide)
  - [Architecture Overview](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Architecture-Overview)
  - [Adapter Development](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Adapter-Development)
  - [Language Pack Development](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Language-Pack-Development)
  - [Contributing Guide](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Contributing-Guide)

## ❤️ Why EmuRPM

Some of my happiest childhood memories are tied to playing Nintendo games. Emulators give classic games a second life, allowing players to revisit the experiences and memories that made them special. EmuRPM is my contribution to that community: a tool intended to make exploring and working with retro-game memory more approachable. I hope more players and developers will join in, improve the tools we share, and help preserve the enjoyment of retro games for the next generation.

## ✨ Key Features

### Automatic discovery designed for changing emulator memory layouts

- **Automatic emulator detection** — detects supported emulator processes and selects the matching adapter when you attach Cheat Engine.
- **Structure-aware address resolution** — adapters use emulator-specific evidence such as module metadata, page tables, memory maps, exported APIs, executable headers, and memory-region topology. The goal is to resolve the current host address at runtime rather than depend on one hard-coded host base.
- **Periodic revalidation** — adapters continue checking the running emulator, recognize game load/close and mapping changes, and refresh their region information when the detected game-memory signature changes.
- **Game-aware memory organization** — where applicable, adapters identify separate main-memory, heap, alias, linear, module, save, and expansion regions instead of treating the entire process as one undifferentiated RAM block.
- **Reduced per-game address maintenance** — for supported emulator builds and game layouts, adapter-based resolution can reduce the need for separate Cheat Engine AOB scripts or host-address pointer chains. Certain games or upstream structural changes may still require adapter adjustments or manual configuration.

> **Compatibility note:** This design can tolerate host-address relocation and some emulator-version changes when the relevant runtime structures remain recognizable. It is not a guarantee that every future emulator release will work without an adapter update. A major upstream change to internal data structures may require corresponding adapter maintenance.

### Native-address mapping and Cheat Engine integration

- **Console-native Guest addresses** — maps selected emulator Host memory ranges to their corresponding console Guest virtual addresses, so familiar console addresses can be used directly in Cheat Engine.
- **Memory API mapping** — routes Cheat Engine's `ReadProcessMemory`, `WriteProcessMemory`, and `VirtualQueryEx` operations through the mapping layer. This allows normal Cheat Engine memory-reading, writing, scanning, and memory-view workflows to work with mapped Guest addresses.
- **Focused scanning over mapped memory regions** — scans can be limited to identified game-memory regions using their console-native address ranges. This can reduce the searched address range and unrelated candidates; the actual reduction depends on the game, enabled regions, and scan criteria.
- **Cheat-code address interoperability** — where address layouts are compatible, the same console-side address can be referenced in Cheat Engine and the corresponding cheat workflow. This is address-level interoperability and does not automatically convert every cheat command or code format.
- **Console cheat address conventions** — supports mapping for common address layouts used by Atmosphère Switch cheats (`[040]`, `[041]`, `[042]`), PSP CWCheat, NDS ARDS-style addresses, and SNES PAR-style address ranges. This is address-layout compatibility, not automatic translation of every cheat-code command or condition into Cheat Engine table syntax.

### Custom mapping for additional regions and unsupported emulators

- **Up to 128 mapping regions** — starts with 12 rows and can expand to 128, allowing complex memory layouts to be split into separate regions.
- **Independent Guest/Host settings** — each row can define an enable state, Host Base Address, Guest Virtual Start, region Size, and a descriptive Note.
- **Flexible address inputs** — address fields can use hexadecimal values, Cheat Engine-resolvable symbols/expressions, plugin global variables, and restricted arithmetic expressions. This makes mappings adaptable to modules and existing Lua scripts rather than only fixed numeric addresses.
- **Optional size limit** — specify an exact region size or leave the size blank for the mapper's automatic range handling, subject to address-space limits and overlap checks.
- **Validation and preview** — the configuration window displays resolved values. Invalid addresses and conflicting Guest ranges are skipped with diagnostic information; resolved-value labels can be clicked to copy.
- **Per-process manual profiles** — manual mappings can be saved by process name and loaded when that process is attached again. With auto-apply enabled, a saved manual profile can be applied when a matching process opens.
- **Automatic/manual switching** — preview the adapter's detected regions with `Auto Address`, apply them unchanged for adapter-driven automatic mode, or edit individual rows and apply a manual override. Checking or unchecking optional adapter regions does not interrupt background tracking, and those selections are retained during incremental refreshes. Only editing the address, virtual start, size, or note fields switches to manual override mode. Use `Auto Address` again to return to adapter detection.
- **Restore native Cheat Engine mode** — use `Restore Native Memory Mode` to remove the active mapping and return Cheat Engine's memory APIs to their normal process-memory behavior.
- **Unsupported-emulator fallback** — use `Apply Emu Mapping [Manual Setup]` to map another process even when it has no built-in adapter.

### Memory handling and scan support

- **Full-range boundary checks** — `EmuRPM` and `EmuWPM` validate the complete requested range, including overflow and region-end conditions, before translating the address. This prevents a single read or write request from silently spilling into an adjacent unmapped region.
- **Read-only page write support** — on 64-bit Cheat Engine, selected supported read-only pages can use a temporary write-permission change followed by an attempt to restore the original protection. Restore failures are tracked for diagnostics.
- **Thread-scoped native-memory bypass** — adapter-side host-memory inspection can bypass EmuRPM mapping on the calling thread. Nested calls are supported, without globally removing the memory hooks during normal adapter scans.
- **Legacy 32-bit Guest pointer handling** — `EmuPtr32Mode` provides applicable 32-bit Guest pointer handling in 64-bit Cheat Engine, including ARM little-endian, MIPS little-endian and mirror normalization, and big-endian conversion. This is intended for legacy console layouts; ordinary 64-bit Switch pointers do not need it. Normalization uses heuristic rules with safeguards for selected common value patterns. The configuration window provides an explicit **`32-bit Pointer Mode`** dropdown with `Auto [Active Mode]`, `Off`, `32-bit LE`, `32-bit MIPS LE (Mirror)`, and `32-bit Big Endian`. Adapter-driven mappings stay in `Auto` and display the active mode in real time; manual mappings can lock a mode and save it per process. Changes take effect immediately while a mapping is active.
- **Console-oriented value types** — provides six custom value types: `3 Bytes`, `2 Byte Big Endian`, `3 Byte Big Endian`, `4 Byte Big Endian`, `Float Big Endian` (byte-order conversion for IEEE-754 32-bit single-precision floating-point values), and `Double Big Endian` (8-byte storage). The Double type uses SSE registers and local stack storage without shared global scratch buffers and is designed to support concurrent scan operations. Cheat Engine exposes it through a 32-bit float custom-type interface, so values are converted between the stored 64-bit representation and single-precision values during scans and edits. Full double-precision numeric handling is not available through this interface. A `Value Between` scan may help accommodate a tolerance range but does not restore double-precision search accuracy. Adapters can select scan profiles and disable Fast Scan when a platform or value layout requires it.
- **Optional `'All'` scan expansion and live toggles** — the configuration window adds a global, unchecked-by-default **`Expand 'All' Scan (1B/2B/Custom)`** preference. When enabled, EmuRPM temporarily includes `Byte`, `2 Bytes`, and `Custom types` in CE's `All` scan only while an emulator mapping is active. EmuRPM records the original CE All-scan settings before enabling the additional types. The saved settings are used when the mapping is deactivated or the option is disabled. After an abnormal CE exit, the recovery record is checked on the next startup and the restoration logic is run. Bottom-bar extended value types, 32-bit pointer mode, Disable Fast Scan, and the `All` scan expansion all take effect immediately while a mapping is active, without clicking `Apply` again.
- **Region-edge pointer handling** — with 32-bit pointer mode enabled in 64-bit CE, the mapper includes a narrow 4-byte pointer-read exception for the final four bytes of a mapped region. Other out-of-range reads remain rejected.

### Extensible, localized, and maintainable

- **Modular core architecture** — a compact `autorun/emurpm.lua` entry point loads five isolated core modules under `autorun/emurpm/core/{i18n,hooks,types,mapper,ui}.lua`. The low-level API assembly hooks are isolated in `core/hooks.lua`. The existing adapter registration and language-pack loading interfaces are retained; third-party extensions using these interfaces should generally remain compatible, while extensions that depend on internal implementation details may need review.
- **Adapter extensions** — add a Lua adapter under `autorun/emurpm/adapters/`; the core discovers and registers adapters that implement the existing interface. A normal adapter addition following this interface does not require a core-file edit.
- **Legacy script integration** — supports the `EmuBase`, `EmuAddr`, `EmuSize`, and `EmuNote` global-variable convention, plus the `applyGlobals()` injection entry point for existing or third-party Lua scripts.
- **Language-pack extensions** — language files under `autorun/emurpm/lang/` are discovered dynamically. Language selection can follow the Cheat Engine interface language or Windows UI language, with English fallback and manual selection.
- **User-controlled updater with integrity checks** — checks for updates without automatically downloading or overwriting files. When an update is requested, pending files are downloaded before installation and checked for Lua syntax, internal `VERSION` values, and SHA-256 hashes from the four-column manifest (`rel_path|version|category|sha256`). Digests use LF-normalized content. GitHub Raw is tried first, with jsDelivr as a fallback; GitHub Actions CI also verifies manifest hashes. `updater.lua` checks for directories with `GetFileAttributesW` and creates missing subdirectories level by level with `CreateDirectoryW`, falling back to `lfs.mkdir` when needed. It includes `emurpm/core/*` in core restart detection. Adapter and language-pack updates support hot reload, while core-engine updates require a Cheat Engine restart.
- **High-DPI configuration UI** — provides a custom-scrollbar region editor, status feedback, resolved-value labels, configurable window size, and 12–128 mapping rows. Debug logging is quiet by default and can be enabled from `About & Updates`.

## 🔍 How automatic address resolution works

EmuRPM does not use one universal signature for every emulator. Each adapter uses evidence appropriate to the emulator's own memory model:

| Emulator | Runtime resolution strategy | What it helps identify |
| :--- | :--- | :--- |
| **Eden** | Parses Switch NSO `MOD0` metadata and dynamic relocation information, then evaluates module clusters and memory-region layout. | Main Guest arena, main code, heap blocks, aliases, and optional SubSDK modules. |
| **Ryubing** | Uses an x64-assisted virtual-memory region enumerator, then groups and validates NSO/module candidates and their surrounding memory layout. | Switch main memory, heap blocks, aliases, and optional SubSDK modules. |
| **Azahar** | Searches for and validates the active 3DS page-table structure using page-table and FCRAM mapping characteristics. | 3DS code, heap, linear-memory and optional CRO regions. |
| **melonDS** | Validates NDS header fields and ARM9 entry-point data against candidate RAM regions; also handles the emulator's unified memory-pool layout. | Main RAM, Shared WRAM, ARM7 WRAM, DTCM, cartridge ROM, and DSi-related memory layouts. |
| **PPSSPP** | Queries the emulator's memory-base pointer through its window-message interface (`0xB118`); if that route is unavailable or does not validate, falls back to process-memory topology checks. | PSP user RAM and optional Kernel RAM/Scratchpad regions, including common user-RAM size layouts. |
| **Snes9x** | Scans and cross-validates the runtime `Map` / `WriteMap` structures with SNES memory-map and ROM-header information. | WRAM, save/expansion RAM, ROM and supported enhancement-chip memory. |
| **Mesen** | Analyzes `MesenCore` memory API wrappers/dispatch code and the runtime memory table, with hardware-memory-size checks for the active console core. | Memory symbols and regions across multiple Mesen console cores. |

Adapters also poll the process while active. When a game closes, the adapter clears stale game symbols and mapping state and returns to a waiting state; when a new game or a changed memory layout is detected, it can rebuild the mapping. The exact strategy and supported regions differ by adapter and emulator build.

## 🎮 Supported Emulators

The adapters currently included in the repository are listed below. Availability of individual regions depends on the running game and the emulator's memory layout.

| Emulator | Platform | Mapped regions and adapter highlights |
| :--- | :--- | :--- |
| **Eden** *(Yuzu forks)* | Nintendo Switch (64-bit) | `NsMain`, `NsHeap` / `NsHeap2..N`, `NsAlias` / `NsAlias2..N`; optional `NsSubSdk0..N`. Uses NSO/MOD0-based Guest address resolution. Detects Unity/Unreal Engine signatures and adjusts heap-gap merging; the merge threshold can be customized in adapter settings. |
| **Ryubing** *(Ryujinx)* | Nintendo Switch (64-bit) | `NsMain`, `NsHeap` / `NsHeap2..N`, `NsAlias` / `NsAlias2..N`; optional `NsSubSdk0..N`. Uses a dedicated x64 region scanner and module-cluster validation to identify Switch memory areas. |
| **Azahar** *(Citra / Lime3DS)* | Nintendo 3DS (32-bit ARM) | `CtrCode`, `CtrHeap`, `CtrLinear`; optional `CtrCRO1..N`. Resolves the active page table and checks FCRAM-backed mappings. |
| **melonDS** | Nintendo DS / DSi (32-bit ARM) | `MainRAM (0x02000000)`, optional `SharedWRAM`, `ARM7WRAM`, `DTCM`, and `CartROM`. Uses NDS header/ARM9 validation and supports the unified memory-pool layout. |
| **PPSSPP** | PlayStation Portable (32-bit MIPS Guest) | `UserRAM (0x08800000)`; optional `KernelRAM` and `Scratchpad`. Also registers `CW` / `CWBase` aliases for CWCheat-oriented address use. |
| **Snes9x** *(64-bit and 32-bit builds)* | Super Nintendo / SFC | `SnesWRAM (0x7E0000)`; SA-1 `SnesBWRAM (0x400000)` or SuperFX `SnesFxRAM (0x700000)` when detected. Optional save RAM, ROM, and CX4/OBC1 coprocessor regions. Applies SNES-specific scan settings, including 3-byte values and Fast Scan handling. |
| **Mesen** | SNES, GBA, NES/FDS, GB/GBC, SMS/Game Gear, PCE/CD/Arcade, WonderSwan | Identifies the active console core and exposes available platform memory symbols, including system RAM, save RAM, ROM, and selected expansion/graphics memory. Uses host-address symbol conventions for legacy table compatibility. |

### Address symbols and compatibility

For adapters that use Guest-native mapping, console-side symbols and corresponding Host-address symbols are registered where available. For example, `NsMain` represents the Guest address, while `NsMainHost` represents the emulator-process address backing that region.

**Mesen is intentionally different:** it retains host-address symbols such as `SnesWRAM` and `GameRAM` for compatibility with existing `.ct` tables. Do not assume every adapter uses the same symbol-address convention.

## 🧩 Custom mapping guide

Use the mapping editor for unsupported emulators, extra memory areas, or a custom layout that differs from an adapter's defaults.

| Field | Meaning |
| :--- | :--- |
| **Host Base Address** | Start address of the memory block in the emulator process. Accepts numeric addresses and CE-resolvable symbols/expressions. |
| **Guest Virtual Start** | Console-side virtual address where the Host block should appear in Cheat Engine. |
| **Region Size** | Number of bytes to map. Leave blank for the mapper's automatic range handling; overlap and address-space checks still apply. |
| **Region Note** | A descriptive label for the region. Can also resolve an `EmuNote` global variable. |
| **Enable / Region** | Includes or excludes the row from the active mapping. |

The **Preset Vars** button fills empty fields with the familiar `EmuBase1`, `EmuAddr1`, `EmuSize1`, and `EmuNote1` variable names (and corresponding numbered names for later rows). This is useful when an existing Lua script or third-party adapter defines the actual values.

For a supported emulator, `Auto Address` runs the adapter's detection pass and previews its current region values. Click **Apply** without editing to resume adapter-driven automatic mode. Checking or unchecking optional adapter regions does not interrupt background tracking, and those selections are retained during incremental refreshes. Only editing address, virtual start, size, or note fields switches to manual override mode; the adapter's background timer is paused so it does not overwrite the custom values. Select `Auto Address` and apply again to return to automatic detection.

For an unsupported process, select **Apply Emu Mapping [Manual Setup]** and create a manual profile. Saved manual profiles are keyed by process name and can be auto-applied on later attachments.

## 📦 Installation

1. Download the latest ZIP from **[Releases](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/releases)**.
2. Extract `emurpm.lua` and the `emurpm` folder directly into `Cheat Engine/autorun/`. If you use `Code → Download ZIP`, copy the contents of its `autorun/` folder into `Cheat Engine/autorun/`.
3. Restart **Cheat Engine**. The **`Emulator Memory`** menu will appear in the top menu bar.

> Users upgrading from v2.x or earlier to v3.0.0 must manually download and overwrite with the Release ZIP once because v3.0.0 introduces the new emurpm/core/ directory layout. Starting from v3.0.0, the updater can create missing directories required by subsequent updates. Supported updates can be installed through Cheat Engine, while updates to core modules still require a restart as prompted.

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

1. Start a supported emulator and attach Cheat Engine to its process.
2. Select **`Emulator Memory` → `Apply Emu Mapping [Ready: <Emulator>]`** to start the adapter and apply its mapping.
3. To activate mappings automatically when attaching to a process, enable **`Auto-apply mapping on process attach`** in **`Configure Memory Mapping`**.
4. Scan values, open the Memory Viewer, trace pointer chains, or use supported console-native addresses. For 8/16-bit retro consoles or big-endian hosts, enable **`Expand 'All' Scan (1B/2B/Custom)`** to search with CE's `All` type; it is off by default, and the restoration logic runs when native mode is restored.
5. Open **`Configure Memory Mapping`** to inspect the detected regions, enable optional regions, or adjust a mapping. Changing optional adapter region checkboxes keeps background tracking active, and selections are retained during incremental refreshes; editing address, virtual start, size, or note fields switches to manual override mode. Use **`Auto Address`** to preview the adapter's current detection result.
6. To configure an unsupported emulator, choose **`Apply Emu Mapping [Manual Setup]`**, define its Host/Guest ranges, and save the manual profile.
7. To restore normal CE memory access, select **`Emulator Memory` → `Restore Native Memory Mode`**.
8. To inspect diagnostic output, enable **`Enable Debug Log`** in **`About & Updates`**. Logging is quiet by default.

## ⚠️ Compatibility Notes

- EmuRPM maps emulator-process memory to console Guest address ranges; it does not emulate a console CPU/GPU or execute console cheat engines.
- Cheat-code compatibility refers to address layouts. Format-specific commands, conditions, button activators, encryption, and code handlers are not automatically converted into Cheat Engine table syntax.
- Automatic detection depends on each emulator adapter's supported memory structures and build behavior. A future upstream change may require an adapter update.
- Optional memory regions are game-dependent. Confirm the relevant region is enabled before using its address.
- 32-bit Guest pointer handling is intended for applicable legacy console layouts. It is separate from the host process's pointer width.
- External writes can bypass emulator-side bookkeeping, especially GPU dirty-page tracking. A successful memory write does not guarantee that every GPU-rendered texture or visual effect refreshes immediately.
- `EmuWPM` read-only page handling is conditional and is not a guarantee that every protected or GPU-managed page can be safely modified.

## 🤝 Contributing & Feedback

- **Bug reports:** use the [Bug Report / Issue form](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/issues/new/choose) and include the relevant CE, EmuRPM, and emulator versions when possible.
- **Adapter requests:** use the same [Issue form selector](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/issues/new/choose) and select **Adapter Request**.
- **Feature ideas:** submit a [Feature Request](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/issues/new/choose) with the use case and expected behavior.
- **Code contributions:** read the [Contributing Guide](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/Contributing-Guide), then open a [Pull Request](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/pulls).

## 🙏 Acknowledgments

The core API-hooking foundation (`ReadProcessMemory`, `WriteProcessMemory`, and `VirtualQueryEx`) is based on the original [`emurpm.lua`](https://github.com/cheat-engine/cheat-engine/blob/master/Cheat%20Engine/bin/autorun/emurpm.lua) by **Dark Byte (Cheat Engine)** and has been substantially reworked and extended for this plugin suite. Thanks to Dark Byte for creating Cheat Engine and the original emulator memory-remapping implementation.

## 📄 License

Licensed under **GNU General Public License v3.0 (GPL-3.0)**. Author: **Riki**.
