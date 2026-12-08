-- EmuRPM Adapter: Snes9x (Super Nintendo / SFC, 64-bit & 32-bit, SA-1 / SuperFX / CX4 / OBC1)
if not emurpm then return nil end

local adapter = {
  id       = "snes9x",
  name     = "Snes9x",
  version  = "2.1.0",
  priority = 50
}

local isValidPtr       = emurpm.isValidPtr
local alignUp          = emurpm.alignUp
local readU32FromBytes = emurpm.readU32FromBytes
local withNativeMemory = emurpm.withNativeMemory
local regSym           = emurpm.regSym
local T                = emurpm.T
local TF               = emurpm.TF
local log              = emurpm.log

-- SFC 扫描配置 (16位 65C816 小端紧排架构：开 3 Bytes、关 FastScan、显式关闭 ptrMode = 0)
local Snes9xScanProfile = {
  type3B     = true,
  be2        = false,
  be3        = false,
  be4        = false,
  noFastScan = true,
  ptrMode    = 0
}

local ALL_SYMS = {
  "Snes9xMapBase",
  "SnesWRAM", "SnesWRAMHost", "SnesWRAMSize",
  "SnesBWRAM", "SnesBWRAMHost", "SnesBWRAMSize",
  "SnesFxRAM", "SnesFxRAMHost", "SnesFxRAMSize",
  "SnesSRAM", "SnesSRAMHost", "SnesSRAMSize",
  "SnesCoprocRAM", "SnesCoprocRAMHost",
  "SnesROM", "SnesROMHost", "SnesROMSize",
  "SnesVRAM", "SnesVRAMHost",
  "GameRAM", "GameROM", "GameSRAM", "GameVRAM"
}

local state = {
  timer      = nil,
  isScanning = false,
  lastPid    = 0,
  mapBase    = 0,
  lastSig    = nil,
  lastTimerErr = nil,
  idleMisses = 0,
  idleTick   = 0
}

local IDLE_BACKOFF_DIV = 4

local function isIdleState()
  return state.mapBase == 0 or state.lastSig == nil
end

local function wasGameLocked()
  return state.mapBase ~= 0 and state.lastSig ~= nil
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

local function getPtrWidth()
  return targetIs64Bit() and 8 or 4
end

local function readTargetPtr(addr)
  if targetIs64Bit() then
    return readQword(addr)
  else
    return readInteger(addr)
  end
end

local function readPtrFromBytes(b, idx, ptrSize)
  if ptrSize == 8 then
    return readU32FromBytes(b, idx) + readU32FromBytes(b, idx + 4) * 0x100000000
  else
    return readU32FromBytes(b, idx)
  end
end

local function clearSyms()
  for _, s in ipairs(ALL_SYMS) do
    pcall(unregisterSymbol, s)
  end
end

local function handleGameClosed()
  if state.lastSig ~= nil then
    state.lastSig = nil
    clearSyms()
    emurpm.onAdapterGameClosed(adapter)
    log(T("log_adapter_closed", adapter.name))
  end
end

local function verifyMapCandidate(candMap, ptrSize)
  if not isValidPtr(candMap) or (candMap % ptrSize) ~= 0 then return nil end

  local wramPtr = readTargetPtr(candMap + 0x7E0 * ptrSize)
  if not isValidPtr(wramPtr) then return nil end

  if readTargetPtr(candMap) ~= wramPtr then return nil end
  if readTargetPtr(candMap + ptrSize) ~= wramPtr then return nil end
  local m2 = readTargetPtr(candMap + 2 * ptrSize)
  local m4 = readTargetPtr(candMap + 4 * ptrSize)
  if (not m2) or m2 >= 0x100 or (not m4) or m4 >= 0x100 then return nil end

  -- 区分 Map 与 WriteMap：Map[0x00F] 必为合法 ROM 指针，且紧邻其后的 WriteMap[0x7E0/0x7F0] 匹配 P / P+0x10000
  local m00F = readTargetPtr(candMap + 0x00F * ptrSize)
  if not isValidPtr(m00F) then return nil end

  local runBytes = readBytes(candMap + 0x7E0 * ptrSize, 32 * ptrSize, true)
  if not runBytes or #runBytes < 32 * ptrSize then return nil end
  local wramHi = wramPtr + 0x10000
  for i = 0, 15 do
    if readPtrFromBytes(runBytes, i * ptrSize + 1, ptrSize) ~= wramPtr then return nil end
    if readPtrFromBytes(runBytes, (16 + i) * ptrSize + 1, ptrSize) ~= wramHi then return nil end
  end

  local writeMapBase = candMap + 4096 * ptrSize
  if readTargetPtr(writeMapBase + 0x7E0 * ptrSize) ~= wramPtr then return nil end
  if readTargetPtr(writeMapBase + 0x7F0 * ptrSize) ~= wramHi then return nil end

  return wramPtr
