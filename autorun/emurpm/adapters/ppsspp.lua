-- EmuRPM Adapter: PPSSPP (PlayStation Portable, 32-bit MIPS Allegrex)
if not emurpm then return nil end

local adapter = {
  id       = "ppsspp",
  name     = "PPSSPP",
  version  = "2.2.1",
  priority = 50
}

local isValidPtr       = emurpm.isValidPtr
local withNativeMemory = emurpm.withNativeMemory
local regSym           = emurpm.regSym
local T                = emurpm.T
local TF               = emurpm.TF
local log              = emurpm.log

-- PSP 扫描配置 (32位 MIPS 小端对齐架构，保持 FastScan，显式指定 ptrMode = 2 启用镜像剥离)
local PpssppScanProfile = {
  type3B     = false,
  be2        = false,
  be3        = false,
  be4        = false,
  noFastScan = false,
  ptrMode    = 2
}

-- PSP 硬件固定虚拟地址与大小常量
local PSP_VIRT_SCRATCHPAD = 0x00010000
local PSP_SIZE_SCRATCHPAD = 0x00004000
local PSP_VIRT_VRAM       = 0x04000000
local PSP_VIRT_KERNEL_RAM = 0x08000000
local PSP_SIZE_KERNEL_RAM = 0x00800000
local PSP_VIRT_USER_RAM   = 0x08800000
local PSP_SIZE_USER_32M   = 0x01800000
local PSP_SIZE_USER_64M   = 0x03800000

local WM_USER_GET_BASE_POINTER = 0xB118

local function getUser32Export(name)
  if not getAddressSafe then return nil end
  local ok, addr = pcall(getAddressSafe, "user32." .. name, true)
  if ok and type(addr) == "number" and addr ~= 0 then return addr end
  return nil
end

local function findPpssppWindowForCurrentPid()
  local curPid = tonumber(getOpenedProcessID()) or 0
  if curPid == 0 then return 0 end

  local fnFind = getUser32Export("FindWindowExA")
  local fnGetPid = getUser32Export("GetWindowThreadProcessId")
  if fnFind and fnGetPid and executeCodeLocalEx and createMemoryStream
     and writeBytesLocal and writeIntegerLocal and readIntegerLocal then
    local okStream, ms = pcall(createMemoryStream)
    if not okStream or not ms then return 0 end
    local okFind, matched = pcall(function()
      ms.Size = 16
      writeBytesLocal(ms.Memory, { 0x50, 0x50, 0x53, 0x53, 0x50, 0x50, 0x57, 0x6E, 0x64, 0 })
      local outPid = ms.Memory + 12
      local previousHwnd = 0
      for _ = 1, 32 do
        local hwnd = tonumber(executeCodeLocalEx(fnFind, 0, previousHwnd, ms.Memory, 0)) or 0
        if hwnd == 0 then return 0 end
        writeIntegerLocal(outPid, 0)
        executeCodeLocalEx(fnGetPid, hwnd, outPid)
        if readIntegerLocal(outPid) == curPid then return hwnd end
        previousHwnd = hwnd
      end
      return 0
    end)
    pcall(function() ms.destroy() end)
    if okFind then return tonumber(matched) or 0 end
    return 0
  end

  if findWindow then return findWindow("PPSSPPWnd", nil) or 0 end
  return 0
end

local function sendPpssppMsgWithTimeout(hwnd, wParam, lParam)
  local fnTimeout = getUser32Export("SendMessageTimeoutW")
  if fnTimeout then
    if not (executeCodeLocalEx and createMemoryStream and writeBytesLocal and readIntegerLocal) then
      return nil
    end
    local okStream, resBuf = pcall(createMemoryStream)
    if not okStream or not resBuf then return nil end
    local okSend, value = pcall(function()
      resBuf.Size = 8
      writeBytesLocal(resBuf.Memory, { 0, 0, 0, 0, 0, 0, 0, 0 })
      local sent = executeCodeLocalEx(fnTimeout, hwnd, WM_USER_GET_BASE_POINTER,
        wParam, lParam, 0x0002, 200, resBuf.Memory)
      if type(sent) ~= "number" or sent == 0 then return nil end
      return readIntegerLocal(resBuf.Memory)
    end)
    pcall(function() resBuf.destroy() end)
    if okSend then return value end
    return nil
  end

  if sendMessage then
    local okSend, value = pcall(sendMessage, hwnd, WM_USER_GET_BASE_POINTER, wParam, lParam)
    if okSend then return value end
  end
  return nil
