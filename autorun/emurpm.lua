-- ============================================================================
-- EmuRPM - Cheat Engine Emulator Memory Virtualization & Auto-Addressing Suite
-- Author : Riki
-- GitHub : https://github.com/qiuyang1008
-- Layout :
--   autorun/emurpm.lua              (Core Engine + Plugin Host + UI)
--   autorun/emurpm/lang/*.lua       (Drop-in Language Packs)
--   autorun/emurpm/adapters/*.lua   (Drop-in Emulator Adapters)
--   autorun/emurpm/updater.lua      (Optional Phase-2 GitHub Updater)
-- ============================================================================

emurpm = emurpm or {}
emurpm.VERSION = "2.3.0"
emurpm.META = {
  author = "Riki",
  github = "https://github.com/qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin",
  repo   = "qiuyang1008/Cheat-Engine-Emulator-Memory-Plugin"
}

emurpm.DEFAULT_MAX_REGIONS = 12
emurpm.VISIBLE_ROWS        = 12
emurpm.HARD_MAX_REGIONS    = 128
emurpm.MAX_HOST_ADDR_64    = 0x00007FFFFFFF0000
emurpm.MAX_HOST_ADDR_32    = 0x7FFF0000
emurpm.MAX_REGIONS         = 12
emurpm.scrollOffset        = 0
emurpm.isDraggingScroll    = false
emurpm.dragStartMouseY     = 0
emurpm.dragStartThumbTop   = 0
emurpm.lastWrittenSlots    = 12
emurpm.isActive            = false
emurpm.activeCount         = 0
emurpm.forcedPtrMode       = nil
emurpm.isBuildingForm      = false
emurpm.isPopulatingForm    = false

-- 插件调度与运行态
emurpm.adapters            = {}
emurpm.adapterMap          = {}
emurpm.matchedAdapter      = nil
emurpm.activeAdapter       = nil
emurpm.runMode             = "idle" -- idle | adapter_wait | adapter_active | adapter_manual | manual_active
emurpm.formSource          = "manual" -- manual | adapter
emurpm.formDirtyManual     = false
emurpm.currentProcKey      = ""
emurpm.lastOpenedPid       = getOpenedProcessID() or 0
emurpm.pendingNativeCleanup = false
emurpm.bypassDepth         = 0
emurpm.ownedCustomTypes   = emurpm.ownedCustomTypes or {}
emurpm.savedFastScanState = emurpm.savedFastScanState
emurpm.bypassOwnerTid     = nil
emurpm.pausedForPreview    = false
emurpm.hasUpdateAvailable  = false
emurpm.updater             = nil
emurpm.adapterNoteSpecs    = {}

-- 语言包状态
emurpm.langPacks           = {}
emurpm.langOrder           = {}
emurpm.langSetting         = "auto"
emurpm.activeLang          = "en"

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
emurpm.LANG_DIR     = emurpm.BASE_DIR .. "lang\\"
emurpm.ADAPTER_DIR  = emurpm.BASE_DIR .. "adapters\\"
emurpm.UPDATER_FILE = emurpm.BASE_DIR .. "updater.lua"

local CA_HIDE = caHide or 1
local MainFormRef = getMainForm()
emurpm.settings = getSettings("emurpm")

-- 清理旧版定时器与事件钩子，支持脚本安全重载
local function safeDestroyTimer(field)
  if emurpm[field] then
    pcall(function()
      emurpm[field].Enabled = false
      emurpm[field].destroy()
    end)
    emurpm[field] = nil
  end
end

safeDestroyTimer("fastScanGuardTimer")
safeDestroyTimer("statusFeedbackTimer")
safeDestroyTimer("scrollDragTimer")
safeDestroyTimer("attachDeferTimer")

if emurpm.activeAdapter and emurpm.activeAdapter.stop then
  pcall(emurpm.activeAdapter.stop)
  emurpm.activeAdapter = nil
end

if emurpm.OldVarTypeOnChange ~= nil and MainFormRef and MainFormRef.VarType then
  MainFormRef.VarType.OnChange = emurpm.OldVarTypeOnChange
  emurpm.OldVarTypeOnChange = nil
end

-- ==================== 1. 多语言系统 (动态扫描 autorun/emurpm/lang/*.lua，兜底默认英文) ====================
local BUILTIN_EN_FALLBACK = {
  menu_root                 = "Emulator Memory",
  menu_apply_no_proc        = "Apply Emu Mapping [No Process]",
  menu_apply_need_manual    = "Apply Emu Mapping [Manual Setup]",
  menu_apply_manual_ready   = "Apply Emu Mapping [Manual: Ready]",
  menu_apply_manual_active  = "Apply Emu Mapping [Manual | Regions: %d]",
  menu_apply_adapter_ready  = "Apply Emu Mapping [Ready: %s]",
  menu_apply_adapter_wait   = "Apply Emu Mapping [%s | Waiting for Game...]",
  menu_apply_adapter_active = "Apply Emu Mapping [%s | Regions: %d]",
  menu_apply_adapter_manual = "Apply Emu Mapping [%s·Manual | Regions: %d]",
  menu_config               = "Configure Memory Mapping",
  menu_restore              = "Restore Native Memory Mode",
  menu_language             = "Language",
  menu_lang_auto            = "Auto (CE / System)",
  menu_about                = "About & Updates",
  menu_about_new            = "About & Updates [New Version]",
  form_title_12             = "Emulator Memory Mapper (12 Regions)",
  form_title_n              = "Emulator Memory Mapper (%d Regions)",
  status_native             = "○ Status: Native CE Memory Mode [Inactive]",
  btn_auto_addr             = "Auto Address",
  btn_preset                = "Preset Vars",
  btn_clear_all             = "Clear All",
  col_enable                = "Enable / Region",
  col_base                  = "Host Base Address",
  col_virt                  = "Virtual Start (default 0x0)",
  col_size                  = "Region Size (blank = unlimited)",
  col_note                  = "Region Note (EmuNote)",
  row_region                = "Region %d",
  val_prefix                = "Val: 0x%X",
  val_prefix_reason         = "Val: 0x%X (%s)",
  lbl_ext_types             = "Extra Value Types:",
  cb_no_fastscan            = "Disable Fast Scan",
  cb_auto_activate          = "Auto-apply mapping on process attach",
  btn_save                  = "Save",
  btn_apply                 = "Apply",
  btn_restore               = "Restore Native",
  btn_close                 = "Close"
}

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

function emurpm.loadLanguagePacks()
  emurpm.langPacks = {}
  emurpm.langOrder = {}

  for _, filePath in ipairs(listLuaFilesInDir(emurpm.LANG_DIR)) do
    local chunk, loadErr = loadfile(filePath)
    if chunk then
      local ok, pack = pcall(chunk)
      if ok and type(pack) == "table" and type(pack.code) == "string" and type(pack.strings) == "table" then
        local code = pack.code:lower()
        pack.code = code
        pack.name = pack.name or code
        pack.version = pack.version or "1.0.0"
        emurpm.langPacks[code] = pack
        emurpm.langOrder[#emurpm.langOrder + 1] = code
      end
    else
      print("[EmuRPM] Language load error (" .. tostring(filePath) .. "): " .. tostring(loadErr))
    end
  end

  if not emurpm.langPacks["en"] then
    emurpm.langPacks["en"] = {
      code        = "en",
      name        = "English",
      version     = "1.0.0",
      winLangIds  = { 0x09 },
      ceFolderPat = { "en_", "en-", "english" },
      strings     = BUILTIN_EN_FALLBACK
    }
    emurpm.langOrder[#emurpm.langOrder + 1] = "en"
  end

  table.sort(emurpm.langOrder, function(a, b)
    if a == "en" then return true end
    if b == "en" then return false end
    return a < b
  end)
end

-- Auto 语言检测 (策略 B)：优先 CE 界面语言 -> 再查 Windows 系统 UI 语言 -> 无法判断一律兜底英文 "en"
function emurpm.detectAutoLang()
  -- 1. 检测 CE 翻译目录
  local ceTrans = ""
  pcall(function()
    if getTranslationFolder then
      ceTrans = tostring(getTranslationFolder() or ""):lower()
    end
  end)
  if ceTrans ~= "" then
    for _, code in ipairs(emurpm.langOrder) do
      local pack = emurpm.langPacks[code]
      if pack and type(pack.ceFolderPat) == "table" then
        for _, pat in ipairs(pack.ceFolderPat) do
          if ceTrans:find(pat:lower(), 1, true) then
            return code
          end
        end
      end
    end
  end

  -- 2. 检测 CE 主菜单是否包含中文字符（兼容改名翻译目录）
  if emurpm.langPacks["zh_cn"] then
    local hasCjkMenu = false
    pcall(function()
      if MainFormRef and MainFormRef.Menu and MainFormRef.Menu.Items and MainFormRef.Menu.Items.Count > 0 then
        local cap = tostring(MainFormRef.Menu.Items[0].Caption or "")
        for i = 1, #cap do
          if cap:byte(i) >= 0xE4 then
            hasCjkMenu = true
            break
          end
        end
      end
    end)
    if hasCjkMenu then return "zh_cn" end
  end

  -- 3. 若 CE 为英文原版，检测 Windows 用户界面主语言 (GetUserDefaultUILanguage)
  local matchedWinCode = nil
  pcall(function()
    local fn = getAddressSafe("kernel32.GetUserDefaultUILanguage", true)
    if fn and fn ~= 0 and executeCodeLocal then
      local langId = executeCodeLocal(fn)
      if type(langId) == "number" and langId > 0 then
        local primaryId = langId & 0x3FF
        for _, code in ipairs(emurpm.langOrder) do
          local pack = emurpm.langPacks[code]
          if pack and type(pack.winLangIds) == "table" then
            for _, wid in ipairs(pack.winLangIds) do
              if primaryId == wid then
                matchedWinCode = code
                return
              end
            end
          end
        end
      end
    end
  end)
  if matchedWinCode then return matchedWinCode end

  -- 4. 无法判断或未知语言，一律默认英文
  return "en"
end

function emurpm.resolveActiveLang()
  local pref = tostring(emurpm.langSetting or "auto"):lower()
  if pref ~= "auto" and emurpm.langPacks[pref] then
    emurpm.activeLang = pref
  else
    emurpm.langSetting = "auto"
    emurpm.activeLang = emurpm.detectAutoLang()
  end
  if not emurpm.langPacks[emurpm.activeLang] then
    emurpm.activeLang = "en"
  end
  return emurpm.activeLang
end

function emurpm.T(key, ...)
  local pack = emurpm.langPacks[emurpm.activeLang]
  local tpl = (pack and pack.strings and pack.strings[key])
           or (emurpm.langPacks["en"] and emurpm.langPacks["en"].strings and emurpm.langPacks["en"].strings[key])
           or BUILTIN_EN_FALLBACK[key]
           or tostring(key)
  if select("#", ...) > 0 then
    local ok, formatted = pcall(string.format, tpl, ...)
    if ok then return formatted end
  end
  return tpl
end

-- 供适配器使用的带英文回退翻译函数（增量新增新模拟器时，旧语言包缺键也能优雅展示英文）
function emurpm.TF(key, fallbackEn, ...)
  local pack = emurpm.langPacks[emurpm.activeLang]
  local tpl = (pack and pack.strings and pack.strings[key])
           or (emurpm.langPacks["en"] and emurpm.langPacks["en"].strings and emurpm.langPacks["en"].strings[key])
           or fallbackEn
           or tostring(key)
  if select("#", ...) > 0 then
    local ok, formatted = pcall(string.format, tpl, ...)
    if ok then return formatted end
  end
  return tpl
end

function emurpm.isLogEnabled()
  return emurpm.settings and emurpm.settings.Value["enable_log"] == "1"
end

function emurpm.log(msg)
  if emurpm.isLogEnabled() and msg ~= nil then
    print(msg)
  end
end

-- ==================== 2. 适配器注册中心与公共底层工具库 ====================
function emurpm.isValidPtr(addr, is64)
  if addr == nil then return false end
  if is64 == nil then is64 = targetIs64Bit() end
  if is64 then
    return addr > 0x10000 and addr < emurpm.MAX_HOST_ADDR_64
  else
    return addr > 0x10000 and addr < emurpm.MAX_HOST_ADDR_32
  end
end

function emurpm.alignUp(val, align)
  local rem = val % align
  return (rem == 0) and val or (val + (align - rem))
end

function emurpm.readSignedInt32(addr)
  local v = readInteger(addr)
  if not v then return nil end
  if v >= 0x80000000 then v = v - 0x100000000 end
  return v
end

function emurpm.readU32FromBytes(b, idx)
  return b[idx] + b[idx + 1] * 0x100 + b[idx + 2] * 0x10000 + b[idx + 3] * 0x1000000
end

function emurpm.readU64FromBytes(b, idx)
  return emurpm.readU32FromBytes(b, idx) + emurpm.readU32FromBytes(b, idx + 4) * 0x100000000
end

function emurpm.regSym(name, addr)
  if addr ~= nil and addr >= 0 and addr < emurpm.MAX_HOST_ADDR_64 then
    pcall(registerSymbol, name, addr, true)
  else
    pcall(unregisterSymbol, name)
  end
end

-- 供所有模拟器插件复用的原生内存按线程旁路执行器（仅当前线程走 Windows 原生 API，支持嵌套且无全局摘钩竞态）
local function getCurrentThreadIdSafe()
  local fn = getAddressSafe("kernel32.GetCurrentThreadId", true)
  if fn and fn ~= 0 and executeCodeLocal then
    local tid = executeCodeLocal(fn)
    if type(tid) == "number" and tid > 0 then return tid end
  end
  return nil
end

emurpm.mainTid = getCurrentThreadIdSafe()

function emurpm.withNativeMemory(fn)
  -- Must be called from CE main thread
  local bypassAddr = getAddressSafe("EmuBypassTid", true)
  local tid = getCurrentThreadIdSafe()
  if emurpm.mainTid and tid and tid ~= emurpm.mainTid then
    error("[EmuRPM] withNativeMemory must only be called from CE main thread")
  end
  if bypassAddr and bypassAddr ~= 0 and tid then
    local prevDepth = emurpm.bypassDepth or 0
    if prevDepth > 0 and emurpm.bypassOwnerTid ~= tid then
      error("[EmuRPM] withNativeMemory must only be called from CE main thread")
    end
    emurpm.bypassDepth = prevDepth + 1
    if prevDepth == 0 then
      emurpm.bypassOwnerTid = tid
      writeIntegerLocal(bypassAddr, tid)
    end
    local ok, r1, r2, r3, r4, r5, r6, r7, r8 = pcall(fn)
    emurpm.bypassDepth = math.max(0, (emurpm.bypassDepth or 1) - 1)
    if emurpm.bypassDepth == 0 then
      emurpm.bypassOwnerTid = nil
      writeIntegerLocal(bypassAddr, 0)
    end
    if not ok then error(r1) end
    return r1, r2, r3, r4, r5, r6, r7, r8
  end
  return fn()
end

-- 统一按 HARD_MAX_REGIONS (128) 清理全部 EmuRPM 全局传递变量
function emurpm.clearEmuGlobals()
  emurpm.adapterNoteSpecs = {}
  local hardMax = emurpm.HARD_MAX_REGIONS or 128
  for i = 1, hardMax do
    _G["EmuBase" .. i]   = nil
    _G["EmuAddr" .. i]   = nil
    _G["EmuSize" .. i]   = nil
    _G["EmuNote" .. i]   = nil
    _G["EmuEnable" .. i] = nil
  end
  EmuType3B     = nil
  EmuTypeBE2    = nil
  EmuTypeBE3    = nil
  EmuTypeBE4    = nil
  EmuNoFastScan = nil
  EmuPtrMode    = nil
end

-- 模拟器插件统一注册入口
function emurpm.registerAdapter(def)
  if type(def) ~= "table" or type(def.id) ~= "string" then return false end
  for _, reqFn in ipairs({ "match", "start", "stop", "scanOnce" }) do
    if type(def[reqFn]) ~= "function" then
      print("[EmuRPM] Invalid adapter interface: " .. tostring(def.id))
      return false
    end
  end
  local id = def.id:lower()
  def.id       = id
  def.name     = def.name or def.id
  def.version  = def.version or "1.0.0"
  def.priority = def.priority or 100

  if emurpm.adapterMap[id] then
    for idx, old in ipairs(emurpm.adapters) do
      if old.id == id then
        emurpm.adapters[idx] = def
        break
      end
    end
  else
    emurpm.adapters[#emurpm.adapters + 1] = def
  end
  emurpm.adapterMap[id] = def

  table.sort(emurpm.adapters, function(a, b)
    if a.priority ~= b.priority then return a.priority < b.priority end
    return a.name:lower() < b.name:lower()
  end)
  return true
end

-- ==================== 3. 扩展数值类型动态注册与安全卸载管理 ====================
local CustomTypeOrder = {
  "3 Bytes",
  "2 Byte Big Endian",
  "3 Byte Big Endian",
  "4 Byte Big Endian"
}

-- CallMethod=1 (cdecl) 下：
-- [64-bit] ECX = 输入数值, RDX = 目标变量虚拟地址, R8 = 输出缓冲区指针
-- [32-bit] [ebp+8] = 输入数值, [ebp+c] = 目标变量虚拟地址, [ebp+10] = 输出缓冲区指针
local CustomTypeDefs = {
  ["3 Bytes"] = [[
    alloc(TypeName, 32)
    alloc(ByteSize, 4)
    alloc(ConvertRoutine, 64)
    alloc(ConvertBackRoutine, 64)
    alloc(UsesFloat, 1)
    alloc(CallMethod, 1)

    TypeName:
    db '3 Bytes',0
    ByteSize:
    dd 3
    UsesFloat:
    db 0
    CallMethod:
    db 1

    ConvertRoutine:
    [64-bit]
    movzx eax, word ptr [rcx]
    movzx edx, byte ptr [rcx+2]
    shl edx, 10
    or eax, edx
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov ecx, [ebp+8]
    movzx eax, word ptr [ecx]
    movzx edx, byte ptr [ecx+2]
    shl edx, 10
    or eax, edx
    pop ebp
    ret
    [/32-bit]

    ConvertBackRoutine:
    [64-bit]
    mov [r8], cx
    shr ecx, 10
    mov [r8+2], cl
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov ecx, [ebp+8]
    mov edx, [ebp+10]
    mov [edx], cx
    shr ecx, 10
    mov [edx+2], cl
    pop ebp
    ret
    [/32-bit]
  ]],

  ["2 Byte Big Endian"] = [[
    alloc(TypeName, 32)
    alloc(ByteSize, 4)
    alloc(ConvertRoutine, 64)
    alloc(ConvertBackRoutine, 64)
    alloc(UsesFloat, 1)
    alloc(CallMethod, 1)

    TypeName:
    db '2 Byte Big Endian',0
    ByteSize:
    dd 2
    UsesFloat:
    db 0
    CallMethod:
    db 1

    ConvertRoutine:
    [64-bit]
    movzx eax, word ptr [rcx]
    xchg al, ah
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov ecx, [ebp+8]
    movzx eax, word ptr [ecx]
    xchg al, ah
    pop ebp
    ret
    [/32-bit]

    ConvertBackRoutine:
    [64-bit]
    mov eax, ecx
    xchg al, ah
    mov [r8], ax
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov eax, [ebp+8]
    mov edx, [ebp+10]
    xchg al, ah
    mov [edx], ax
    pop ebp
    ret
    [/32-bit]
  ]],

  ["3 Byte Big Endian"] = [[
    alloc(TypeName, 32)
    alloc(ByteSize, 4)
    alloc(ConvertRoutine, 64)
    alloc(ConvertBackRoutine, 64)
    alloc(UsesFloat, 1)
    alloc(CallMethod, 1)

    TypeName:
    db '3 Byte Big Endian',0
    ByteSize:
    dd 3
    UsesFloat:
    db 0
    CallMethod:
    db 1

    ConvertRoutine:
    [64-bit]
    movzx eax, byte ptr [rcx]
    shl eax, 10
    movzx edx, byte ptr [rcx+1]
    shl edx, 8
    or eax, edx
    movzx edx, byte ptr [rcx+2]
    or eax, edx
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov ecx, [ebp+8]
    movzx eax, byte ptr [ecx]
    shl eax, 10
    movzx edx, byte ptr [ecx+1]
    shl edx, 8
    or eax, edx
    movzx edx, byte ptr [ecx+2]
    or eax, edx
    pop ebp
    ret
    [/32-bit]

    ConvertBackRoutine:
    [64-bit]
    mov [r8+2], cl
    shr ecx, 8
    mov [r8+1], cl
    shr ecx, 8
    mov [r8], cl
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov ecx, [ebp+8]
    mov edx, [ebp+10]
    mov [edx+2], cl
    shr ecx, 8
    mov [edx+1], cl
    shr ecx, 8
    mov [edx], cl
    pop ebp
    ret
    [/32-bit]
  ]],

  ["4 Byte Big Endian"] = [[
    alloc(TypeName, 32)
    alloc(ByteSize, 4)
    alloc(ConvertRoutine, 64)
    alloc(ConvertBackRoutine, 64)
    alloc(UsesFloat, 1)
    alloc(CallMethod, 1)

    TypeName:
    db '4 Byte Big Endian',0
    ByteSize:
    dd 4
    UsesFloat:
    db 0
    CallMethod:
    db 1

    ConvertRoutine:
    [64-bit]
    mov eax, [rcx]
    bswap eax
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov ecx, [ebp+8]
    mov eax, [ecx]
    bswap eax
    pop ebp
    ret
    [/32-bit]

    ConvertBackRoutine:
    [64-bit]
    mov eax, ecx
    bswap eax
    mov [r8], eax
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov eax, [ebp+8]
    mov edx, [ebp+10]
    bswap eax
    mov [edx], eax
    pop ebp
    ret
    [/32-bit]
  ]]
}

local function unloadSingleCustomType(typeName)
  pcall(function()
    if not emurpm.ownedCustomTypes[typeName] then return end
    local ct = getCustomType and getCustomType(typeName) or nil
    if not ct then return end

    local al = getAddressList()
    if al and al.Count then
      for i = 0, al.Count - 1 do
        local rec = al.getMemoryRecord(i)
        if rec and rec.CustomTypeName == typeName then
          return
        end
      end
    end
    local mf = MainFormRef or getMainForm()
    if mf and mf.VarType and mf.VarType.Text == typeName then return end
    ct.destroy()
    emurpm.ownedCustomTypes[typeName] = nil
  end)
end

local function registerSingleCustomType(typeName)
  pcall(function()
    local ct = getCustomType and getCustomType(typeName) or nil
    if not ct and CustomTypeDefs[typeName] then
      local newCt = registerCustomTypeAutoAssembler(CustomTypeDefs[typeName])
      if not newCt and getCustomType then
        newCt = getCustomType(typeName)
      end
      if newCt then emurpm.ownedCustomTypes[typeName] = true end
    end
  end)
end

function emurpm.syncCustomTypes(isApplying)
  if not frmEmuMemory then return end
  if isApplying then
    local enableMap = {
      ["3 Bytes"]           = frmEmuMemory.cbType3B.Checked,
      ["2 Byte Big Endian"] = frmEmuMemory.cbTypeBE2.Checked,
      ["3 Byte Big Endian"] = frmEmuMemory.cbTypeBE3.Checked,
      ["4 Byte Big Endian"] = frmEmuMemory.cbTypeBE4.Checked
    }
    for _, tName in ipairs(CustomTypeOrder) do
      if enableMap[tName] then
        registerSingleCustomType(tName)
      else
        unloadSingleCustomType(tName)
      end
    end
  else
    -- Keep plugin-owned custom types in CE dropdown across process/native transitions.
  end
end

-- ==================== 4. 快速扫描守护与表单基础工具 ====================
function emurpm.setFastScanState(disableFastScan)
  pcall(function()
    local mf = MainFormRef or getMainForm()
    if not mf then return end
    if disableFastScan then
      if emurpm.savedFastScanState == nil then
        emurpm.savedFastScanState = {
          checked = mf.cbFastScan and mf.cbFastScan.Checked or false,
          alignment = mf.edtAlignment and mf.edtAlignment.Text or "4"
        }
      end
      if mf.cbFastScan and mf.cbFastScan.Checked then
        mf.cbFastScan.Checked = false
        if mf.cbFastScan.OnClick then mf.cbFastScan.OnClick(mf.cbFastScan) end
      end
    elseif emurpm.savedFastScanState ~= nil then
      local saved = emurpm.savedFastScanState
      if mf.cbFastScan and mf.cbFastScan.Checked ~= saved.checked then
        mf.cbFastScan.Checked = saved.checked
        if mf.cbFastScan.OnClick then mf.cbFastScan.OnClick(mf.cbFastScan) end
      end
      if mf.edtAlignment then mf.edtAlignment.Text = saved.alignment end
      emurpm.savedFastScanState = nil
    end
  end)
end

local function enforceFastScanGuard()
  if emurpm.isActive and frmEmuMemory and frmEmuMemory.cbNoFastScan and frmEmuMemory.cbNoFastScan.Checked then
    local mf = MainFormRef
    if mf and mf.cbFastScan and mf.cbFastScan.Checked then
      emurpm.setFastScanState(true)
    end
  end
end

pcall(function()
  if MainFormRef and MainFormRef.VarType then
    emurpm.OldVarTypeOnChange = MainFormRef.VarType.OnChange
    MainFormRef.VarType.OnChange = function(sender)
      if emurpm.OldVarTypeOnChange then
        emurpm.OldVarTypeOnChange(sender)
      end
      enforceFastScanGuard()
    end
  end
end)

emurpm.fastScanGuardTimer = createTimer(MainFormRef, false)
emurpm.fastScanGuardTimer.Interval = 200
emurpm.fastScanGuardTimer.OnTimer = enforceFastScanGuard

emurpm.statusFeedbackTimer = createTimer(MainFormRef, false)
emurpm.statusFeedbackTimer.Interval = 2200
emurpm.statusFeedbackTimer.OnTimer = function(timer)
  timer.Enabled = false
  if emurpm.updateStatusUI then emurpm.updateStatusUI() end
end

function emurpm.showTempStatusFeedback(msg, color)
  if frmEmuMemory and frmEmuMemory.lblStatus then
    frmEmuMemory.lblStatus.Caption = msg
    frmEmuMemory.lblStatus.Font.Color = color or 0x804000
    if emurpm.statusFeedbackTimer then
      emurpm.statusFeedbackTimer.Enabled = false
      emurpm.statusFeedbackTimer.Enabled = true
    end
  end
end

function emurpm.isTextEmpty(str)
  return (not str) or (str:match("^%s*(.-)%s*$") == "")
end

function emurpm.isGroupAllEmpty(grp)
  return emurpm.isTextEmpty(grp.edtAddress.Text)
     and emurpm.isTextEmpty(grp.edtVirtual0.Text)
     and emurpm.isTextEmpty(grp.edtMemsize.Text)
     and emurpm.isTextEmpty(grp.edtNote.Text)
end

function emurpm.parseEmuValue(str, depth)
  depth = depth or 0
  if depth > 4 then return nil end
  if not str then return nil end
  str = str:match("^%s*(.-)%s*$")
  if str == "" then return nil end

  local gVal = _G[str]
  if gVal ~= nil then
    if type(gVal) == "number" then
      return gVal
    elseif type(gVal) == "string" and gVal ~= str then
      return emurpm.parseEmuValue(gVal, depth + 1)
    end
  end

  if str:match("^[Ee]mu[A-Za-z]+%d*$") then
    return nil
  end

  if str:match("^0[xX][0-9a-fA-F]+$") then
    return tonumber(str)
  end

  if str:match("^[0-9a-fA-F]+$") then
    return tonumber(str, 16)
  end

  local addr = getAddressSafe(str)
  if addr ~= nil then
    return addr
  end

  if str:match("^[%w%s%+%-%*/%%%(%)%.&|~<>]+$") then
    local stripped = str
      :gsub("0[xX][0-9a-fA-F]+", "0")
      :gsub("%d+%.?%d*[eE][%+%-]?%d+", "0")
      :gsub("math%.([A-Za-z_][%w_]*)", function(k)
        return (math[k] ~= nil) and "0" or "BAD"
      end)
      :gsub("%f[%w_]tonumber%f[^%w_]", "0")
    if not stripped:match("[A-Za-z_]") then
      local safeEnv = { math = math, tonumber = tonumber }
      local fn = load("return " .. str, "=emurpm_expr", "t", safeEnv)
      if fn then
        local ok, val = pcall(fn)
        if ok and type(val) == "number" and val == val and val ~= math.huge and val ~= -math.huge and val >= 0 then
          local intVal = math.tointeger(val)
          if intVal ~= nil then return intVal end
          local floored = math.floor(val)
          local asInt = math.tointeger(floored)
          if asInt ~= nil then return asInt end
        end
      end
    end
  end

  return nil