end

local function scanRegionForMapBase(baseAddr, regionSize, ptrSize)
  local mapBytes  = 4096 * ptrSize
  local minOff7E0 = 0x7E0 * ptrSize
  if regionSize < mapBytes * 2 then return nil end

  local chunkSize = 0x40000
  local overlap   = 0x200
  local stride    = 8 * ptrSize
  local cur       = baseAddr
  local endAddr   = baseAddr + regionSize

  while cur < endAddr do
    local toRead = math.min(chunkSize, endAddr - cur)
    if toRead < 24 * ptrSize then break end

    local b = readBytes(cur, toRead, true)
    if b and #b >= 24 * ptrSize then
      local limit = #b - 24 * ptrSize + 1
      local off   = 1
      while off <= limit do
        local v0 = readPtrFromBytes(b, off, ptrSize)
        if isValidPtr(v0) then
          local v8 = readPtrFromBytes(b, off + 8 * ptrSize, ptrSize)
          if v8 == v0 then
            local v16 = readPtrFromBytes(b, off + 16 * ptrSize, ptrSize)
            if v16 == v0 + 0x10000 then
              local startOff = off
              for _ = 1, 7 do
                local prevOff = startOff - ptrSize
                if prevOff >= 1 and readPtrFromBytes(b, prevOff, ptrSize) == v0 then
                  startOff = prevOff
                else
                  break
                end
              end
              local addr7E0 = cur + (startOff - 1)
              local candMap = addr7E0 - minOff7E0
              if candMap >= baseAddr and (candMap + mapBytes * 2) <= endAddr then
                if verifyMapCandidate(candMap, ptrSize) then
                  return candMap
                end
              end
            end
          end
        end
        off = off + stride
      end
    end

    if cur + toRead >= endAddr then break end
    cur = cur + toRead - overlap
  end

  return nil
end