end

local ALL_SYMS = {
  "pPspMemoryBase", "PspArenaBase",
  "PspUserRAM", "PspUserRAMHost", "PspUserRAMSize",
  "CW", "CWBase",
  "PspKernelRAM", "PspKernelRAMHost",
  "PspScratchpad", "PspScratchpadHost",
  "PspVRAM", "PspVRAMHost",
  "GameRAM", "GameROM", "GameSRAM", "GameVRAM"
}

local state = {
  timer         = nil,
  isScanning    = false,
  lastPid       = 0,
  staticBasePtr = 0,
  lastArenaBase = 0,
  lastSig       = nil,
  lastTimerErr  = nil
}

local function clearSyms()
  for _, s in ipairs(ALL_SYMS) do
    pcall(unregisterSymbol, s)
  end
end

local function resetGameCache()
  state.lastArenaBase = 0
  state.lastSig       = nil
end

local function handleGameClosed()
  if state.lastSig ~= nil or state.lastArenaBase ~= 0 then
    resetGameCache()
    clearSyms()
    emurpm.onAdapterGameClosed(adapter)
    log(T("log_adapter_closed", adapter.name))
  end
end

local function queryBaseViaWindowMessage()
  local hwnd = findPpssppWindowForCurrentPid()
  if not hwnd or hwnd == 0 then return nil, false end

  if state.staticBasePtr == 0 then
    local ptrLo = sendPpssppMsgWithTimeout(hwnd, 0, 2)
    local ptrHi = sendPpssppMsgWithTimeout(hwnd, 0, 3)
    if ptrLo ~= nil and ptrHi ~= nil then
      local staticAddr = (ptrLo & 0xFFFFFFFF) | ((ptrHi & 0xFFFFFFFF) << 32)
      if isValidPtr(staticAddr, true) then
        state.staticBasePtr = staticAddr
      end
    end
  end

  if isValidPtr(state.staticBasePtr, true) then
    local baseFromPtr = readPointer(state.staticBasePtr)
    if isValidPtr(baseFromPtr, true) then
      return baseFromPtr, false
    elseif baseFromPtr == 0 then
      return nil, true
    end
  end

  local valLo = sendPpssppMsgWithTimeout(hwnd, 0, 0)
  local valHi = sendPpssppMsgWithTimeout(hwnd, 0, 1)
  if valLo ~= nil and valHi ~= nil then
    local baseVal = (valLo & 0xFFFFFFFF) | ((valHi & 0xFFFFFFFF) << 32)
    if isValidPtr(baseVal, true) then
      return baseVal, false
    end
  end

  return nil, false
end

