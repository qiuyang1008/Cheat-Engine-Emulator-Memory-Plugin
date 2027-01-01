-- ============================================================================
-- EmuRPM - Cheat Engine Emulator Memory Virtualization & Auto-Addressing Suite
-- Author : Riki
-- GitHub : https://github.com/qiuyang1008
-- Layout :
--   autorun/emurpm.lua              (Entry Point + Core Module Loader)
--   autorun/emurpm/core/*.lua       (Modular Core: i18n, hooks, types, mapper, ui)
--   autorun/emurpm/lang/*.lua       (Drop-in Language Packs)
--   autorun/emurpm/adapters/*.lua   (Drop-in Emulator Adapters)
--   autorun/emurpm/updater.lua      (Optional GitHub + jsDelivr Auto-Updater)
-- ============================================================================

emurpm = emurpm or {}
if emurpm.virtualSymList then
  local sl = emurpm.virtualSymList
  emurpm.virtualSymList = nil
  if type(emurpm.virtualModNames) == "table" then
    for _, mName in ipairs(emurpm.virtualModNames) do
      pcall(function()
        if sl.deleteModule then sl.deleteModule(mName) end
      end)
    end
  end
  pcall(function() if sl.clear then sl.clear() end end)
  pcall(function() if sl.unregister then sl.unregister() end end)
  pcall(function() if sl.destroy then sl.destroy() end end)
  if reinitializeSymbolhandler then pcall(reinitializeSymbolhandler, false) end
end
emurpm.virtualModNames = {}
emurpm.virtualModSig = nil
if type(emurpm.virtualEndSyms) == "table" then
  for _, symName in ipairs(emurpm.virtualEndSyms) do
    pcall(unregisterSymbol, symName)
  end
end
local prevActiveAdapter = emurpm.activeAdapter
if prevActiveAdapter and prevActiveAdapter.stop then
  pcall(prevActiveAdapter.stop)
end
emurpm.VERSION = "3.5.0"
emurpm.META = {
  author = "Riki",
  github = "https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin",
  repo   = "qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin"
}

-- 核心常量与容量配置
emurpm.DEFAULT_MAX_REGIONS = 12
emurpm.VISIBLE_ROWS        = 12
emurpm.HARD_MAX_REGIONS    = 128
emurpm.MAX_HOST_ADDR_64    = 0x00007FFFFFFF0000
emurpm.MAX_HOST_ADDR_32    = 0x7FFF0000
emurpm.MAX_REGIONS         = 12

-- 滚动条与窗口运行态
emurpm.scrollOffset        = 0
emurpm.currentVisibleRows  = emurpm.VISIBLE_ROWS
emurpm.isDraggingScroll    = false
emurpm.dragStartMouseY     = 0
emurpm.dragStartThumbTop   = 0
emurpm.maxThumbTravel      = 0
emurpm.adapterStatusTip    = ""
emurpm.lastWrittenSlots    = 12
emurpm.isActive            = false
emurpm.activeCount         = 0
emurpm.forcedPtrMode       = nil
emurpm.userPtrMode         = "auto" -- "auto" | "0" | "1" | "2" | "3"
emurpm.effectivePtrMode    = 0
emurpm.isBuildingForm      = false
emurpm.isPopulatingForm    = false

-- 插件调度与运行态
emurpm.adapters             = {}
emurpm.adapterMap           = {}
emurpm.matchedAdapter       = nil
emurpm.activeAdapter        = nil
emurpm.runMode              = "idle" -- idle | adapter_wait | adapter_active | adapter_manual | manual_active
emurpm.formSource             = "manual" -- manual | adapter
emurpm.formDirtyManual        = false
emurpm.formTextDirty          = false
emurpm.adapterEnableOverrides = {}
emurpm.adapterSlotKeys        = {}
emurpm.virtualSymList         = nil
emurpm.virtualModNames        = {}
emurpm.virtualModSig          = nil
emurpm.virtualEndSyms         = {}
emurpm.adapterModuleMeta      = {}
emurpm.activeValidRegions     = {}
emurpm.currentProcKey       = ""
emurpm.lastOpenedPid        = getOpenedProcessID() or 0
emurpm.pendingNativeCleanup = false
emurpm.bypassDepth          = 0
emurpm.ownedCustomTypes     = emurpm.ownedCustomTypes or {}
emurpm.savedFastScanState   = emurpm.savedFastScanState
emurpm.savedAllScanState    = emurpm.savedAllScanState
emurpm.bypassOwnerTid       = nil
emurpm.pausedForPreview     = false
emurpm.hasUpdateAvailable   = false
emurpm.updater              = nil
emurpm.adapterNoteSpecs     = {}
emurpm.hasHookedAPI         = emurpm.hasHookedAPI or false
emurpm.updaterBusy          = emurpm.updaterBusy or false
emurpm.updateCheckState     = "idle" -- idle | latest | available | error
emurpm.previewBackup        = nil

-- 语言包状态
emurpm.langPacks            = {}
emurpm.langOrder            = {}
emurpm.langSetting          = "auto"
emurpm.activeLang           = "en"

-- 规范化 autorun 子目录路径
local function getNormalizedAutorunDir()
  local dir = (getAutorunPath and getAutorunPath()) or ""
  if dir == "" and getCheatEngineDir then
    dir = getCheatEngineDir() .. "autorun\\"
  end
  if dir ~= "" and dir:sub(-1) ~= "\\" and dir:sub(-1) ~= "/" then
    dir = dir .. "\\"
  end
  return dir
end

emurpm.AUTORUN_DIR  = getNormalizedAutorunDir()
emurpm.BASE_DIR     = emurpm.AUTORUN_DIR .. "emurpm\\"
emurpm.CORE_DIR     = emurpm.BASE_DIR .. "core\\"
emurpm.LANG_DIR     = emurpm.BASE_DIR .. "lang\\"
emurpm.ADAPTER_DIR  = emurpm.BASE_DIR .. "adapters\\"
emurpm.UPDATER_FILE = emurpm.BASE_DIR .. "updater.lua"

emurpm.settings = getSettings("emurpm")

-- 内部跨模块共享上下文（不污染全局 _G）
local MainFormRef = getMainForm()

local function safeDestroyTimer(field)
  if emurpm[field] then
    pcall(function()
      emurpm[field].Enabled = false
      emurpm[field].destroy()
    end)
    emurpm[field] = nil
  end
end

local function listLuaFilesInDir(dirPath)
  local files = {}
  if not dirPath or dirPath == "" or not getFileList then return files end
  local ok, raw = pcall(getFileList, dirPath, "*.lua")
  if (not ok) or type(raw) ~= "table" then
    ok, raw = pcall(getFileList, dirPath)
  end
  if ok and type(raw) == "table" then
    for _, fullPath in ipairs(raw) do
      if type(fullPath) == "string" and fullPath:lower():match("%.lua$") then
        files[#files + 1] = fullPath
      end
    end
  end
  table.sort(files, function(a, b) return a:lower() < b:lower() end)
  return files
end

emurpm._ctx = {
  CA_HIDE           = caHide or 1,
  MainFormRef       = MainFormRef,
  safeDestroyTimer  = safeDestroyTimer,
  listLuaFilesInDir = listLuaFilesInDir
}

-- 安全热重载清理：销毁旧定时器、停旧适配器、还原旧 VarType 钩子
safeDestroyTimer("fastScanGuardTimer")
safeDestroyTimer("statusFeedbackTimer")
safeDestroyTimer("scrollDragTimer")
safeDestroyTimer("attachDeferTimer")

emurpm.activeAdapter = nil

if emurpm.OldVarTypeOnChange ~= nil and MainFormRef and MainFormRef.VarType then
  MainFormRef.VarType.OnChange = emurpm.OldVarTypeOnChange
  emurpm.OldVarTypeOnChange = nil
end

-- 按严格单向依赖顺序装载核心子模块
local CORE_MODULES = {
  "i18n.lua",
  "hooks.lua",
  "types.lua",
  "mapper.lua",
  "ui.lua"
}

for _, modName in ipairs(CORE_MODULES) do
  local fullPath = emurpm.CORE_DIR .. modName
  local chunk, loadErr = loadfile(fullPath)
  if not chunk then
    error(string.format("[EmuRPM] Failed to load core module '%s': %s (check autorun/emurpm/core/; if upgrading from v2.x, download and extract the full Release ZIP)",
      modName, tostring(loadErr)))
  end
  local ok, runErr = pcall(chunk)
  if not ok then
    error(string.format("[EmuRPM] Core module '%s' initialization failed: %s",
      modName, tostring(runErr)))
  end
end

-- 统一启动初始化流程（全部 5 个核心模块装载完成后执行）
emurpm.loadLanguagePacks()
emurpm.langSetting = emurpm.settings.Value["language"] or "auto"
emurpm.resolveActiveLang()
emurpm.buildEmuForm()
emurpm.loadGlobalPrefs()
if emurpm.recoverAllScanExtBackup then
  emurpm.recoverAllScanExtBackup()
end
emurpm.loadAdapters()
emurpm.loadOptionalUpdater()
emurpm.buildMainMenu()
emurpm.applyUITranslations()
emurpm.onProcessChanged()

emurpm.log(emurpm.T("log_loaded_suite", emurpm.VERSION, #emurpm.adapters, #emurpm.langOrder, emurpm.activeLang))

if emurpm.updater and emurpm.updater.checkStartup then
  local autoUp = emurpm.settings.Value["auto_check_update"]
  if autoUp == nil or autoUp == "" or autoUp == "1" then
    pcall(emurpm.updater.checkStartup)
  end
end
