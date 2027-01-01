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
  <a href="https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/releases/latest"><img src="https://img.shields.io/github/v/release/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin?display_name=tag&sort=semver" alt="最新版本"></a>
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-GPL--3.0-blue" alt="GPL-3.0 许可证"></a>
  <img src="https://img.shields.io/badge/platform-Cheat%20Engine%20%7C%20Windows-5b6ee1" alt="Cheat Engine · Windows">
  <img src="https://img.shields.io/badge/emulators-Switch%20%C2%B7%203DS%20%C2%B7%20NDS%20%C2%B7%20PSP%20%C2%B7%20SNES-7c3aed" alt="支持 Switch、3DS、NDS、PSP 和 SNES 模拟器">
  <img src="https://img.shields.io/badge/Lua-CE%20autorun-FFB003" alt="Lua · Cheat Engine autorun">
</p>

<p align="center">
  <a href="https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki">使用文档</a> ·
  <a href="https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/releases/latest">下载</a> ·
  <a href="#-核心功能">核心功能</a> ·
  <a href="#-已支持模拟器">已支持模拟器</a> ·
  <a href="#-安装步骤">安装步骤</a> ·
  <a href="#-快速开始">快速开始</a>
</p>

EmuRPM 是一套面向 **Cheat Engine (CE)** 的 `autorun` 插件，用于自动识别受支持的模拟器进程、解析游戏内存区域，并按对应游戏机的原生虚拟地址布局映射到 CE。

模拟器升级时，内存池可能重新分配，内存区域可能拆分或合并，内部结构也可能变化。EmuRPM 的适配器因此会结合模拟器自身的运行时结构、内存区域拓扑、API 查询及结构特征来定位内存，而不是只依赖用户手工维护的某一个宿主机基址或每款游戏独立的指针链。

用户可以在 CE 中扫描数值、浏览映射内存、追踪指针、使用兼容的游戏机原生地址，也可以自行定义客户机地址与宿主机地址之间的映射关系。

## 📚 文档入口

- **[项目 Wiki](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki)**：安装、使用手册、内存映射、扫描、地址兼容性及故障排查。
- **[开发者中心 Developer Center](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Developer-Guide)**：开发文档、接口说明及贡献指引。
  - [开发者指南](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Developer-Guide)
  - [内部架构概览](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Architecture-Overview)
  - [适配器开发](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Adapter-Development)
  - [语言包开发](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Language-Pack-Development)
  - [贡献指南](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Contributing-Guide)

## ❤️ 项目初衷

任天堂游戏陪伴了我的童年，也留下了许多至今难忘的快乐。模拟器让这些经典作品跨越时间与硬件的限制，在今天依然能够被重新体验，也让一代代玩家有机会重温那些珍贵的回忆。EmuRPM 希望为复古游戏社区贡献一份力量，让经典游戏的内存探索与研究更加便捷。期待更多玩家和开发者加入，一起完善工具、分享经验，让复古游戏的乐趣持续传承。

## ✨ 核心功能

### 面向模拟器内存布局变化的自动识别

- **自动识别模拟器**：附加受支持的模拟器进程后，插件自动识别进程并选择对应适配器。
- **基于运行时结构的自动寻址**：适配器结合模拟器模块元数据、页表、内存映射、导出 API、可执行文件头及内存区域拓扑等信息，动态解析当前宿主机地址，而不是单纯依赖某一个固定基址。
- **周期性重新校验**：适配器在运行期间持续检查模拟器状态，识别游戏加载、关闭及映射变化；当游戏内存特征发生变化时，重新整理内存区域信息。
- **按游戏内存结构拆分映射**：根据具体模拟器的内存模型，分别识别主内存、堆、别名区、线性内存、模块、存档区及扩展内存，而不是将整个模拟器进程视为一整块 RAM。
- **减少逐游戏寻址维护**：对于适配器已覆盖的模拟器版本和游戏布局，自动识别可以减少单独编写 CE AOB 脚本或维护宿主机地址指针链的需要。遇到特殊游戏布局或上游结构变化时，仍可能需要调整适配器或进行手动配置。