end

function emurpm.parseEmuNote(str)
  if not str then return nil end
  str = str:match("^%s*(.-)%s*$")
  if str == "" then return nil end
  if str:match("^[Ee]mu[Nn]ote%d*$") then
    if _G[str] ~= nil then
      local val = tostring(_G[str]):match("^%s*(.-)%s*$")
      return (val ~= "") and val or nil
    end
    return nil
  end
  if str:match("^%$[a-zA-Z_]") then return nil end

  return str
end

function emurpm.refreshCEViews()
  pcall(function()
    local al = getAddressList()
    if al and al.rebuildDescriptionCache then
      al.rebuildDescriptionCache()
    end
    local mv = getMemoryViewForm()
    if mv then
      if mv.HexadecimalView then mv.HexadecimalView.repaint() end
      if mv.DisassemblerView then mv.DisassemblerView.repaint() end
    end
  end)
end

-- 检查当前面板是否有行引用了模拟器插件的动态全局变量 (EmuBase* / EmuAddr* / EmuSize* / EmuNote*)
function emurpm.formUsesAdapterGlobals()
  if not frmEmuMemory or not frmEmuMemory.groups then return false end
  for i = 1, emurpm.MAX_REGIONS do
    local grp = frmEmuMemory.groups[i]
    if grp and (not emurpm.isGroupAllEmpty(grp)) then
      local fields = { grp.edtAddress.Text, grp.edtVirtual0.Text, grp.edtMemsize.Text, grp.edtNote.Text }
      for _, txt in ipairs(fields) do
        if type(txt) == "string" and txt:match("^%s*[Ee]mu[A-Za-z]+%d+%s*$") then
          return true
        end
      end
    end
  end
  return false
end

-- 检查面板中是否至少存在一条非空行
function emurpm.formHasAnyRow()
  if not frmEmuMemory or not frmEmuMemory.groups then return false end
  for i = 1, emurpm.MAX_REGIONS do
    local grp = frmEmuMemory.groups[i]
    if grp and (not emurpm.isGroupAllEmpty(grp)) then
      return true
    end
  end
  return false
end

local function bindCopyOnClick(lbl, isNoteLabel)
  if not lbl then return end
  pcall(function() lbl.Cursor = -21 end)
  lbl.OnClick = function(sender)
    local cap = sender.Caption or ""
    if cap == "" then return end
    local copyStr
    if isNoteLabel then
      copyStr = cap:match("^%s*(.-)%s*$")
    else
      copyStr = cap:match("0[xX][0-9a-fA-F]+")
    end
    if copyStr and copyStr ~= "" then
      writeToClipboard(copyStr)
      emurpm.showTempStatusFeedback(emurpm.T("status_copied", copyStr))
    end
  end
end

function emurpm.markManualDirty()
  if (not emurpm.isBuildingForm) and (not emurpm.isPopulatingForm) then
    emurpm.formDirtyManual = true
  end
end

function emurpm.syncGroupCheckboxState(i)
  if not frmEmuMemory or not frmEmuMemory.groups or not frmEmuMemory.groups[i] then return end
  local grp = frmEmuMemory.groups[i]
  local prevPop = emurpm.isPopulatingForm
  emurpm.isPopulatingForm = true
  if emurpm.isGroupAllEmpty(grp) then
    grp.cbEnable.Checked = false
    grp.cbEnable.Enabled = false
  else
    grp.cbEnable.Enabled = true
  end
  emurpm.isPopulatingForm = prevPop
end

function emurpm.syncAllCheckboxStates()
  if not frmEmuMemory or not frmEmuMemory.groups then return end
  for i = 1, emurpm.MAX_REGIONS do
    emurpm.syncGroupCheckboxState(i)
  end
end

function emurpm.clearSingleRow(i)
  if not frmEmuMemory or not frmEmuMemory.groups or not frmEmuMemory.groups[i] then return end
  local grp = frmEmuMemory.groups[i]
  local prevPop = emurpm.isPopulatingForm
  emurpm.isPopulatingForm = true
  grp.edtAddress.Text    = ""
  grp.edtVirtual0.Text   = ""
  grp.edtMemsize.Text    = ""
  grp.edtNote.Text       = ""
  grp.cbEnable.Checked   = false
  grp.cbEnable.Enabled   = false
  grp.lblBaseVal.Caption = ""
  grp.lblVirtVal.Caption = ""
  grp.lblSizeVal.Caption = ""
  grp.lblNoteVal.Caption = ""
  emurpm.isPopulatingForm = prevPop
end

function emurpm.setScrollOffset(newOffset)
  local maxOffset = math.max(0, emurpm.MAX_REGIONS - emurpm.VISIBLE_ROWS)
  local clamped = math.max(0, math.min(maxOffset, math.floor(tonumber(newOffset) or 0)))
  if clamped ~= emurpm.scrollOffset then
    emurpm.scrollOffset = clamped
    if frmEmuMemory and frmEmuMemory.relayout then
      frmEmuMemory.relayout()
    end
  end
end

local function handleFormMouseWheel(sender, shift, wheelDelta, x, y)
  if emurpm.MAX_REGIONS <= emurpm.VISIBLE_ROWS then return end
  local d = tonumber(wheelDelta) or 0
  if d > 0 then
    emurpm.setScrollOffset(emurpm.scrollOffset - 1)
  elseif d < 0 then
    emurpm.setScrollOffset(emurpm.scrollOffset + 1)
  end
end

local function bindWheelSafe(ctrl)
  if not ctrl then return end
  pcall(function() ctrl.OnMouseWheel = handleFormMouseWheel end)
end

function emurpm.createSingleRowControls(i)
  if not frmEmuMemory or not frmEmuMemory.groups then return end
  if frmEmuMemory.groups[i] then return frmEmuMemory.groups[i] end

  local cbEnable = createCheckBox(frmEmuMemory)
  cbEnable.Caption = emurpm.T("row_region", i)
  cbEnable.Checked = false
  cbEnable.Enabled = false
  cbEnable.OnClick = function()
    emurpm.markManualDirty()
  end

  local edtBase = createEdit(frmEmuMemory)
  edtBase.Text = ""
  local lblBaseVal = createLabel(frmEmuMemory)
  lblBaseVal.Caption = ""
  bindCopyOnClick(lblBaseVal, false)

  local edtVirt = createEdit(frmEmuMemory)
  edtVirt.Text = ""
  local lblVirtVal = createLabel(frmEmuMemory)
  lblVirtVal.Caption = ""
  bindCopyOnClick(lblVirtVal, false)

  local edtSize = createEdit(frmEmuMemory)
  edtSize.Text = ""
  local lblSizeVal = createLabel(frmEmuMemory)
  lblSizeVal.Caption = ""
  bindCopyOnClick(lblSizeVal, false)

  local edtNote = createEdit(frmEmuMemory)
  edtNote.Text = ""
  local lblNoteVal = createLabel(frmEmuMemory)
  lblNoteVal.Caption = ""
  bindCopyOnClick(lblNoteVal, true)

  local btnRowClear = createButton(frmEmuMemory)
  btnRowClear.Caption = "×"
  btnRowClear.OnClick = function()
    emurpm.clearSingleRow(i)
    emurpm.markManualDirty()
  end

  local function onEditChanged()
    emurpm.syncGroupCheckboxState(i)
    emurpm.markManualDirty()
  end
  edtBase.OnChange = onEditChanged
  edtVirt.OnChange = onEditChanged
  edtSize.OnChange = onEditChanged
  edtNote.OnChange = onEditChanged

  bindWheelSafe(cbEnable)
  bindWheelSafe(edtBase)
  bindWheelSafe(edtVirt)
  bindWheelSafe(edtSize)
  bindWheelSafe(edtNote)
  bindWheelSafe(btnRowClear)
  bindWheelSafe(lblBaseVal)
  bindWheelSafe(lblVirtVal)
  bindWheelSafe(lblSizeVal)
  bindWheelSafe(lblNoteVal)

  local grp = {
    cbEnable    = cbEnable,
    edtAddress  = edtBase,
    edtVirtual0 = edtVirt,
    edtMemsize  = edtSize,
    edtNote     = edtNote,
    btnRowClear = btnRowClear,
    lblBaseVal  = lblBaseVal,
    lblVirtVal  = lblVirtVal,
    lblSizeVal  = lblSizeVal,
    lblNoteVal  = lblNoteVal
  }
  frmEmuMemory.groups[i] = grp
  return grp
end

function emurpm.ensureGroupRows(targetCount)
  if not frmEmuMemory or not frmEmuMemory.groups then return end
  local limit = math.min(emurpm.HARD_MAX_REGIONS, math.max(emurpm.DEFAULT_MAX_REGIONS, tonumber(targetCount) or 12))
  for i = #frmEmuMemory.groups + 1, limit do
    emurpm.createSingleRowControls(i)
  end
end

function emurpm.setRegionCapacity(newMax, skipRelayout)
  local targetMax = math.floor(tonumber(newMax) or emurpm.DEFAULT_MAX_REGIONS)
  if targetMax < emurpm.DEFAULT_MAX_REGIONS then targetMax = emurpm.DEFAULT_MAX_REGIONS end
  if targetMax > emurpm.HARD_MAX_REGIONS then targetMax = emurpm.HARD_MAX_REGIONS end

  if frmEmuMemory and frmEmuMemory.groups then
    emurpm.ensureGroupRows(targetMax)
    if targetMax < #frmEmuMemory.groups then
      for i = targetMax + 1, #frmEmuMemory.groups do
        emurpm.clearSingleRow(i)
      end
    end
  end

  emurpm.MAX_REGIONS = targetMax
  local maxOffset = math.max(0, emurpm.MAX_REGIONS - emurpm.VISIBLE_ROWS)
  if emurpm.scrollOffset > maxOffset then emurpm.scrollOffset = maxOffset end
  if emurpm.scrollOffset < 0 then emurpm.scrollOffset = 0 end

  if frmEmuMemory then
    if emurpm.MAX_REGIONS > emurpm.VISIBLE_ROWS then
      frmEmuMemory.Caption = emurpm.T("form_title_n", emurpm.MAX_REGIONS)
    else
      frmEmuMemory.Caption = emurpm.T("form_title_12")
    end
    if (not skipRelayout) and frmEmuMemory.relayout then
      frmEmuMemory.relayout()
    end
  end
end

function emurpm.detectHighestGlobalSlot()
  local highest = 0
  for i = 1, emurpm.HARD_MAX_REGIONS do
    if _G["EmuBase" .. i] ~= nil or _G["EmuAddr" .. i] ~= nil
       or _G["EmuSize" .. i] ~= nil or _G["EmuNote" .. i] ~= nil then
      highest = i
    end
  end
  return highest
end

function emurpm.consumeForcedPtrModeGlobal()
  if EmuPtrMode ~= nil then
    local pm = tonumber(EmuPtrMode)
    if pm and pm >= 0 and pm <= 3 then
      emurpm.forcedPtrMode = math.floor(pm)
    else
      emurpm.forcedPtrMode = nil
    end
    EmuPtrMode = nil
  end
end

