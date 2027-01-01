-- ============================================================================
-- EmuRPM Core Module [4/5]: Expression Parser, Region Arbitration & Mapper
-- Handles value/note parsing, conflict resolution, pointer mode resolution,
-- adapter registration/sync, and applying/restoring EmuRPM region slots.
-- ============================================================================
if not emurpm then return nil end

local VERSION = "3.5.0"

-- ==================== 1. 全局变量清理、虚拟模块与适配器注册中心 ====================
function emurpm.clearVirtualModules(skipSymRefresh)
  local hadAny = (emurpm.virtualSymList ~= nil)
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
  end
  emurpm.virtualModNames = {}
  emurpm.virtualModSig   = nil

  if type(emurpm.virtualEndSyms) == "table" then
    for _, symName in ipairs(emurpm.virtualEndSyms) do
      pcall(unregisterSymbol, symName)
    end
  end
  emurpm.virtualEndSyms = {}

  if hadAny and (not skipSymRefresh) and reinitializeSymbolhandler then
    pcall(reinitializeSymbolhandler, false)
  end
end

function emurpm.isVirtualModuleCatEnabled(cat)
  if not cat then return false end
  local c = tostring(cat):lower()
  if frmEmuMemory then
    if c == "main"   and frmEmuMemory.cbVModMain   then return frmEmuMemory.cbVModMain.Checked   end
    if c == "heap"   and frmEmuMemory.cbVModHeap   then return frmEmuMemory.cbVModHeap.Checked   end
    if c == "alias"  and frmEmuMemory.cbVModAlias  then return frmEmuMemory.cbVModAlias.Checked  end
    if c == "subsdk" and frmEmuMemory.cbVModSubSdk then return frmEmuMemory.cbVModSubSdk.Checked end
    if c == "sdk"    and frmEmuMemory.cbVModSdk    then return frmEmuMemory.cbVModSdk.Checked    end
  end
  local st = emurpm.settings
  if not st then return c == "main" end
  local v = st.Value["vmod_" .. c]
  if v == nil or v == "" then return c == "main" end
  return v == "1"
end

local function rangeOverlapsAccepted(accepted, startAddr, endAddr)
  for _, item in ipairs(accepted) do
    if startAddr < (item.base + item.size) and endAddr > item.base then
      return true
    end
  end
  return false
end