> **兼容性说明：** 这种设计能够适应宿主机地址迁移，并在相关运行时结构保持可识别时兼容部分模拟器版本变化；但不代表未来所有模拟器版本都能保证无需更新插件。若上游版本大幅改变内部数据结构，仍可能需要维护对应适配器。

### 原生地址映射与 Cheat Engine 集成

- **游戏机原生客户机地址**：将模拟器进程中的 Host 内存区域映射到对应主机平台的 Guest 虚拟地址，使 CE 中的地址与熟悉的游戏机内存布局相对应。
- **内存 API 映射**：通过映射层处理 CE 的 `ReadProcessMemory`、`WriteProcessMemory` 和 `VirtualQueryEx` 操作，使 CE 原有的内存读取、写入、扫描及内存视图工作流能够使用映射后的 Guest 地址。
- **在映射区域内进行针对性扫描**：扫描可以限定在已识别的游戏内存区域，并使用游戏机原生地址。这样可以缩小搜索地址范围并减少无关候选结果；实际变化取决于具体游戏、启用的映射区域和扫描条件。
- **金手指地址互通**：对于地址布局兼容的格式，同一个游戏机原生地址可以在 CE 与对应金手指工作流中直接对应和参考。这里指地址层面的互通，并非自动转换所有金手指指令或代码格式。
- **兼容常见主机金手指地址体系**：支持 Atmosphère Switch 金手指的 `[040]`、`[041]`、`[042]` 地址布局，以及 PSP CWCheat、NDS ARDS 风格地址和 SNES PAR 风格地址范围。这里指地址布局映射兼容，并不意味着不同格式的指令、条件和命令会自动转换为 CE 表格语法。

### 自定义映射配置

- **最多 128 个映射区域**：默认提供 12 行配置，并可扩展至 128 行，满足复杂内存布局的分段映射需求。
- **每个区域独立配置**：可分别设置启用状态、Host Base Address、Guest Virtual Start、Region Size 和备注。
- **灵活的地址输入方式**：地址栏支持十六进制数值、CE 可解析的符号/地址表达式、插件全局变量及受限算术表达式。映射不必局限于固定数值，也可结合模块符号和现有 Lua 脚本动态计算。
- **区域大小可选**：可以指定精确区域大小，也可以留空按映射器的范围计算规则处理；仍受地址空间上限和区域重叠检查约束。
- **映射校验与结果预览**：配置窗口显示地址解析结果；无效地址或 Guest 地址范围冲突的区域会被跳过，并给出诊断原因。解析结果标签支持点击复制。
- **按进程保存手动方案**：自定义映射可按进程名保存，并在之后重新附加时加载。启用自动应用后，可在匹配进程打开时自动启用已保存的手动配置。
- **自动/手动自由切换**：通过 `Auto Address` 预览适配器识别到的区域；不修改文本配置直接 `Apply` 可恢复适配器自动模式。勾选或取消勾选适配器的可选区域不会中断后台自动跟踪，并会在增量刷新时保留；只有修改地址、Guest 起址、大小或备注文本框才会切入手动覆盖模式。再次执行 `Auto Address` 可返回自动识别。
- **恢复 CE 原生内存模式**：通过 `Restore Native Memory Mode` 取消当前映射，让 Cheat Engine 的内存 API 恢复正常进程内存访问行为。
- **未支持模拟器也能使用**：选择 `Apply Emu Mapping [Manual Setup]`，即可为没有内置适配器的进程手动建立内存映射。

### 内存访问与扫描能力