local function verifyPspArenaAndSize(arenaBase, rwMap, skipTitle)
  if not isValidPtr(arenaBase, true) then return nil end

  local scratchHost = arenaBase + PSP_VIRT_SCRATCHPAD
  local vramHost    = arenaBase + PSP_VIRT_VRAM
  local kramHost    = arenaBase + PSP_VIRT_KERNEL_RAM
  local uramHost    = arenaBase + PSP_VIRT_USER_RAM

  local kProbe  = readQword(kramHost)
  local ebootQ1 = readQword(uramHost + 0x4000)
  local ebootQ2 = readQword(uramHost + 0x4100)
  local ebootQ3 = readQword(uramHost + 0x5000)
  local ebootQ4 = readQword(uramHost + 0x8000)
  local uramQ0  = readQword(uramHost)
  if not kProbe or not ebootQ1 then return nil end

  if ebootQ1 == 0 and (not ebootQ2 or ebootQ2 == 0) and (not ebootQ3 or ebootQ3 == 0) and (not uramQ0 or uramQ0 == 0) then
    return nil
  end

  local is64MbMode = false
  local extRamHost = arenaBase + 0x0A000000
  local extStartQ  = readQword(extRamHost)
  local extMidQ    = readQword(arenaBase + 0x0B000000)
  local extEndQ    = readQword(arenaBase + 0x0BFFFFF0)
  local extEbootQ1 = readQword(extRamHost + 0x804000)
  local extEbootQ2 = readQword(extRamHost + 0x804100)

  if extStartQ ~= nil and extMidQ ~= nil and extEndQ ~= nil and extEbootQ1 ~= nil then
    local extCommitted = true
    if rwMap then
      extCommitted = false
      for _, r in ipairs(rwMap) do
        if extRamHost >= r.BaseAddress and extRamHost < (r.BaseAddress + r.RegionSize) then
          extCommitted = true
          break
        end
      end
    end

    if extCommitted then
      local isMirror = (extEbootQ1 == ebootQ1 and extEbootQ2 == ebootQ2 and extStartQ == kProbe)
      if not isMirror then
        is64MbMode = true
      end
    end
  end

  local gameTitle = "PSP Game"
  if not skipTitle then
    pcall(function()
      if getWindowCaption then
        local hwnd = findPpssppWindowForCurrentPid()
        if hwnd and hwnd ~= 0 then
          local cap = getWindowCaption(hwnd)
          if cap and cap ~= "" then
            local sub = cap:match("%s+%-%s+(.+)$") or cap:match("%-%s*(.+)$")
            if sub and sub ~= "" then gameTitle = sub end
          end
        end
      end
    end)
  end

  local userRamSize = is64MbMode and PSP_SIZE_USER_64M or PSP_SIZE_USER_32M
  local totalMb     = is64MbMode and 64 or 32
  local sig         = string.format("%X|%X|%X|%X|%X|%X",
    arenaBase, userRamSize, ebootQ1 or 0, ebootQ2 or 0, ebootQ3 or 0, ebootQ4 or 0)

  return {
    arenaBase   = arenaBase,
    scratchHost = scratchHost,
    vramHost    = vramHost,
    kramHost    = kramHost,
    uramHost    = uramHost,
    userRamSize = userRamSize,
    totalMb     = totalMb,
    gameTitle   = gameTitle,
    sig         = sig
  }
end

