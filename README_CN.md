# CheatEngine-Emulator-Memory-Plugin (EmuRPM)

[English](./README.md) | **简体中文**

一套面向 **Cheat Engine** 的 `autorun` 模拟器自动寻址与原生内存虚拟化插件套件。

告别每次重启模拟器都乱跳的宿主机内存地址——本插件将模拟器的客户机内存按**游戏机原生虚拟地址**直接映射到 CE 中，让 **CE 常规扫描、多级指针追踪与各平台金手指地址（大气层 / CWCheat / ARDS / PAR）实现 1:1 无缝通用**。

## ✨ 核心亮点
- **零配置插件化运行**：放进 `Cheat Engine/autorun/` 即自动加载，附加模拟器后自动识别，无需再手动打开或勾选各类寻址 CT 表。
- **原生虚拟地址，与金手指 1:1 通用**：Switch 大气层三基址（`[040] NsMain` / `[041] NsHeap` / `[042] NsAlias`）、PSP `CW+偏移`、NDS `02xxxxxx`、3DS `00/08/14/30`、SFC `7E/7F/40/70` 全部零心算直连。
- **启发式 32 位多级指针净化 (`EmuPtr32Mode`)**：让 64 位 CE 无缝解析 32 位主机多级指针，按主机架构细分为 ARM 小端、MIPS 小端+镜像剥离、大端 `bswap` 模式；常规大块扫描完全不受影响，对精确整数 Double（绝对值 ≤ 2²¹）与特定浮点位型（`2.0f / -0.0f / -2.0f`）加有过滤护栏，并支持处理区域末尾 4 字节指针（如 GBA `0x03007FFC`）。
- **跨界安全保护与只读页穿透写入 (`EmuRPM` / `EmuWPM`)**：64 位与 32 位钩子均严格执行 `[addr, addr + size)` 完整区间越界拦截防写穿宿主机，并通过按线程原生旁路（`EmuBypassTid`，基于 `gs:[48]`/`fs:[24]`）消除多线程扫表竞态；64 位 CE 额外支持对 Switch GPU 写追踪只读页与只读常量做白名单最小化提权（`0x02→0x04`、`0x20→0x40` 及兜底 RWX）、还原前保护属性复查与 `EmuWpmRestoreFailCount` 失败计数诊断。外部直写会绕过模拟器 GPU 页故障脏页追踪（CPU 游玩数值正常生效；GPU 缓存贴图可能不会立即重绘）。
- **高分屏防留白 UI + 手动配置按进程记忆**：支持 12~128 槽位自绘滑块滚动（200% DPI 实测无错位）；未内置支持的模拟器支持按进程名自动记忆手动配置；随时可在“全自动 / 模拟器手动微调 / 纯手动”间无缝切换。
- **中英双语自动适配 & 热插拔扩展**：自动跟随 CE / Windows 语言（默认英文兜底），支持菜单即时切换；新模拟器或新语言包丢进 `adapters/` 或 `lang/` 目录即可自动识别，无需修改核心代码。
- **内置一键更新器**：启动静默后台检查（不卡顿、不私自覆盖），支持**存量文件更新**与**新增模拟器/语言包增量拉取**（GitHub + jsDelivr 双源容灾）。

## 🎮 已支持模拟器一览