- **完整区间边界检查**：`EmuRPM` 和 `EmuWPM` 会检查完整读写范围，包括地址溢出和区域末尾条件，再执行地址转换，避免单次读写请求越过当前映射区域。
- **只读页面写入支持**：在 64 位 Cheat Engine 下，部分受支持的只读页面可在写入时临时调整权限，并尝试恢复原有保护属性；恢复失败会留下诊断计数。
- **线程级原生内存旁路**：适配器读取或检查模拟器宿主机内存时，可让当前调用线程临时绕过 EmuRPM 映射。支持嵌套调用，常规扫描期间不需要全局摘除内存钩子。
- **旧式 32 位客户机指针处理**：`EmuPtr32Mode` 为 64 位 CE 提供适用的 32 位客户机指针处理，包括 ARM 小端、MIPS 小端及镜像地址归一化、大端转换。该功能主要面向旧式主机内存布局，普通 64 位 Switch 指针并不需要；归一化采用启发式规则，并针对部分常见数值模式设置保护条件。配置窗口现提供显式的 **`32位指针模式`** 下拉框，包括 `Auto [生效模式]`、`关闭`、`32位小端 (ARM / x86)`、`32位 MIPS 小端 (镜像剥离)` 和 `32位大端 (Big Endian)`。适配器运行时保持 `Auto` 并实时反显生效模式；纯手动映射可锁定模式并按进程保存。映射激活期间切换后立即生效。
- **主机专用数值类型**：提供 6 种自定义数值类型：`3 Bytes`、`2 Byte Big Endian`、`3 Byte Big Endian`、`4 Byte Big Endian`、`Float Big Endian`（对 IEEE-754 32 位单精度浮点数据执行大端字节序转换）和 `Double Big Endian`（8 字节存储）。Double 类型使用 SSE 寄存器和局部栈空间处理数据，不依赖共享全局中转缓冲区，设计上用于支持并发扫描场景。但 CE 的自定义数值类型通过 32 位浮点接口桥接，扫描及编辑时需要在 64 位存储格式与单精度浮点数之间进行转换，因此不能通过该接口实现完整的双精度数值处理。`Value Between` 区间扫描可用于设置一定的搜索容差，但不能恢复双精度搜索能力。适配器还可选择对应平台的扫描配置，并在特定主机或数值布局需要时关闭 Fast Scan。
- **可选 `All` 类型搜索扩展与底栏即时生效**：配置窗口新增默认关闭的全局偏好 **`All类型搜索扩展 (1B/2B/自定义)`**。启用后，仅在模拟器映射激活期间自动将 `Byte`、`2 Bytes` 和 `Custom types` 纳入 CE 的 `All` 搜索。启用扩展前，EmuRPM 会记录 CE 原有的 All 扫描选项。映射停用或关闭该功能时，会根据保存的设置执行恢复；如果 CE 异常退出，下次启动时会检查恢复记录并执行相应的恢复处理。底栏扩展数值类型、32 位指针模式、关闭 Fast Scan 和 `All` 搜索扩展在映射激活期间均可即时生效，无需重新点击“应用映射”。
- **区域末尾指针处理**：在 64 位 CE 且启用 32 位指针模式时，针对映射区域末尾最后 4 字节的指针读取提供有限特例；其他越界读取仍会被拒绝。

### 可扩展、可本地化、便于维护

- **模块化核心架构**：精简入口 `autorun/emurpm.lua` 加载 5 个相互隔离的核心模块：`autorun/emurpm/core/{i18n,hooks,types,mapper,ui}.lua`。底层 API 汇编钩子独立封装在 `core/hooks.lua`；保留现有适配器注册和语言包加载接口。基于这些接口开发的第三方扩展通常可以继续使用；如果扩展依赖核心内部实现或未公开的内部变量，则可能需要检查兼容性。
- **适配器扩展**：将 Lua 适配器放入 `autorun/emurpm/adapters/`，核心会自动发现并注册符合接口要求的适配器。按现有接口新增适配器通常无需修改核心文件。
- **兼容外部脚本**：支持 `EmuBase`、`EmuAddr`、`EmuSize`、`EmuNote` 等全局变量约定，并提供 `applyGlobals()` 注入入口，方便现有 Lua 脚本或第三方适配器直接提交映射信息。
- **语言包扩展**：动态发现 `autorun/emurpm/lang/` 下的语言文件。语言可跟随 CE 界面语言或 Windows UI 语言自动选择，也可手动指定；无法识别时回退到英文。
- **带完整性校验的用户主动更新**：启动时进行非阻塞更新检查，但不会自动下载覆盖文件。用户主动发起更新后，更新器先下载待更新文件，再检查 Lua 语法、文件内部 `VERSION` 及四列清单（`rel_path|version|category|sha256`）中的 SHA-256 摘要；摘要按统一 LF 换行格式计算。下载优先使用 GitHub Raw，失败时回退 jsDelivr；GitHub Actions CI 也会核对清单摘要。`updater.lua` 使用 `GetFileAttributesW` 检查目录，并优先通过 `CreateDirectoryW` 逐级创建缺失子目录；需要时回退到 `lfs.mkdir`。更新器将 `emurpm/core/*` 纳入核心重启判定。适配器和语言包支持热重载，核心模块更新后按提示重启 CE。
- **高分屏配置界面**：提供自绘滚动条、状态反馈、解析结果显示、窗口尺寸记忆和 12–128 行映射配置。默认不输出大量控制台日志，需要时可在 `About & Updates` 中开启调试日志。

