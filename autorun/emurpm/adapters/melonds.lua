-- EmuRPM Adapter: melonDS (Nintendo DS / DSi, 32-bit ARM9/ARM7)
if not emurpm then return nil end

local adapter = {
  id       = "melonds",
  name     = "melonDS",
  version  = "2.1.1",
  priority = 50
}

local isValidPtr       = emurpm.isValidPtr
local withNativeMemory = emurpm.withNativeMemory
local regSym           = emurpm.regSym
local T                = emurpm.T
local TF               = emurpm.TF
local log              = emurpm.log

-- NDS 扫描配置 (32位 ARM9 小端对齐架构，保持 FastScan，显式指定 ptrMode = 1)
local MelonScanProfile = {
  type3B     = false,
  be2        = false,
  be3        = false,
  be4        = false,
  noFastScan = false,
  ptrMode    = 1
}

-- melonDS 统一内存池 (MemoryTotalSize = 0x10DC000) 内置固定区域偏移常量
local MELON_POOL_TOTAL_SIZE = 0x10DC000
local MELON_OFF_MAIN_RAM    = 0x0000000
local MELON_OFF_SHARED_WRAM = 0x1000000
local MELON_OFF_ARM7_WRAM   = 0x1008000
local MELON_OFF_ARM9_DTCM   = 0x1018000

local NINTENDO_LOGO_QWORD1  = 0x21A29A6951AEFF24
local NINTENDO_LOGO_QWORD2  = 0xAD09E4840A82843D

local ALL_SYMS = {
  "NdsMemoryBase",
  "NdsMainRAM", "NdsMainRAMHost", "NdsMainRAMSize", "NdsHeader",
  "NdsSharedWRAM", "NdsSharedWRAMHost",
  "NdsARM7WRAM", "NdsARM7WRAMHost",
  "NdsDTCM", "NdsDTCMHost",
  "NdsCartROM",
  "GameRAM", "GameROM", "GameSRAM"
}

local state = {
  timer       = nil,
  isScanning  = false,
  lastPid     = 0,
  lastRamHost = 0,
  lastRamSize = 0,
  lastHdrAddr = 0,
  lastSig     = nil,
  lastTimerErr = nil,
  idleMisses  = 0,
  idleTick    = 0
}

local IDLE_BACKOFF_DIV = 4

local function isIdleState()
  return state.lastSig == nil
end

local function resetIdleBackoff()
  state.idleMisses = 0
  state.idleTick = 0
end

local function shouldSkipIdleScan(previewOnly)
  if (not previewOnly) and isIdleState() and state.idleMisses >= 2 then
    state.idleTick = state.idleTick + 1
    return (state.idleTick % IDLE_BACKOFF_DIV) ~= 0
  end
  return false
end

local function updateIdleBackoff(previewOnly, action, wasLocked)
  if previewOnly then return end
  if action == "sync" or action == "unchanged" or (action == "closed" and wasLocked) then
    resetIdleBackoff()
  elseif isIdleState() then
    state.idleMisses = state.idleMisses + 1
  end
end

local function clearSyms()
  for _, s in ipairs(ALL_SYMS) do
    pcall(unregisterSymbol, s)
  end
end

local function resetCache()
  state.lastRamHost = 0
  state.lastRamSize = 0
  state.lastHdrAddr = 0
  state.lastSig     = nil
end

local function handleGameClosed()
  if state.lastSig ~= nil or state.lastRamHost ~= 0 then
    resetCache()
    clearSyms()
    emurpm.onAdapterGameClosed(adapter)
    log(T("log_adapter_closed", adapter.name))
  end
end