-- 清空全部表单输入与预览（不改动 cbAutoActivate）
function emurpm.clearAll()
  emurpm.adapterNoteSpecs = {}
  emurpm.forcedPtrMode = nil
  if not frmEmuMemory then
    emurpm.MAX_REGIONS  = emurpm.DEFAULT_MAX_REGIONS
    emurpm.scrollOffset = 0
    return
  end
  local prevPop = emurpm.isPopulatingForm
  emurpm.isPopulatingForm = true
  local totalPooled = frmEmuMemory.groups and #frmEmuMemory.groups or emurpm.MAX_REGIONS
  for i = 1, totalPooled do
    emurpm.clearSingleRow(i)
  end
  emurpm.scrollOffset = 0
  emurpm.setRegionCapacity(emurpm.DEFAULT_MAX_REGIONS)

  if frmEmuMemory.cbType3B     then frmEmuMemory.cbType3B.Checked     = false end
  if frmEmuMemory.cbTypeBE2    then frmEmuMemory.cbTypeBE2.Checked    = false end
  if frmEmuMemory.cbTypeBE3    then frmEmuMemory.cbTypeBE3.Checked    = false end
  if frmEmuMemory.cbTypeBE4    then frmEmuMemory.cbTypeBE4.Checked    = false end
  if frmEmuMemory.cbNoFastScan then frmEmuMemory.cbNoFastScan.Checked = false end
  emurpm.isPopulatingForm = prevPop
end

function emurpm.saveWindowSize()
  if not frmEmuMemory or emurpm.isBuildingForm then return end
  if frmEmuMemory.Width and frmEmuMemory.Width > 400 then
    emurpm.settings.Value["win_width"] = tostring(frmEmuMemory.Width)
  end
  if frmEmuMemory.Height and frmEmuMemory.Height > 350 then
    emurpm.settings.Value["win_height"] = tostring(frmEmuMemory.Height)
  end
end

function emurpm.applySavedWindowSize()
  if not frmEmuMemory then return end
  local savedW = tonumber(emurpm.settings.Value["win_width"])
  local savedH = tonumber(emurpm.settings.Value["win_height"])
  if savedW and savedW > 400 then frmEmuMemory.Width  = savedW end
  if savedH and savedH > 350 then frmEmuMemory.Height = savedH end
end

-- 将 _G["EmuBase1..N"] 等全局变量填充到配置器表单（供自动寻址预览与应用共用）
function emurpm.populateFormFromGlobals(regionCount, sourceTag)
  if not frmEmuMemory then
    emurpm.buildEmuForm()
  end

  local highestGlobal = emurpm.detectHighestGlobalSlot()
  local requestedN = math.max(tonumber(regionCount) or 0, highestGlobal)
  local targetMax = math.min(emurpm.HARD_MAX_REGIONS, math.max(emurpm.DEFAULT_MAX_REGIONS, requestedN))

  local prevPop = emurpm.isPopulatingForm
  emurpm.isPopulatingForm = true

  emurpm.clearAll()
  if targetMax > emurpm.DEFAULT_MAX_REGIONS then
    emurpm.setRegionCapacity(targetMax)
  end

  for i = 1, targetMax do
    local grp = frmEmuMemory.groups[i]
    local hasB = (_G["EmuBase" .. i] ~= nil)
    local hasA = (_G["EmuAddr" .. i] ~= nil)
    local hasS = (_G["EmuSize" .. i] ~= nil)
    local hasN = (_G["EmuNote" .. i] ~= nil)

    if hasB or hasA or hasS or hasN then
      grp.edtAddress.Text  = hasB and string.format("EmuBase%d", i) or ""
      grp.edtVirtual0.Text = hasA and string.format("EmuAddr%d", i) or ""
      grp.edtMemsize.Text  = hasS and string.format("EmuSize%d", i) or ""
      grp.edtNote.Text     = hasN and string.format("EmuNote%d", i) or ""
      emurpm.syncGroupCheckboxState(i)
      if hasB then
        grp.cbEnable.Checked = (_G["EmuEnable" .. i] ~= false)
      end
      _G["EmuEnable" .. i] = nil
    end
  end

  if EmuType3B     ~= nil then frmEmuMemory.cbType3B.Checked     = (EmuType3B == true);     EmuType3B     = nil end
  if EmuTypeBE2    ~= nil then frmEmuMemory.cbTypeBE2.Checked    = (EmuTypeBE2 == true);    EmuTypeBE2    = nil end
  if EmuTypeBE3    ~= nil then frmEmuMemory.cbTypeBE3.Checked    = (EmuTypeBE3 == true);    EmuTypeBE3    = nil end
  if EmuTypeBE4    ~= nil then frmEmuMemory.cbTypeBE4.Checked    = (EmuTypeBE4 == true);    EmuTypeBE4    = nil end
  if EmuNoFastScan ~= nil then frmEmuMemory.cbNoFastScan.Checked = (EmuNoFastScan == true); EmuNoFastScan = nil end
  emurpm.consumeForcedPtrModeGlobal()

  emurpm.formSource      = sourceTag or "adapter"
  emurpm.formDirtyManual = false
  emurpm.isPopulatingForm = prevPop
end

-- 兼容旧外部脚本与插件的统一注入入口
function emurpm.applyGlobals(regionCount, opts)
  emurpm.populateFormFromGlobals(regionCount, "adapter")
  if opts and opts.fromAdapter then
    emurpm.activeAdapter = opts.fromAdapter
    emurpm.runMode = "adapter_active"
  end
  emurpm.emuSetAddress(nil, { fromAdapter = opts and opts.fromAdapter or nil })
end

-- 供所有适配器调用的统一区域同步函数（支持 previewOnly=true 仅填表预览，供“自动寻址”按钮使用）
function emurpm.refreshAdapterNotesForLang()
  if not emurpm.adapterNoteSpecs then return end
  local unpackFn = table.unpack or unpack
  for slot, spec in pairs(emurpm.adapterNoteSpecs) do
    if type(spec) == "table" and spec.key then
      local args = spec.args
      if type(args) == "table" and #args > 0 then
        _G["EmuNote" .. slot] = emurpm.TF(spec.key, spec.fallback or "", unpackFn(args))
      else
        _G["EmuNote" .. slot] = emurpm.TF(spec.key, spec.fallback or "")
      end
    end
  end
end

function emurpm.syncAdapterRegions(adapter, regionList, scanOpts, previewOnly)
  local hardMax = emurpm.HARD_MAX_REGIONS or 128
  local unpackFn = table.unpack or unpack
  local noteSpecs = {}
  emurpm.clearEmuGlobals()

  local opts = scanOpts or {}
  EmuType3B     = (opts.type3B == true)
  EmuTypeBE2    = (opts.be2 == true)
  EmuTypeBE3    = (opts.be3 == true)
  EmuTypeBE4    = (opts.be4 == true)
  EmuNoFastScan = (opts.noFastScan == true)
  EmuPtrMode    = opts.ptrMode

  local slot = 0
  for _, r in ipairs(regionList or {}) do
    if emurpm.isValidPtr(r.base) and slot < hardMax then
      if r.size ~= nil and (type(r.size) ~= "number" or r.size <= 0) then
        emurpm.log(string.format("[EmuRPM] Skipped invalid region (%s): invalid size=%s", tostring(r.note or ""), tostring(r.size)))
      else
        slot = slot + 1
        _G["EmuBase" .. slot]   = r.base
        _G["EmuAddr" .. slot]   = r.addr or 0
        _G["EmuSize" .. slot]   = (r.size == nil) and 0 or r.size
        if type(r.noteKey) == "string" and r.noteKey ~= "" then
          local fallback = r.noteFallback or r.note or ""
          if type(r.noteArgs) == "table" and #r.noteArgs > 0 then
            _G["EmuNote" .. slot] = emurpm.TF(r.noteKey, fallback, unpackFn(r.noteArgs))
          else
            _G["EmuNote" .. slot] = emurpm.TF(r.noteKey, fallback)
          end
          noteSpecs[slot] = {
            key      = r.noteKey,
            fallback = fallback,
            args     = r.noteArgs
          }
        else
          _G["EmuNote" .. slot] = r.note or ""
        end
        _G["EmuEnable" .. slot] = (r.enable ~= false)
      end
    end
  end

  if previewOnly then
    emurpm.populateFormFromGlobals(slot, "adapter")
    emurpm.adapterNoteSpecs = noteSpecs
    if emurpm.refreshResolvedLabels then emurpm.refreshResolvedLabels() end
    return slot
  else
    emurpm.applyGlobals(slot, { fromAdapter = adapter })
    emurpm.adapterNoteSpecs = noteSpecs
    return slot
  end
end

-- 供所有适配器在检测到游戏关闭时调用：清理映射与表单，但保持插件后台监听（菜单切回“等待游戏...”）
function emurpm.onAdapterGameClosed(adapter)
  emurpm.clearEmuGlobals()
  emurpm.clearAll()
  if emurpm.restoreNativeMode then
    emurpm.restoreNativeMode(true) -- keepAdapter = true
  end
  if emurpm.activeAdapter == adapter then
    emurpm.runMode = "adapter_wait"
  end
  if emurpm.updateStatusUI then emurpm.updateStatusUI() end
end

-- ==================== 5. 构建动态区域配置器窗口 (含“自动寻址”按钮与高 DPI 自绘滚动栏) ====================
function emurpm.getDpiScale()
  local dpiScale = 1.0
  pcall(function()
    if MainFormRef and MainFormRef.PixelsPerInch and MainFormRef.PixelsPerInch > 96 then
      dpiScale = MainFormRef.PixelsPerInch / 96.0
    end
  end)
  pcall(function()
    local h = MainFormRef.Canvas.getTextHeight("测Ag")
    if h and (h / 15.0) > dpiScale then
      dpiScale = h / 15.0
    end
  end)
  return dpiScale
end

function emurpm.getScreenDimensions()
  local sw, sh = 1920, 1000
  pcall(function()
    if Screen and Screen.WorkAreaHeight and Screen.WorkAreaHeight > 400 then
      sh = Screen.WorkAreaHeight
      sw = Screen.WorkAreaWidth or sw
    elseif getScreenHeight then
      local h = getScreenHeight()
      local w = getScreenWidth and getScreenWidth() or sw
      if h and h > 400 then sh = h; sw = w end
    end
  end)
  return sw, sh
end