## 🔍 自动寻址如何适应模拟器变化

EmuRPM 并非对所有模拟器使用同一种扫描特征，而是根据各模拟器自身的内存模型选择不同识别依据：

| 模拟器 | 运行时寻址策略 | 主要识别内容 |
| :--- | :--- | :--- |
| **Eden** | 解析 Switch NSO 的 `MOD0` 元数据及动态重定位信息，再结合模块簇和内存区域布局进行判断。 | 主 Guest Arena、主代码、堆区块、别名区及可选 SubSDK 模块。 |
| **Ryubing** | 使用 x64 辅助的虚拟内存区域枚举器，对内存区域进行分组，并验证 NSO/模块候选及其周边内存布局。 | Switch 主内存、堆区块、别名区及可选 SubSDK 模块。 |
| **Azahar** | 根据页表特征和 FCRAM 映射特征，搜索并校验当前活动的 3DS 页表结构。 | 3DS 代码、堆、线性内存及可选 CRO 区域。 |
| **melonDS** | 校验 NDS 头部字段、ARM9 入口点与候选 RAM 区域之间的关系，并处理模拟器统一内存池布局。 | 主 RAM、Shared WRAM、ARM7 WRAM、DTCM、卡带 ROM 及 DSi 相关内存布局。 |
| **PPSSPP** | 优先通过窗口消息接口（`0xB118`）查询模拟器内存基址；接口不可用或结果未通过校验时，回退到进程内存拓扑检查。 | PSP 用户 RAM，以及可选 Kernel RAM / Scratchpad；同时校验常见用户 RAM 容量布局。 |
| **Snes9x** | 扫描并交叉校验运行时 `Map` / `WriteMap` 结构，并结合 SNES 内存映射和 ROM 头部信息判断。 | WRAM、存档/扩展 RAM、ROM 及受支持增强芯片的内存。 |
| **Mesen** | 分析 `MesenCore` 内存 API 包装函数/分发代码及运行时内存表，并通过硬件内存尺寸特征校验当前主机核心。 | 多种 Mesen 主机核心的内存符号和区域。 |

适配器在运行期间还会周期性检查进程状态。游戏关闭时，适配器清理过期的游戏符号和映射状态，并返回等待状态；检测到新游戏或内存布局发生变化时，可重新构建映射。各适配器的检测策略及可用区域会因模拟器和构建版本而异。

## 🎮 已支持模拟器

下表列出仓库当前集成的适配器。各区域是否可用，取决于当前游戏及模拟器的内存布局。