function emurpm.syncVirtualModules()
  if (not emurpm.isActive) or (not createSymbolList) then
    if emurpm.virtualSymList ~= nil or #(emurpm.virtualEndSyms or {}) > 0 then
      emurpm.clearVirtualModules(false)
    end
    return
  end
  local regs = emurpm.activeValidRegions
  local meta = emurpm.adapterModuleMeta
  if (not regs) or #regs == 0 or (not meta) then
    if emurpm.virtualSymList ~= nil or #(emurpm.virtualEndSyms or {}) > 0 then
      emurpm.clearVirtualModules(false)
    end
    return
  end

  local grouped = { main = {}, subsdk = {}, sdk = {}, heap = {}, alias = {} }
  for _, reg in ipairs(regs) do
    local m = meta[reg.index]
    if m and type(m.name) == "string" and m.name ~= ""
       and (not reg.isUnlimited) and reg.memSize and reg.memSize > 0 then
      local c = tostring(m.cat or "main"):lower()
      if grouped[c] and emurpm.isVirtualModuleCatEnabled(c) then
        grouped[c][#grouped[c] + 1] = {
          name         = m.name,
          base         = reg.virtBase,
          endA         = reg.virtBase + reg.memSize,
          size         = reg.memSize,
          baseOverride = m.baseOverride,
          is64         = (m.is64 ~= false)
        }
      end
    end
  end

  local toAdd    = {}
  local seenName = {}

  local function tryAccept(name, base, endA, is64)
    if (not name) or name == "" or endA <= base then return end
    local lowerName = name:lower()
    if seenName[lowerName] then return end
    if rangeOverlapsAccepted(toAdd, base, endA) then return end
    seenName[lowerName] = true
    toAdd[#toAdd + 1] = { name = name, base = base, size = endA - base, is64 = is64 }
  end

  local function tryAcceptSingleSpan(list)
    if #list == 0 then return end
    table.sort(list, function(a, b) return a.base < b.base end)
    local first   = list[1]
    local minBase = first.base
    local maxEnd  = first.endA
    local ovBase  = nil
    for i = 1, #list do
      if list[i].endA > maxEnd then maxEnd = list[i].endA end
      if list[i].baseOverride and list[i].baseOverride >= 0 and list[i].baseOverride < maxEnd then
        if (not ovBase) or list[i].baseOverride < ovBase then
          ovBase = list[i].baseOverride
        end
      end
    end
    if ovBase and ovBase < minBase and (not rangeOverlapsAccepted(toAdd, ovBase, maxEnd)) then
      minBase = ovBase
    end
    tryAccept(first.name, minBase, maxEnd, first.is64)
  end

  -- 严格优先级：Main -> SubSdk (各独立动态库) -> Sdk (nnSdk) -> Heap (唯一1个) -> Alias (唯一1个)
  tryAcceptSingleSpan(grouped.main)

  table.sort(grouped.subsdk, function(a, b) return a.base < b.base end)
  for _, s in ipairs(grouped.subsdk) do
    tryAccept(s.name, s.base, s.endA, s.is64)
  end

  tryAcceptSingleSpan(grouped.sdk)
  tryAcceptSingleSpan(grouped.heap)
  tryAcceptSingleSpan(grouped.alias)

  local newSig = ""
  if #toAdd > 0 then
    local sigParts = {}
    for i = 1, #toAdd do
      local item = toAdd[i]
      sigParts[i] = string.format("%s:%X:%X:%d", item.name, item.base, item.size, item.is64 and 1 or 0)
    end
    newSig = table.concat(sigParts, "|")
  end

  if emurpm.isActive and emurpm.virtualSymList ~= nil and newSig ~= "" and newSig == emurpm.virtualModSig then
    return
  end

  if newSig == "" then
    if emurpm.virtualSymList ~= nil or #(emurpm.virtualEndSyms or {}) > 0 then
      emurpm.clearVirtualModules(false)
    end
    return
  end

  emurpm.clearVirtualModules(true)

  local ok, sl = pcall(function()
    local list = createSymbolList()
    if not list then return nil end
    for _, item in ipairs(toAdd) do
      local ceModSize = math.min(item.size, 0xFFFFF000)
      list.addModule(item.name, item.name, item.base, ceModSize, item.is64)
    end
    list.register()
    return list
  end)
  if ok and sl then
    emurpm.virtualSymList = sl
    local modNames = {}
    local endSyms  = {}
    for _, item in ipairs(toAdd) do
      modNames[#modNames + 1] = item.name
      local endName = item.name .. "End"
      emurpm.regSym(endName, item.base + item.size - 1)
      endSyms[#endSyms + 1] = endName
    end
    emurpm.virtualModNames = modNames
    emurpm.virtualEndSyms  = endSyms
    emurpm.virtualModSig   = newSig
    if reinitializeSymbolhandler then
      pcall(reinitializeSymbolhandler, false)
    end
  else
    emurpm.log("[EmuRPM] Failed to register virtual modules: " .. tostring(sl))
  end
end

function emurpm.clearEmuGlobals()
  emurpm.adapterNoteSpecs = {}
  emurpm.adapterSlotKeys = {}
  emurpm.adapterModuleMeta = {}
  emurpm.adapterStatusTip = ""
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
  EmuTypeFBE    = nil
  EmuTypeDBE    = nil
  EmuNoFastScan = nil
  EmuPtrMode    = nil
end

local function makeRegionOverrideKey(adapter, r)
  local adId = (adapter and adapter.id) or "unknown"
  local nKey = (type(r.noteKey) == "string" and r.noteKey ~= "") and r.noteKey or tostring(r.note or "")
  local baseKey = nKey:gsub("_n$", "")
  return string.format("%s|%s|%X", adId, baseKey, tonumber(r.addr) or 0)
end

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

-- ==================== 2. 表达式安全解析与表单检查辅助 ====================
function emurpm.isTextEmpty(str)
  return (not str) or (str:match("^%s*(.-)%s*$") == "")
end

local function isEmuGlobalVarName(str)
  return type(str) == "string" and str:match("^%s*[Ee]mu[A-Za-z]+%d*%s*$") ~= nil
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
    local mf = getMainForm()
    if mf and mf.Foundlist3 then
      if mf.Foundlist3.invalidate then mf.Foundlist3.invalidate() end
      if mf.Foundlist3.repaint then mf.Foundlist3.repaint() end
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

-- ==================== 3. 适配器区域同步与 0ms 语言热刷新 ====================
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

-- 将 _G["EmuBase1..N"] 等全局变量填充到配置器表单（供自动寻址预览与应用共用）
function emurpm.populateFormFromGlobals(regionCount, sourceTag, preserveActiveState)
  if not frmEmuMemory then
    emurpm.buildEmuForm()
  end

  local highestGlobal = emurpm.detectHighestGlobalSlot()
  local requestedN = math.max(tonumber(regionCount) or 0, highestGlobal)
  local targetMax = math.min(emurpm.HARD_MAX_REGIONS, math.max(emurpm.DEFAULT_MAX_REGIONS, requestedN))

  local prevPop = emurpm.isPopulatingForm
  emurpm.isPopulatingForm = true

  emurpm.clearAll(preserveActiveState == true)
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

  if EmuType3B     ~= nil and frmEmuMemory.cbType3B     then frmEmuMemory.cbType3B.Checked     = (EmuType3B == true);     EmuType3B     = nil end
  if EmuTypeBE2    ~= nil and frmEmuMemory.cbTypeBE2    then frmEmuMemory.cbTypeBE2.Checked    = (EmuTypeBE2 == true);    EmuTypeBE2    = nil end
  if EmuTypeBE3    ~= nil and frmEmuMemory.cbTypeBE3    then frmEmuMemory.cbTypeBE3.Checked    = (EmuTypeBE3 == true);    EmuTypeBE3    = nil end
  if EmuTypeBE4    ~= nil and frmEmuMemory.cbTypeBE4    then frmEmuMemory.cbTypeBE4.Checked    = (EmuTypeBE4 == true);    EmuTypeBE4    = nil end
  if EmuTypeFBE    ~= nil and frmEmuMemory.cbTypeFBE    then frmEmuMemory.cbTypeFBE.Checked    = (EmuTypeFBE == true);    EmuTypeFBE    = nil end
  if EmuTypeDBE    ~= nil and frmEmuMemory.cbTypeDBE    then frmEmuMemory.cbTypeDBE.Checked    = (EmuTypeDBE == true);    EmuTypeDBE    = nil end
  if EmuNoFastScan ~= nil and frmEmuMemory.cbNoFastScan then frmEmuMemory.cbNoFastScan.Checked = (EmuNoFastScan == true); EmuNoFastScan = nil end
  emurpm.consumeForcedPtrModeGlobal()

  -- 适配器同步保持下拉框为 Auto (0)，不冒充用户强锁
  emurpm.userPtrMode = "auto"
  if emurpm.setPtrModeComboSelection then
    emurpm.setPtrModeComboSelection("auto")
  end

  emurpm.formSource       = sourceTag or "adapter"
  emurpm.formDirtyManual  = false
  emurpm.formTextDirty    = false
  emurpm.isPopulatingForm = prevPop
end

-- 兼容旧外部脚本与插件的统一注入入口
function emurpm.applyGlobals(regionCount, opts)
  emurpm.populateFormFromGlobals(regionCount, "adapter", false)
  emurpm.adapterModuleMeta = (opts and type(opts.moduleMeta) == "table") and opts.moduleMeta or {}
  emurpm.adapterStatusTip = (opts and type(opts.statusTip) == "string") and opts.statusTip or ""
  if opts and opts.preserveUserPtrMode and emurpm.setPtrModeComboSelection then
    emurpm.setPtrModeComboSelection(opts.preserveUserPtrMode)
  end
  if opts and opts.fromAdapter then
    emurpm.activeAdapter = opts.fromAdapter
    emurpm.runMode = "adapter_active"
  end
  emurpm.emuSetAddress(nil, { fromAdapter = opts and opts.fromAdapter or nil })
end

-- 供所有适配器调用的统一区域同步函数（支持 previewOnly=true 仅填表预览，供“自动寻址”按钮使用）
function emurpm.syncAdapterRegions(adapter, regionList, scanOpts, previewOnly)
  local hardMax = emurpm.HARD_MAX_REGIONS or 128
  local unpackFn = table.unpack or unpack
  local noteSpecs = {}
  local slotKeys = {}
  local modMeta = {}
  local preserveUserPtrMode = nil
  if (not previewOnly) and emurpm.activeAdapter == adapter
     and emurpm.userPtrMode and emurpm.userPtrMode ~= "auto" then
    preserveUserPtrMode = emurpm.userPtrMode
  end
  local savedActiveMeta = previewOnly and emurpm.adapterModuleMeta or nil
  emurpm.clearEmuGlobals()

  local opts = scanOpts or {}
  local statusTip = (type(opts.statusTip) == "string") and opts.statusTip or ""
  EmuType3B     = (opts.type3B == true)
  EmuTypeBE2    = (opts.be2 == true)
  EmuTypeBE3    = (opts.be3 == true)
  EmuTypeBE4    = (opts.be4 == true)
  EmuTypeFBE    = (opts.floatBE == true)
  EmuTypeDBE    = (opts.doubleBE == true)
  EmuNoFastScan = (opts.noFastScan == true)
  EmuPtrMode    = opts.ptrMode

  local slot = 0
  for _, r in ipairs(regionList or {}) do
    if emurpm.isValidPtr(r.base) and slot < hardMax then
      if r.size ~= nil and (type(r.size) ~= "number" or r.size <= 0) then
        emurpm.log(string.format("[EmuRPM] Skipped invalid region (%s): invalid size=%s",
          tostring(r.note or r.noteFallback or r.noteKey or ""), tostring(r.size)))
      else
        slot = slot + 1
        _G["EmuBase" .. slot]   = r.base
        _G["EmuAddr" .. slot]   = r.addr or 0
        _G["EmuSize" .. slot]   = (r.size == nil) and 0 or r.size
        local ovKey = makeRegionOverrideKey(adapter, r)
        slotKeys[slot] = ovKey
        local effEnable = (r.enable ~= false)
        if (not previewOnly) and emurpm.adapterEnableOverrides
           and emurpm.adapterEnableOverrides[ovKey] ~= nil then
          effEnable = (emurpm.adapterEnableOverrides[ovKey] == true)
        end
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
        _G["EmuEnable" .. slot] = effEnable
        if type(r.moduleName) == "string" and r.moduleName ~= "" then
          modMeta[slot] = {
            name         = r.moduleName,
            cat          = r.moduleCat or "main",
            baseOverride = r.moduleBase,
            is64         = (r.moduleIs64 ~= false)
          }
        end
      end
    end
  end

  if previewOnly then
    emurpm.populateFormFromGlobals(slot, "adapter", true)
    emurpm.adapterModuleMeta = (emurpm.isActive and savedActiveMeta) or modMeta
    emurpm.adapterStatusTip = statusTip
    emurpm.adapterNoteSpecs = noteSpecs
    emurpm.adapterSlotKeys = slotKeys
    if emurpm.refreshResolvedLabels then emurpm.refreshResolvedLabels() end
    return slot
  else
    emurpm.applyGlobals(slot, { fromAdapter = adapter, preserveUserPtrMode = preserveUserPtrMode, statusTip = statusTip, moduleMeta = modMeta })
    emurpm.adapterNoteSpecs = noteSpecs
    emurpm.adapterSlotKeys = slotKeys
    return slot
  end
end

-- 供所有适配器在检测到游戏关闭时调用：清理映射与表单，但保持插件后台监听（菜单切回“等待游戏...”）
function emurpm.onAdapterGameClosed(adapter)
  emurpm.activeValidRegions = {}
  emurpm.clearVirtualModules()
  emurpm.clearEmuGlobals()
  emurpm.adapterStatusTip = ""
  emurpm.clearAll()
  if emurpm.restoreNativeMode then
    emurpm.restoreNativeMode(true) -- keepAdapter = true
  end
  if emurpm.activeAdapter == adapter then
    emurpm.runMode = "adapter_wait"
  end
  if emurpm.updateStatusUI then emurpm.updateStatusUI() end
end

-- ==================== 4. 32 位指针模式决策、区域仲裁与标签解析 ====================
-- 优先级：用户显式下拉框 (0..3) > 适配器指定 (forcedPtrMode) > 32 位安全启发式推断
function emurpm.resolveEffectivePtrMode(validRegions)
  local userSel = tostring(emurpm.userPtrMode or "auto"):lower()
  if userSel == "0" or userSel == "1" or userSel == "2" or userSel == "3" then
    return tonumber(userSel)
  end

  if emurpm.forcedPtrMode ~= nil then
    return emurpm.forcedPtrMode
  end

  if (not validRegions) or #validRegions == 0 then
    return 0
  end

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
  if not is32BitGuest then return 0 end

  local hasBigEndianType = frmEmuMemory and (
       (frmEmuMemory.cbTypeBE4 and frmEmuMemory.cbTypeBE4.Checked)
    or (frmEmuMemory.cbTypeFBE and frmEmuMemory.cbTypeFBE.Checked)
    or (frmEmuMemory.cbTypeDBE and frmEmuMemory.cbTypeDBE.Checked)
  )
  return hasBigEndianType and 3 or 1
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

      local virtEmpty = emurpm.isTextEmpty(grp.edtVirtual0.Text)
      local sizeEmpty = emurpm.isTextEmpty(grp.edtMemsize.Text)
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
        invalidVirt = (not virtEmpty) and (not isEmuGlobalVarName(grp.edtVirtual0.Text)) and (virtBase == nil),
        invalidSize = (not sizeEmpty) and (not isEmuGlobalVarName(grp.edtMemsize.Text)) and (memSize == nil),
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
      if item.invalidVirt then
        item.accepted = false
        item.skipReason = emurpm.T("skip_invalid_virt")
      elseif item.invalidSize then
        item.accepted = false
        item.skipReason = emurpm.T("skip_invalid_size")
      else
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

    if item.invalidVirt then
      grp.lblVirtVal.Caption = emurpm.T("skip_invalid_virt")
      grp.lblVirtVal.Font.Color = colorSkipped
    elseif item.hasVirt then
      grp.lblVirtVal.Caption = emurpm.T("val_prefix", item.virtBase)
      grp.lblVirtVal.Font.Color = rowColor
    else
      grp.lblVirtVal.Caption = ""
    end

    if item.invalidSize then
      grp.lblSizeVal.Caption = emurpm.T("skip_invalid_size")
      grp.lblSizeVal.Font.Color = colorSkipped
    elseif item.hasSize then
      grp.lblSizeVal.Caption = emurpm.T("val_prefix", item.memSize)
      grp.lblSizeVal.Font.Color = rowColor
    else
      grp.lblSizeVal.Caption = ""
    end

    if item.hasNote then
      grp.lblNoteVal.Caption = item.noteText
      grp.lblNoteVal.Font.Color = rowColor
    else
      grp.lblNoteVal.Caption = ""
    end
  end

  -- 实时更新下拉框 Auto [生效模式] 反显
  emurpm.effectivePtrMode = emurpm.resolveEffectivePtrMode(acceptedRegions)
  if emurpm.updatePtrModeComboDisplay then
    emurpm.updatePtrModeComboDisplay()
  end

  return rawList, acceptedRegions
end

-- ==================== 5. 适配器停启、恢复原生模式与激活映射 ====================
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

function emurpm.applyLivePtrMode()
  if not emurpm.isActive then return end
  local _, validRegions = emurpm.refreshResolvedLabels()
  validRegions = validRegions or {}
  local ptrModeVal = (#validRegions > 0) and emurpm.resolveEffectivePtrMode(validRegions) or 0
  emurpm.effectivePtrMode = ptrModeVal

  local ptr32Addr = getAddressSafe("EmuPtr32Mode", true)
  if ptr32Addr and ptr32Addr ~= 0 then
    writeIntegerLocal(ptr32Addr, ptrModeVal)
  end
  if emurpm.updatePtrModeComboDisplay then emurpm.updatePtrModeComboDisplay() end
  emurpm.refreshCEViews()
end

function emurpm.restoreNativeMode(keepAdapter)
  emurpm.pausedForPreview = false
  emurpm.adapterStatusTip = ""
  emurpm.activeValidRegions = {}
  emurpm.clearVirtualModules()
  if not keepAdapter then
    emurpm.stopActiveAdapter()
    emurpm.runMode = "idle"
    emurpm.forcedPtrMode = nil
    emurpm.adapterEnableOverrides = {}
    emurpm.previewBackup = nil
  end

  if emurpm.hasHookedAPI or emurpm.isActive then
    if onAPIPointerChange then
      onAPIPointerChange(nil)
    end

    if windows_ReadProcessMemory then
      setAPIPointer(1, windows_ReadProcessMemory)
      setAPIPointer(2, windows_WriteProcessMemory)
      setAPIPointer(3, windows_VirtualQueryEx)
    end
    emurpm.hasHookedAPI = false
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
  emurpm.effectivePtrMode = 0

  if emurpm.fastScanGuardTimer then
    emurpm.fastScanGuardTimer.Enabled = false
  end

  emurpm.syncCustomTypes(false)
  emurpm.setFastScanState(false)
  if emurpm.setAllScanExtState then emurpm.setAllScanExtState(false) end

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
  if emurpm.hasHookedAPI or emurpm.isActive then
    if onAPIPointerChange then
      onAPIPointerChange(nil)
    end

    if windows_ReadProcessMemory then
      setAPIPointer(1, windows_ReadProcessMemory)
      setAPIPointer(2, windows_WriteProcessMemory)
      setAPIPointer(3, windows_VirtualQueryEx)
    end
    emurpm.hasHookedAPI = false
  end

  local highestGlobal = emurpm.detectHighestGlobalSlot()
  if highestGlobal > emurpm.MAX_REGIONS then
    emurpm.setRegionCapacity(highestGlobal)
  end

  if frmEmuMemory then
    local prevPop = emurpm.isPopulatingForm
    emurpm.isPopulatingForm = true
    if EmuType3B     ~= nil and frmEmuMemory.cbType3B     then frmEmuMemory.cbType3B.Checked     = (EmuType3B == true);     EmuType3B     = nil end
    if EmuTypeBE2    ~= nil and frmEmuMemory.cbTypeBE2    then frmEmuMemory.cbTypeBE2.Checked    = (EmuTypeBE2 == true);    EmuTypeBE2    = nil end
    if EmuTypeBE3    ~= nil and frmEmuMemory.cbTypeBE3    then frmEmuMemory.cbTypeBE3.Checked    = (EmuTypeBE3 == true);    EmuTypeBE3    = nil end
    if EmuTypeBE4    ~= nil and frmEmuMemory.cbTypeBE4    then frmEmuMemory.cbTypeBE4.Checked    = (EmuTypeBE4 == true);    EmuTypeBE4    = nil end
    if EmuTypeFBE    ~= nil and frmEmuMemory.cbTypeFBE    then frmEmuMemory.cbTypeFBE.Checked    = (EmuTypeFBE == true);    EmuTypeFBE    = nil end
    if EmuTypeDBE    ~= nil and frmEmuMemory.cbTypeDBE    then frmEmuMemory.cbTypeDBE.Checked    = (EmuTypeDBE == true);    EmuTypeDBE    = nil end
    if EmuNoFastScan ~= nil and frmEmuMemory.cbNoFastScan then frmEmuMemory.cbNoFastScan.Checked = (EmuNoFastScan == true); EmuNoFastScan = nil end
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
  local ptr32Addr = getAddressSafe("EmuPtr32Mode", true)

  local ptrModeVal = 0
  if #validRegions > 0 then
    ptrModeVal = emurpm.resolveEffectivePtrMode(validRegions)
  end
  emurpm.effectivePtrMode = ptrModeVal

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
    emurpm.activeValidRegions = validRegions
    emurpm.syncVirtualModules()
    emurpm.setEmuPointer()
    if onAPIPointerChange then
      onAPIPointerChange(emurpm.setEmuPointer)
    end

    local noFast = (frmEmuMemory and frmEmuMemory.cbNoFastScan and frmEmuMemory.cbNoFastScan.Checked) or false
    emurpm.setFastScanState(noFast)
    local extAll = (frmEmuMemory and frmEmuMemory.cbExtAllScan and frmEmuMemory.cbExtAllScan.Checked)
                or (emurpm.settings and emurpm.settings.Value["ext_all_scan"] == "1")
    if emurpm.setAllScanExtState then
      emurpm.setAllScanExtState(extAll)
    end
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
    emurpm.activeValidRegions = {}
    emurpm.clearVirtualModules()
    if emurpm.fastScanGuardTimer then
      emurpm.fastScanGuardTimer.Enabled = false
    end
    emurpm.syncCustomTypes(false)
    emurpm.setFastScanState(false)
    if emurpm.setAllScanExtState then emurpm.setAllScanExtState(false) end
    if not (opts and opts.fromAdapter) then
      emurpm.runMode = "idle"
      emurpm.log(emurpm.T("log_no_valid_regions"))
    end
  end

  if emurpm.updatePtrModeComboDisplay then
    emurpm.updatePtrModeComboDisplay()
  end
  emurpm.updateStatusUI()
  emurpm.refreshCEViews()
end

return { VERSION = VERSION }