local function findSnes9xMapBase(ptrSize)
  local rawRegions = enumMemoryRegions()
  if not rawRegions or #rawRegions == 0 then return nil end

  local priorityMods = {}
  pcall(function()
    local mods = enumModules()
    if mods then
      for idx, m in ipairs(mods) do
        if m.Address and m.Size and m.Size > 0 then
          local nameLower = (m.Name or ""):lower()
          if idx == 1 or nameLower:find("snes9x", 1, true) then
            priorityMods[#priorityMods + 1] = { startAddr = m.Address, endAddr = m.Address + m.Size }
          end
        end
      end
    end
  end)

  local function inRanges(addr, ranges)
    for _, mr in ipairs(ranges) do
      if addr >= mr.startAddr and addr < mr.endAddr then return true end
    end
    return false
  end

  local pass1, pass2, pass3 = {}, {}, {}
  local minMapRegion = 4096 * ptrSize * 2

  for _, r in ipairs(rawRegions) do
    local st  = r.State or 0
    local tp  = r.Type or 0
    local pr  = (r.Protect or 0) & 0xFF
    local isG = ((r.Protect or 0) & 0x100) ~= 0
    local sz  = r.RegionSize or 0

    if st == 0x1000 and (not isG) and (pr == 0x04 or pr == 0x08 or pr == 0x40 or pr == 0x80) and sz >= minMapRegion then
      if tp == 0x1000000 then
        if inRanges(r.BaseAddress, priorityMods) then
          pass1[#pass1 + 1] = r
        else
          pass2[#pass2 + 1] = r
        end
      elseif tp == 0x20000 and sz <= 0x10000000 then
        pass3[#pass3 + 1] = r
      end
    end
  end

  local passList = (#pass1 > 0) and { pass1, pass2 } or { pass1, pass2, pass3 }
  for pIdx, list in ipairs(passList) do
    local scannedPrivate = 0
    for _, r in ipairs(list) do
      if pIdx == 3 then
        if scannedPrivate >= 0x2000000 then break end
        scannedPrivate = scannedPrivate + (r.RegionSize or 0)
      end
      local found = scanRegionForMapBase(r.BaseAddress, r.RegionSize, ptrSize)
      if found then return found end
    end
  end

  return nil
end

local function parseSnesHeaderAt(hdrAddr)
  local b = readBytes(hdrAddr, 0x20, true)
  if not b or #b < 0x20 then return nil end

  local chars   = {}
  local nonZero = false
  for i = 1, 21 do
    local c = b[i]
    if c ~= 0 then nonZero = true end
    chars[#chars + 1] = (c >= 0x20 and c <= 0x7E) and string.char(c) or " "
  end

  local title = table.concat(chars):match("^%s*(.-)%s*$")
  if title == "" then title = "SNES Game" end

  local mapMode      = b[0x16] or 0
  local romType      = b[0x17] or 0
  local romSizeCode  = b[0x18] or 0
  local sramSizeCode = b[0x19] or 0
  local makerCode    = b[0x1B] or 0
  local checksumComp = (b[0x1D] or 0) + (b[0x1E] or 0) * 0x100
  local checksum     = (b[0x1F] or 0) + (b[0x20] or 0) * 0x100

  local extRamSizeCode = 0
  if makerCode == 0x33 then
    local extB = readBytes(hdrAddr - 3, 1, true)
    if extB and extB[1] then extRamSizeCode = extB[1] end
  end

  if (not nonZero) and checksum == 0 and checksumComp == 0 and romSizeCode == 0 then
    return nil
  end

  return {
    title          = title,
    mapMode        = mapMode,
    romType        = romType,
    romSizeCode    = romSizeCode,
    sramSizeCode   = sramSizeCode,
    extRamSizeCode = extRamSizeCode,
    checksumComp   = checksumComp,
    checksum       = checksum
  }
end

local function extractSnesBuffers(mapBase, wramPtr, hdrInfo, ptrSize)
  local romPtr, romAllocSize   = nil, nil
  local sramPtr, sramAllocSize = nil, nil
  local vramPtr                = nil
  local c4RamPtr, obc1RamPtr   = nil, nil

  local auxStart    = mapBase - 6 * ptrSize
  local auxScanBase = mapBase - 16 * ptrSize
  if isValidPtr(auxScanBase) then
    local auxPtrs = {}
    for i = 0, 15 do
      local p = readTargetPtr(auxScanBase + i * ptrSize)
      if isValidPtr(p) then auxPtrs[#auxPtrs + 1] = p end
    end
    for _, pFill in ipairs(auxPtrs) do
      for _, pOther in ipairs(auxPtrs) do
        if pOther == pFill + 0x418000 then
          c4RamPtr = pOther
        elseif pOther == pFill + 0x408000 then
          obc1RamPtr = pOther
        end
      end
      if c4RamPtr or obc1RamPtr then break end
    end
  end

  local isInlineLayout = (mapBase > wramPtr) and ((mapBase - wramPtr) > 0x20000) and ((mapBase - wramPtr) <= 0x80000)

  if isInlineLayout then
    local scanStart     = alignUp(wramPtr + 0x20000, ptrSize)
    local scanEnd       = auxStart - 4 * ptrSize
    local sramScanStart = scanStart

    local a = scanStart
    while a <= scanEnd do
      local vBeg = readTargetPtr(a)
      if isValidPtr(vBeg) then
        local vEnd = readTargetPtr(a + ptrSize)
        local vCap = readTargetPtr(a + 2 * ptrSize)
        local pRom = readTargetPtr(a + 3 * ptrSize)
        if vEnd and vCap and pRom and vEnd > vBeg and vCap >= vEnd then
          local vecLen = vEnd - vBeg
          if vecLen >= 0x48000 and vecLen <= 0x4000000 and pRom == (vBeg + 0x8000) then
            romPtr        = pRom
            romAllocSize  = vecLen - 0x8000
            sramScanStart = a + 4 * ptrSize
            break
          end
        end
      end
      a = a + ptrSize
    end

    local bAddr         = sramScanStart
    local afterSramAddr = nil
    while bAddr <= scanEnd do
      local sBeg = readTargetPtr(bAddr)
      if isValidPtr(sBeg) then
        local sEnd  = readTargetPtr(bAddr + ptrSize)
        local sCap  = readTargetPtr(bAddr + 2 * ptrSize)
        local pSram = readTargetPtr(bAddr + 3 * ptrSize)
        if sEnd and sCap and pSram and sEnd > sBeg and sCap >= sEnd then
          local sLen = sEnd - sBeg
          if sLen >= 0x20000 and sLen <= 0x200000 and pSram == sBeg then
            sramPtr       = pSram
            sramAllocSize = sLen
            afterSramAddr = bAddr + 4 * ptrSize
            break
          end
        end
      end
      bAddr = bAddr + ptrSize
    end

    local candVram = auxStart - 0x10000
    if afterSramAddr and candVram >= afterSramAddr and (candVram - afterSramAddr) <= 0x40 then
      vramPtr = candVram
    elseif (not afterSramAddr) and candVram >= scanStart then
      vramPtr = candVram
    end
  end

  if not romPtr then
    local mmLow = hdrInfo.mapMode & 0x0F
    if mmLow == 1 or mmLow == 5 then
      local mC00 = readTargetPtr(mapBase + 0xC00 * ptrSize)
      if isValidPtr(mC00) then romPtr = mC00 end
    end
    if not romPtr then
      local m008 = readTargetPtr(mapBase + 0x008 * ptrSize)
      if isValidPtr(m008) then
        romPtr = (mmLow == 1 or mmLow == 5) and m008 or (m008 + 0x8000)
      end
    end
  end

  if (not sramPtr) or (not vramPtr) then
    local oldStart = mapBase - 0x200
    local oldEnd   = auxStart - 4 * ptrSize
    if isValidPtr(oldStart) and oldEnd >= oldStart then
      local p = oldStart
      while p <= oldEnd do
        if readTargetPtr(p) == wramPtr and romPtr and readTargetPtr(p + ptrSize) == romPtr then
          local candV = readTargetPtr(p + 2 * ptrSize)
          local candS = readTargetPtr(p + 3 * ptrSize)
          if isValidPtr(candV) and isValidPtr(candS) and candV ~= candS then
            if not vramPtr then vramPtr = candV end
            if not sramPtr then sramPtr = candS end
            break
          end
        end
        p = p + ptrSize
      end
    end
  end

  return romPtr, romAllocSize, sramPtr, sramAllocSize, vramPtr, c4RamPtr, obc1RamPtr
end

local function scanSnes9xMemory(forceResync)
  local ptrSize = getPtrWidth()

  if state.mapBase ~= 0 then
    if readTargetPtr(state.mapBase) == nil then
      state.mapBase = 0
    end
  end

  if state.mapBase == 0 then
    local foundMap = findSnes9xMapBase(ptrSize)
    if not foundMap then return "closed" end
    state.mapBase = foundMap
  end

  local wramPtr = readTargetPtr(state.mapBase + 0x7E0 * ptrSize)
  local m00F    = readTargetPtr(state.mapBase + 0x00F * ptrSize)
  if (not isValidPtr(wramPtr)) or (not isValidPtr(m00F)) then
    return "closed"
  end

  local hdrAddr = m00F + 0xFFC0
  local hdrInfo = parseSnesHeaderAt(hdrAddr)
  if not hdrInfo then return "closed" end

  local romPtr, romAllocSize, sramPtr, sramAllocSize, vramPtr, c4RamPtr, obc1RamPtr =
    extractSnesBuffers(state.mapBase, wramPtr, hdrInfo, ptrSize)

  local rt        = hdrInfo.romType
  local isSA1     = (rt == 0x32 or rt == 0x34 or rt == 0x35)
  local isSuperFX = (rt == 0x13 or rt == 0x14 or rt == 0x15 or rt == 0x1A)
  local isCX4     = (rt == 0xF3)
  local isOBC1    = (rt == 0x25)
  local chipTag   = isSA1 and "SA-1" or (isSuperFX and "SuperFX" or (isCX4 and "CX4" or (isOBC1 and "OBC1" or "Standard")))

  local romSize = 0
  if isValidPtr(romPtr) then
    if hdrInfo.romSizeCode >= 7 and hdrInfo.romSizeCode <= 14 then
      romSize = 1024 << hdrInfo.romSizeCode
    elseif romAllocSize and romAllocSize > 0 then
      romSize = romAllocSize
    else
      romSize = 0x400000
    end
    if romAllocSize and romAllocSize > 0 and romSize > romAllocSize then
      romSize = romAllocSize
    end
  end

  local stdSramSize = (hdrInfo.sramSizeCode >= 1 and hdrInfo.sramSizeCode <= 9) and (1024 << hdrInfo.sramSizeCode) or 0
  local extRamSize  = (hdrInfo.extRamSizeCode >= 1 and hdrInfo.extRamSizeCode <= 9) and (1024 << hdrInfo.extRamSizeCode) or 0
  local effSramSize = 0

  if isValidPtr(sramPtr) then
    if isSA1 then
      effSramSize = math.max(stdSramSize, extRamSize)
      if effSramSize == 0 then effSramSize = 0x40000 end
      if sramAllocSize and effSramSize > sramAllocSize then effSramSize = sramAllocSize end
      if effSramSize > 0x100000 then effSramSize = 0x100000 end
    elseif isSuperFX then
      effSramSize = math.max(stdSramSize, extRamSize)
      if effSramSize == 0 then effSramSize = 0x20000 end
      if sramAllocSize and effSramSize > sramAllocSize then effSramSize = sramAllocSize end
      if effSramSize > 0x80000 then effSramSize = 0x80000 end
    else
      effSramSize = stdSramSize
      if sramAllocSize and effSramSize > sramAllocSize then effSramSize = sramAllocSize end
      if effSramSize > 0x80000 then effSramSize = 0x80000 end
    end
  end

  local rQ1 = isValidPtr(romPtr) and (readQword(romPtr) or 0) or 0
  local rQ2 = isValidPtr(romPtr) and (readQword(romPtr + 0x1000) or 0) or 0
  local rQ3 = isValidPtr(romPtr) and (readQword(romPtr + 0x4000) or 0) or 0
  local rQ4 = readQword(hdrAddr) or 0
  local newSig = string.format("%X|%X|%X|%s|%X|%X|%s|%04X:%04X|%X:%X:%X:%X",
    wramPtr, romPtr or 0, sramPtr or 0, chipTag, romSize, effSramSize,
    hdrInfo.title, hdrInfo.checksumComp, hdrInfo.checksum, rQ1, rQ2, rQ3, rQ4)

  if (not forceResync) and newSig == state.lastSig then
    return "unchanged"
  end

  local emuRegions = {}
  emuRegions[#emuRegions + 1] = {
    note         = TF("note_snes_wram", "SNES WRAM 128KB (SnesWRAM)"),
    noteKey      = "note_snes_wram",
    noteFallback = "SNES WRAM 128KB (SnesWRAM)",
    base         = wramPtr,
    addr         = 0x7E0000,
    size         = 0x20000,
    enable       = true
  }

  if isValidPtr(sramPtr) and effSramSize > 0 then
    if isSA1 then
      emuRegions[#emuRegions + 1] = {
        note   = TF("note_snes_bwram_kb", "SA-1 BW-RAM %dKB (SnesBWRAM)", effSramSize // 1024),
        noteKey      = "note_snes_bwram_kb",
        noteFallback = "SA-1 BW-RAM %dKB (SnesBWRAM)",
        noteArgs     = { effSramSize // 1024 },
        base   = sramPtr,
        addr   = 0x400000,
        size   = effSramSize,
        enable = true
      }
    elseif isSuperFX then
      emuRegions[#emuRegions + 1] = {
        note   = TF("note_snes_fxram_kb", "SuperFX RAM %dKB (SnesFxRAM)", effSramSize // 1024),
        noteKey      = "note_snes_fxram_kb",
        noteFallback = "SuperFX RAM %dKB (SnesFxRAM)",
        noteArgs     = { effSramSize // 1024 },
        base   = sramPtr,
        addr   = 0x700000,
        size   = effSramSize,
        enable = true
      }
    else
      emuRegions[#emuRegions + 1] = {
        note   = TF("note_snes_sram_kb", "SNES Save RAM %dKB (SnesSRAM)", effSramSize // 1024),
        noteKey      = "note_snes_sram_kb",
        noteFallback = "SNES Save RAM %dKB (SnesSRAM)",
        noteArgs     = { effSramSize // 1024 },
        base   = sramPtr,
        addr   = 0x700000,
        size   = effSramSize,
        enable = false
      }
    end
  end

  if isCX4 and isValidPtr(c4RamPtr) then
    emuRegions[#emuRegions + 1] = {
      note         = TF("note_snes_cx4", "CX4 Coproc RAM 8KB (SnesCoprocRAM)"),
      noteKey      = "note_snes_cx4",
      noteFallback = "CX4 Coproc RAM 8KB (SnesCoprocRAM)",
      base         = c4RamPtr,
      addr         = 0x400000,
      size         = 0x2000,
      enable       = false
    }
  elseif isOBC1 and isValidPtr(obc1RamPtr) then
    emuRegions[#emuRegions + 1] = {
      note         = TF("note_snes_obc1", "OBC1 Coproc RAM 8KB (SnesCoprocRAM)"),
      noteKey      = "note_snes_obc1",
      noteFallback = "OBC1 Coproc RAM 8KB (SnesCoprocRAM)",
      base         = obc1RamPtr,
      addr         = 0x400000,
      size         = 0x2000,
      enable       = false
    }
  end

  if isValidPtr(romPtr) and romSize > 0 then
    emuRegions[#emuRegions + 1] = {
      note         = TF("note_snes_rom_kb", "SNES ROM %dKB (SnesROM)", romSize // 1024),
      noteKey      = "note_snes_rom_kb",
      noteFallback = "SNES ROM %dKB (SnesROM)",
      noteArgs     = { romSize // 1024 },
      base         = romPtr,
      addr         = 0x800000,
      size         = romSize,
      enable       = false
    }
  end

  clearSyms()
  regSym("Snes9xMapBase", state.mapBase)
  regSym("SnesWRAM",      0x7E0000)
  regSym("SnesWRAMHost",  wramPtr)
  regSym("SnesWRAMSize",  0x20000)
  regSym("GameRAM",       0x7E0000)

  if isValidPtr(sramPtr) and effSramSize > 0 then
    if isSA1 then
      regSym("SnesBWRAM",     0x400000)
      regSym("SnesBWRAMHost", sramPtr)
      regSym("SnesBWRAMSize", effSramSize)
      regSym("GameSRAM",      0x400000)
    elseif isSuperFX then
      regSym("SnesFxRAM",     0x700000)
      regSym("SnesFxRAMHost", sramPtr)
      regSym("SnesFxRAMSize", effSramSize)
      regSym("GameSRAM",      0x700000)
    else
      regSym("SnesSRAM",     0x700000)
      regSym("SnesSRAMHost", sramPtr)
      regSym("SnesSRAMSize", effSramSize)
      regSym("GameSRAM",     0x700000)
    end
  end

  if isCX4 and isValidPtr(c4RamPtr) then
    regSym("SnesCoprocRAM",     0x400000)
    regSym("SnesCoprocRAMHost", c4RamPtr)
  elseif isOBC1 and isValidPtr(obc1RamPtr) then
    regSym("SnesCoprocRAM",     0x400000)
    regSym("SnesCoprocRAMHost", obc1RamPtr)
  end

  if isValidPtr(romPtr) and romSize > 0 then
    regSym("SnesROM",     0x800000)
    regSym("SnesROMHost", romPtr)
    regSym("SnesROMSize", romSize)
    regSym("GameROM",     0x800000)
  end

  if isValidPtr(vramPtr) then
    regSym("SnesVRAM",     vramPtr)
    regSym("SnesVRAMHost", vramPtr)
    regSym("GameVRAM",     vramPtr)
  end

  local activeCount = 0
  for _, r in ipairs(emuRegions) do
    if r.enable ~= false then activeCount = activeCount + 1 end
  end

  local summaryInfo = {
    title       = hdrInfo.title,
    chipTag     = chipTag,
    mapBase     = state.mapBase,
    vramPtr     = vramPtr,
    activeCount = activeCount,
    is64Bit     = targetIs64Bit()
  }

  return "sync", emuRegions, newSig, summaryInfo
end

function adapter.match(procKey, is64, modSet)
  if procKey:find("snes9x", 1, true) then return true end
  if modSet then
    for modName, _ in pairs(modSet) do
      if modName:find("snes9x", 1, true) then return true end
    end
  end
  return false
end

function adapter.scanOnce(previewOnly)
  if state.isScanning then return 0 end

  local curPid = getOpenedProcessID()
  if curPid == 0 then
    if not previewOnly then
      local wasLocked = wasGameLocked()
      handleGameClosed()
      state.lastPid = 0
      state.mapBase = 0
      updateIdleBackoff(false, wasLocked and "closed" or nil, wasLocked)
    end
    return 0
  end
  if curPid ~= state.lastPid then
    if (not previewOnly) and state.lastPid ~= 0 then
      handleGameClosed()
      state.mapBase = 0
      state.lastPid = 0
      resetIdleBackoff()
      return 0
    end
    state.lastSig = nil
    state.mapBase = 0
    state.lastPid = curPid
    if not previewOnly then resetIdleBackoff() end
  end

  if shouldSkipIdleScan(previewOnly) then return 0 end

  local wasLocked = wasGameLocked()
  state.isScanning = true
  local ok, action, emuRegions, newSig, info = pcall(withNativeMemory, function()
    return scanSnes9xMemory(previewOnly == true)
  end)
  state.isScanning = false
  updateIdleBackoff(previewOnly, ok and action or nil, wasLocked)

  if not ok then
    log(T("log_adapter_error", adapter.name, tostring(action)))
    return 0
  end

  if action == "sync" and info then
    if previewOnly then
      return emurpm.syncAdapterRegions(adapter, emuRegions, Snes9xScanProfile, true)
    end

    local archTag = info.is64Bit and "64-bit" or "32-bit"
    log("==================================================================")
    log(string.format("[Snes9x] Game: %s [%s | %s | MapBase = 0x%X]", info.title, info.chipTag, archTag, info.mapBase))
    for i, r in ipairs(emuRegions) do
      local vStart = r.addr or 0
      local vEnd   = vStart + (r.size or 0)
      local tag    = "[" .. (r.note or "") .. "]"
      log(string.format("  ├─ Region %d %-32s : Host=0x%X -> Virt=[0x%06X - 0x%06X] (Size: 0x%X | %s)",
        i, tag, r.base, vStart, vEnd, r.size or 0, (r.enable ~= false) and "Active" or "Standby"))
    end
    if info.vramPtr then
      log(string.format("  ├─ VRAM Symbol [SnesVRAM] : Host=0x%X (Host direct-read, excluded from scan)", info.vramPtr))
    end
    log(T("log_syncing", #emuRegions, info.activeCount))
    log("==================================================================")

    local slots = emurpm.syncAdapterRegions(adapter, emuRegions, Snes9xScanProfile, false)
    state.lastSig = newSig
    return slots
  elseif action == "closed" and (not previewOnly) then
    handleGameClosed()
  end

  return 0
end

function adapter.start()
  if getOpenedProcessID() == 0 then
    error(T("log_need_process"))
  end

  state.lastSig = nil
  resetIdleBackoff()
  if getOpenedProcessID() ~= state.lastPid then
    state.mapBase = 0
    state.lastPid = getOpenedProcessID()
  end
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
  state.mapBase    = 0
  state.lastSig    = nil
  clearSyms()
end

return adapter