function emurpm.buildEmuForm()
  if frmEmuMemory then
    pcall(function() frmEmuMemory.OnClose = nil; frmEmuMemory.destroy() end)
    frmEmuMemory = nil
  end

  emurpm.isBuildingForm = true
  local dpiScale = emurpm.getDpiScale()
  local screenW, screenH = emurpm.getScreenDimensions()
  local defaultW = math.min(math.floor(980 * dpiScale), math.floor(screenW * 0.85))
  local defaultH = math.floor(screenH * 0.75)
  if defaultH < 520 then defaultH = 520 end

  frmEmuMemory = createForm(false)
  frmEmuMemory.Caption = emurpm.T("form_title_12")
  frmEmuMemory.BorderStyle = "bsSizeable"
  frmEmuMemory.Position = "poScreenCenter"
  frmEmuMemory.Width = defaultW
  frmEmuMemory.Height = defaultH
  bindWheelSafe(frmEmuMemory)

  frmEmuMemory.OnClose = function(sender)
    emurpm.isDraggingScroll = false
    emurpm.saveWindowSize()
    emurpm.resumePreviewPausedAdapter()
    return CA_HIDE
  end

  local lblStatus = createLabel(frmEmuMemory)
  lblStatus.Caption = emurpm.T("status_native")
  lblStatus.Font.Color = 0x555555
  frmEmuMemory.lblStatus = lblStatus

  local btnAutoAddr = createButton(frmEmuMemory)
  btnAutoAddr.Caption = emurpm.T("btn_auto_addr")
  frmEmuMemory.btnAutoAddr = btnAutoAddr

  local btnPreset = createButton(frmEmuMemory)
  btnPreset.Caption = emurpm.T("btn_preset")
  frmEmuMemory.btnPreset = btnPreset

  local btnClear = createButton(frmEmuMemory)
  btnClear.Caption = emurpm.T("btn_clear_all")
  frmEmuMemory.btnClear = btnClear

  local lblGroup = createLabel(frmEmuMemory)
  lblGroup.Caption = emurpm.T("col_enable")
  frmEmuMemory.lblGroup = lblGroup

  local lblBase = createLabel(frmEmuMemory)
  lblBase.Caption = emurpm.T("col_base")
  frmEmuMemory.lblBase = lblBase

  local lblVirt = createLabel(frmEmuMemory)
  lblVirt.Caption = emurpm.T("col_virt")
  frmEmuMemory.lblVirt = lblVirt

  local lblSize = createLabel(frmEmuMemory)
  lblSize.Caption = emurpm.T("col_size")
  frmEmuMemory.lblSize = lblSize

  local lblNote = createLabel(frmEmuMemory)
  lblNote.Caption = emurpm.T("col_note")
  frmEmuMemory.lblNote = lblNote

  frmEmuMemory.groups = {}
  local initRows = math.max(emurpm.DEFAULT_MAX_REGIONS, emurpm.MAX_REGIONS)
  for i = 1, initRows do
    emurpm.createSingleRowControls(i)
  end

  frmEmuMemory.edtAddress  = frmEmuMemory.groups[1].edtAddress
  frmEmuMemory.edtVirtual0 = frmEmuMemory.groups[1].edtVirtual0
  frmEmuMemory.edtMemsize  = frmEmuMemory.groups[1].edtMemsize
  frmEmuMemory.edtNote     = frmEmuMemory.groups[1].edtNote

  local btnScrollUp = createButton(frmEmuMemory)
  btnScrollUp.Caption = "▲"
  btnScrollUp.Visible = false
  btnScrollUp.OnClick = function()
    emurpm.setScrollOffset(emurpm.scrollOffset - 1)
  end
  frmEmuMemory.btnScrollUp = btnScrollUp

  local btnScrollDown = createButton(frmEmuMemory)
  btnScrollDown.Caption = "▼"
  btnScrollDown.Visible = false
  btnScrollDown.OnClick = function()
    emurpm.setScrollOffset(emurpm.scrollOffset + 1)
  end
  frmEmuMemory.btnScrollDown = btnScrollDown

  local pnlScrollTrack = createPanel(frmEmuMemory)
  pnlScrollTrack.Caption = ""
  pnlScrollTrack.BevelOuter = "bvLowered"
  pnlScrollTrack.Color = 0xE6E6E6
  pnlScrollTrack.Visible = false
  bindWheelSafe(pnlScrollTrack)
  frmEmuMemory.pnlScrollTrack = pnlScrollTrack

  local pnlScrollThumb = createPanel(pnlScrollTrack)
  pnlScrollThumb.Caption = ""
  pnlScrollThumb.BevelOuter = "bvRaised"
  pnlScrollThumb.Color = 0xA8A8A8
  pcall(function() pnlScrollThumb.Cursor = -21 end)
  bindWheelSafe(pnlScrollThumb)
  frmEmuMemory.pnlScrollThumb = pnlScrollThumb

  pnlScrollTrack.OnMouseDown = function(sender, button, shift, x, y)
    if emurpm.MAX_REGIONS <= emurpm.VISIBLE_ROWS then return end
    local clickY = tonumber(y) or 0
    if clickY < pnlScrollThumb.Top then
      emurpm.setScrollOffset(emurpm.scrollOffset - 4)
    elseif clickY > (pnlScrollThumb.Top + pnlScrollThumb.Height) then
      emurpm.setScrollOffset(emurpm.scrollOffset + 4)
    end
  end

  pnlScrollThumb.OnMouseDown = function(sender, button, shift, x, y)
    if emurpm.MAX_REGIONS <= emurpm.VISIBLE_ROWS then return end
    local _, my = getMousePos()
    emurpm.dragStartMouseY   = my or 0
    emurpm.dragStartThumbTop = pnlScrollThumb.Top or 0
    emurpm.isDraggingScroll  = true
    if emurpm.scrollDragTimer then
      emurpm.scrollDragTimer.Enabled = true
    end
  end

  local lblExtTypes = createLabel(frmEmuMemory)
  lblExtTypes.Caption = emurpm.T("lbl_ext_types")
  frmEmuMemory.lblExtTypes = lblExtTypes

  local cbType3B = createCheckBox(frmEmuMemory)
  cbType3B.Caption = "3 Bytes"
  cbType3B.Checked = false
  cbType3B.OnClick = emurpm.markManualDirty
  frmEmuMemory.cbType3B = cbType3B

  local cbTypeBE2 = createCheckBox(frmEmuMemory)
  cbTypeBE2.Caption = "2 Byte Big Endian"
  cbTypeBE2.Checked = false
  cbTypeBE2.OnClick = emurpm.markManualDirty
  frmEmuMemory.cbTypeBE2 = cbTypeBE2

  local cbTypeBE3 = createCheckBox(frmEmuMemory)
  cbTypeBE3.Caption = "3 Byte Big Endian"
  cbTypeBE3.Checked = false
  cbTypeBE3.OnClick = emurpm.markManualDirty
  frmEmuMemory.cbTypeBE3 = cbTypeBE3

  local cbTypeBE4 = createCheckBox(frmEmuMemory)
  cbTypeBE4.Caption = "4 Byte Big Endian"
  cbTypeBE4.Checked = false
  cbTypeBE4.OnClick = emurpm.markManualDirty
  frmEmuMemory.cbTypeBE4 = cbTypeBE4

  local cbNoFastScan = createCheckBox(frmEmuMemory)
  cbNoFastScan.Caption = emurpm.T("cb_no_fastscan")
  cbNoFastScan.Checked = false
  cbNoFastScan.OnClick = emurpm.markManualDirty
  frmEmuMemory.cbNoFastScan = cbNoFastScan

  local cbAuto = createCheckBox(frmEmuMemory)
  cbAuto.Caption = emurpm.T("cb_auto_activate")
  cbAuto.OnClick = function()
    if not emurpm.isBuildingForm then
      emurpm.settings.Value["autoactivate"] = cbAuto.Checked and "1" or "0"
    end
  end
  frmEmuMemory.cbAutoActivate = cbAuto

  local btnSave = createButton(frmEmuMemory)
  btnSave.Caption = emurpm.T("btn_save")
  frmEmuMemory.btnSave = btnSave

  local btnApply = createButton(frmEmuMemory)
  btnApply.Caption = emurpm.T("btn_apply")
  btnApply.Default = true
  frmEmuMemory.btnApply = btnApply

  local btnRestore = createButton(frmEmuMemory)
  btnRestore.Caption = emurpm.T("btn_restore")
  frmEmuMemory.btnRestore = btnRestore

  local btnClose = createButton(frmEmuMemory)
  btnClose.Caption = emurpm.T("btn_close")
  btnClose.Cancel = true
  frmEmuMemory.btnClose = btnClose

  btnAutoAddr.OnClick = function()
    if emurpm.runAutoAddressPreview then
      emurpm.runAutoAddressPreview()
    end
  end

  btnPreset.OnClick = function()
    local highestGlobal = emurpm.detectHighestGlobalSlot()
    if highestGlobal > emurpm.MAX_REGIONS then
      emurpm.setRegionCapacity(highestGlobal, true)
    end
    local prevPop = emurpm.isPopulatingForm
    emurpm.isPopulatingForm = true
    for i = 1, emurpm.MAX_REGIONS do
      local grp = frmEmuMemory.groups[i]
      local wasChecked = grp.cbEnable.Checked

      if emurpm.isTextEmpty(grp.edtAddress.Text)  then grp.edtAddress.Text  = string.format("EmuBase%d", i) end
      if emurpm.isTextEmpty(grp.edtVirtual0.Text) then grp.edtVirtual0.Text = string.format("EmuAddr%d", i) end
      if emurpm.isTextEmpty(grp.edtMemsize.Text)  then grp.edtMemsize.Text  = string.format("EmuSize%d", i) end
      if emurpm.isTextEmpty(grp.edtNote.Text)     then grp.edtNote.Text     = string.format("EmuNote%d", i) end

      emurpm.syncGroupCheckboxState(i)
      grp.cbEnable.Checked = wasChecked
    end
    emurpm.isPopulatingForm = prevPop
    emurpm.markManualDirty()
    if frmEmuMemory.relayout then frmEmuMemory.relayout() end
    if emurpm.refreshResolvedLabels then emurpm.refreshResolvedLabels() end
  end

  btnClear.OnClick = function()
    emurpm.clearAll()
    emurpm.formSource = "manual"
    emurpm.markManualDirty()
  end

  btnSave.OnClick = function()
    if emurpm.handleManualSaveClick then
      emurpm.handleManualSaveClick()
    end
  end

  btnApply.OnClick = function(self)
    if emurpm.handleFormApplyClick then
      emurpm.handleFormApplyClick(self)
    end
  end

  btnRestore.OnClick = function()
    if emurpm.restoreNativeMode then
      emurpm.restoreNativeMode(false)
    end
  end

  btnClose.OnClick = function()
    emurpm.isDraggingScroll = false
    emurpm.saveWindowSize()
    emurpm.resumePreviewPausedAdapter()
    frmEmuMemory.hide()
  end

  local isRelayouting = false
  local function relayout()
    if isRelayouting or not frmEmuMemory then return end
    isRelayouting = true

    local W = frmEmuMemory.ClientWidth or frmEmuMemory.Width
    local H = frmEmuMemory.ClientHeight or frmEmuMemory.Height

    local pad = math.max(6, math.floor(8 * dpiScale))
    local sampleEdtH = frmEmuMemory.groups[1].edtAddress.Height
    if not sampleEdtH or sampleEdtH < 18 then sampleEdtH = math.floor(22 * dpiScale) end
    local sampleLblH = lblGroup.Height
    if not sampleLblH or sampleLblH < 12 then sampleLblH = math.floor(15 * dpiScale) end

    local maxGrpIdx = math.min(#frmEmuMemory.groups, emurpm.MAX_REGIONS)
    local sampleCbW = frmEmuMemory.groups[maxGrpIdx].cbEnable.Width
    if not sampleCbW or sampleCbW < 60 then sampleCbW = math.floor(86 * dpiScale) end
    local labelColW = math.max(sampleCbW + pad, math.floor(94 * dpiScale))

    local topBtnH  = math.max(sampleEdtH + 2, math.floor(24 * dpiScale))
    local topGap   = math.floor(8 * dpiScale)
    local btnClearW    = math.max(math.floor(86 * dpiScale),  sampleLblH * 5)
    local btnPresetW   = math.max(math.floor(110 * dpiScale), sampleLblH * 6)
    local btnAutoAddrW = math.max(math.floor(100 * dpiScale), sampleLblH * 6)

    btnClear.Width  = btnClearW;  btnClear.Height  = topBtnH
    btnClear.Left   = W - pad - btnClearW
    btnClear.Top    = pad

    btnPreset.Width = btnPresetW; btnPreset.Height = topBtnH
    btnPreset.Left  = btnClear.Left - topGap - btnPresetW
    btnPreset.Top   = pad

    btnAutoAddr.Width = btnAutoAddrW; btnAutoAddr.Height = topBtnH
    btnAutoAddr.Left  = btnPreset.Left - topGap - btnAutoAddrW
    btnAutoAddr.Top   = pad

    lblStatus.Left = pad
    lblStatus.Top  = pad + math.max(0, math.floor((topBtnH - sampleLblH) / 2))

    local needScroll = (emurpm.MAX_REGIONS > emurpm.VISIBLE_ROWS)
    local maxOffset  = math.max(0, emurpm.MAX_REGIONS - emurpm.VISIBLE_ROWS)
    if emurpm.scrollOffset > maxOffset then emurpm.scrollOffset = maxOffset end
    if emurpm.scrollOffset < 0 then emurpm.scrollOffset = 0 end

    local headerTop  = pad + topBtnH + math.floor(6 * dpiScale)
    local clearBtnW  = math.max(sampleEdtH, math.floor(24 * dpiScale))
    local smallGap   = math.floor(6 * dpiScale)
    local scrollBarW = needScroll and math.max(18, math.floor(20 * dpiScale)) or 0
    local scrollGap  = needScroll and smallGap or 0

    local availW = math.max(
      math.floor(400 * dpiScale),
      W - labelColW - clearBtnW - scrollBarW - scrollGap - pad * 5 - smallGap
    )
    local col1W = math.floor(availW * 0.27)
    local col2W = math.floor(availW * 0.24)
    local col3W = math.floor(availW * 0.24)
    local col4W = availW - col1W - col2W - col3W

    local col0X      = pad
    local col1X      = col0X + labelColW
    local col2X      = col1X + col1W + pad
    local col3X      = col2X + col2W + pad
    local col4X      = col3X + col3W + pad
    local colClearX  = col4X + col4W + smallGap
    local colScrollX = colClearX + clearBtnW + smallGap

    lblGroup.Left = col0X; lblGroup.Top = headerTop
    lblBase.Left  = col1X; lblBase.Top  = headerTop
    lblVirt.Left  = col2X; lblVirt.Top  = headerTop
    lblSize.Left  = col3X; lblSize.Top  = headerTop
    lblNote.Left  = col4X; lblNote.Top  = headerTop

    local cbH = cbAuto.Height
    if not cbH or cbH < 16 then cbH = sampleEdtH end
    local btnH = math.max(sampleEdtH + math.floor(4 * dpiScale), math.floor(28 * dpiScale))
    local btnGap = math.floor(8 * dpiScale)
    local btnSaveW    = math.max(math.floor(96 * dpiScale),  sampleLblH * 5)
    local btnApplyW   = math.max(math.floor(96 * dpiScale),  sampleLblH * 5)
    local btnRestoreW = math.max(math.floor(124 * dpiScale), sampleLblH * 7)
    local btnCloseW   = math.max(math.floor(88 * dpiScale),  sampleLblH * 5)

    local btnTop = H - pad - btnH
    btnClose.Width  = btnCloseW;   btnClose.Height  = btnH
    btnClose.Left   = W - pad - btnCloseW
    btnClose.Top    = btnTop

    btnRestore.Width  = btnRestoreW; btnRestore.Height = btnH
    btnRestore.Left   = btnClose.Left - btnGap - btnRestoreW
    btnRestore.Top    = btnTop

    btnApply.Width  = btnApplyW;   btnApply.Height  = btnH
    btnApply.Left   = btnRestore.Left - btnGap - btnApplyW
    btnApply.Top    = btnTop

    btnSave.Width   = btnSaveW;    btnSave.Height   = btnH
    btnSave.Left    = btnApply.Left - btnGap - btnSaveW
    btnSave.Top     = btnTop

    local cbRow2Top = btnTop - math.floor(6 * dpiScale) - cbH
    cbNoFastScan.Left = col0X
    cbNoFastScan.Top  = cbRow2Top
    local wFast = (cbNoFastScan.Width and cbNoFastScan.Width > 80) and cbNoFastScan.Width or math.floor(280 * dpiScale)

    cbAuto.Left = col0X + wFast + math.floor(24 * dpiScale)
    cbAuto.Top  = cbRow2Top

    local extTop = cbRow2Top - math.floor(4 * dpiScale) - cbH
    lblExtTypes.Left = col0X
    lblExtTypes.Top  = extTop + math.max(0, math.floor((cbH - sampleLblH) / 2))

    local extTitleW = (lblExtTypes.Width and lblExtTypes.Width > 40) and lblExtTypes.Width or math.floor(125 * dpiScale)
    local itemGap   = math.floor(16 * dpiScale)

    cbType3B.Left = col0X + extTitleW + math.floor(6 * dpiScale)
    cbType3B.Top  = extTop
    local w3B = (cbType3B.Width and cbType3B.Width > 30) and cbType3B.Width or math.floor(75 * dpiScale)

    cbTypeBE2.Left = cbType3B.Left + w3B + itemGap
    cbTypeBE2.Top  = extTop
    local wBE2 = (cbTypeBE2.Width and cbTypeBE2.Width > 50) and cbTypeBE2.Width or math.floor(140 * dpiScale)

    cbTypeBE3.Left = cbTypeBE2.Left + wBE2 + itemGap
    cbTypeBE3.Top  = extTop
    local wBE3 = (cbTypeBE3.Width and cbTypeBE3.Width > 50) and cbTypeBE3.Width or math.floor(140 * dpiScale)

    cbTypeBE4.Left = cbTypeBE3.Left + wBE3 + itemGap
    cbTypeBE4.Top  = extTop

    local rowsStartTop = headerTop + sampleLblH + math.floor(4 * dpiScale)
    local availRowsH = math.max(
      emurpm.VISIBLE_ROWS * (sampleEdtH + 8),
      extTop - rowsStartTop - math.floor(2 * dpiScale)
    )
    local rowStep  = availRowsH / emurpm.VISIBLE_ROWS
    local valGap   = 1
    local firstVis = emurpm.scrollOffset + 1
    local lastVis  = emurpm.scrollOffset + emurpm.VISIBLE_ROWS

    for i = 1, #frmEmuMemory.groups do
      local grp = frmEmuMemory.groups[i]
      if i <= emurpm.MAX_REGIONS and i >= firstVis and i <= lastVis then
        local visIdx = i - firstVis + 1
        local rTop   = rowsStartTop + math.floor((visIdx - 1) * rowStep)
        local valTop = rTop + sampleEdtH + valGap

        grp.cbEnable.Left = col0X
        grp.cbEnable.Top  = rTop + math.max(0, math.floor((sampleEdtH - sampleLblH) / 2))

        grp.edtAddress.Left  = col1X; grp.edtAddress.Top  = rTop; grp.edtAddress.Width  = col1W
        grp.edtVirtual0.Left = col2X; grp.edtVirtual0.Top = rTop; grp.edtVirtual0.Width = col2W
        grp.edtMemsize.Left  = col3X; grp.edtMemsize.Top  = rTop; grp.edtMemsize.Width  = col3W
        grp.edtNote.Left     = col4X; grp.edtNote.Top     = rTop; grp.edtNote.Width     = col4W

        grp.btnRowClear.Left   = colClearX
        grp.btnRowClear.Top    = rTop
        grp.btnRowClear.Width  = clearBtnW
        grp.btnRowClear.Height = sampleEdtH

        grp.lblBaseVal.Left = col1X + 2; grp.lblBaseVal.Top = valTop
        grp.lblVirtVal.Left = col2X + 2; grp.lblVirtVal.Top = valTop
        grp.lblSizeVal.Left = col3X + 2; grp.lblSizeVal.Top = valTop
        grp.lblNoteVal.Left = col4X + 2; grp.lblNoteVal.Top = valTop

        grp.cbEnable.Visible    = true
        grp.edtAddress.Visible  = true
        grp.edtVirtual0.Visible = true
        grp.edtMemsize.Visible  = true
        grp.edtNote.Visible     = true
        grp.btnRowClear.Visible = true
        grp.lblBaseVal.Visible  = true
        grp.lblVirtVal.Visible  = true
        grp.lblSizeVal.Visible  = true
        grp.lblNoteVal.Visible  = true
      else
        grp.cbEnable.Visible    = false
        grp.edtAddress.Visible  = false
        grp.edtVirtual0.Visible = false
        grp.edtMemsize.Visible  = false
        grp.edtNote.Visible     = false
        grp.btnRowClear.Visible = false
        grp.lblBaseVal.Visible  = false
        grp.lblVirtVal.Visible  = false
        grp.lblSizeVal.Visible  = false
        grp.lblNoteVal.Visible  = false
      end
    end

    if needScroll then
      local sbTop       = rowsStartTop
      local lastSlotTop = rowsStartTop + math.floor((emurpm.VISIBLE_ROWS - 1) * rowStep)
      local sbBottom    = lastSlotTop + sampleEdtH + sampleLblH + 2
      local sbTotalH    = math.max(80, sbBottom - sbTop)
      local arrowH      = math.min(scrollBarW, math.floor(sbTotalH * 0.14))

      btnScrollUp.Left    = colScrollX
      btnScrollUp.Top     = sbTop
      btnScrollUp.Width   = scrollBarW
      btnScrollUp.Height  = arrowH
      btnScrollUp.Enabled = (emurpm.scrollOffset > 0)
      btnScrollUp.Visible = true

      btnScrollDown.Left    = colScrollX
      btnScrollDown.Top     = sbTop + sbTotalH - arrowH
      btnScrollDown.Width   = scrollBarW
      btnScrollDown.Height  = arrowH
      btnScrollDown.Enabled = (emurpm.scrollOffset < maxOffset)
      btnScrollDown.Visible = true

      local trackTop = sbTop + arrowH + 1
      local trackH   = math.max(24, sbTotalH - arrowH * 2 - 2)
      pnlScrollTrack.Left    = colScrollX
      pnlScrollTrack.Top     = trackTop
      pnlScrollTrack.Width   = scrollBarW
      pnlScrollTrack.Height  = trackH
      pnlScrollTrack.Visible = true

      local thumbH = math.max(math.floor(18 * dpiScale), math.floor(trackH * (emurpm.VISIBLE_ROWS / emurpm.MAX_REGIONS)))
      if thumbH > trackH then thumbH = trackH end
      local maxThumbTravel = math.max(0, trackH - thumbH)
      local thumbTop = (maxOffset > 0) and math.floor((emurpm.scrollOffset / maxOffset) * maxThumbTravel + 0.5) or 0

      pnlScrollThumb.Left    = 1
      pnlScrollThumb.Top     = thumbTop
      pnlScrollThumb.Width   = math.max(8, scrollBarW - 2)
      pnlScrollThumb.Height  = thumbH
      pnlScrollThumb.Visible = true

      frmEmuMemory.maxThumbTravel = maxThumbTravel
    else
      btnScrollUp.Visible    = false
      btnScrollDown.Visible  = false
      pnlScrollTrack.Visible = false
      frmEmuMemory.maxThumbTravel = 0
    end

    isRelayouting = false
  end

  frmEmuMemory.relayout = relayout
  frmEmuMemory.OnResize = relayout
  frmEmuMemory.OnShow = function()
    emurpm.applySavedWindowSize()
    if emurpm.applyUITranslations then emurpm.applyUITranslations() end
    relayout()
    emurpm.syncAllCheckboxStates()
    if emurpm.refreshResolvedLabels then emurpm.refreshResolvedLabels() end
    if emurpm.updateStatusUI then emurpm.updateStatusUI() end
  end

  relayout()
  emurpm.isBuildingForm = false
end

emurpm.scrollDragTimer = createTimer(MainFormRef, false)
emurpm.scrollDragTimer.Interval = 25
emurpm.scrollDragTimer.OnTimer = function(timer)
  if (not emurpm.isDraggingScroll) or (not frmEmuMemory) or (not frmEmuMemory.Visible) then
    emurpm.isDraggingScroll = false
    timer.Enabled = false
    return
  end
  local lmbDown = isKeyPressed and isKeyPressed(1)
  if not lmbDown then
    emurpm.isDraggingScroll = false
    timer.Enabled = false
    return
  end
  local maxOffset = math.max(0, emurpm.MAX_REGIONS - emurpm.VISIBLE_ROWS)
  local maxTravel = frmEmuMemory.maxThumbTravel or 0
  if maxOffset <= 0 or maxTravel <= 0 then return end

  local _, curY = getMousePos()
  if not curY then return end
  local newThumbTop = emurpm.dragStartThumbTop + (curY - emurpm.dragStartMouseY)
  local ratio = math.max(0, math.min(1, newThumbTop / maxTravel))
  local targetOffset = math.floor(ratio * maxOffset + 0.5)
  emurpm.setScrollOffset(targetOffset)
end

-- ==================== 6. 分配动态区域表 (128 槽位) 与 RPM/WPM/VQE 底层汇编钩子 ====================
if windows_ReadProcessMemory then
  if getAddressSafe("EmuRPM", true) ~= nil then
    if onAPIPointerChange then onAPIPointerChange(nil) end
    if windows_ReadProcessMemory then
      setAPIPointer(1, windows_ReadProcessMemory)
      setAPIPointer(2, windows_WriteProcessMemory)
      setAPIPointer(3, windows_VirtualQueryEx)
    end
  end
end

if getAddressSafe("EmuRPM", true) or getAddressSafe("EmuHookMem", true) then
  if getAddressSafe("EmuHookMem", true) then
    pcall(autoAssemble, "dealloc(EmuHookMem)", true)
  end
  for _, sym in ipairs({
    "EmuHookMem", "EmuRegions", "EmuRegionCount", "EmuPtr32Mode",
    "EmuBypassTid", "EmuWpmRestoreFailCount",
    "EmuBaseAddress", "EmuVirtualBaseAddress", "EmuSize",
    "EmuRPM", "EmuWPM", "EmuVQE"
  }) do
    pcall(unregisterSymbol, sym)
  end
end

local extraSlotsAsm = string.rep("  dq 0,0,0,0\n", emurpm.HARD_MAX_REGIONS - 1)
local hookMemSize = math.max(8192, emurpm.HARD_MAX_REGIONS * 0x20 + 0x1000)

local aaOk, aaErr = autoAssemble([[
  alloc(EmuHookMem, ]] .. tostring(hookMemSize) .. [[)
  label(EmuRegions)
  label(EmuRegionCount)
  label(EmuPtr32Mode)
  label(EmuBypassTid)
  label(EmuWpmRestoreFailCount)
  label(EmuBaseAddress)
  label(EmuVirtualBaseAddress)
  label(EmuSize)
  label(EmuRPM)
  label(EmuWPM)
  label(EmuVQE)
  label(rpm_loop)
  label(rpm_next)
  label(rpm_hit)
  label(rpm_done)
  label(rpm_chk_tail_ptr32)
  label(rpm_oob)
  label(rpm_oob_ret)
  label(rpm_ptr32_process)
  label(rpm_ptr32_le)
  label(rpm_chk_raw)
  label(rpm_raw_lo_ok)
  label(rpm_chk_raw_next)
  label(rpm_raw_hit)
  label(rpm_chk_mir)
  label(rpm_mir_lo_ok)
  label(rpm_chk_mir_next)
  label(rpm_clean_hi32)
  label(rpm_ptr32_miss)
  label(rpm_tail_fail)
  label(rpm_ptr32_exit)
  label(wpm_loop)
  label(wpm_next)
  label(wpm_hit)
  label(wpm_done)
  label(wpm_oob)
  label(wpm_oob_ret)
  label(wpm_set_rw)
  label(wpm_prot_ok)
  label(wpm_do_retry)
  label(wpm_restore_fail)
  label(wpm_restore_done)
  label(wpm_ret_zero)
  label(wpm_exit)
  label(vqe_loop)
  label(vqe_before_region)
  label(vqe_free_aligned)
  label(vqe_inside_region)
  label(vqe_commit_aligned)
  label(vqe_passthrough)
  label(vqe_pt_vstart_ok)
  label(vqe_pt_vend_clamp)
  label(vqe_pt_vend_ok)
  label(vqe_mark_free)
  label(vqe_pt_done)
  label(vqe_fail_pop)
  label(invalidlength)
  label(rpm_native)
  label(wpm_native)
  label(vqe_native)

  registersymbol(EmuHookMem)
  registersymbol(EmuRegions)
  registersymbol(EmuRegionCount)
  registersymbol(EmuPtr32Mode)
  registersymbol(EmuBypassTid)
  registersymbol(EmuWpmRestoreFailCount)
  registersymbol(EmuBaseAddress)
  registersymbol(EmuVirtualBaseAddress)
  registersymbol(EmuSize)
  registersymbol(EmuRPM)
  registersymbol(EmuWPM)
  registersymbol(EmuVQE)

  EmuHookMem:
  EmuRegions:
  EmuVirtualBaseAddress:
  dq 80000000
  EmuBaseAddress:
  dq 0
  EmuSize:
  dq 0
  dq 80100000
]] .. extraSlotsAsm .. [[
  EmuRegionCount:
  dd 0
  // EmuPtr32Mode: 0=关闭, 1=32位ARM小端, 2=32位MIPS小端+镜像剥离(&3FFFFFFF), 3=32位大端(bswap)
  EmuPtr32Mode:
  dd 0
  // EmuBypassTid: 非零时仅该线程走 Windows 原生 API（零全局摘钩竞态）
  EmuBypassTid:
  dd 0
  // EmuWpmRestoreFailCount: 64位只读页写穿后 VirtualProtectEx 保护恢复失败的原子诊断计数
  EmuWpmRestoreFailCount:
  dd 0

  // ==================== ReadProcessMemory Hook ====================
  EmuRPM:
  [64-bit]
  cmp rcx,-1
  je rpm_native
  mov eax,gs:[48]
  cmp eax,[EmuBypassTid]
  je rpm_native
  push rsi
  push rdi
  lea rsi,[EmuRegions]
  mov edi,[EmuRegionCount]
  test edi,edi
  jz rpm_done

  rpm_loop:
  cmp rdx,[rsi+00]
  jb rpm_next
  cmp rdx,[rsi+18]
  jae rpm_next

  // 完整区间边界检查：确保 [rdx, rdx + r9) 不溢出且不越过当前区域末尾 [rsi+18]
  mov rax,rdx
  add rax,r9
  jc rpm_chk_tail_ptr32
  cmp rax,[rsi+18]
  ja rpm_chk_tail_ptr32

  sub rdx,[rsi+00]
  add rdx,[rsi+08]
  jmp rpm_hit

  rpm_next:
  add rsi,20
  dec edi
  jnz rpm_loop

  rpm_done:
  pop rdi
  pop rsi
  rpm_native:
  jmp kernel32.ReadProcessMemory

  // 区域尾 4 字节 32 位指针特例（例如 GBA IWRAM 末尾 0x03007FFC 的 IRQ 向量指针）：
  // 仅当 r9==8 且 EmuPtr32Mode!=0 且剩余 >=4 字节时，改读 4 字节验证是否为合法指针（非指针仍严格拒绝）
  rpm_chk_tail_ptr32:
  cmp r9,8
  jne rpm_oob
  cmp dword ptr [EmuPtr32Mode],0
  je rpm_oob
  mov rax,[rsi+18]
  sub rax,rdx
  cmp rax,4
  jb rpm_oob

  sub rdx,[rsi+00]
  add rdx,[rsi+08]
  push rbx
  sub rsp,30
  mov rbx,r8
  mov r9,4
  mov rax,[rsp+70]
  mov [rsp+20],rax
  call kernel32.ReadProcessMemory
  test eax,eax
  jz rpm_ptr32_exit
  mov r10d,1
  jmp rpm_ptr32_process

  rpm_oob:
  mov rax,[rsp+38]
  test rax,rax
  jz rpm_oob_ret
  mov qword ptr [rax],0
  rpm_oob_ret:
  pop rdi
  pop rsi
  xor eax,eax
  ret

  rpm_hit:
  cmp r9,8
  jne rpm_done
  cmp dword ptr [EmuPtr32Mode],0
  je rpm_done

  push rbx
  sub rsp,30
  mov rbx,r8
  mov rax,[rsp+70]
  mov [rsp+20],rax
  call kernel32.ReadProcessMemory
  test eax,eax
  jz rpm_ptr32_exit
  xor r10d,r10d

  rpm_ptr32_process:
  // 以下路径严格保持 rax (ReadProcessMemory BOOL 返回值) 与 r10d (0=常规8B读, 1=尾部4B特例) 不被破坏
  mov ecx,[rbx]
  // [IEEE-754 整数 Double 护栏] 绝对值 <= 2^21 的精确整数 Double (如 1.0/2.0/100.0) 低 32 位全为 0，直接放行
  test ecx,ecx
  jz rpm_ptr32_miss

  cmp dword ptr [EmuPtr32Mode],3
  jne rpm_ptr32_le
  bswap ecx

  rpm_ptr32_le:
  lea rsi,[EmuRegions]
  mov edi,[EmuRegionCount]
  test edi,edi
  jz rpm_ptr32_miss

  rpm_chk_raw:
  mov r8,[rsi+00]
  sub r8,10000
  jae rpm_raw_lo_ok
  xor r8,r8
  rpm_raw_lo_ok:
  cmp rcx,r8
  jb rpm_chk_raw_next
  mov r8,[rsi+18]
  add r8,10000
  cmp rcx,r8
  jb rpm_raw_hit
  rpm_chk_raw_next:
  add rsi,20
  dec edi
  jnz rpm_chk_raw

  cmp dword ptr [EmuPtr32Mode],2
  jne rpm_ptr32_miss

  mov edx,ecx
  and edx,3FFFFFFF
  // [IEEE-754 特定 Float 护栏] 拦截 2.0f(0x40000000)/-0.0f(0x80000000)/-2.0f(0xC0000000) 剥离高两位后归零误判
  test edx,edx
  jz rpm_ptr32_miss
  cmp edx,ecx
  je rpm_ptr32_miss
  lea rsi,[EmuRegions]
  mov edi,[EmuRegionCount]

  rpm_chk_mir:
  mov r8,[rsi+00]
  sub r8,10000
  jae rpm_mir_lo_ok
  xor r8,r8
  rpm_mir_lo_ok:
  cmp rdx,r8
  jb rpm_chk_mir_next
  mov r8,[rsi+18]
  add r8,10000
  cmp rdx,r8
  jae rpm_chk_mir_next
  mov [rbx],edx
  jmp rpm_clean_hi32
  rpm_chk_mir_next:
  add rsi,20
  dec edi
  jnz rpm_chk_mir
  jmp rpm_ptr32_miss

  rpm_raw_hit:
  cmp dword ptr [EmuPtr32Mode],3
  jne rpm_clean_hi32
  mov [rbx],ecx

  rpm_clean_hi32:
  mov dword ptr [rbx+04],0
  test r10d,r10d
  jz rpm_ptr32_exit
  mov rcx,[rsp+70]
  test rcx,rcx
  jz rpm_ptr32_exit
  mov qword ptr [rcx],8
  jmp rpm_ptr32_exit

  rpm_ptr32_miss:
  test r10d,r10d
  jz rpm_ptr32_exit
  mov rcx,[rsp+70]
  test rcx,rcx
  jz rpm_tail_fail
  mov qword ptr [rcx],0
  rpm_tail_fail:
  xor eax,eax

  rpm_ptr32_exit:
  add rsp,30
  pop rbx
  pop rdi
  pop rsi
  ret
  [/64-bit]

  [32-bit]
  cmp dword ptr [esp+04],-1
  je rpm_native
  mov eax,fs:[24]
  cmp eax,[EmuBypassTid]
  je rpm_native
  push esi
  push edi
  push edx
  mov edx,[esp+14]
  lea esi,[EmuRegions]
  mov edi,[EmuRegionCount]
  test edi,edi
  jz rpm_done

  rpm_loop:
  cmp edx,[esi+00]
  jb rpm_next
  cmp edx,[esi+18]
  jae rpm_next

  mov eax,edx
  add eax,[esp+1C]
  jc rpm_oob
  cmp eax,[esi+18]
  ja rpm_oob

  sub edx,[esi+00]
  add edx,[esi+08]
  mov [esp+14],edx
  jmp rpm_done

  rpm_next:
  add esi,20
  dec edi
  jnz rpm_loop

  rpm_done:
  pop edx
  pop edi
  pop esi
  rpm_native:
  jmp kernel32.ReadProcessMemory

  rpm_oob:
  mov eax,[esp+20]
  test eax,eax
  jz rpm_oob_ret
  mov dword ptr [eax],0
  rpm_oob_ret:
  pop edx
  pop edi
  pop esi
  xor eax,eax
  ret 14
  [/32-bit]

  // ==================== WriteProcessMemory Hook ====================
  EmuWPM:
  [64-bit]
  cmp rcx,-1
  je wpm_native
  mov eax,gs:[48]
  cmp eax,[EmuBypassTid]
  je wpm_native
  push rsi
  push rdi
  lea rsi,[EmuRegions]
  mov edi,[EmuRegionCount]
  test edi,edi
  jz wpm_done

  wpm_loop:
  cmp rdx,[rsi+00]
  jb wpm_next
  cmp rdx,[rsi+18]
  jae wpm_next

  // 完整区间边界检查：严禁跨区域写入污染相邻宿主机内存
  mov rax,rdx
  add rax,r9
  jc wpm_oob
  cmp rax,[rsi+18]
  ja wpm_oob

  sub rdx,[rsi+00]
  add rdx,[rsi+08]
  jmp wpm_hit

  wpm_next:
  add rsi,20
  dec edi
  jnz wpm_loop

  wpm_done:
  pop rdi
  pop rsi
  wpm_native:
  jmp kernel32.WriteProcessMemory

  wpm_oob:
  mov rax,[rsp+38]
  test rax,rax
  jz wpm_oob_ret
  mov qword ptr [rax],0
  wpm_oob_ret:
  pop rdi
  pop rsi
  xor eax,eax
  ret

  // 64 位只读页安全写穿路径：按原保护最小提权 (0x02->0x04, 0x20->0x40)，还原前复查当前保护防覆盖模拟器状态
  // 栈槽：[rsp+28]=oldProt | [rsp+2C]=dummyProt | [rsp+30..5F]=MBI | [rsp+60]=retryRet | [rsp+68]=tempProt | [rsp+D0]=arg5
  wpm_hit:
  push rbx
  push r12
  push r13
  push r14
  push r15
  sub rsp,70

  mov r12,rcx
  mov r13,rdx
  mov r14,r8
  mov r15,r9
  mov rbx,[rsp+D0]

  mov [rsp+20],rbx
  call kernel32.WriteProcessMemory
  test eax,eax
  jnz wpm_exit

  test r15,r15
  jz wpm_ret_zero

  mov rcx,r12
  mov rdx,r13
  lea r8,[rsp+30]
  mov r9,#48
  call kernel32.VirtualQueryEx
  test rax,rax
  jz wpm_ret_zero

  cmp dword ptr [rsp+50],1000
  jne wpm_ret_zero
  mov ecx,[rsp+54]
  test ecx,100
  jnz wpm_ret_zero
  and ecx,FF
  cmp ecx,02
  je wpm_set_rw
  cmp ecx,20
  jne wpm_ret_zero
  mov dword ptr [rsp+68],40
  jmp wpm_prot_ok

  wpm_set_rw:
  mov dword ptr [rsp+68],04

  wpm_prot_ok:
  mov rax,[rsp+30]
  add rax,[rsp+48]
  jc wpm_ret_zero
  cmp rax,r13
  jbe wpm_ret_zero
  sub rax,r13
  cmp r15,rax
  ja wpm_ret_zero

  mov rcx,r12
  mov rdx,r13
  mov r8,r15
  mov r9d,[rsp+68]
  lea rax,[rsp+28]
  mov [rsp+20],rax
  call kernel32.VirtualProtectEx
  test eax,eax
  jnz wpm_do_retry

  // 仅当 0x04 罕见失败时尝试回退至 0x40 (RWX)
  cmp dword ptr [rsp+68],40
  je wpm_ret_zero
  mov dword ptr [rsp+68],40
  mov rcx,r12
  mov rdx,r13
  mov r8,r15
  mov r9d,40
  lea rax,[rsp+28]
  mov [rsp+20],rax
  call kernel32.VirtualProtectEx
  test eax,eax
  jz wpm_ret_zero

  wpm_do_retry:
  mov rcx,r12
  mov rdx,r13
  mov r8,r14
  mov r9,r15
  mov [rsp+20],rbx
  call kernel32.WriteProcessMemory
  mov [rsp+60],rax

  // 还原前复查保护属性：若该页仍为我们刚设置的临时保护才还原，防止覆盖模拟器并发改写的新状态
  mov rcx,r12
  mov rdx,r13
  lea r8,[rsp+30]
  mov r9,#48
  call kernel32.VirtualQueryEx
  test rax,rax
  jz wpm_restore_fail
  cmp dword ptr [rsp+50],1000
  jne wpm_restore_done
  mov ecx,[rsp+54]
  and ecx,FF
  cmp ecx,[rsp+68]
  jne wpm_restore_done

  mov rcx,r12
  mov rdx,r13
  mov r8,r15
  mov r9d,[rsp+28]
  lea rax,[rsp+2C]
  mov [rsp+20],rax
  call kernel32.VirtualProtectEx
  test eax,eax
  jnz wpm_restore_done

  wpm_restore_fail:
  lock inc dword ptr [EmuWpmRestoreFailCount]

  wpm_restore_done:
  mov rax,[rsp+60]
  jmp wpm_exit

  wpm_ret_zero:
  xor eax,eax

  wpm_exit:
  add rsp,70
  pop r15
  pop r14
  pop r13
  pop r12
  pop rbx
  pop rdi
  pop rsi
  ret
  [/64-bit]

  // 注：32 位 CE 分支仅执行完整区间边界检查与地址转换；只读页穿透提权仅在 64 位 CE 分支启用
  [32-bit]
  cmp dword ptr [esp+04],-1
  je wpm_native
  mov eax,fs:[24]
  cmp eax,[EmuBypassTid]
  je wpm_native
  push esi
  push edi
  push edx
  mov edx,[esp+14]
  lea esi,[EmuRegions]
  mov edi,[EmuRegionCount]
  test edi,edi
  jz wpm_done

  wpm_loop:
  cmp edx,[esi+00]
  jb wpm_next
  cmp edx,[esi+18]
  jae wpm_next

  mov eax,edx
  add eax,[esp+1C]
  jc wpm_oob
  cmp eax,[esi+18]
  ja wpm_oob

  sub edx,[esi+00]
  add edx,[esi+08]
  mov [esp+14],edx
  jmp wpm_done

  wpm_next:
  add esi,20
  dec edi
  jnz wpm_loop

  wpm_done:
  pop edx
  pop edi
  pop esi
  wpm_native:
  jmp kernel32.WriteProcessMemory

  wpm_oob:
  mov eax,[esp+20]
  test eax,eax
  jz wpm_oob_ret
  mov dword ptr [eax],0
  wpm_oob_ret:
  pop edx
  pop edi
  pop esi
  xor eax,eax
  ret 14
  [/32-bit]

  // ==================== VirtualQueryEx Hook ====================
  EmuVQE:
  [64-bit]
  cmp rcx,-1
  je vqe_native
  mov eax,gs:[48]
  cmp eax,[EmuBypassTid]
  je vqe_native
  cmp dword ptr [EmuRegionCount],0
  je vqe_native
  cmp r9,#48
  jb invalidlength

  mov eax,[EmuRegionCount]
  push rsi
  push rdi
  push rbx
  sub rsp,20

  lea rsi,[EmuRegions]
  mov edi,eax
  xor rbx,rbx

  vqe_loop:
  cmp rdx,[rsi+00]
  jb vqe_before_region
  cmp rdx,[rsi+18]
  jb vqe_inside_region

  mov rbx,[rsi+18]
  add rsi,20
  dec edi
  jnz vqe_loop

  jmp vqe_fail_pop

  vqe_before_region:
  mov rax,rdx
  and rax,fffffffffffff000
  cmp rax,rbx
  jae vqe_free_aligned
  mov rax,rbx
  vqe_free_aligned:
  mov [r8+00],rax
  mov qword ptr [r8+08],0
  mov qword ptr [r8+10],1
  mov rcx,[rsi+00]
  sub rcx,rax
  mov [r8+18],rcx
  mov dword ptr [r8+20],10000
  mov dword ptr [r8+24],1
  mov dword ptr [r8+28],0
  add rsp,20
  pop rbx
  pop rdi
  pop rsi
  mov rax,#48
  ret

  vqe_inside_region:
  cmp qword ptr [rsi+10],0
  je vqe_passthrough
  mov rax,[rsi+00]
  or rax,[rsi+08]
  or rax,[rsi+10]
  test eax,FFF
  jz vqe_passthrough

  mov rax,rdx
  and rax,fffffffffffff000
  cmp rax,[rsi+00]
  jae vqe_commit_aligned
  mov rax,[rsi+00]
  vqe_commit_aligned:
  mov [r8+00],rax
  mov rcx,[rsi+00]
  mov [r8+08],rcx
  mov qword ptr [r8+10],40
  mov rcx,[rsi+18]
  sub rcx,rax
  mov [r8+18],rcx
  mov dword ptr [r8+20],1000
  mov dword ptr [r8+24],40
  mov dword ptr [r8+28],20000
  add rsp,20
  pop rbx
  pop rdi
  pop rsi
  mov rax,#48
  ret

  vqe_passthrough:
  mov rdi,r8
  mov rbx,rdx
  sub rdx,[rsi+00]
  add rdx,[rsi+08]
  mov rax,00007FFFFFFF0000
  cmp rdx,rax
  jae vqe_fail_pop

  call kernel32.VirtualQueryEx
  test rax,rax
  jz vqe_fail_pop

  mov r8,rbx
  and r8,fffffffffffff000
  cmp r8,[rsi+00]
  jae vqe_pt_vstart_ok
  mov r8,[rsi+00]
  vqe_pt_vstart_ok:

  mov r9,[rdi+00]
  add r9,[rdi+18]
  jc vqe_pt_vend_clamp
  cmp r9,[rsi+08]
  jbe vqe_fail_pop
  sub r9,[rsi+08]
  add r9,[rsi+00]
  jc vqe_pt_vend_clamp
  cmp r9,[rsi+18]
  jbe vqe_pt_vend_ok
  vqe_pt_vend_clamp:
  mov r9,[rsi+18]
  vqe_pt_vend_ok:

  cmp r9,r8
  jbe vqe_fail_pop

  mov [rdi+00],r8
  sub r9,r8
  mov [rdi+18],r9

  cmp dword ptr [rdi+20],1000
  jne vqe_mark_free
  mov ecx,[rdi+24]
  test ecx,100
  jnz vqe_mark_free
  and ecx,FF
  cmp ecx,1
  jbe vqe_mark_free

  mov rcx,[rsi+00]
  mov [rdi+08],rcx
  mov qword ptr [rdi+10],40
  mov dword ptr [rdi+20],1000
  mov dword ptr [rdi+24],40
  mov dword ptr [rdi+28],20000
  jmp vqe_pt_done

  vqe_mark_free:
  mov qword ptr [rdi+08],0
  mov qword ptr [rdi+10],1
  mov dword ptr [rdi+20],10000
  mov dword ptr [rdi+24],1
  mov dword ptr [rdi+28],0

  vqe_pt_done:
  add rsp,20
  pop rbx
  pop rdi
  pop rsi
  mov rax,#48
  ret

  vqe_fail_pop:
  add rsp,20
  pop rbx
  pop rdi
  pop rsi
  invalidlength:
  xor rax,rax
  ret
  vqe_native:
  jmp kernel32.VirtualQueryEx
  [/64-bit]

  [32-bit]
  cmp dword ptr [esp+04],-1
  je vqe_native
  mov eax,fs:[24]
  cmp eax,[EmuBypassTid]
  je vqe_native
  cmp dword ptr [EmuRegionCount],0
  je vqe_native
  push ebp
  mov ebp,esp
  cmp dword ptr [ebp+14],#28
  jb invalidlength

  mov eax,[EmuRegionCount]
  push esi
  push edi
  push ebx
  lea esi,[EmuRegions]
  mov edi,eax
  xor ebx,ebx
  mov edx,[ebp+c]
  mov ecx,[ebp+10]

  vqe_loop:
  cmp edx,[esi+00]
  jb vqe_before_region
  cmp edx,[esi+18]
  jb vqe_inside_region

  mov ebx,[esi+18]
  add esi,20
  dec edi
  jnz vqe_loop

  jmp vqe_fail_pop

  vqe_before_region:
  mov eax,edx
  and eax,fffff000
  cmp eax,ebx
  jae vqe_free_aligned
  mov eax,ebx
  vqe_free_aligned:
  mov [ecx+00],eax
  mov dword ptr [ecx+04],0
  mov dword ptr [ecx+08],1
  mov edx,[esi+00]
  sub edx,eax
  mov [ecx+0c],edx
  mov dword ptr [ecx+10],10000
  mov dword ptr [ecx+14],1
  mov dword ptr [ecx+18],0
  pop ebx
  pop edi
  pop esi
  mov eax,#28
  pop ebp
  ret 10

  vqe_inside_region:
  cmp dword ptr [esi+10],0
  je vqe_passthrough
  mov eax,[esi+00]
  or eax,[esi+08]
  or eax,[esi+10]
  test eax,FFF
  jz vqe_passthrough

  mov eax,edx
  and eax,fffff000
  cmp eax,[esi+00]
  jae vqe_commit_aligned
  mov eax,[esi+00]
  vqe_commit_aligned:
  mov [ecx+00],eax
  mov edx,[esi+00]
  mov [ecx+04],edx
  mov dword ptr [ecx+08],40
  mov edx,[esi+18]
  sub edx,eax
  mov [ecx+0c],edx
  mov dword ptr [ecx+10],1000
  mov dword ptr [ecx+14],40
  mov dword ptr [ecx+18],20000
  pop ebx
  pop edi
  pop esi
  mov eax,#28
  pop ebp
  ret 10

  vqe_passthrough:
  mov edi,ecx
  mov ebx,edx
  sub edx,[esi+00]
  add edx,[esi+08]
  cmp edx,7FFF0000
  jae vqe_fail_pop

  push [ebp+14]
  push edi
  push edx
  push [ebp+08]
  call kernel32.VirtualQueryEx
  test eax,eax
  jz vqe_fail_pop

  mov eax,ebx
  and eax,fffff000
  cmp eax,[esi+00]
  jae vqe_pt_vstart_ok
  mov eax,[esi+00]
  vqe_pt_vstart_ok:

  mov edx,[edi+00]
  add edx,[edi+0c]
  jc vqe_pt_vend_clamp
  cmp edx,[esi+08]
  jbe vqe_fail_pop
  sub edx,[esi+08]
  add edx,[esi+00]
  jc vqe_pt_vend_clamp
  cmp edx,[esi+18]
  jbe vqe_pt_vend_ok
  vqe_pt_vend_clamp:
  mov edx,[esi+18]
  vqe_pt_vend_ok:

  cmp edx,eax
  jbe vqe_fail_pop

  mov [edi+00],eax
  sub edx,eax
  mov [edi+0c],edx

  cmp dword ptr [edi+10],1000
  jne vqe_mark_free
  mov ecx,[edi+14]
  test ecx,100
  jnz vqe_mark_free
  and ecx,FF
  cmp ecx,1
  jbe vqe_mark_free

  mov ecx,[esi+00]
  mov [edi+04],ecx
  mov dword ptr [edi+08],40
  mov dword ptr [edi+10],1000
  mov dword ptr [edi+14],40
  mov dword ptr [edi+18],20000
  jmp vqe_pt_done

  vqe_mark_free:
  mov dword ptr [edi+04],0
  mov dword ptr [edi+08],1
  mov dword ptr [edi+10],10000
  mov dword ptr [edi+14],1
  mov dword ptr [edi+18],0

  vqe_pt_done:
  pop ebx
  pop edi
  pop esi
  mov eax,#28
  pop ebp
  ret 10

  vqe_fail_pop:
  pop ebx
  pop edi
  pop esi
  invalidlength:
  xor eax,eax
  pop ebp
  ret 10
  vqe_native:
  jmp kernel32.VirtualQueryEx
  [/32-bit]
]], true)

if not aaOk then
  error("[EmuRPM] Hook assembly failed: " .. tostring(aaErr))
end

-- ==================== 7. 核心映射应用、标签解析（第 4 列纯净备注）与三态状态栏 ====================
function emurpm.setEmuPointer()
  setAPIPointer(1, getAddress("EmuRPM", true))
  setAPIPointer(2, getAddress("EmuWPM", true))
  setAPIPointer(3, getAddress("EmuVQE", true))
end

function emurpm.getCurrentProcessKey()
  local pid = getOpenedProcessID()
  if not pid or pid == 0 then return "" end
  local name = ""
  if type(process) == "string" and process ~= "" then
    name = process
  else
    pcall(function()
      local mods = enumModules()
      if mods and mods[1] and mods[1].Name then
        name = mods[1].Name
      end
    end)
  end
  name = name:match("([^\\/]+)$") or name
  return (name:lower():gsub("[^%w%._%-]", "_"))
end

function emurpm.getManualProfileSettings(procKey)
  if not procKey or procKey == "" then return nil end
  return getSettings("emurpm\\manual\\" .. procKey)
end

function emurpm.hasSavedManualProfile(procKey)
  local st = emurpm.getManualProfileSettings(procKey)
  return st ~= nil and st.Value["has_profile"] == "1"
end

function emurpm.updateStatusUI()
  local pid   = getOpenedProcessID() or 0
  local count = (emurpm.isActive and emurpm.activeCount) or 0

  -- 1. 配置器窗口状态栏与“自动寻址”按钮可用态
  if frmEmuMemory then
    if frmEmuMemory.btnAutoAddr then
      frmEmuMemory.btnAutoAddr.Enabled = (pid ~= 0 and emurpm.matchedAdapter ~= nil)
    end
    if frmEmuMemory.lblStatus then
      local fsTip  = (frmEmuMemory.cbNoFastScan and frmEmuMemory.cbNoFastScan.Checked) and emurpm.T("status_nofast_tip") or ""
      local capTip = (emurpm.MAX_REGIONS > emurpm.VISIBLE_ROWS) and emurpm.T("status_cap_tip", emurpm.MAX_REGIONS) or ""

      if emurpm.isActive and count > 0 then
        if emurpm.runMode == "adapter_active" and emurpm.activeAdapter then
          frmEmuMemory.lblStatus.Caption = emurpm.T("status_adapter_active", emurpm.activeAdapter.name, count, capTip, fsTip)
          frmEmuMemory.lblStatus.Font.Color = 0x1B7F2A
        elseif emurpm.runMode == "adapter_manual" and emurpm.matchedAdapter then
          frmEmuMemory.lblStatus.Caption = emurpm.T("status_adapter_manual", emurpm.matchedAdapter.name, count, capTip, fsTip)
          frmEmuMemory.lblStatus.Font.Color = 0x0066AA
        else
          frmEmuMemory.lblStatus.Caption = emurpm.T("status_manual_active", count, capTip, fsTip)
          frmEmuMemory.lblStatus.Font.Color = 0x1B7F2A
        end
      elseif emurpm.runMode == "adapter_wait" and emurpm.activeAdapter then
        frmEmuMemory.lblStatus.Caption = emurpm.T("status_adapter_wait", emurpm.activeAdapter.name)
        frmEmuMemory.lblStatus.Font.Color = 0x804000
      else
        frmEmuMemory.lblStatus.Caption = emurpm.T("status_native")
        frmEmuMemory.lblStatus.Font.Color = 0x555555
      end
    end
  end

  -- 2. 主菜单文字与第 1 项智能状态机
  if emurpm.menuItem then
    emurpm.menuItem.Caption = emurpm.T("menu_root")
  end

  if emurpm.miApply then
    if pid == 0 then
      emurpm.miApply.Caption = emurpm.T("menu_apply_no_proc")
    elseif emurpm.isActive and count > 0 then
      if emurpm.runMode == "adapter_active" and emurpm.activeAdapter then
        emurpm.miApply.Caption = emurpm.T("menu_apply_adapter_active", emurpm.activeAdapter.name, count)
      elseif emurpm.runMode == "adapter_manual" and emurpm.matchedAdapter then
        emurpm.miApply.Caption = emurpm.T("menu_apply_adapter_manual", emurpm.matchedAdapter.name, count)
      else
        emurpm.miApply.Caption = emurpm.T("menu_apply_manual_active", count)
      end
    elseif emurpm.runMode == "adapter_wait" and emurpm.activeAdapter then
      emurpm.miApply.Caption = emurpm.T("menu_apply_adapter_wait", emurpm.activeAdapter.name)
    elseif emurpm.matchedAdapter then
      emurpm.miApply.Caption = emurpm.T("menu_apply_adapter_ready", emurpm.matchedAdapter.name)
    else
      if emurpm.hasSavedManualProfile(emurpm.currentProcKey) or emurpm.formHasAnyRow() then
        emurpm.miApply.Caption = emurpm.T("menu_apply_manual_ready")
      else
        emurpm.miApply.Caption = emurpm.T("menu_apply_need_manual")
      end
    end
  end

  if emurpm.miAbout then
    emurpm.miAbout.Caption = emurpm.hasUpdateAvailable and emurpm.T("menu_about_new") or emurpm.T("menu_about")
  end
end

function emurpm.refreshResolvedLabels()
  if not frmEmuMemory then return {}, {} end

  emurpm.ensureGroupRows(emurpm.MAX_REGIONS)
  emurpm.syncAllCheckboxStates()

  local maxHostAddr = emurpm.MAX_HOST_ADDR_64
  pcall(function()
    if getOpenedProcessID() ~= 0 and (not targetIs64Bit()) then
      maxHostAddr = emurpm.MAX_HOST_ADDR_32
    end
  end)

  local rawList = {}
  emurpm.withNativeMemory(function()
    for i = 1, emurpm.MAX_REGIONS do
      local grp = frmEmuMemory.groups[i]
      local isEnabled = grp.cbEnable.Enabled and grp.cbEnable.Checked

      local hostBase = emurpm.parseEmuValue(grp.edtAddress.Text)
      local virtBase = emurpm.parseEmuValue(grp.edtVirtual0.Text)
      local memSize  = emurpm.parseEmuValue(grp.edtMemsize.Text)
      local noteText = emurpm.parseEmuNote(grp.edtNote.Text)

      local hasBase = (hostBase ~= nil and hostBase > 0)
      local hasVirt = (virtBase ~= nil and virtBase >= 0)
      local hasSize = (memSize ~= nil and memSize > 0)
      local hasNote = (noteText ~= nil and noteText ~= "")

      rawList[i] = {
        index       = i,
        enabled     = isEnabled,
        hasBase     = hasBase,
        hasVirt     = hasVirt,
        hasSize     = hasSize,
        hasNote     = hasNote,
        isUnlimited = (hasBase and (not hasSize)),
        hostBase    = hostBase,
        virtBase    = virtBase,
        memSize     = memSize,
        noteText    = noteText,
        accepted    = false,
        skipReason  = nil
      }
    end
  end)

  local defaultOriginOwner = nil
  local candidateRegions = {}

  for i = 1, emurpm.MAX_REGIONS do
    local item = rawList[i]
    if item.enabled and item.hasBase then
      item.effVirt = item.hasVirt and item.virtBase or 0
      if not item.hasVirt then
        if defaultOriginOwner == nil then
          defaultOriginOwner = item.index
          table.insert(candidateRegions, item)
        else
          item.accepted = false
          item.skipReason = emurpm.T("skip_origin_conflict", defaultOriginOwner)
        end
      else
        table.insert(candidateRegions, item)
      end
    end
  end

  local acceptedRegions = {}
  for _, item in ipairs(candidateRegions) do
    local maxSpan = (item.hostBase < maxHostAddr) and (maxHostAddr - item.hostBase) or 0x100000000
    local desiredEnd
    if item.hasSize then
      desiredEnd = item.effVirt + item.memSize
    else
      desiredEnd = math.min(maxHostAddr, item.effVirt + maxSpan)
    end

    local conflictIdx = nil
    for _, acc in ipairs(acceptedRegions) do
      if acc.hasSize then
        if item.hasSize then
          if item.effVirt < acc.virtEnd and desiredEnd > acc.virtBase then
            conflictIdx = acc.index
            break
          end
        else
          if item.effVirt >= acc.virtBase and item.effVirt < acc.virtEnd then
            conflictIdx = acc.index
            break
          elseif item.effVirt < acc.virtBase and desiredEnd > acc.virtBase then
            desiredEnd = acc.virtBase
          end
        end
      else
        if item.effVirt == acc.virtBase then
          conflictIdx = acc.index
          break
        elseif item.effVirt < acc.virtBase and desiredEnd > acc.virtBase then
          if item.hasSize then
            conflictIdx = acc.index
            break
          else
            desiredEnd = acc.virtBase
          end
        end
      end
    end

    if conflictIdx then
      item.accepted = false
      item.skipReason = emurpm.T("skip_overlap", conflictIdx)
    elseif desiredEnd <= item.effVirt then
      item.accepted = false
      item.skipReason = emurpm.T("skip_zero_span")
    else
      for _, acc in ipairs(acceptedRegions) do
        if (not acc.hasSize) and acc.virtBase < item.effVirt and acc.virtEnd > item.effVirt then
          acc.virtEnd = item.effVirt
        end
      end

      item.accepted = true
      table.insert(acceptedRegions, {
        index       = item.index,
        hostBase    = item.hostBase,
        virtBase    = item.effVirt,
        memSize     = item.hasSize and item.memSize or 0,
        virtEnd     = desiredEnd,
        hasSize     = item.hasSize,
        isUnlimited = (not item.hasSize),
        noteText    = item.noteText
      })
    end
  end

  for i = 1, emurpm.MAX_REGIONS do
    local grp  = frmEmuMemory.groups[i]
    local item = rawList[i]

    local colorActive  = 0x1B7F2A
    local colorSkipped = 0x0055CC
    local colorIdle    = 0x666666

    local rowColor = colorIdle
    if item.enabled and item.hasBase then
      rowColor = item.accepted and colorActive or colorSkipped
    end

    if item.hasBase then
      if item.enabled and (not item.accepted) and item.skipReason then
        grp.lblBaseVal.Caption = emurpm.T("val_prefix_reason", item.hostBase, item.skipReason)
      else
        grp.lblBaseVal.Caption = emurpm.T("val_prefix", item.hostBase)
      end
      grp.lblBaseVal.Font.Color = rowColor
    else
      grp.lblBaseVal.Caption = ""
    end

    if item.hasVirt then
      grp.lblVirtVal.Caption = emurpm.T("val_prefix", item.virtBase)
      grp.lblVirtVal.Font.Color = rowColor
    else
      grp.lblVirtVal.Caption = ""
    end

    if item.hasSize then
      grp.lblSizeVal.Caption = emurpm.T("val_prefix", item.memSize)
      grp.lblSizeVal.Font.Color = rowColor
    else
      grp.lblSizeVal.Caption = ""
    end

    -- 第 4 列直接显示纯净备注文字（去掉多余的“备注:”前缀）
    if item.hasNote then
      grp.lblNoteVal.Caption = item.noteText
      grp.lblNoteVal.Font.Color = rowColor
    else
      grp.lblNoteVal.Caption = ""
    end
  end

  return rawList, acceptedRegions
end

function emurpm.pauseActiveAdapterTimer()
  if emurpm.activeAdapter and emurpm.activeAdapter.pause then
    pcall(emurpm.activeAdapter.pause)
  end
end

function emurpm.stopActiveAdapter()
  emurpm.pausedForPreview = false
  if emurpm.activeAdapter then
    if emurpm.activeAdapter.stop then
      pcall(emurpm.activeAdapter.stop)
    end
    emurpm.activeAdapter = nil
  end
end

function emurpm.restoreNativeMode(keepAdapter)
  emurpm.pausedForPreview = false
  if not keepAdapter then
    emurpm.stopActiveAdapter()
    emurpm.runMode = "idle"
    emurpm.forcedPtrMode = nil
  end

  if onAPIPointerChange then
    onAPIPointerChange(nil)
  end

  if windows_ReadProcessMemory then
    setAPIPointer(1, windows_ReadProcessMemory)
    setAPIPointer(2, windows_WriteProcessMemory)
    setAPIPointer(3, windows_VirtualQueryEx)
  end

  local countAddr = getAddressSafe("EmuRegionCount", true)
  if countAddr then writeIntegerLocal(countAddr, 0) end

  local ptr32Addr = getAddressSafe("EmuPtr32Mode", true)
  if ptr32Addr then writeIntegerLocal(ptr32Addr, 0) end

  local bypassAddr = getAddressSafe("EmuBypassTid", true)
  if bypassAddr and bypassAddr ~= 0 then writeIntegerLocal(bypassAddr, 0) end
  emurpm.bypassDepth = 0
  emurpm.bypassOwnerTid = nil

  emurpm.isActive = false
  emurpm.activeCount = 0

  if emurpm.fastScanGuardTimer then
    emurpm.fastScanGuardTimer.Enabled = false
  end

  emurpm.syncCustomTypes(false)
  emurpm.setFastScanState(false)

  emurpm.refreshResolvedLabels()
  emurpm.updateStatusUI()
  emurpm.refreshCEViews()
  if not keepAdapter then
    local failAddr = getAddressSafe("EmuWpmRestoreFailCount", true)
    local failCnt = (failAddr and failAddr ~= 0) and (readIntegerLocal(failAddr) or 0) or 0
    if failCnt > 0 then
      emurpm.log("[EmuRPM] Warning: EmuWpmRestoreFailCount = " .. failCnt)
    end
    emurpm.log(emurpm.T("log_restored"))
  end
end

function emurpm.emuSetAddress(sender, opts)
  if onAPIPointerChange then
    onAPIPointerChange(nil)
  end

  if windows_ReadProcessMemory then
    setAPIPointer(1, windows_ReadProcessMemory)
    setAPIPointer(2, windows_WriteProcessMemory)
    setAPIPointer(3, windows_VirtualQueryEx)
  end

  local highestGlobal = emurpm.detectHighestGlobalSlot()
  if highestGlobal > emurpm.MAX_REGIONS then
    emurpm.setRegionCapacity(highestGlobal)
  end

  if frmEmuMemory then
    local prevPop = emurpm.isPopulatingForm
    emurpm.isPopulatingForm = true
    if EmuType3B     ~= nil then frmEmuMemory.cbType3B.Checked     = (EmuType3B == true);     EmuType3B     = nil end
    if EmuTypeBE2    ~= nil then frmEmuMemory.cbTypeBE2.Checked    = (EmuTypeBE2 == true);    EmuTypeBE2    = nil end
    if EmuTypeBE3    ~= nil then frmEmuMemory.cbTypeBE3.Checked    = (EmuTypeBE3 == true);    EmuTypeBE3    = nil end
    if EmuTypeBE4    ~= nil then frmEmuMemory.cbTypeBE4.Checked    = (EmuTypeBE4 == true);    EmuTypeBE4    = nil end
    if EmuNoFastScan ~= nil then frmEmuMemory.cbNoFastScan.Checked = (EmuNoFastScan == true); EmuNoFastScan = nil end
    emurpm.isPopulatingForm = prevPop
  end
  emurpm.consumeForcedPtrModeGlobal()

  emurpm.isActive = false
  emurpm.pausedForPreview = false
  local rawList, validRegions = emurpm.refreshResolvedLabels()

  for i = 1, emurpm.MAX_REGIONS do
    local item = rawList[i]
    if item and item.enabled and item.hasBase and (not item.accepted) and item.skipReason then
      emurpm.log(emurpm.T("log_skip_region", item.index, item.hostBase, item.skipReason))
    end
  end

  table.sort(validRegions, function(a, b)
    return a.virtBase < b.virtBase
  end)

  local regionsBaseAddr = getAddressSafe("EmuRegions", true)
  local countAddr       = getAddressSafe("EmuRegionCount", true)
  if not regionsBaseAddr or regionsBaseAddr == 0 or not countAddr or countAddr == 0 then
    emurpm.log("[EmuRPM] Hook symbols missing; please reload emurpm.lua.")
    return
  end
  local ptr32Addr       = getAddressSafe("EmuPtr32Mode", true)

  local ptrModeVal = 0
  if #validRegions > 0 then
    if emurpm.forcedPtrMode ~= nil then
      ptrModeVal = emurpm.forcedPtrMode
    else
      local is32BitGuest = true
      local maxEndAddr   = 0
      for _, reg in ipairs(validRegions) do
        local endAddr = reg.virtEnd
        if endAddr > maxEndAddr then maxEndAddr = endAddr end
        if reg.isUnlimited or endAddr > 0x100000000 then
          is32BitGuest = false
          break
        end
      end
      if maxEndAddr <= 0x01000000 then is32BitGuest = false end
      if is32BitGuest then
        if frmEmuMemory and frmEmuMemory.cbTypeBE4 and frmEmuMemory.cbTypeBE4.Checked then
          ptrModeVal = 3
        else
          ptrModeVal = 1
        end
      end
    end
  end

  local clearLimit = math.min(
    emurpm.HARD_MAX_REGIONS,
    math.max(emurpm.MAX_REGIONS, emurpm.lastWrittenSlots or 12, #validRegions)
  )

  writeIntegerLocal(countAddr, 0)
  for i = 0, clearLimit - 1 do
    local slotAddr = regionsBaseAddr + (i * 0x20)
    local reg = validRegions[i + 1]
    if reg then
      writeQwordLocal(slotAddr + 0x00, reg.virtBase)
      writeQwordLocal(slotAddr + 0x08, reg.hostBase)
      writeQwordLocal(slotAddr + 0x10, reg.memSize)
      writeQwordLocal(slotAddr + 0x18, reg.virtEnd)
      local noteTag = (reg.noteText and reg.noteText ~= "") and (" [" .. reg.noteText .. "]") or ""
      if reg.isUnlimited then
        emurpm.log(emurpm.T("log_activate_unlimited", reg.index, noteTag, reg.hostBase, reg.virtBase, reg.virtEnd))
      else
        emurpm.log(emurpm.T("log_activate_fixed", reg.index, noteTag, reg.hostBase, reg.virtBase, reg.virtEnd, reg.memSize))
      end
    else
      writeQwordLocal(slotAddr + 0x00, 0)
      writeQwordLocal(slotAddr + 0x08, 0)
      writeQwordLocal(slotAddr + 0x10, 0)
      writeQwordLocal(slotAddr + 0x18, 0)
    end
  end
  emurpm.lastWrittenSlots = #validRegions

  writeIntegerLocal(countAddr, #validRegions)
  if ptr32Addr then
    writeIntegerLocal(ptr32Addr, ptrModeVal)
  end

  if #validRegions > 0 then
    emurpm.syncCustomTypes(true)

    emurpm.isActive = true
    emurpm.activeCount = #validRegions
    emurpm.setEmuPointer()
    if onAPIPointerChange then
      onAPIPointerChange(emurpm.setEmuPointer)
    end

    local noFast = (frmEmuMemory and frmEmuMemory.cbNoFastScan.Checked) or false
    emurpm.setFastScanState(noFast)
    if emurpm.fastScanGuardTimer then
      emurpm.fastScanGuardTimer.Enabled = noFast
    end

    if opts and opts.fromAdapter then
      emurpm.runMode = "adapter_active"
    elseif emurpm.runMode ~= "adapter_manual" then
      emurpm.runMode = "manual_active"
    end
  else
    emurpm.isActive = false
    emurpm.activeCount = 0
    if emurpm.fastScanGuardTimer then
      emurpm.fastScanGuardTimer.Enabled = false
    end
    emurpm.syncCustomTypes(false)
    emurpm.setFastScanState(false)
    if not (opts and opts.fromAdapter) then
      emurpm.runMode = "idle"
      emurpm.log(emurpm.T("log_no_valid_regions"))
    end
  end

  emurpm.updateStatusUI()
  emurpm.refreshCEViews()
end

-- ==================== 8. 按进程注册表手动配置记忆、适配器调度与进程切换监听 ====================
function emurpm.saveGlobalPrefs()
  if frmEmuMemory and frmEmuMemory.cbAutoActivate then
    emurpm.settings.Value["autoactivate"] = frmEmuMemory.cbAutoActivate.Checked and "1" or "0"
  end
  emurpm.settings.Value["language"] = tostring(emurpm.langSetting or "auto")
  emurpm.saveWindowSize()
end

function emurpm.loadGlobalPrefs()
  emurpm.langSetting = emurpm.settings.Value["language"]
  if (not emurpm.langSetting) or emurpm.langSetting == "" then
    emurpm.langSetting = "auto"
  end
  emurpm.resolveActiveLang()

  if frmEmuMemory and frmEmuMemory.cbAutoActivate then
    local prevBuild = emurpm.isBuildingForm
    emurpm.isBuildingForm = true
    frmEmuMemory.cbAutoActivate.Checked = (emurpm.settings.Value["autoactivate"] == "1")
    emurpm.isBuildingForm = prevBuild
  end
  emurpm.applySavedWindowSize()
end

function emurpm.saveManualProfile(procKey)
  if (not frmEmuMemory) or (not procKey) or procKey == "" then return false end
  local st = emurpm.getManualProfileSettings(procKey)
  if not st then return false end

  emurpm.syncAllCheckboxStates()
  st.Value["has_profile"] = "1"
  st.Value["max_regions"] = tostring(emurpm.MAX_REGIONS)
  for i = 1, emurpm.MAX_REGIONS do
    local grp = frmEmuMemory.groups[i]
    local suffix = (i == 1) and "" or tostring(i)
    st.Value["enabled" .. suffix]     = grp.cbEnable.Checked and "1" or "0"
    st.Value["baseaddress" .. suffix] = grp.edtAddress.Text
    st.Value["virtual0" .. suffix]    = grp.edtVirtual0.Text
    st.Value["memorysize" .. suffix]  = grp.edtMemsize.Text
    st.Value["note" .. suffix]        = grp.edtNote.Text
  end
  st.Value["type_3b"]    = frmEmuMemory.cbType3B.Checked and "1" or "0"
  st.Value["type_be2"]   = frmEmuMemory.cbTypeBE2.Checked and "1" or "0"
  st.Value["type_be3"]   = frmEmuMemory.cbTypeBE3.Checked and "1" or "0"
  st.Value["type_be4"]   = frmEmuMemory.cbTypeBE4.Checked and "1" or "0"
  st.Value["nofastscan"] = frmEmuMemory.cbNoFastScan.Checked and "1" or "0"
  return true
end

function emurpm.clearManualProfile(procKey)
  if (not procKey) or procKey == "" then return end
  local st = emurpm.getManualProfileSettings(procKey)
  if not st then return end
  local oldMax = tonumber(st.Value["max_regions"]) or emurpm.DEFAULT_MAX_REGIONS
  if oldMax > emurpm.HARD_MAX_REGIONS then oldMax = emurpm.HARD_MAX_REGIONS end
  st.Value["has_profile"] = "0"
  st.Value["max_regions"] = tostring(emurpm.DEFAULT_MAX_REGIONS)
  for i = 1, oldMax do
    local suffix = (i == 1) and "" or tostring(i)
    st.Value["enabled" .. suffix]     = "0"
    st.Value["baseaddress" .. suffix] = ""
    st.Value["virtual0" .. suffix]    = ""
    st.Value["memorysize" .. suffix]  = ""
    st.Value["note" .. suffix]        = ""
  end
end

function emurpm.loadManualProfileToForm(procKey)
  if (not frmEmuMemory) or (not emurpm.hasSavedManualProfile(procKey)) then return false end
  local st = emurpm.getManualProfileSettings(procKey)
  if not st then return false end

  local prevPop = emurpm.isPopulatingForm
  emurpm.isPopulatingForm = true
  emurpm.clearAll()

  local savedMax = tonumber(st.Value["max_regions"]) or emurpm.DEFAULT_MAX_REGIONS
  if savedMax < emurpm.DEFAULT_MAX_REGIONS then savedMax = emurpm.DEFAULT_MAX_REGIONS end
  if savedMax > emurpm.HARD_MAX_REGIONS then savedMax = emurpm.HARD_MAX_REGIONS end

  local effectiveMax = emurpm.DEFAULT_MAX_REGIONS
  if savedMax > emurpm.DEFAULT_MAX_REGIONS then
    for i = emurpm.DEFAULT_MAX_REGIONS + 1, savedMax do
      local b = st.Value["baseaddress" .. i]
      local v = st.Value["virtual0" .. i]
      local s = st.Value["memorysize" .. i]
      local n = st.Value["note" .. i]
      if (b and b ~= "") or (v and v ~= "") or (s and s ~= "") or (n and n ~= "") then
        effectiveMax = i
      end
    end
  end
  emurpm.setRegionCapacity(effectiveMax, true)

  for i = 1, emurpm.MAX_REGIONS do
    local grp = frmEmuMemory.groups[i]
    local suffix = (i == 1) and "" or tostring(i)
    grp.edtAddress.Text  = st.Value["baseaddress" .. suffix] or ""
    grp.edtVirtual0.Text = st.Value["virtual0" .. suffix] or ""
    grp.edtMemsize.Text  = st.Value["memorysize" .. suffix] or ""
    grp.edtNote.Text     = st.Value["note" .. suffix] or ""
    emurpm.syncGroupCheckboxState(i)
    if grp.cbEnable.Enabled then
      grp.cbEnable.Checked = (st.Value["enabled" .. suffix] == "1")
    end
  end

  frmEmuMemory.cbType3B.Checked     = (st.Value["type_3b"] == "1")
  frmEmuMemory.cbTypeBE2.Checked    = (st.Value["type_be2"] == "1")
  frmEmuMemory.cbTypeBE3.Checked    = (st.Value["type_be3"] == "1")
  frmEmuMemory.cbTypeBE4.Checked    = (st.Value["type_be4"] == "1")
  frmEmuMemory.cbNoFastScan.Checked = (st.Value["nofastscan"] == "1")

  emurpm.formSource       = "manual"
  emurpm.formDirtyManual  = false
  emurpm.isPopulatingForm = prevPop

  if frmEmuMemory.relayout then frmEmuMemory.relayout() end
  emurpm.refreshResolvedLabels()
  return true
end

function emurpm.handleManualSaveClick()
  emurpm.saveGlobalPrefs()
  local procKey = emurpm.getCurrentProcessKey()
  emurpm.currentProcKey = procKey

  if emurpm.formUsesAdapterGlobals() then
    emurpm.showTempStatusFeedback(emurpm.T("status_save_dynamic_warn"), 0x0055CC)
  elseif procKey ~= "" then
    if emurpm.formHasAnyRow() then
      emurpm.saveManualProfile(procKey)
      emurpm.showTempStatusFeedback(emurpm.T("status_saved_manual", procKey), 0x1B7F2A)
    else
      emurpm.clearManualProfile(procKey)
      emurpm.showTempStatusFeedback(emurpm.T("status_cleared_manual", procKey), 0x555555)
    end
  end

  emurpm.refreshResolvedLabels()
  emurpm.updateStatusUI()
  emurpm.log(emurpm.T("log_saved_settings"))
end

function emurpm.startAdapter(adapter)
  if not adapter then return end
  if getOpenedProcessID() == 0 then
    emurpm.log(emurpm.T("log_need_process"))
    return
  end

  if emurpm.activeAdapter and emurpm.activeAdapter ~= adapter then
    emurpm.stopActiveAdapter()
  end

  emurpm.activeAdapter   = adapter
  emurpm.formSource      = "adapter"
  emurpm.formDirtyManual = false
  emurpm.runMode         = "adapter_wait"

  local ok, err = pcall(adapter.start)
  if not ok then
    emurpm.log(emurpm.T("log_adapter_error", adapter.name, tostring(err)))
    emurpm.activeAdapter = nil
    emurpm.runMode       = "idle"
  elseif (not emurpm.isActive) then
    emurpm.runMode = "adapter_wait"
  end

  emurpm.updateStatusUI()
end

function emurpm.resumePreviewPausedAdapter()
  if emurpm.pausedForPreview and emurpm.activeAdapter
     and (emurpm.runMode == "adapter_active" or emurpm.runMode == "adapter_wait") then
    emurpm.pausedForPreview = false
    emurpm.log(emurpm.TF("log_adapter_resumed", "[EmuRPM] Resumed background watcher: %s", emurpm.activeAdapter.name))
    emurpm.startAdapter(emurpm.activeAdapter)
  else
    emurpm.pausedForPreview = false
  end
end

function emurpm.runAutoAddressPreview()
  if getOpenedProcessID() == 0 then
    emurpm.showTempStatusFeedback(emurpm.T("log_need_process"), 0x0055CC)
    return
  end
  if not emurpm.matchedAdapter then
    emurpm.showTempStatusFeedback(emurpm.T("status_autoscan_unavail"), 0x555555)
    return
  end

  if emurpm.activeAdapter ~= nil
     and (emurpm.runMode == "adapter_active" or emurpm.runMode == "adapter_wait") then
    emurpm.pausedForPreview = true
  else
    emurpm.pausedForPreview = false
  end
  emurpm.pauseActiveAdapterTimer()
  local ad = emurpm.matchedAdapter
  local ok, slotCount = pcall(ad.scanOnce, true)
  if not ok then
    emurpm.resumePreviewPausedAdapter()
    emurpm.log(emurpm.T("log_adapter_error", ad.name, tostring(slotCount)))
    emurpm.showTempStatusFeedback(emurpm.T("log_adapter_error", ad.name, tostring(slotCount)), 0x0000CC)
    return
  end

  emurpm.formSource      = "adapter"
  emurpm.formDirtyManual = false
  if type(slotCount) == "number" and slotCount > 0 then
    emurpm.showTempStatusFeedback(emurpm.T("status_autoscan_ok", ad.name, slotCount), 0x1B7F2A)
  else
    emurpm.showTempStatusFeedback(emurpm.T("status_autoscan_wait", ad.name), 0x804000)
  end
end

function emurpm.handleFormApplyClick(sender)
  emurpm.pausedForPreview = false
  emurpm.saveGlobalPrefs()
  if getOpenedProcessID() == 0 then
    emurpm.log(emurpm.T("log_need_process"))
    emurpm.showTempStatusFeedback(emurpm.T("log_need_process"), 0x0055CC)
    return
  end

  -- 场景 B：刚点过“自动寻址”且未手动改过参数 -> 切换回完整插件全自动模式
  if emurpm.matchedAdapter and emurpm.formSource == "adapter" and (not emurpm.formDirtyManual) then
    emurpm.startAdapter(emurpm.matchedAdapter)
    return
  end

  -- 场景 A / 纯手动：暂停后台适配器防覆盖用户改动；按是否仍引用 EmuBase* 区分“[模拟器·手动]”与“[手动配置]”
  emurpm.pauseActiveAdapterTimer()
  local usesAdapter = (emurpm.matchedAdapter ~= nil) and emurpm.formUsesAdapterGlobals()
  if usesAdapter then
    emurpm.runMode = "adapter_manual"
  else
    emurpm.runMode = "manual_active"
    emurpm.forcedPtrMode = nil
    if (not emurpm.matchedAdapter) and emurpm.currentProcKey ~= "" and emurpm.formHasAnyRow() then
      emurpm.saveManualProfile(emurpm.currentProcKey)
    end
  end

  emurpm.emuSetAddress(sender)
end

function emurpm.handleApplyMenuClick()
  if getOpenedProcessID() == 0 then
    emurpm.log(emurpm.T("log_need_process"))
    return
  end

  if emurpm.matchedAdapter then
    if emurpm.runMode == "adapter_manual" then
      emurpm.emuSetAddress()
    else
      emurpm.startAdapter(emurpm.matchedAdapter)
    end
  else
    if emurpm.formHasAnyRow() then
      emurpm.runMode = "manual_active"
      emurpm.forcedPtrMode = nil
      emurpm.emuSetAddress()
    else
      emurpm.openConfigForm()
    end
  end
end

function emurpm.openConfigForm()
  if not frmEmuMemory then
    emurpm.buildEmuForm()
    emurpm.loadGlobalPrefs()
  else
    emurpm.applySavedWindowSize()
  end
  frmEmuMemory.show()
  frmEmuMemory.bringToFront()
end

function emurpm.detectMatchedAdapter(procKey)
  local pid = getOpenedProcessID()
  if not pid or pid == 0 then return nil end

  procKey = procKey or emurpm.getCurrentProcessKey()
  local is64    = targetIs64Bit()

  -- Pass 1: 仅凭进程名快速匹配，不阻塞等待 SymbolHandler 的 enumModules()
  for _, ad in ipairs(emurpm.adapters) do
    if type(ad.match) == "function" then
      local ok, matched = pcall(ad.match, procKey, is64, nil)
      if ok and matched then return ad end
    end
  end

  -- Pass 2: 未按进程名命中时再查模块表（兼容改名 exe 或 DLL 核心）
  local modSet = {}
  pcall(function()
    local mods = enumModules()
    if mods then
      for _, m in ipairs(mods) do
        if m.Name then modSet[m.Name:lower()] = true end
      end
    end
  end)

  for _, ad in ipairs(emurpm.adapters) do
    if type(ad.match) == "function" then
      local ok, matched = pcall(ad.match, procKey, is64, modSet)
      if ok and matched then return ad end
    end
  end
  return nil
end

function emurpm.emergencyUnhook()
  emurpm.pausedForPreview = false
  emurpm.pauseActiveAdapterTimer()
  if onAPIPointerChange then pcall(onAPIPointerChange, nil) end
  if windows_ReadProcessMemory then
    setAPIPointer(1, windows_ReadProcessMemory)
    setAPIPointer(2, windows_WriteProcessMemory)
    setAPIPointer(3, windows_VirtualQueryEx)
  end
  local countAddr = getAddressSafe("EmuRegionCount", true)
  if countAddr and countAddr ~= 0 then writeIntegerLocal(countAddr, 0) end
  local ptr32Addr = getAddressSafe("EmuPtr32Mode", true)
  if ptr32Addr and ptr32Addr ~= 0 then writeIntegerLocal(ptr32Addr, 0) end
  local bypassAddr = getAddressSafe("EmuBypassTid", true)
  if bypassAddr and bypassAddr ~= 0 then writeIntegerLocal(bypassAddr, 0) end
  emurpm.bypassDepth = 0
  emurpm.bypassOwnerTid = nil
  if emurpm.isActive then emurpm.pendingNativeCleanup = true end
  emurpm.isActive    = false
  emurpm.activeCount = 0
end

function emurpm.scheduleProcessChange(pid)
  local newPid = tonumber(pid) or (getOpenedProcessID() or 0)
  if newPid ~= emurpm.lastOpenedPid then
    emurpm.lastOpenedPid = newPid
    emurpm.emergencyUnhook()
  end
  if emurpm.attachDeferTimer then
    emurpm.attachDeferTimer.Enabled = false
    emurpm.attachDeferTimer.Enabled = true
  end
end

function emurpm.onProcessChanged()
  emurpm.pausedForPreview = false
  local needCleanup = emurpm.isActive or emurpm.pendingNativeCleanup
                   or (emurpm.savedFastScanState ~= nil)
                   or (emurpm.fastScanGuardTimer and emurpm.fastScanGuardTimer.Enabled)
  emurpm.emergencyUnhook()
  emurpm.pendingNativeCleanup = false
  if needCleanup then
    emurpm.restoreNativeMode(true)
  end
  emurpm.stopActiveAdapter()
  emurpm.clearEmuGlobals()
  emurpm.clearAll()

  local pid = getOpenedProcessID() or 0
  emurpm.lastOpenedPid = pid
  if not pid or pid == 0 then
    emurpm.currentProcKey  = ""
    emurpm.matchedAdapter  = nil
    emurpm.runMode         = "idle"
    emurpm.formSource      = "manual"
    emurpm.formDirtyManual = false
    emurpm.updateStatusUI()
    return
  end

  emurpm.currentProcKey = emurpm.getCurrentProcessKey()
  emurpm.matchedAdapter = emurpm.detectMatchedAdapter(emurpm.currentProcKey)
  emurpm.runMode        = "idle"

  local autoApply = (frmEmuMemory and frmEmuMemory.cbAutoActivate and frmEmuMemory.cbAutoActivate.Checked)
                 or (emurpm.settings.Value["autoactivate"] == "1")

  if emurpm.matchedAdapter then
    emurpm.formSource      = "adapter"
    emurpm.formDirtyManual = false
    if autoApply then
      emurpm.startAdapter(emurpm.matchedAdapter)
    end
  else
    emurpm.formSource      = "manual"
    emurpm.formDirtyManual = false
    if emurpm.hasSavedManualProfile(emurpm.currentProcKey) then
      emurpm.loadManualProfileToForm(emurpm.currentProcKey)
      if autoApply then
        emurpm.runMode = "manual_active"
        emurpm.emuSetAddress()
      end
    end
  end

  emurpm.updateStatusUI()
end

-- 延迟 150ms 处理进程附加，避开 CE OnProcessOpened 早于模块/符号就绪的时序问题
emurpm.attachDeferTimer = createTimer(MainFormRef, false)
emurpm.attachDeferTimer.Interval = 150
emurpm.attachDeferTimer.OnTimer = function(timer)
  timer.Enabled = false
  emurpm.onProcessChanged()
end

if emurpm.hookedOnOpenProcess and onOpenProcess == emurpm.OnOpenProcessHook then
  onOpenProcess = emurpm.OldOnOpenProcess
end
emurpm.OldOnOpenProcess = nil
local prevOnOpenProcess = onOpenProcess
emurpm.OldOnOpenProcess = prevOnOpenProcess
function onOpenProcess(processid)
  emurpm.scheduleProcessChange(processid)
  if prevOnOpenProcess ~= nil then
    return prevOnOpenProcess(processid)
  end
end
emurpm.OnOpenProcessHook = onOpenProcess
emurpm.hookedOnOpenProcess = true

if emurpm.hookedOnProcessOpened and MainFormRef.OnProcessOpened == emurpm.OnProcessOpened then
  MainFormRef.OnProcessOpened = emurpm.OldOnProcessOpened
end
emurpm.OldOnProcessOpened = nil

local prevOnProcessOpened = MainFormRef.OnProcessOpened
function emurpm.OnProcessOpened(processid, processhandle, caption)
  emurpm.scheduleProcessChange(processid)
  if prevOnProcessOpened ~= nil then
    return prevOnProcessOpened(processid, processhandle, caption)
  end
end

emurpm.OldOnProcessOpened = prevOnProcessOpened
MainFormRef.OnProcessOpened = emurpm.OnProcessOpened
emurpm.hookedOnProcessOpened = true

-- ==================== 9. “关于与更新”弹窗、动态语言菜单与热重载 ====================
function emurpm.refreshAboutForm()
  if not frmEmuAbout then return end
  frmEmuAbout.Caption                = emurpm.T("about_title")
  frmEmuAbout.lblHeader.Caption      = emurpm.T("about_header")
  frmEmuAbout.lblVersion.Caption     = emurpm.T("about_version", emurpm.VERSION)
  frmEmuAbout.lblAuthor.Caption      = emurpm.T("about_author", emurpm.META.author)
  frmEmuAbout.lblGithub.Caption      = emurpm.T("about_github", emurpm.META.github)
  frmEmuAbout.lblBugHint.Caption     = emurpm.T("about_bug_hint")
  frmEmuAbout.lblAdapters.Caption    = emurpm.T("about_loaded_adapters", #emurpm.adapters)

  local langNames = {}
  for _, code in ipairs(emurpm.langOrder) do
    local p = emurpm.langPacks[code]
    if p then langNames[#langNames + 1] = string.format("%s (%s)", p.name, code) end
  end
  frmEmuAbout.lblLangs.Caption = emurpm.T("about_loaded_langs", #emurpm.langOrder, table.concat(langNames, ", "))

  local lines = {}
  if #emurpm.adapters == 0 then
    lines[1] = emurpm.T("about_no_adapters")
  else
    for idx, ad in ipairs(emurpm.adapters) do
      lines[#lines + 1] = string.format("%d. %s  (v%s | id=%s)", idx, ad.name, ad.version or "1.0.0", ad.id)
    end
  end
  frmEmuAbout.memoAdapters.Lines.Text = table.concat(lines, "\r\n")

  frmEmuAbout.cbAutoUpdate.Caption = emurpm.T("about_cb_auto_update")
  local autoUp = emurpm.settings.Value["auto_check_update"]
  frmEmuAbout.cbAutoUpdate.Checked = (autoUp == nil or autoUp == "" or autoUp == "1")

  frmEmuAbout.cbEnableLog.Caption = emurpm.T("about_cb_enable_log")
  frmEmuAbout.cbEnableLog.Checked = (emurpm.settings.Value["enable_log"] == "1")

  frmEmuAbout.btnOpenGit.Caption     = emurpm.T("about_btn_open_git")
  frmEmuAbout.btnCopyGit.Caption     = emurpm.T("about_btn_copy_git")
  frmEmuAbout.btnCheckUpdate.Caption = emurpm.T("about_btn_check_update")
  frmEmuAbout.btnReload.Caption      = emurpm.T("about_btn_reload")
  frmEmuAbout.btnClose.Caption       = emurpm.T("about_btn_close")

  if emurpm.hasUpdateAvailable then
    frmEmuAbout.lblUpdateStatus.Caption = emurpm.T("about_update_available")
    frmEmuAbout.lblUpdateStatus.Font.Color = 0x0055CC
  elseif emurpm.updater then
    frmEmuAbout.lblUpdateStatus.Caption = emurpm.T("about_update_latest")
    frmEmuAbout.lblUpdateStatus.Font.Color = 0x1B7F2A
  else
    frmEmuAbout.lblUpdateStatus.Caption = emurpm.T("about_update_not_ready")
    frmEmuAbout.lblUpdateStatus.Font.Color = 0x666666
  end
end

function emurpm.buildAboutForm()
  if frmEmuAbout then
    pcall(function() frmEmuAbout.OnClose = nil; frmEmuAbout.destroy() end)
    frmEmuAbout = nil
  end

  local dpiScale = emurpm.getDpiScale()
  local W = math.floor(560 * dpiScale)
  local H = math.floor(430 * dpiScale)
  local pad = math.floor(14 * dpiScale)

  frmEmuAbout = createForm(false)
  frmEmuAbout.BorderStyle = "bsDialog"
  frmEmuAbout.Position = "poScreenCenter"
  frmEmuAbout.Width = W
  frmEmuAbout.Height = H
  frmEmuAbout.OnClose = function() return CA_HIDE end

  local y = pad
  local lineH = math.floor(22 * dpiScale)

  local lblHeader = createLabel(frmEmuAbout)
  lblHeader.Left = pad; lblHeader.Top = y
  lblHeader.Font.Style = "[fsBold]"
  frmEmuAbout.lblHeader = lblHeader
  y = y + math.floor(26 * dpiScale)

  local lblVersion = createLabel(frmEmuAbout)
  lblVersion.Left = pad; lblVersion.Top = y
  frmEmuAbout.lblVersion = lblVersion
  y = y + lineH

  local lblAuthor = createLabel(frmEmuAbout)
  lblAuthor.Left = pad; lblAuthor.Top = y
  frmEmuAbout.lblAuthor = lblAuthor
  y = y + lineH

  local lblGithub = createLabel(frmEmuAbout)
  lblGithub.Left = pad; lblGithub.Top = y
  lblGithub.Font.Color = 0xCC5500
  pcall(function() lblGithub.Cursor = -21 end)
  lblGithub.OnClick = function()
    if shellExecute then shellExecute(emurpm.META.github) end
  end
  frmEmuAbout.lblGithub = lblGithub
  y = y + lineH

  local lblBugHint = createLabel(frmEmuAbout)
  lblBugHint.Left = pad; lblBugHint.Top = y
  lblBugHint.Font.Color = 0x555555
  frmEmuAbout.lblBugHint = lblBugHint
  y = y + math.floor(26 * dpiScale)

  local lblAdapters = createLabel(frmEmuAbout)
  lblAdapters.Left = pad; lblAdapters.Top = y
  frmEmuAbout.lblAdapters = lblAdapters
  y = y + lineH

  local memoH = math.floor(120 * dpiScale)
  local memoAdapters = createMemo(frmEmuAbout)
  memoAdapters.Left = pad; memoAdapters.Top = y
  memoAdapters.Width = W - pad * 2; memoAdapters.Height = memoH
  memoAdapters.ReadOnly = true
  memoAdapters.ScrollBars = "ssAutoVertical"
  frmEmuAbout.memoAdapters = memoAdapters
  y = y + memoH + math.floor(8 * dpiScale)

  local lblLangs = createLabel(frmEmuAbout)
  lblLangs.Left = pad; lblLangs.Top = y
  frmEmuAbout.lblLangs = lblLangs
  y = y + math.floor(24 * dpiScale)

  local cbAutoUpdate = createCheckBox(frmEmuAbout)
  cbAutoUpdate.Left = pad; cbAutoUpdate.Top = y
  cbAutoUpdate.OnClick = function()
    emurpm.settings.Value["auto_check_update"] = cbAutoUpdate.Checked and "1" or "0"
  end
  frmEmuAbout.cbAutoUpdate = cbAutoUpdate

  local cbEnableLog = createCheckBox(frmEmuAbout)
  cbEnableLog.Left = pad + math.floor(250 * dpiScale)
  cbEnableLog.Top  = cbAutoUpdate.Top
  cbEnableLog.OnClick = function()
    emurpm.settings.Value["enable_log"] = cbEnableLog.Checked and "1" or "0"
  end
  frmEmuAbout.cbEnableLog = cbEnableLog
  y = y + math.floor(26 * dpiScale)

  local lblUpdateStatus = createLabel(frmEmuAbout)
  lblUpdateStatus.Left = pad; lblUpdateStatus.Top = y
  frmEmuAbout.lblUpdateStatus = lblUpdateStatus

  local btnH   = math.floor(28 * dpiScale)
  local btnTop = H - pad - btnH
  local gap    = math.floor(8 * dpiScale)
  local bwOpen = math.floor(96 * dpiScale)
  local bwCopy = math.floor(84 * dpiScale)
  local bwChk  = math.floor(114 * dpiScale)
  local bwRel  = math.floor(104 * dpiScale)
  local bwCls  = math.floor(76 * dpiScale)

  local btnOpenGit = createButton(frmEmuAbout)
  btnOpenGit.Left = pad; btnOpenGit.Top = btnTop; btnOpenGit.Width = bwOpen; btnOpenGit.Height = btnH
  btnOpenGit.OnClick = function()
    if shellExecute then shellExecute(emurpm.META.github) end
  end
  frmEmuAbout.btnOpenGit = btnOpenGit

  local btnCopyGit = createButton(frmEmuAbout)
  btnCopyGit.Left = btnOpenGit.Left + bwOpen + gap; btnCopyGit.Top = btnTop; btnCopyGit.Width = bwCopy; btnCopyGit.Height = btnH
  btnCopyGit.OnClick = function()
    writeToClipboard(emurpm.META.github)
    frmEmuAbout.lblUpdateStatus.Caption = emurpm.T("about_git_copied")
    frmEmuAbout.lblUpdateStatus.Font.Color = 0x1B7F2A
  end
  frmEmuAbout.btnCopyGit = btnCopyGit

  local btnClose = createButton(frmEmuAbout)
  btnClose.Left = W - pad - bwCls; btnClose.Top = btnTop; btnClose.Width = bwCls; btnClose.Height = btnH
  btnClose.Cancel = true
  btnClose.OnClick = function() frmEmuAbout.hide() end
  frmEmuAbout.btnClose = btnClose

  local btnReload = createButton(frmEmuAbout)
  btnReload.Left = btnClose.Left - gap - bwRel; btnReload.Top = btnTop; btnReload.Width = bwRel; btnReload.Height = btnH
  btnReload.OnClick = function()
    emurpm.reloadPlugins()
    emurpm.refreshAboutForm()
    frmEmuAbout.lblUpdateStatus.Caption = emurpm.T("about_reloaded", #emurpm.adapters, #emurpm.langOrder)
    frmEmuAbout.lblUpdateStatus.Font.Color = 0x1B7F2A
  end
  frmEmuAbout.btnReload = btnReload

  local btnCheckUpdate = createButton(frmEmuAbout)
  btnCheckUpdate.Left = btnReload.Left - gap - bwChk; btnCheckUpdate.Top = btnTop; btnCheckUpdate.Width = bwChk; btnCheckUpdate.Height = btnH
  btnCheckUpdate.OnClick = function()
    if emurpm.updater and emurpm.updater.checkManual then
      emurpm.updater.checkManual(frmEmuAbout)
    else
      frmEmuAbout.lblUpdateStatus.Caption = emurpm.T("about_update_not_ready")
      frmEmuAbout.lblUpdateStatus.Font.Color = 0x0055CC
    end
  end
  frmEmuAbout.btnCheckUpdate = btnCheckUpdate

  emurpm.refreshAboutForm()
end

function emurpm.openAboutForm()
  if not frmEmuAbout then
    emurpm.buildAboutForm()
  else
    emurpm.refreshAboutForm()
  end
  frmEmuAbout.show()
  frmEmuAbout.bringToFront()
end

-- 动态刷新全部界面语言（菜单、配置窗、关于窗即时切换无需重启 CE）
function emurpm.applyUITranslations()
  emurpm.refreshAdapterNotesForLang()
  if frmEmuMemory then
    if emurpm.MAX_REGIONS > emurpm.VISIBLE_ROWS then
      frmEmuMemory.Caption = emurpm.T("form_title_n", emurpm.MAX_REGIONS)
    else
      frmEmuMemory.Caption = emurpm.T("form_title_12")
    end
    frmEmuMemory.btnAutoAddr.Caption    = emurpm.T("btn_auto_addr")
    frmEmuMemory.btnPreset.Caption      = emurpm.T("btn_preset")
    frmEmuMemory.btnClear.Caption       = emurpm.T("btn_clear_all")
    frmEmuMemory.lblGroup.Caption       = emurpm.T("col_enable")
    frmEmuMemory.lblBase.Caption        = emurpm.T("col_base")
    frmEmuMemory.lblVirt.Caption        = emurpm.T("col_virt")
    frmEmuMemory.lblSize.Caption        = emurpm.T("col_size")
    frmEmuMemory.lblNote.Caption        = emurpm.T("col_note")
    frmEmuMemory.lblExtTypes.Caption    = emurpm.T("lbl_ext_types")
    frmEmuMemory.cbNoFastScan.Caption   = emurpm.T("cb_no_fastscan")
    frmEmuMemory.cbAutoActivate.Caption = emurpm.T("cb_auto_activate")
    frmEmuMemory.btnSave.Caption        = emurpm.T("btn_save")
    frmEmuMemory.btnApply.Caption       = emurpm.T("btn_apply")
    frmEmuMemory.btnRestore.Caption     = emurpm.T("btn_restore")
    frmEmuMemory.btnClose.Caption       = emurpm.T("btn_close")

    for i = 1, #frmEmuMemory.groups do
      frmEmuMemory.groups[i].cbEnable.Caption = emurpm.T("row_region", i)
    end
    if frmEmuMemory.relayout then frmEmuMemory.relayout() end
    emurpm.refreshResolvedLabels()
  end

  if emurpm.miOpen    then emurpm.miOpen.Caption    = emurpm.T("menu_config") end
  if emurpm.miRestore then emurpm.miRestore.Caption = emurpm.T("menu_restore") end
  if emurpm.miLang    then emurpm.miLang.Caption    = emurpm.T("menu_language") end
  if emurpm.rebuildLanguageSubmenu then emurpm.rebuildLanguageSubmenu() end
  if frmEmuAbout then emurpm.refreshAboutForm() end

  emurpm.updateStatusUI()
end

function emurpm.setLanguage(langCode)
  emurpm.langSetting = tostring(langCode or "auto"):lower()
  emurpm.settings.Value["language"] = emurpm.langSetting
  emurpm.resolveActiveLang()
  emurpm.applyUITranslations()
end

function emurpm.rebuildLanguageSubmenu()
  if not emurpm.miLang then return end
  if emurpm.miLang.clear then
    emurpm.miLang.clear()
  else
    while emurpm.miLang.Count > 0 do
      emurpm.miLang.delete(0)
    end
  end

  local miAuto = createMenuItem(MainFormRef.Menu)
  miAuto.Caption = emurpm.T("menu_lang_auto")
  miAuto.Checked = (emurpm.langSetting == "auto")
  miAuto.OnClick = function() emurpm.setLanguage("auto") end
  emurpm.miLang.add(miAuto)

  local sep = createMenuItem(MainFormRef.Menu)
  sep.Caption = "-"
  emurpm.miLang.add(sep)

  for _, code in ipairs(emurpm.langOrder) do
    local pack = emurpm.langPacks[code]
    if pack then
      local miItem = createMenuItem(MainFormRef.Menu)
      miItem.Caption = pack.name
      miItem.Checked = (emurpm.langSetting == code)
      miItem.OnClick = function() emurpm.setLanguage(code) end
      emurpm.miLang.add(miItem)
    end
  end
end

function emurpm.buildMainMenu()
  if emurpm.menuItem then
    pcall(function() emurpm.menuItem.destroy() end)
    emurpm.menuItem = nil
  end

  local mi = createMenuItem(MainFormRef.Menu)
  mi.Caption = emurpm.T("menu_root")
  MainFormRef.Menu.Items.insert(math.max(0, MainFormRef.Menu.Items.Count - 1), mi)
  emurpm.menuItem = mi

  -- 第 1 项：应用模拟映射 [智能状态]
  local miApply = createMenuItem(MainFormRef.Menu)
  miApply.Caption = emurpm.T("menu_apply_no_proc")
  miApply.OnClick = function() emurpm.handleApplyMenuClick() end
  mi.add(miApply)
  emurpm.miApply = miApply

  -- 第 2 项：配置模拟映射关系
  local miOpen = createMenuItem(MainFormRef.Menu)
  miOpen.Caption = emurpm.T("menu_config")
  miOpen.OnClick = function() emurpm.openConfigForm() end
  mi.add(miOpen)
  emurpm.miOpen = miOpen

  -- 第 3 项：恢复原生内存模式
  local miRestore = createMenuItem(MainFormRef.Menu)
  miRestore.Caption = emurpm.T("menu_restore")
  miRestore.OnClick = function() emurpm.restoreNativeMode(false) end
  mi.add(miRestore)
  emurpm.miRestore = miRestore

  local sep = createMenuItem(MainFormRef.Menu)
  sep.Caption = "-"
  mi.add(sep)

  -- 第 4 项：界面语言 (动态加载 emurpm/lang/*.lua)
  local miLang = createMenuItem(MainFormRef.Menu)
  miLang.Caption = emurpm.T("menu_language")
  mi.add(miLang)
  emurpm.miLang = miLang
  emurpm.rebuildLanguageSubmenu()

  -- 第 5 项：关于与更新 (检测到新版时自动显示 [新版本] / [New Version])
  local miAbout = createMenuItem(MainFormRef.Menu)
  miAbout.Caption = emurpm.T("menu_about")
  miAbout.OnClick = function() emurpm.openAboutForm() end
  mi.add(miAbout)
  emurpm.miAbout = miAbout
end

-- ==================== 10. 动态扫描加载适配器/语言包/可选更新器与启动初始化 ====================
function emurpm.loadAdapters()
  emurpm.stopActiveAdapter()
  emurpm.adapters   = {}
  emurpm.adapterMap = {}

  for _, filePath in ipairs(listLuaFilesInDir(emurpm.ADAPTER_DIR)) do
    local chunk, loadErr = loadfile(filePath)
    if chunk then
      local ok, res = pcall(chunk)
      if not ok then
        print("[EmuRPM] Adapter error (" .. tostring(filePath) .. "): " .. tostring(res))
      elseif type(res) == "table" and res.id then
        emurpm.registerAdapter(res)
      end
    else
      print("[EmuRPM] Adapter syntax error (" .. tostring(filePath) .. "): " .. tostring(loadErr))
    end
  end
end

function emurpm.loadOptionalUpdater()
  emurpm.updater = nil
  local chunk = loadfile(emurpm.UPDATER_FILE)
  if chunk then
    local ok, mod = pcall(chunk)
    if ok and type(mod) == "table" then
      emurpm.updater = mod
    end
  end
end

function emurpm.reloadPlugins()
  local preserveManualForm = (emurpm.formSource == "manual" and emurpm.formDirtyManual)
  emurpm.loadLanguagePacks()
  emurpm.resolveActiveLang()
  emurpm.loadAdapters()
  emurpm.loadOptionalUpdater()
  emurpm.applyUITranslations()
  if preserveManualForm then
    emurpm.currentProcKey = emurpm.getCurrentProcessKey()
    emurpm.matchedAdapter = emurpm.detectMatchedAdapter(emurpm.currentProcKey)
    if emurpm.refreshResolvedLabels then emurpm.refreshResolvedLabels() end
    emurpm.updateStatusUI()
  else
    emurpm.onProcessChanged()
  end
end

-- 启动初始化流程
emurpm.loadLanguagePacks()
emurpm.langSetting = emurpm.settings.Value["language"] or "auto"
emurpm.resolveActiveLang()
emurpm.buildEmuForm()
emurpm.loadGlobalPrefs()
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