local function scanPpssppMemory(forceResync)
  if (not forceResync) and state.lastSig ~= nil and isValidPtr(state.lastArenaBase, true) then
    local currentArena = state.lastArenaBase
    if isValidPtr(state.staticBasePtr, true) then
      local ptrVal = readPointer(state.staticBasePtr)
      if ptrVal and ptrVal == 0 then
        return "closed"
      elseif isValidPtr(ptrVal, true) then
        currentArena = ptrVal
      end
    end

    if currentArena == state.lastArenaBase then
      local fastCheck = verifyPspArenaAndSize(currentArena, nil, true)
      if fastCheck and fastCheck.sig == state.lastSig then
        return "unchanged"
      end
    end
  end

  local msgArena, isMenuIdle = queryBaseViaWindowMessage()
  if isMenuIdle then return "closed" end

  local arenaInfo = nil
  if isValidPtr(msgArena, true) then
    arenaInfo = verifyPspArenaAndSize(msgArena, nil)
    if (not arenaInfo) and readQword(msgArena + PSP_VIRT_KERNEL_RAM) ~= nil then
      return "closed"
    end
  end

  if not arenaInfo then
    local rawRegions = enumMemoryRegions()
    local rwRegions  = {}
    if rawRegions then
      for _, r in ipairs(rawRegions) do
        local st      = r.State or 0x1000
        local mType   = r.Type or 0x40000
        local prot    = r.Protect or 0
        local lowProt = prot & 0xFF
        local isGuard = (prot & 0x100) ~= 0

        if st == 0x1000 and (not isGuard)
           and (mType == 0x40000 or mType == 0x20000)
           and (lowProt == 0x04 or lowProt == 0x40)
           and r.RegionSize and r.RegionSize >= 0x4000 then
          rwRegions[#rwRegions + 1] = {
            BaseAddress = r.BaseAddress,
            RegionSize  = r.RegionSize,
            Type        = mType
          }
        end
      end
    end

    if #rwRegions > 0 then
      table.sort(rwRegions, function(a, b) return a.BaseAddress < b.BaseAddress end)

      local merged = {}
      for _, r in ipairs(rwRegions) do
        local prev = merged[#merged]
        if prev and prev.Type == r.Type and (prev.BaseAddress + prev.RegionSize == r.BaseAddress) then
          prev.RegionSize = prev.RegionSize + r.RegionSize
        else
          merged[#merged + 1] = {
            BaseAddress = r.BaseAddress,
            RegionSize  = r.RegionSize,
            Type        = r.Type
          }
        end
      end

      local regionStartSet = {}
      for _, r in ipairs(merged) do
        regionStartSet[r.BaseAddress] = r.RegionSize
      end

      for _, r in ipairs(merged) do
        if r.RegionSize >= 0x02000000 and r.RegionSize <= 0x08000000 and r.BaseAddress > PSP_VIRT_KERNEL_RAM then
          local candArena = r.BaseAddress - PSP_VIRT_KERNEL_RAM
          local hasScratch = (regionStartSet[candArena + PSP_VIRT_SCRATCHPAD] ~= nil)
          local hasVram    = (regionStartSet[candArena + PSP_VIRT_VRAM] ~= nil)
          if hasScratch and hasVram then
            arenaInfo = verifyPspArenaAndSize(candArena, merged)
            if arenaInfo then break end
          end
        end
      end
    end
  end

  if not arenaInfo then return "closed" end
  if (not forceResync) and arenaInfo.sig == state.lastSig then return "unchanged" end

  local emuRegions = {}
  local userMb     = arenaInfo.userRamSize // 0x100000

  emuRegions[#emuRegions + 1] = {
    note         = TF("note_psp_user", "PSP User RAM %dMB (PspUserRAM)", userMb),
    noteKey      = "note_psp_user",
    noteFallback = "PSP User RAM %dMB (PspUserRAM)",
    noteArgs     = { userMb },
    base         = arenaInfo.uramHost,
    addr         = PSP_VIRT_USER_RAM,
    size         = arenaInfo.userRamSize,
    enable       = true
  }
  emuRegions[#emuRegions + 1] = {
    note         = TF("note_psp_kernel", "PSP Kernel RAM 8MB (PspKernelRAM)"),
    noteKey      = "note_psp_kernel",
    noteFallback = "PSP Kernel RAM 8MB (PspKernelRAM)",
    base         = arenaInfo.kramHost,
    addr         = PSP_VIRT_KERNEL_RAM,
    size         = PSP_SIZE_KERNEL_RAM,
    enable       = false
  }
  emuRegions[#emuRegions + 1] = {
    note         = TF("note_psp_scratch", "PSP Scratchpad 16KB (PspScratchpad)"),
    noteKey      = "note_psp_scratch",
    noteFallback = "PSP Scratchpad 16KB (PspScratchpad)",
    base         = arenaInfo.scratchHost,
    addr         = PSP_VIRT_SCRATCHPAD,
    size         = PSP_SIZE_SCRATCHPAD,
    enable       = false
  }

  clearSyms()
  if isValidPtr(state.staticBasePtr, true) then
    regSym("pPspMemoryBase", state.staticBasePtr)
  end
  regSym("PspArenaBase",      arenaInfo.arenaBase)
  regSym("PspUserRAM",        PSP_VIRT_USER_RAM)
  regSym("PspUserRAMHost",    arenaInfo.uramHost)
  regSym("PspUserRAMSize",    arenaInfo.userRamSize)
  regSym("CW",                PSP_VIRT_USER_RAM)
  regSym("CWBase",            PSP_VIRT_USER_RAM)
  regSym("PspKernelRAM",      PSP_VIRT_KERNEL_RAM)
  regSym("PspKernelRAMHost",  arenaInfo.kramHost)
  regSym("PspScratchpad",     PSP_VIRT_SCRATCHPAD)
  regSym("PspScratchpadHost", arenaInfo.scratchHost)
  regSym("PspVRAM",           arenaInfo.vramHost)
  regSym("PspVRAMHost",       arenaInfo.vramHost)
  regSym("GameRAM",           PSP_VIRT_USER_RAM)
  regSym("GameROM",           PSP_VIRT_USER_RAM + 0x4000)
  regSym("GameSRAM",          PSP_VIRT_SCRATCHPAD)
  regSym("GameVRAM",          arenaInfo.vramHost)

  return "sync", emuRegions, arenaInfo.arenaBase, arenaInfo.sig, arenaInfo
end

function adapter.match(procKey, is64, modSet)
  return is64 and procKey:find("ppsspp", 1, true) ~= nil
end

function adapter.scanOnce(previewOnly)
  if state.isScanning then return 0 end

  local curPid = getOpenedProcessID()
  if curPid == 0 or (not targetIs64Bit()) then
    if not previewOnly then
      handleGameClosed()
      state.lastPid       = 0
      state.staticBasePtr = 0
    end
    return 0
  end
  if curPid ~= state.lastPid then
    if (not previewOnly) and state.lastPid ~= 0 then
      handleGameClosed()
      resetGameCache()
      state.staticBasePtr = 0
      state.lastPid       = 0
      return 0
    end
    resetGameCache()
    state.staticBasePtr = 0
    state.lastPid       = curPid
  end

  state.isScanning = true
  local ok, action, emuRegions, arenaBase, newSig, info = pcall(withNativeMemory, function()
    return scanPpssppMemory(previewOnly == true)
  end)
  state.isScanning = false

  if not ok then
    log(T("log_adapter_error", adapter.name, tostring(action)))
    return 0
  end

  if action == "sync" and info then
    if previewOnly then
      return emurpm.syncAdapterRegions(adapter, emuRegions, PpssppScanProfile, true)
    end

    local uramEnd = PSP_VIRT_USER_RAM + info.userRamSize
    log("==================================================================")
    log(string.format("[PPSSPP] Game: %s (%dMB Mode | ArenaBase = 0x%X)", info.gameTitle, info.totalMb, info.arenaBase))
    log(string.format("  ├─ Region 1 [UserRAM]    : Host=0x%X -> Virt=[0x08800000 - 0x%08X] (Size: 0x%X)",
      info.uramHost, uramEnd, info.userRamSize))
    log(string.format("  ├─ Region 2 [KernelRAM]  : Host=0x%X -> Virt=[0x08000000 - 0x08800000] (Size: 0x800000)",
      info.kramHost))
    log(string.format("  ├─ Region 3 [Scratchpad] : Host=0x%X -> Virt=[0x00010000 - 0x00014000] (Size: 0x4000)",
      info.scratchHost))
    log("  ├─ CWCheat Symbol [CW]   : CW = 0x08800000")
    log(T("log_syncing", #emuRegions, 1))
    log("==================================================================")

    local slots = emurpm.syncAdapterRegions(adapter, emuRegions, PpssppScanProfile, false)
    state.lastArenaBase = arenaBase
    state.lastSig       = newSig
    return slots
  elseif action == "closed" and (not previewOnly) then
    handleGameClosed()
  end

  return 0
end

function adapter.start()
  if getOpenedProcessID() == 0 or (not targetIs64Bit()) then
    error(T("log_adapter_require_64", adapter.name))
  end

  resetGameCache()
  state.lastPid = getOpenedProcessID()
  adapter.scanOnce(false)

  if state.lastSig == nil then
    log(T("log_adapter_started", adapter.name))
  end

  if state.timer then
    pcall(function() state.timer.Enabled = false; state.timer.destroy() end)
    state.timer = nil
  end
  state.timer = createTimer(getMainForm())
  state.timer.Interval = 1000
  state.timer.OnTimer = function()
    if emurpm.activeAdapter ~= adapter then
      adapter.pause()
      return
    end
    local ok, err = pcall(adapter.scanOnce, false)
    if not ok then
      local errStr = tostring(err)
      if state.lastTimerErr ~= errStr then
        state.lastTimerErr = errStr
        emurpm.log(string.format("[EmuRPM] %s timer error: %s", adapter.name, errStr))
      end
    else
      state.lastTimerErr = nil
    end
  end
end

function adapter.pause()
  if state.timer then
    pcall(function() state.timer.Enabled = false end)
  end
end

function adapter.stop()
  if state.timer then
    pcall(function()
      state.timer.Enabled = false
      state.timer.destroy()
    end)
    state.timer = nil
  end
  state.isScanning    = false
  state.lastTimerErr  = nil
  state.lastPid       = 0
  state.staticBasePtr = 0
  resetGameCache()
  clearSyms()
end

return adapter