local function checkNdsHeaderAt(hdrAddr)
  if not isValidPtr(hdrAddr, true) then return nil end

  local arm9Entry = readInteger(hdrAddr + 0x24)
  local arm9Ram   = readInteger(hdrAddr + 0x28)
  local arm9Size  = readInteger(hdrAddr + 0x2C)
  local arm7Entry = readInteger(hdrAddr + 0x34)
  local arm7Ram   = readInteger(hdrAddr + 0x38)
  local arm7Size  = readInteger(hdrAddr + 0x3C)

  if not arm9Entry or not arm9Ram or not arm9Size or not arm7Entry or not arm7Ram or not arm7Size then
    return nil
  end
  if arm9Entry < 0x02000000 or arm9Entry >= 0x023FFE00 then return nil end
  if arm9Ram   < 0x02000000 or arm9Ram   >= 0x023FFE00 then return nil end
  if arm9Size  <= 0 or arm9Size > 0x3FFE00 then return nil end

  local validArm7 = ((arm7Entry >= 0x02000000 and arm7Entry < 0x023FFE00)
                  or (arm7Entry >= 0x037F8000 and arm7Entry < 0x03810000))
                and (arm7Size > 0 and arm7Size <= 0x100000)
  if not validArm7 then return nil end

  local logo1 = readQword(hdrAddr + 0xC0)
  local logo2 = readQword(hdrAddr + 0xC8)
  local isStandardLogo = (logo1 == NINTENDO_LOGO_QWORD1 and logo2 == NINTENDO_LOGO_QWORD2)
  if not isStandardLogo then
    local crcPair = readInteger(hdrAddr + 0x15C)
    if not crcPair or (crcPair & 0xFFFF) ~= 0xCF56 then
      return nil
    end
  end

  local rawBytes = readBytes(hdrAddr, 0x18, true)
  local titleChars, codeChars = {}, {}
  if rawBytes then
    for i = 1, 12 do
      local b = rawBytes[i]
      if not b or b == 0 then break end
      if b >= 0x20 and b <= 0x7E then titleChars[#titleChars + 1] = string.char(b) end
    end
    for i = 13, 16 do
      local b = rawBytes[i]
      if b and b >= 0x20 and b <= 0x7E then codeChars[#codeChars + 1] = string.char(b) end
    end
  end

  local unitCode  = rawBytes and rawBytes[0x13] or 0
  local gameTitle = (#titleChars > 0) and table.concat(titleChars) or "NDS Game"
  local gameCode  = (#codeChars == 4) and table.concat(codeChars) or "NDS0"

  return {
    hdrAddr   = hdrAddr,
    arm9Entry = arm9Entry,
    arm9Ram   = arm9Ram,
    arm9Size  = arm9Size,
    unitCode  = unitCode,
    title     = gameTitle,
    code      = gameCode,
    sig       = string.format("%s:%X:%X", gameCode, arm9Entry, arm9Size)
  }
end

local function verifyMainRamOrigin(candRamBase, hdrInfo)
  if not isValidPtr(candRamBase, true) then return false end
  if readQword(candRamBase + 0xC0) == NINTENDO_LOGO_QWORD1 then
    return false
  end
  local entryOff   = hdrInfo.arm9Entry - 0x02000000
  local firstInstr = readInteger(candRamBase + entryOff)
  return firstInstr ~= nil and firstInstr ~= 0
end

local function scanMelonMemory(forceResync)
  if (not forceResync) and state.lastSig ~= nil and isValidPtr(state.lastRamHost, true) and isValidPtr(state.lastHdrAddr, true) then
    local hCheck = checkNdsHeaderAt(state.lastHdrAddr)
    if hCheck and verifyMainRamOrigin(state.lastRamHost, hCheck) then
      local curSig = string.format("%X|%X|%s", state.lastRamHost, state.lastRamSize, hCheck.sig)
      if curSig == state.lastSig then
        return "unchanged"
      end
    end
  end

  local rawRegions = enumMemoryRegions()
  if not rawRegions or #rawRegions == 0 then return "closed" end

  local largeRwRegions = {}
  for _, r in ipairs(rawRegions) do
    local st      = r.State or 0x1000
    local mType   = r.Type or 0x20000
    local prot    = r.Protect or 0
    local lowProt = prot & 0xFF
    local isGuard = (prot & 0x100) ~= 0

    if st == 0x1000 and (not isGuard)
       and (mType == 0x20000 or mType == 0x40000)
       and (lowProt == 0x04 or lowProt == 0x40)
       and r.RegionSize and r.RegionSize >= 0x400000 then
      largeRwRegions[#largeRwRegions + 1] = {
        BaseAddress = r.BaseAddress,
        RegionSize  = r.RegionSize,
        Type        = mType
      }
    end
  end

  if #largeRwRegions == 0 then return "closed" end

  table.sort(largeRwRegions, function(a, b)
    local aIsPool = (a.Type == 0x40000 and a.RegionSize == MELON_POOL_TOTAL_SIZE)
    local bIsPool = (b.Type == 0x40000 and b.RegionSize == MELON_POOL_TOTAL_SIZE)
    if aIsPool ~= bIsPool then return aIsPool end
    return a.BaseAddress < b.BaseAddress
  end)

  local foundMainRam     = nil
  local foundRamSize     = 0x400000
  local foundSpanSize    = 0
  local foundHdrInfo     = nil
  local foundCartRom     = nil
  local foundRomSize     = 0
  local foundIsExactPool = false
  local hasUnifiedPool   = false

  local heapHdrOffsets = { 0x0, 0x10, 0x20, 0x30, 0x40, 0x80 }

  for _, r in ipairs(largeRwRegions) do
    for _, hOff in ipairs(heapHdrOffsets) do
      local base      = r.BaseAddress + hOff
      local availSpan = r.RegionSize - hOff
      if availSpan >= 0x400000 then
        if not foundCartRom then
          local romHdr = checkNdsHeaderAt(base)
          if romHdr then
            foundCartRom = base
            foundRomSize = availSpan
          end
        end

        if not foundMainRam then
          local ndsHdr = checkNdsHeaderAt(base + 0x3FFE00)
          if ndsHdr and verifyMainRamOrigin(base, ndsHdr) then
            foundMainRam     = base
            foundHdrInfo     = ndsHdr
            foundSpanSize    = availSpan
            foundIsExactPool = (r.Type == 0x40000 and r.RegionSize == MELON_POOL_TOTAL_SIZE and hOff == 0)
            local dsiHdr = (availSpan >= 0x1000000 and ndsHdr.unitCode > 0) and checkNdsHeaderAt(base + 0xFFFE00) or nil
            if dsiHdr then
              foundRamSize = 0x1000000
              foundHdrInfo = dsiHdr
            else
              foundRamSize = 0x400000
            end
          end
        end

        if not foundMainRam and availSpan >= 0x1000000 then
          local dsiHdr = checkNdsHeaderAt(base + 0xFFFE00)
          if dsiHdr and verifyMainRamOrigin(base, dsiHdr) then
            foundMainRam     = base
            foundHdrInfo     = dsiHdr
            foundSpanSize    = availSpan
            foundRamSize     = 0x1000000
            foundIsExactPool = (r.Type == 0x40000 and r.RegionSize == MELON_POOL_TOTAL_SIZE and hOff == 0)
          end
        end
      end
    end
  end

  if not foundMainRam then
    for _, r in ipairs(largeRwRegions) do
      if r.RegionSize >= 0x1000000 and r.RegionSize <= 0x4000000 then
        local maxScanOff = r.RegionSize - 0x400000
        for pageOff = 0, maxScanOff, 0x1000 do
          local candBase  = r.BaseAddress + pageOff
          local availSpan = r.RegionSize - pageOff
          local ndsHdr = checkNdsHeaderAt(candBase + 0x3FFE00)
          if ndsHdr and verifyMainRamOrigin(candBase, ndsHdr) then
            foundMainRam     = candBase
            foundHdrInfo     = ndsHdr
            foundSpanSize    = availSpan
            foundIsExactPool = false
            local dsiHdr = (availSpan >= 0x1000000 and ndsHdr.unitCode > 0) and checkNdsHeaderAt(candBase + 0xFFFE00) or nil
            if dsiHdr then
              foundRamSize = 0x1000000
              foundHdrInfo = dsiHdr
            else
              foundRamSize = 0x400000
            end
            break
          elseif availSpan >= 0x1000000 then
            local dsiHdr = checkNdsHeaderAt(candBase + 0xFFFE00)
            if dsiHdr and verifyMainRamOrigin(candBase, dsiHdr) then
              foundMainRam     = candBase
              foundHdrInfo     = dsiHdr
              foundSpanSize    = availSpan
              foundRamSize     = 0x1000000
              foundIsExactPool = false
              break
            end
          end
        end
      end
      if foundMainRam then break end
    end
  end

  if not foundMainRam or not foundHdrInfo then return "closed" end

  if foundIsExactPool then
    hasUnifiedPool = true
  else
    for _, r in ipairs(largeRwRegions) do
      if r.Type == 0x40000 and r.RegionSize == MELON_POOL_TOTAL_SIZE and r.BaseAddress ~= foundMainRam then
        local hdrOff  = (foundRamSize == 0x1000000) and 0xFFFE00 or 0x3FFE00
        local poolHdr = checkNdsHeaderAt(r.BaseAddress + hdrOff)
                     or checkNdsHeaderAt(r.BaseAddress + 0x3FFE00)
        if poolHdr and verifyMainRamOrigin(r.BaseAddress, poolHdr) then
          foundMainRam   = r.BaseAddress
          foundHdrInfo   = poolHdr
          foundSpanSize  = r.RegionSize
          hasUnifiedPool = true
          break
        end
      end
    end
  end

  local newSig = string.format("%X|%X|%s", foundMainRam, foundRamSize, foundHdrInfo.sig)
  if (not forceResync) and newSig == state.lastSig then
    return "unchanged"
  end

  local emuRegions = {}
  local modeNoteKey, modeNoteFallback = (foundRamSize == 0x1000000)
    and "note_nds_main_16m" or "note_nds_main_4m",
    (foundRamSize == 0x1000000) and "DSi Main RAM 16MB (NdsMainRAM)" or "NDS Main RAM 4MB (NdsMainRAM)"
  local modeLabel = TF(modeNoteKey, modeNoteFallback)
  local dtcmVirt   = (foundRamSize == 0x1000000) and 0x0B000000 or 0x027E0000

  emuRegions[#emuRegions + 1] = {
    note         = modeLabel,
    noteKey      = modeNoteKey,
    noteFallback = modeNoteFallback,
    base         = foundMainRam + MELON_OFF_MAIN_RAM,
    addr         = 0x02000000,
    size         = foundRamSize,
    enable       = true
  }

  local swramHost, arm7Host, dtcmHost = nil, nil, nil
  if hasUnifiedPool then
    swramHost = foundMainRam + MELON_OFF_SHARED_WRAM
    arm7Host  = foundMainRam + MELON_OFF_ARM7_WRAM
    dtcmHost  = foundMainRam + MELON_OFF_ARM9_DTCM

    emuRegions[#emuRegions + 1] = {
      note         = TF("note_nds_swram", "NDS Shared WRAM 32KB (NdsSharedWRAM)"),
      noteKey      = "note_nds_swram",
      noteFallback = "NDS Shared WRAM 32KB (NdsSharedWRAM)",
      base         = swramHost,
      addr         = 0x03000000,
      size         = 0x8000,
      enable       = false
    }
    emuRegions[#emuRegions + 1] = {
      note         = TF("note_nds_arm7", "NDS ARM7 WRAM 64KB (NdsARM7WRAM)"),
      noteKey      = "note_nds_arm7",
      noteFallback = "NDS ARM7 WRAM 64KB (NdsARM7WRAM)",
      base         = arm7Host,
      addr         = 0x03800000,
      size         = 0x10000,
      enable       = false
    }
    emuRegions[#emuRegions + 1] = {
      note         = TF("note_nds_dtcm", "NDS ARM9 DTCM 16KB (NdsDTCM)"),
      noteKey      = "note_nds_dtcm",
      noteFallback = "NDS ARM9 DTCM 16KB (NdsDTCM)",
      base         = dtcmHost,
      addr         = dtcmVirt,
      size         = 0x4000,
      enable       = false
    }
  end

  if foundCartRom and foundCartRom ~= foundMainRam then
    emuRegions[#emuRegions + 1] = {
      note         = TF("note_nds_rom", "NDS Cart ROM (NdsCartROM)"),
      noteKey      = "note_nds_rom",
      noteFallback = "NDS Cart ROM (NdsCartROM)",
      base         = foundCartRom,
      addr         = 0x08000000,
      size         = foundRomSize,
      enable       = false
    }
  end

  clearSyms()
  regSym("NdsMemoryBase",  foundMainRam)
  regSym("NdsMainRAM",     0x02000000)
  regSym("NdsMainRAMHost", foundMainRam)
  regSym("NdsMainRAMSize", foundRamSize)
  regSym("NdsHeader",      0x02000000 + (foundHdrInfo.hdrAddr - foundMainRam))
  regSym("GameRAM",        0x02000000)

  if hasUnifiedPool then
    regSym("NdsSharedWRAM",     0x03000000)
    regSym("NdsSharedWRAMHost", swramHost)
    regSym("NdsARM7WRAM",       0x03800000)
    regSym("NdsARM7WRAMHost",   arm7Host)
    regSym("NdsDTCM",           dtcmVirt)
    regSym("NdsDTCMHost",       dtcmHost)
  end

  if foundCartRom then
    regSym("NdsCartROM", foundCartRom)
    regSym("GameROM",    foundCartRom)
  else
    regSym("GameROM",    0x02000000)
  end

  local summaryInfo = {
    ramHost   = foundMainRam,
    ramSize   = foundRamSize,
    spanSize  = foundSpanSize,
    isPool    = hasUnifiedPool,
    swramHost = swramHost,
    arm7Host  = arm7Host,
    dtcmHost  = dtcmHost,
    dtcmVirt  = dtcmVirt,
    title     = foundHdrInfo.title,
    code      = foundHdrInfo.code,
    arm9Ent   = foundHdrInfo.arm9Entry,
    cartRom   = foundCartRom
  }

  return "sync", emuRegions, foundMainRam, foundHdrInfo.hdrAddr, newSig, summaryInfo
end

function adapter.match(procKey, is64, modSet)
  return is64 and procKey:find("melonds", 1, true) ~= nil
end

function adapter.scanOnce(previewOnly)
  if state.isScanning then return 0 end

  local curPid = getOpenedProcessID()
  if curPid == 0 or (not targetIs64Bit()) then
    if not previewOnly then
      local wasLocked = state.lastSig ~= nil
      handleGameClosed()
      state.lastPid = 0
      updateIdleBackoff(false, wasLocked and "closed" or nil, wasLocked)
    end
    return 0
  end
  if curPid ~= state.lastPid then
    if (not previewOnly) and state.lastPid ~= 0 then
      handleGameClosed()
      resetCache()
      state.lastPid = 0
      resetIdleBackoff()
      return 0
    end
    resetCache()
    state.lastPid = curPid
    if not previewOnly then resetIdleBackoff() end
  end

  if shouldSkipIdleScan(previewOnly) then return 0 end

  local wasLocked = state.lastSig ~= nil
  state.isScanning = true
  local ok, action, emuRegions, ramHost, hdrAddr, newSig, info = pcall(withNativeMemory, function()
    return scanMelonMemory(previewOnly == true)
  end)
  state.isScanning = false
  updateIdleBackoff(previewOnly, ok and action or nil, wasLocked)

  if not ok then
    log(T("log_adapter_error", adapter.name, tostring(action)))
    return 0
  end

  if action == "sync" and info then
    if previewOnly then
      return emurpm.syncAdapterRegions(adapter, emuRegions, MelonScanProfile, true)
    end

    log("==================================================================")
    log(string.format("[melonDS] Game: %s [%s] (ARM9 Entry = 0x%08X)", info.title, info.code, info.arm9Ent))
    log(string.format("  ├─ Region 1 [MainRAM]    : Host=0x%X -> Virt=[0x02000000 - 0x%08X] (Size: 0x%X)",
      info.ramHost, 0x02000000 + info.ramSize, info.ramSize))
    if info.isPool then
      log(string.format("  ├─ Region 2 [SharedWRAM] : Host=0x%X -> Virt=[0x03000000 - 0x03008000] (Size: 0x8000)", info.swramHost))
      log(string.format("  ├─ Region 3 [ARM7WRAM]   : Host=0x%X -> Virt=[0x03800000 - 0x03810000] (Size: 0x10000)", info.arm7Host))
      log(string.format("  ├─ Region 4 [ARM9 DTCM]  : Host=0x%X -> Virt=[0x%08X - 0x%08X] (Size: 0x4000)",
        info.dtcmHost, info.dtcmVirt, info.dtcmVirt + 0x4000))
    end
    if info.cartRom then
      log(string.format("  ├─ Region %d [CartROM]    : Host=0x%X (Standby)", #emuRegions, info.cartRom))
    end
    log(T("log_syncing", #emuRegions, 1))
    log("==================================================================")

    local slots = emurpm.syncAdapterRegions(adapter, emuRegions, MelonScanProfile, false)
    state.lastRamHost = ramHost
    state.lastRamSize = info.ramSize
    state.lastHdrAddr = hdrAddr
    state.lastSig     = newSig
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

  resetCache()
  resetIdleBackoff()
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
  state.isScanning = false
  state.lastTimerErr = nil
  resetIdleBackoff()
  state.lastPid    = 0
  resetCache()
  clearSyms()
end

return adapter