| 模拟器 | 目标平台 | 映射区域与适配器特点 |
| :--- | :--- | :--- |
| **Eden** *(Yuzu 分支)* | Nintendo Switch（64位） | `NsMain`、`NsHeap` / `NsHeap2..N`、`NsAlias` / `NsAlias2..N`；可选 `NsSubSdk0..N`。基于 NSO/MOD0 结构解析 Guest 地址；识别 Unity/Unreal Engine 特征并调整堆间隙合并策略，合并阈值可在适配器配置中自定义。 |
| **Ryubing** *(Ryujinx)* | Nintendo Switch（64位） | `NsMain`、`NsHeap` / `NsHeap2..N`、`NsAlias` / `NsAlias2..N`；可选 `NsSubSdk0..N`。使用专用 x64 区域扫描器及模块簇校验识别 Switch 内存区域。 |
| **Azahar** *(Citra / Lime3DS)* | Nintendo 3DS（32位 ARM） | `CtrCode`、`CtrHeap`、`CtrLinear`；可选 `CtrCRO1..N`。识别活动页表并校验 FCRAM 映射。 |
| **melonDS** | Nintendo DS / DSi（32位 ARM） | `MainRAM (0x02000000)`；可选 `SharedWRAM`、`ARM7WRAM`、`DTCM`、`CartROM`。结合 NDS 头部/ARM9 信息识别，并支持统一内存池布局。 |
| **PPSSPP** | PlayStation Portable（32位 MIPS 客户机） | `UserRAM (0x08800000)`；可选 `KernelRAM`、`Scratchpad`。同时注册 `CW` / `CWBase` 等 CWCheat 相关别名。 |
| **Snes9x** *(64位及32位版本)* | Super Nintendo / SFC | `SnesWRAM (0x7E0000)`；检测到 SA-1 时映射 `SnesBWRAM (0x400000)`，检测到 SuperFX 时映射 `SnesFxRAM (0x700000)`。还可选映射存档 RAM、ROM 和 CX4/OBC1 协处理器内存，并应用 SNES 专用扫描配置。 |
| **Mesen** | SNES、GBA、NES/FDS、GB/GBC、SMS/Game Gear、PCE/CD/Arcade、WonderSwan | 识别当前主机核心，并提供对应平台可用的内存符号，包括系统 RAM、存档 RAM、ROM 及部分扩展/图形内存；在可用时还包括 NES/FDS/MMC5 内存、GB HRAM、SNES SA-1/SuperFX 内存和 PCE CD/Arcade Card 内存。为兼容旧 CT 表，保留宿主机地址符号约定。 |

### 地址符号说明

采用 Guest 原生地址映射的适配器，会在适用时注册游戏机地址符号及对应的 Host 地址符号。例如 `NsMain` 表示 Guest 地址，`NsMainHost` 表示该区域在模拟器进程中的宿主机地址。

**Mesen 有意采用不同方式：** 为兼容既有 `.ct` 表，Mesen 保留 `SnesWRAM`、`GameRAM` 等宿主机地址符号约定。使用时不要假设所有适配器的符号地址含义完全相同。

## 🧩 自定义地址映射指南

对于尚未支持的模拟器、额外内存区域，或与适配器默认配置不同的内存布局，可以使用映射配置器自行建立映射。

| 配置项 | 说明 |
| :--- | :--- |
| **Host Base Address** | 模拟器进程中内存块的起始地址。支持数值地址及 CE 可解析的符号/表达式。 |
| **Guest Virtual Start** | 希望该 Host 内存块在 CE 中对应的游戏机虚拟起始地址。 |
| **Region Size** | 映射字节数。留空时按映射器的范围计算规则处理，仍会进行地址空间上限和区域重叠校验。 |
| **Region Note** | 区域说明文字，也可引用 `EmuNote` 全局变量。 |
| **Enable / Region** | 控制该区域是否参与当前映射。 |

点击 **Preset Vars**，可为尚未填写的字段预置 `EmuBase1`、`EmuAddr1`、`EmuSize1`、`EmuNote1` 等变量名，后续区域按序号递增。这适合已有 Lua 脚本或第三方适配器提供实际地址数值的情况。

对于已有适配器的模拟器，点击 **Auto Address** 会执行一次自动识别并预览当前区域。保持文本配置不变并点击 **Apply**，即可恢复适配器驱动的自动模式。勾选或取消勾选适配器的可选区域不会中断后台自动跟踪，并会在增量刷新时保留；只有修改地址、Guest 起址、大小或备注文本框才会切入手动覆盖模式，后台适配器定时器会暂停，避免自动扫描覆盖用户的自定义值。再次点击 **Auto Address** 并应用，即可回到自动识别。

对于没有内置适配器的进程，选择 **Apply Emu Mapping [Manual Setup]** 创建手动配置。保存后的手动方案按进程名区分，后续可自动加载。

## 📦 安装步骤

1. 前往 **[Releases 发布页](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/releases)** 下载最新版 ZIP。
2. 将解压得到的 `emurpm.lua` 和 `emurpm` 文件夹直接放入 `Cheat Engine/autorun/`。如果通过 `Code → Download ZIP` 下载，请将压缩包内 `autorun/` 文件夹中的内容复制到 `Cheat Engine/autorun/`。
3. 重启 **Cheat Engine**，顶部菜单栏将出现 **`Emulator Memory`**。