| 模拟器 | 目标平台 | 映射区域（默认激活 / 填入待命） | 核心特性 |
| :--- | :--- | :--- | :--- |
| **Eden** *(Yuzu 分支)* | Switch (64位) | **激活**：`NsMain`、`NsHeap1..K`、`NsAlias1..N`<br>**待命**：`NsSubSdk0..M` | Fastmem `MOD0`/`DT_RELA` 自动还原，Unity/UE 自动主堆空隙合并，4KB VQE 实时抠空洞 |
| **Ryubing** *(Ryujinx)* | Switch (64位) | **激活**：`NsMain`、`NsHeap1..K`、`NsAlias1..N`<br>**待命**：`NsSubSdk0..M` | 内置 x64 汇编极速内存岛扫描器，PPTC 安全引擎识别，单调只增不减区间锁 |
| **Azahar** *(Citra / Lime3DS)* | 3DS (32位) | **激活**：`CtrCode`、`CtrHeap`、`CtrLinear`<br>**待命**：`CtrCRO1..N` | 8MB `PageTable` 五重指纹+体量评分，Vulkan 置 0 页弥合，FCRAM 防重影锚定裁剪 |
| **melonDS** | NDS / DSi (32位) | **激活**：`MainRAM (0x02000000)`<br>**待命**：`SharedWRAM`、`ARM7WRAM`、`DTCM`、`CartROM` | 卡带头 + 任天堂 Logo/CRC16 双校验，统一 `0x10DC000` 池识别，DSi 16MB 适配 |
| **PPSSPP** | PSP (32位) | **激活**：`UserRAM (0x08800000)`<br>**待命**：`KernelRAM`、`Scratchpad` | `0xB118` 官方消息 + 拓扑兜底，32/64MB 防镜像校验，`CW` 符号 + MIPS 镜像指针剥离 |
| **Snes9x** *(64 & 32位)* | SNES / SFC | **激活**：`SnesWRAM (0x7E0000)` + SA-1 `SnesBWRAM (0x400000)` / SuperFX `SnesFxRAM (0x700000)`<br>**待命**：`SnesSRAM`、`SnesROM`、`CX4/OBC1` | 零版本偏移 `Map[4096]` 静态绿字锚点，自动开 3 Bytes 类型与关闭快速扫描守护 |
| **Mesen** | SFC / GBA / FC / GB / GBC / SMS / PCE / WS | **激活**：各机种主内存（含 FC 磁碟机/MMC5 双 RAM、GB 高速零页、SA-1/SuperFX、PCE 超级光盘与 2MB 街机卡）<br>**待命**：存档 RAM / 只读 ROM | 动态反汇编 `MesenCore.dll` 导出表，7 大机种硬件尺寸指纹自动识别 |

*注：`Mesen` 为兼容旧版 `.ct` 表而将 `SnesWRAM`、`GameRAM` 等符号注册为宿主机地址；其余现代适配器均注册为客户机原生虚拟地址（宿主机地址另附 `+ *Host` 符号）。*

## 📦 安装步骤
1. 前往 **[Releases 发布页](https://github.com/qiuyang1008/CheatEngine-Emulator-Memory-Plugin/releases)** 下载最新版 ZIP 压缩包，将解压出来的 **`emurpm.lua`** 与 **`emurpm`** 文件夹**直接放入 `Cheat Engine/autorun/` 目录内** *(若通过页面右上角 `Code → Download ZIP` 下载，请将其中的 `autorun/` 文件夹内容合并复制到 `Cheat Engine/autorun/`)*。
2. 确认最终目录结构如下：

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

3. 重启 **Cheat Engine**，顶部菜单栏会出现 **`Emulator Memory`**。

## 🚀 使用方式
1. 打开模拟器并在 CE 中附加（Attach）该模拟器进程。
2. 点击顶部菜单 **`Emulator Memory` → `应用模拟映射 [待生效: 模拟器名]`** 即可开始自动寻址与映射。
   - 若希望每次附加进程自动生效，打开 `配置模拟映射关系` 勾选 **`附加进程时自动应用映射`** 即可。
3. 需要微调区域或勾选待命区（如 `NsSubSdk`、`CtrCRO`、`SnesROM`）时，在配置窗口修改后点 **`应用映射`** 即切为 `[模拟器·手动]`；想恢复全自动只需点顶部的 **`自动寻址`** 再点 **`应用映射`**。
4. 遇到未内置支持的模拟器（如 VirtuaNES），点击 **`应用模拟映射 [待手动配置]`** 配置并保存后，将按进程名自动记忆，下次附加直接可用。
5. 调试日志默认静默关闭；如需排查问题查看控制台输出，可在 **`关于与更新`** 弹窗中勾选 **`输出调试日志`**。

## 🤝 反馈与贡献
- 如遇 Bug 或希望适配新模拟器，欢迎提交 **[Issue](https://github.com/qiuyang1008/CheatEngine-Emulator-Memory-Plugin/issues)**。
- 欢迎贡献新语言包或新模拟器插件：只需向 `autorun/emurpm/lang/` 或 `autorun/emurpm/adapters/` 放入单个 `.lua` 文件即可自动生效。

## 🙏 致谢
本项目的核心 API 钩子思路（`ReadProcessMemory` / `WriteProcessMemory` / `VirtualQueryEx`）基于 Cheat Engine 作者 **Dark Byte** 的官方原版 [`emurpm.lua`](https://github.com/cheat-engine/cheat-engine/blob/master/Cheat%20Engine/bin/autorun/emurpm.lua) 进行深度重构与生态扩展。特此向 Dark Byte 致敬与感谢！

## 📄 开源协议
本项目基于 **GNU General Public License v3.0 (GPL-3.0)** 开源 — 作者：**Riki**。