> v2.x 及更早版本升级至 v3.0.0 因新增了 emurpm/core/ 模块化目录结构，请手动下载最新 Release ZIP 覆盖 Cheat Engine/autorun/ 一次；从 v3.0.0 起，更新器可在安装后续更新时自动创建所需的新增子目录。符合更新器规则的后续文件更新可通过 CE 在线完成；涉及核心模块的更新仍需按提示重启 CE。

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

1. 启动受支持的模拟器，并在 CE 中附加（Attach）该模拟器进程。
2. 点击 **`Emulator Memory` → `Apply Emu Mapping [Ready: <Emulator>]`**，启动适配器并应用映射。
3. 如需在附加进程时自动启用映射，可在 **`Configure Memory Mapping`** 中勾选 **`Auto-apply mapping on process attach`**。
4. 在 CE 中扫描数值、打开 Memory Viewer、追踪多级指针，或使用受支持的游戏机原生地址。玩 8/16 位复古主机或大端主机时，如需使用 CE 的 `All` 类型一键搜索，可勾选 **`All类型搜索扩展 (1B/2B/自定义)`**；该选项默认关闭，恢复原生模式时会执行 CE 原设置的恢复逻辑。
5. 打开 **`Configure Memory Mapping`** 查看自动识别结果、启用可选区域或调整映射。勾选或取消勾选适配器的可选区域不会中断后台跟踪，增量刷新时也会保留；修改地址、Guest 起址、大小或备注文本框会进入手动覆盖模式。可通过 **`Auto Address`** 预览当前识别结果。
6. 如需配置未内置支持的模拟器，选择 **`Apply Emu Mapping [Manual Setup]`**，设置 Host/Guest 地址范围并保存手动方案。
7. 如需恢复 CE 原生内存访问，可选择 **`Emulator Memory` → `Restore Native Memory Mode`**。
8. 如需查看诊断输出，可在 **`About & Updates`** 中启用 **`Enable Debug Log`**。默认情况下控制台日志保持静默。

## ⚠️ 兼容性说明

- EmuRPM 负责将模拟器进程内存映射到游戏机 Guest 地址范围，不负责模拟主机 CPU/GPU，也不负责执行主机金手指引擎。
- 金手指兼容主要指地址布局。格式专属命令、条件、按键激活、加密机制及代码处理器不会自动转换为 CE 表格语法。
- 自动识别依赖各适配器所使用的模拟器内存结构及构建行为。未来上游版本改变相关结构时，可能需要更新适配器。
- 可选内存区域依赖具体游戏。使用地址前应确认对应区域已启用。
- 32 位 Guest 指针处理针对适用的旧式主机内存布局，与宿主机进程的指针宽度是不同概念。
- CE 外部写入可能绕过模拟器内部状态更新，尤其是 GPU 脏页追踪。内存写入成功不代表所有 GPU 贴图或画面效果都会立即刷新。
- `EmuWPM` 的只读页面写入处理受页面类型及适配器支持范围限制，不保证所有受保护或 GPU 管理页面均可安全修改。

## 🤝 反馈与贡献

- **问题反馈**：使用 [Bug Report / 问题报告表单](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/issues/new/choose)，尽量提供 CE、EmuRPM 和模拟器版本及复现步骤。
- **请求新增模拟器**：在 [Issue 模板选择页](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/issues/new/choose) 中选择 **Adapter Request**。
- **功能建议**：通过 [Feature Request](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/issues/new/choose) 描述使用场景、当前问题和期望行为。
- **参与代码贡献**：先阅读[贡献指南](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/wiki/CN-Contributing-Guide)，然后通过 [Pull Requests](https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin/pulls) 提交修改。

## 🙏 致谢

本项目的核心 API Hook 思路（`ReadProcessMemory`、`WriteProcessMemory` 和 `VirtualQueryEx`）基于 Cheat Engine 作者 **Dark Byte** 的原版 [`emurpm.lua`](https://github.com/cheat-engine/cheat-engine/blob/master/Cheat%20Engine/bin/autorun/emurpm.lua) 进行重构和扩展。感谢 Dark Byte 创建 Cheat Engine 及原始模拟器内存映射实现。

## 📄 开源协议

本项目基于 **GNU General Public License v3.0（GPL-3.0）** 开源。作者：**Riki**。
