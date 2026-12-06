-- EmuRPM Adapter: Mesen (SNES/SA-1/SuperFX/SGB, GBA, NES/FDS/MMC5, GB/GBC, SMS/GG, PCE/CD/Arcade, WS)
if not emurpm then return nil end

local adapter = {
  id       = "mesen",
  name     = "Mesen",
  version  = "2.0.1",
  priority = 50
}

local isValidPtr       = emurpm.isValidPtr
local readSignedInt32  = emurpm.readSignedInt32
local withNativeMemory = emurpm.withNativeMemory
local T                = emurpm.T
local TF               = emurpm.TF
local log              = emurpm.log

-- Mesen 保持宿主机地址符号约定，兼容未激活区直查与旧 CT 表
local function regHostSym(name, ptr)
  if isValidPtr(ptr, true) then
    pcall(registerSymbol, name, ptr, true)
  else
    pcall(unregisterSymbol, name)
  end
end

-- 分平台扫描配置表：GBA 为 32 位 ARM 小端 (1)；其余 8/16 位复古机显式关闭 (0)
local ConsoleScanProfiles = {
  SNES = { type3B = true, be2 = false, be3 = false, be4 = false, noFastScan = true, ptrMode = 0 },
  GBA  = { type3B = true, be2 = false, be3 = false, be4 = false, noFastScan = true, ptrMode = 1 },
  NES  = { type3B = true, be2 = false, be3 = false, be4 = false, noFastScan = true, ptrMode = 0 },
  GB   = { type3B = true, be2 = false, be3 = false, be4 = false, noFastScan = true, ptrMode = 0 },
  SMS  = { type3B = true, be2 = false, be3 = false, be4 = false, noFastScan = true, ptrMode = 0 },
  PCE  = { type3B = true, be2 = false, be3 = false, be4 = false, noFastScan = true, ptrMode = 0 },
  WS   = { type3B = true, be2 = false, be3 = false, be4 = false, noFastScan = true, ptrMode = 0 }
}

local CONSOLE_SYMS = {
  "GameROM", "GameRAM", "GameSRAM", "GameVRAM",
  "SnesROM", "SnesWRAM", "SnesBWRAM", "SnesFxRAM", "SnesSRAM", "SnesVRAM", "SnesOAM", "SnesCGRAM", "SpcRAM", "SnesCoprocRAM",
  "NesROM", "NesRAM", "NesWRAM", "NesSRAM", "NesVRAM", "NesOAM", "NesPAL", "NesCHR",
  "GbROM", "GbWRAM", "GbSRAM", "GbHRAM", "GbVRAM", "GbOAM",
  "GbaROM", "GbaIWRAM", "GbaEWRAM", "GbaSRAM", "GbaBIOS", "GbaVRAM", "GbaOAM", "GbaPAL",
  "PceROM", "PceWRAM", "PceSRAM", "PceCDRAM", "PceCardRAM", "PceArcadeRAM", "PceVRAM", "PcePAL", "PceOAM",
  "SmsROM", "SmsWRAM", "SmsSRAM", "SmsBIOS", "SmsVRAM", "SmsPAL",
  "WsROM", "WsWRAM", "WsSRAM", "WsBIOS"
}

local state = {
  timer          = nil,
  isScanning     = false,
  lastPid        = 0,
  globalAddr     = nil,
  coreFailCount  = 0,
  coreFailLogged = false,
  tableOffset    = 0x2D0,
  consoleName    = "None",
  lastRam        = 0,
  lastSlotAddr   = 0,
  lastClusterSig = nil
}

local function clearConsoleSyms()
  for _, s in ipairs(CONSOLE_SYMS) do
    pcall(unregisterSymbol, s)
  end
end

local function resetGameCache()
  state.lastClusterSig = nil
  state.lastSlotAddr   = 0
  state.lastRam        = 0
  state.consoleName    = "None"
end

local function handleGameClosed()
  if state.lastClusterSig ~= nil or state.lastRam ~= 0 then
    resetGameCache()
    clearConsoleSyms()
    emurpm.onAdapterGameClosed(adapter)
    log(T("log_adapter_closed", adapter.name))
  end
end

-- 动态反汇编 MesenCore.dll 导出表定位全局 Emulator* 与内存表起始偏移
local function analyzeMesenCore()
  local wrapper = getAddressSafe("MesenCore.GetMemoryValue")
               or getAddressSafe("MesenCore.dll!GetMemoryValue")
  if not wrapper then return nil, 0x2D0 end

  local wBytes = readBytes(wrapper, 80, true)
  if not wBytes then return nil, 0x2D0 end

  local dispatchFunc = nil
  for i = 1, #wBytes - 5 do
    if wBytes[i] == 0xE8 then
      local callAddr = wrapper + i - 1
      local rel = readSignedInt32(callAddr + 1)
      if rel then
        dispatchFunc = (callAddr + 5) + rel
        break
      end
    end
  end
  if not dispatchFunc then return nil, 0x2D0 end

  local dBytes = readBytes(dispatchFunc, 80, true)
  if not dBytes then return nil, 0x2D0 end

  local hits = {}
  for i = 1, #dBytes - 7 do
    local b1, b2, b3 = dBytes[i], dBytes[i + 1], dBytes[i + 2]
    if (b1 == 0x48 or b1 == 0x4C) and b2 == 0x8B and b3 < 0x40 and (b3 % 8) == 5 then
      local instrAddr = dispatchFunc + i - 1
      local disp = readSignedInt32(instrAddr + 3)
      if disp then
        hits[#hits + 1] = (instrAddr + 7) + disp
      end
    end
  end

  local tableBaseOffset = 0x2D0
  local setStateWrapper = getAddressSafe("MesenCore.SetMemoryState")
                       or getAddressSafe("MesenCore.dll!SetMemoryState")
  if setStateWrapper then
    local sBytes = readBytes(setStateWrapper, 32, true)
    if sBytes then
      for i = 1, #sBytes - 7 do
        if sBytes[i] == 0x48 and sBytes[i + 1] == 0x8D and sBytes[i + 2] == 0x05 then
          local instr  = setStateWrapper + i - 1
          local disp   = readSignedInt32(instr + 3)
          local vtable = disp and ((instr + 7) + disp) or nil
          local lambda = isValidPtr(vtable, true) and readPointer(vtable + 0x10) or nil
          if isValidPtr(lambda, true) then
            local lBytes = readBytes(lambda, 96, true)
            if lBytes then
              for j = 1, #lBytes - 4 do
                if lBytes[j] == 0x48 and lBytes[j + 1] == 0x8D and lBytes[j + 2] == 0x4F then
                  local d8 = lBytes[j + 3]
                  if d8 >= 0x10 and d8 <= 0x7F then
                    tableBaseOffset = d8 * 0x10
                    break
                  end
                end
              end
            end
          end
          break
        end
      end
    end
  end

  return hits[2], tableBaseOffset
end

local function getClusterSignature(emuPtr, centerSlotAddr)
  if not isValidPtr(emuPtr, true) or not isValidPtr(centerSlotAddr, true) then return nil end
  local t = { string.format("%X", emuPtr) }
  for off = -0x20, 0x40, 0x10 do
    local p  = readPointer(centerSlotAddr + off) or 0
    local sz = readInteger(centerSlotAddr + off + 0x08) or 0
    t[#t + 1] = string.format("%X:%X", p, sz)
  end
  return table.concat(t, "|")
end

local function getSlot(emuPtr, baseOff, idx)
  local slotAddr = emuPtr + baseOff + (idx * 0x10)
  local ptr  = readPointer(slotAddr)
  local size = readInteger(slotAddr + 0x08)
  if isValidPtr(ptr, true) and size and size > 0 and size <= 0x4000000 then
    return ptr, size, slotAddr
  end
  return nil, 0, nil
end

local function findSlotBySize(emuPtr, baseOff, startIdx, endIdx, targetSize1, targetSize2)
  for idx = startIdx, endIdx do
    local p, sz = getSlot(emuPtr, baseOff, idx)
    if p and (sz == targetSize1 or (targetSize2 and sz == targetSize2)) then
      return p, sz, idx
    end
  end
  return nil, 0, nil
end

local function detectSnesRomType(snesRom, rSize)
  if not isValidPtr(snesRom, true) or not rSize or rSize < 0x8000 then return nil end

  local bestScore   = -1
  local bestRomType = nil
  local offsets     = { 0x7FC0, 0xFFC0, 0x40FFC0 }

  for _, off in ipairs(offsets) do
    if (off + 0x40) <= rSize then
      local b = readBytes(snesRom + off, 0x40, true)
      if b and #b >= 0x40 then
        local mapMode      = b[0x16] or 0
        local romType      = b[0x17] or 0
        local romSizeCode  = b[0x18] or 0
        local sramSizeCode = b[0x19] or 0
        local comp         = (b[0x1D] or 0) + (b[0x1E] or 0) * 0x100
        local sum          = (b[0x1F] or 0) + (b[0x20] or 0) * 0x100
        local resetVec     = (b[0x3D] or 0) + (b[0x3E] or 0) * 0x100
        local mmLow        = mapMode & 0x0F

        local sc = 0
        if (comp + sum) == 0xFFFF and sum ~= 0 then sc = sc + 40 end
        if (mapMode & 0x20) ~= 0 then sc = sc + 10 end
        if off == 0x7FC0 and (mmLow == 0 or mmLow == 2 or mmLow == 3) then
          sc = sc + 20
        elseif off == 0xFFC0 and (mmLow == 1 or mmLow == 5) then
          sc = sc + 20
        elseif off == 0x40FFC0 and mmLow == 5 then
          sc = sc + 25
        end
        if romSizeCode >= 7 and romSizeCode <= 14 then sc = sc + 10 end
        if sramSizeCode <= 9 then sc = sc + 5 end
        if resetVec >= 0x8000 then sc = sc + 10 end
        for i = 1, 21 do
          local c = b[i]
          if c >= 0x20 and c <= 0x7E then sc = sc + 1 end
        end

        if sc > bestScore then
          bestScore   = sc
          bestRomType = romType
        end
      end
    end
  end

  return bestRomType
end

local function scanMesenTables(forceResync)
  if not state.globalAddr then return "unchanged" end
  local emuPtr = readPointer(state.globalAddr)
  if not isValidPtr(emuPtr, true) then return "closed" end

  if (not forceResync) and state.lastClusterSig ~= nil and state.lastSlotAddr ~= 0 then
    if getClusterSignature(emuPtr, state.lastSlotAddr) == state.lastClusterSig then
      return "unchanged"
    end
  end

  local baseOff         = state.tableOffset or 0x2D0
  local detectedConsole = nil
  local scanProfile     = nil
  local mainRamPtr      = nil
  local mainSlotAddr    = 0
  local sramPtr         = nil
  local romPtr          = nil
  local vramPtr         = nil
  local emuRegions      = {}

  -- [通道 1] SFC / SNES (+ SA-1 / SuperFX / DSP / CX4 / SGB)
  for s = 10, 20 do
    local snesWram, wSize, wSlot = getSlot(emuPtr, baseOff, s + 1)
    local snesOam, oamSize       = getSlot(emuPtr, baseOff, s + 4)
    if snesWram and wSize == 0x20000 and oamSize == 0x220 then
      local snesRom, rSize  = getSlot(emuPtr, baseOff, s)
      local snesSram, sSize = getSlot(emuPtr, baseOff, s + 2)
      local snesVram, _     = getSlot(emuPtr, baseOff, s + 3)
      local snesCg, _       = getSlot(emuPtr, baseOff, s + 5)
      local spcRam, _       = getSlot(emuPtr, baseOff, s + 7)

      local sgbHram, sgbHSize, hIdx = findSlotBySize(emuPtr, baseOff, 32, 48, 0x7F)
      local sgbWram, sgbWSize       = nil, 0
      local sgbRom, _               = nil, 0
      local sgbSram, sgbSSize       = nil, 0
      if sgbHram and hIdx then
        sgbWram, sgbWSize = getSlot(emuPtr, baseOff, hIdx - 2)
        sgbRom, _         = getSlot(emuPtr, baseOff, hIdx - 3)
        sgbSram, sgbSSize = getSlot(emuPtr, baseOff, hIdx - 1)
      end

      local snesRomType = detectSnesRomType(snesRom, rSize)
      local isSA1       = (snesRomType == 0x32 or snesRomType == 0x34 or snesRomType == 0x35)
      local isSuperFX   = (snesRomType == 0x13 or snesRomType == 0x14 or snesRomType == 0x15 or snesRomType == 0x1A)

      local coSlots  = {}
      local maxCoIdx = hIdx and math.min(hIdx - 4, s + 18) or (s + 18)
      for co = s + 9, maxCoIdx do
        local coPtr, coSz = getSlot(emuPtr, baseOff, co)
        if coPtr and coSz > 0
           and coPtr ~= sgbRom and coPtr ~= sgbWram and coPtr ~= sgbSram and coPtr ~= sgbHram then
          coSlots[#coSlots + 1] = { idx = co, ptr = coPtr, size = coSz }
        end
      end

      clearConsoleSyms()
      regHostSym("SnesROM",   snesRom)
      regHostSym("SnesWRAM",  snesWram)
      regHostSym("SnesSRAM",  snesSram)
      regHostSym("SnesVRAM",  snesVram)
      regHostSym("SnesOAM",   snesOam)
      regHostSym("SnesCGRAM", snesCg)
      regHostSym("SpcRAM",    spcRam)

      emuRegions[#emuRegions + 1] = { note = TF("note_snes_wram", "SNES WRAM 128KB (SnesWRAM)"), base = snesWram, addr = 0x7E0000, size = wSize, enable = true }
      detectedConsole = "SFC / SNES"

      if isSA1 then
        detectedConsole = "SFC / SNES (SA-1)"
        if snesSram and sSize > 0 then
          regHostSym("SnesBWRAM", snesSram)
          emuRegions[#emuRegions + 1] = { note = TF("note_snes_bwram", "SA-1 BW-RAM (SnesBWRAM)"), base = snesSram, addr = 0x400000, size = sSize, enable = true }
        end
        for _, c in ipairs(coSlots) do
          if c.size == 0x800 then
            regHostSym("SnesCoprocRAM", c.ptr)
            emuRegions[#emuRegions + 1] = { note = TF("note_snes_sa1_iram", "SA-1 I-RAM (CoprocRAM)"), base = c.ptr, addr = 0x3000, size = c.size, enable = false }
            break
          end
        end
      elseif isSuperFX then
        detectedConsole = "SFC / SNES (SuperFX)"
        local fxPtr, fxSize = nil, 0
        for _, c in ipairs(coSlots) do
          if c.size >= 0x4000 and c.size <= 0x40000 then
            fxPtr, fxSize = c.ptr, c.size
            break
          end
        end
        if (not fxPtr) and snesSram and sSize > 0 then
          fxPtr, fxSize = snesSram, sSize
        end
        if fxPtr and fxSize > 0 then
          regHostSym("SnesFxRAM", fxPtr)
          regHostSym("SnesCoprocRAM", fxPtr)
          emuRegions[#emuRegions + 1] = { note = TF("note_snes_fxram", "SuperFX RAM (SnesFxRAM)"), base = fxPtr, addr = 0x700000, size = fxSize, enable = true }
        end
      else
        if snesSram and sSize > 0 then
          emuRegions[#emuRegions + 1] = { note = TF("note_snes_sram", "SNES Save RAM (SnesSRAM)"), base = snesSram, addr = 0x700000, size = sSize, enable = false }
        end
        local chosenCo = nil
        if #coSlots >= 3 and (coSlots[1].size == 0x1800 or coSlots[1].size == 0x2000) and coSlots[2].size == 0x800 then
          chosenCo = coSlots[3]
        elseif #coSlots > 0 then
          chosenCo = coSlots[1]
        end
        if chosenCo then
          regHostSym("SnesCoprocRAM", chosenCo.ptr)
          emuRegions[#emuRegions + 1] = { note = TF("note_snes_coproc", "SNES Coproc RAM (CoprocRAM)"), base = chosenCo.ptr, addr = 0x400000, size = chosenCo.size, enable = false }
        end
      end

      if snesRom and rSize > 0 then
        emuRegions[#emuRegions + 1] = { note = TF("note_snes_rom", "SNES ROM (SnesROM)"), base = snesRom, addr = 0x800000, size = rSize, enable = false }
      end

      scanProfile  = ConsoleScanProfiles.SNES
      mainRamPtr   = snesWram
      mainSlotAddr = wSlot
      sramPtr      = snesSram
      romPtr       = snesRom
      vramPtr      = snesVram

      if sgbHram and sgbWram then
        regHostSym("GbROM",  sgbRom)
        regHostSym("GbWRAM", sgbWram)
        regHostSym("GbSRAM", sgbSram)
        regHostSym("GbHRAM", sgbHram)
        detectedConsole = "SFC + Super Game Boy"
        emuRegions[#emuRegions + 1] = { note = TF("note_sgb_wram", "SGB Main RAM (GbWRAM)"), base = sgbWram, addr = 0xC000, size = sgbWSize, enable = true }
        if sgbHram and sgbHSize > 0 then
          local sgbHramAddr = (0xC000 + sgbWSize <= 0xFF80) and 0xFF80 or 0x1FF80
          emuRegions[#emuRegions + 1] = { note = TF("note_sgb_hram", "SGB High RAM (GbHRAM)"), base = sgbHram, addr = sgbHramAddr, size = sgbHSize, enable = true }
        end
        if sgbSram and sgbSSize > 0 then
          local sgbSramAddr = (0xA000 + sgbSSize <= 0xC000) and 0xA000 or 0x20000
          emuRegions[#emuRegions + 1] = { note = TF("note_sgb_sram", "SGB Save RAM (GbSRAM)"), base = sgbSram, addr = sgbSramAddr, size = sgbSSize, enable = false }
        end
      end
      break
    end
  end

  -- [通道 2] GBA
  if not detectedConsole then
    for idx = 24, 90 do
      local pIwram, szIwram        = getSlot(emuPtr, baseOff, idx)
      local pEwram, szEwram, eSlot = getSlot(emuPtr, baseOff, idx + 1)
      if pIwram and pEwram and szIwram == 0x8000 and szEwram == 0x40000 then
        local gbaRom, szRom = nil, 0
        for rIdx = idx - 1, math.max(24, idx - 3), -1 do
          local pr, szr = getSlot(emuPtr, baseOff, rIdx)
          if pr and szr ~= 0x4000 then gbaRom, szRom = pr, szr; break end
        end
        local gbaSram, szSram   = getSlot(emuPtr, baseOff, idx + 2)
        local gbaBios           = findSlotBySize(emuPtr, baseOff, idx - 2, idx + 4, 0x4000)
        local gbaVram           = findSlotBySize(emuPtr, baseOff, idx + 2, idx + 6, 0x18000)
        local gbaOam, _, oamIdx = findSlotBySize(emuPtr, baseOff, idx + 3, idx + 7, 0x400)
        local gbaPal            = oamIdx and findSlotBySize(emuPtr, baseOff, oamIdx + 1, oamIdx + 2, 0x400) or nil

        if gbaSram and (gbaSram == gbaBios or gbaSram == gbaVram) then
          gbaSram, szSram = nil, 0
        end

        clearConsoleSyms()
        regHostSym("GbaROM",   gbaRom)
        regHostSym("GbaIWRAM", pIwram)
        regHostSym("GbaEWRAM", pEwram)
        regHostSym("GbaSRAM",  gbaSram)
        regHostSym("GbaBIOS",  gbaBios)
        regHostSym("GbaVRAM",  gbaVram)
        regHostSym("GbaOAM",   gbaOam)
        regHostSym("GbaPAL",   gbaPal)

        emuRegions[#emuRegions + 1] = { note = TF("note_gba_ewram", "GBA External WRAM (GbaEWRAM)"), base = pEwram, addr = 0x02000000, size = szEwram, enable = true }
        emuRegions[#emuRegions + 1] = { note = TF("note_gba_iwram", "GBA Internal WRAM (GbaIWRAM)"), base = pIwram, addr = 0x03000000, size = szIwram, enable = true }
        if gbaSram and szSram > 0 then
          emuRegions[#emuRegions + 1] = { note = TF("note_gba_sram", "GBA Save RAM (GbaSRAM)"), base = gbaSram, addr = 0x0E000000, size = szSram, enable = false }
        end
        if gbaRom and szRom > 0 then
          emuRegions[#emuRegions + 1] = { note = TF("note_gba_rom", "GBA ROM (GbaROM)"), base = gbaRom, addr = 0x08000000, size = szRom, enable = false }
        end

        detectedConsole = "GBA (Game Boy Advance)"
        scanProfile     = ConsoleScanProfiles.GBA
        mainRamPtr      = pEwram
        mainSlotAddr    = eSlot
        sramPtr         = gbaSram
        romPtr          = gbaRom
        vramPtr         = gbaVram
        break
      end
    end
  end

  -- [通道 3] FC / NES (+ FDS / MMC5 双 RAM 去重)
  if not detectedConsole then
    for idx = 24, 90 do
      local pRam, szRam, rSlot = getSlot(emuPtr, baseOff, idx)
      if pRam and szRam == 0x800 then
        local nesOam = findSlotBySize(emuPtr, baseOff, idx + 3, idx + 8, 0x100)
        local nesPal = findSlotBySize(emuPtr, baseOff, idx + 4, idx + 9, 0x20)
        if nesOam or nesPal then
          local nesRom, szRom = getSlot(emuPtr, baseOff, idx - 1)
          local nesWram, szW  = getSlot(emuPtr, baseOff, idx + 1)
          local nesSram, szS  = getSlot(emuPtr, baseOff, idx + 2)
          local nesVram, _    = getSlot(emuPtr, baseOff, idx + 3)
          local nesChr, _     = getSlot(emuPtr, baseOff, idx + 8)
          if not nesChr then nesChr, _ = getSlot(emuPtr, baseOff, idx + 9) end

          local hasSram         = (nesSram ~= nil and szS > 0)
          local hasDistinctWram = (nesWram ~= nil and szW > 0 and nesWram ~= nesSram)
          local nesExtRam       = hasSram and nesSram or (hasDistinctWram and nesWram or nil)
          local nesExtSz        = hasSram and szS or (hasDistinctWram and szW or 0)

          clearConsoleSyms()
          regHostSym("NesROM",  nesRom)
          regHostSym("NesRAM",  pRam)
          regHostSym("NesWRAM", nesWram or nesSram)
          regHostSym("NesSRAM", nesExtRam)
          regHostSym("NesVRAM", nesVram)
          regHostSym("NesOAM",  nesOam)
          regHostSym("NesPAL",  nesPal)
          regHostSym("NesCHR",  nesChr)

          emuRegions[#emuRegions + 1] = { note = TF("note_nes_ram", "NES Internal RAM (NesRAM)"), base = pRam, addr = 0x0000, size = szRam, enable = true }

          local nesRomAddr = 0x8000
          if hasSram and hasDistinctWram then
            emuRegions[#emuRegions + 1] = { note = TF("note_nes_sram", "NES Save RAM (NesSRAM)"), base = nesSram, addr = 0x6000, size = szS, enable = true }
            local wramAddr = (0x6000 + szS <= 0x10000) and 0x10000 or (0x6000 + szS)
            emuRegions[#emuRegions + 1] = { note = TF("note_nes_wram", "NES Work RAM (NesWRAM)"), base = nesWram, addr = wramAddr, size = szW, enable = true }
            nesRomAddr = math.max(0x20000, wramAddr + szW)
          elseif nesExtRam and nesExtSz > 0 then
            emuRegions[#emuRegions + 1] = { note = TF("note_nes_extram", "NES Work/Save RAM (NesSRAM)"), base = nesExtRam, addr = 0x6000, size = nesExtSz, enable = true }
            if 0x6000 + nesExtSz > 0x8000 then
              nesRomAddr = (0x6000 + nesExtSz <= 0x10000) and 0x10000 or (0x6000 + nesExtSz)
            end
          end

          if nesRom and szRom > 0 then
            emuRegions[#emuRegions + 1] = { note = TF("note_nes_rom", "NES ROM (NesROM)"), base = nesRom, addr = nesRomAddr, size = szRom, enable = false }
          end

          detectedConsole = "FC / NES"
          scanProfile     = ConsoleScanProfiles.NES
          mainRamPtr      = pRam
          mainSlotAddr    = rSlot
          sramPtr         = nesExtRam
          romPtr          = nesRom
          vramPtr         = nesVram
          break
        end
      end
    end
  end

  -- [通道 4] GB / GBC (GbWRAM + GbHRAM 激活，大存档与 GBC HRAM 自动防冲突，补齐 GbROM 待命)
  if not detectedConsole then
    for s = 24, 90 do
      local p0, sz0        = getSlot(emuPtr, baseOff, s)
      local p1, sz1, wSlot = getSlot(emuPtr, baseOff, s + 1)
      if p0 and p1 and (sz1 == 0x2000 or sz1 == 0x8000 or sz1 == 0x10000) then
        local gbHram, szHram = findSlotBySize(emuPtr, baseOff, s + 2, s + 5, 0x7F, 0x80)
        local gbOam          = findSlotBySize(emuPtr, baseOff, s + 4, s + 8, 0xA0)
        if gbHram or gbOam then
          local p2, sz2    = getSlot(emuPtr, baseOff, s + 2)
          local gbVram     = findSlotBySize(emuPtr, baseOff, s + 4, s + 7, 0x2000, 0x4000)
          local realGbSram = (p2 and sz2 > 0 and p2 ~= gbHram) and p2 or nil

          clearConsoleSyms()
          regHostSym("GbROM",  p0)
          regHostSym("GbWRAM", p1)
          regHostSym("GbSRAM", realGbSram)
          regHostSym("GbHRAM", gbHram)
          regHostSym("GbVRAM", gbVram)
          regHostSym("GbOAM",  gbOam)

          emuRegions[#emuRegions + 1] = { note = TF("note_gb_wram", "GB Main RAM (GbWRAM)"), base = p1, addr = 0xC000, size = sz1, enable = true }
          if gbHram and szHram > 0 then
            local gbHramAddr = (0xC000 + sz1 <= 0xFF80) and 0xFF80 or 0x1FF80
            emuRegions[#emuRegions + 1] = { note = TF("note_gb_hram", "GB High RAM (GbHRAM)"), base = gbHram, addr = gbHramAddr, size = szHram, enable = true }
          end
          if realGbSram then
            local gbSramAddr = (0xA000 + sz2 <= 0xC000) and 0xA000 or 0x20000
            emuRegions[#emuRegions + 1] = { note = TF("note_gb_sram", "GB Save RAM (GbSRAM)"), base = realGbSram, addr = gbSramAddr, size = sz2, enable = false }
          end
          if p0 and sz0 > 0 then
            emuRegions[#emuRegions + 1] = { note = TF("note_gb_rom", "GB ROM (GbROM)"), base = p0, addr = 0x100000, size = sz0, enable = false }
          end

          detectedConsole = "GB / GBC"
          scanProfile     = ConsoleScanProfiles.GB
          mainRamPtr      = p1
          mainSlotAddr    = wSlot
          sramPtr         = realGbSram
          romPtr          = p0
          vramPtr         = gbVram
          break
        end
      end
    end
  end

  -- [通道 5] SMS / Game Gear / ColecoVision
  if not detectedConsole then
    for s = 24, 90 do
      local p0, sz0        = getSlot(emuPtr, baseOff, s)
      local p1, sz1, wSlot = getSlot(emuPtr, baseOff, s + 1)
      if p0 and p1 and (sz1 == 0x2000 or sz1 == 0x400) then
        local smsVram = findSlotBySize(emuPtr, baseOff, s + 3, s + 6, 0x4000)
        local smsPal  = findSlotBySize(emuPtr, baseOff, s + 4, s + 7, 0x20, 0x40)
        if smsVram and smsPal then
          local p2, sz2     = getSlot(emuPtr, baseOff, s + 2)
          local p3, _       = getSlot(emuPtr, baseOff, s + 3)
          local realSmsBios = (p3 and p3 ~= smsVram and p3 ~= smsPal) and p3 or nil
          local bAddr       = (sz1 == 0x400) and 0x6000 or 0xC000

          clearConsoleSyms()
          regHostSym("SmsROM",  p0)
          regHostSym("SmsWRAM", p1)
          regHostSym("SmsSRAM", p2)
          regHostSym("SmsBIOS", realSmsBios)
          regHostSym("SmsVRAM", smsVram)
          regHostSym("SmsPAL",  smsPal)

          emuRegions[#emuRegions + 1] = { note = TF("note_sms_wram", "SMS/GG Main RAM (SmsWRAM)"), base = p1, addr = bAddr, size = sz1, enable = true }
          if p2 and sz2 > 0 then
            local smsSramAddr = (bAddr == 0xC000 and (0x8000 + sz2 <= 0xC000)) and 0x8000 or 0x10000
            emuRegions[#emuRegions + 1] = { note = TF("note_sms_sram", "SMS/GG Save RAM (SmsSRAM)"), base = p2, addr = smsSramAddr, size = sz2, enable = false }
          end

          detectedConsole = (sz1 == 0x400) and "ColecoVision" or "SMS / Game Gear"
          scanProfile     = ConsoleScanProfiles.SMS
          mainRamPtr      = p1
          mainSlotAddr    = wSlot
          sramPtr         = p2
          romPtr          = p0
          vramPtr         = smsVram
          break
        end
      end
    end
  end

  -- [通道 6] PC Engine (PCE / CD-ROM² / Super CD-ROM² / Arcade Card 2MB)
  if not detectedConsole then
    for s = 24, 90 do
      local p0, sz0        = getSlot(emuPtr, baseOff, s)
      local p1, sz1, wSlot = getSlot(emuPtr, baseOff, s + 1)
      if p0 and p1 and (sz1 == 0x2000 or sz1 == 0x8000) then
        local pcePal = findSlotBySize(emuPtr, baseOff, s + 7, s + 12, 0x400)
        local pceOam = findSlotBySize(emuPtr, baseOff, s + 8, s + 12, 0x200)
        if pcePal or pceOam then
          local p2, sz2      = getSlot(emuPtr, baseOff, s + 2)
          local p3, sz3      = getSlot(emuPtr, baseOff, s + 3)
          local p4, sz4      = getSlot(emuPtr, baseOff, s + 4)
          local p5, sz5      = getSlot(emuPtr, baseOff, s + 5)
          local pceArcadePtr = (p5 and sz5 == 0x200000) and p5 or nil
          local pceArcadeSz  = pceArcadePtr and sz5 or 0

          local vramCands = {}
          for vIdx = s + 5, s + 9 do
            local vp, vsz = getSlot(emuPtr, baseOff, vIdx)
            if vp and vsz == 0x10000 then
              vramCands[#vramCands + 1] = { idx = vIdx, ptr = vp }
            end
          end
          local pceVram = nil
          if #vramCands > 0 then
            if p3 and #vramCands >= 2 and vramCands[2].idx == (vramCands[1].idx + 1) then
              pceVram = vramCands[2].ptr
            else
              pceVram = vramCands[1].ptr
            end
          end

          if pceVram then
            clearConsoleSyms()
            regHostSym("PceROM",       p0)
            regHostSym("PceWRAM",      p1)
            regHostSym("PceSRAM",      p2)
            regHostSym("PceCDRAM",     p3)
            regHostSym("PceCardRAM",   p4)
            regHostSym("PceArcadeRAM", pceArcadePtr)
            regHostSym("PceVRAM",      pceVram)
            regHostSym("PcePAL",       pcePal)
            regHostSym("PceOAM",       pceOam)

            emuRegions[#emuRegions + 1] = { note = TF("note_pce_wram", "PCE Work RAM (PceWRAM)"), base = p1, addr = 0x2000, size = sz1, enable = true }
            if p3 and sz3 > 0 then
              emuRegions[#emuRegions + 1] = { note = TF("note_pce_cdram", "PCE CD-ROM2 RAM (PceCDRAM)"), base = p3, addr = 0x80000, size = sz3, enable = true }
            end
            if p4 and sz4 > 0 then
              emuRegions[#emuRegions + 1] = { note = TF("note_pce_cardram", "PCE Super CD RAM (CardRAM)"), base = p4, addr = 0x100000, size = sz4, enable = true }
            end
            if pceArcadePtr and pceArcadeSz > 0 then
              emuRegions[#emuRegions + 1] = { note = TF("note_pce_arcade", "PCE Arcade Card 2MB (ArcadeRAM)"), base = pceArcadePtr, addr = 0x200000, size = pceArcadeSz, enable = true }
            end
            if p2 and sz2 > 0 then
              emuRegions[#emuRegions + 1] = { note = TF("note_pce_sram", "PCE Backup RAM (PceSRAM)"), base = p2, addr = 0xF70000, size = sz2, enable = false }
            end

            if pceArcadePtr then
              detectedConsole = "PC Engine (Arcade CD-ROM²)"
            elseif p4 and sz4 > 0 then
              detectedConsole = "PC Engine (Super CD-ROM²)"
            elseif p3 and sz3 > 0 then
              detectedConsole = "PC Engine (CD-ROM²)"
            else
              detectedConsole = "PC Engine (PCE)"
            end
            scanProfile  = ConsoleScanProfiles.PCE
            mainRamPtr   = p1
            mainSlotAddr = wSlot
            sramPtr      = p2 or p3
            romPtr       = p0
            vramPtr      = pceVram
            break
          end
        end
      end
    end
  end

  -- [通道 7] WonderSwan (WS / WSC)
  if not detectedConsole then
    for s = 65, 95 do
      local p0, sz0        = getSlot(emuPtr, baseOff, s)
      local p1, sz1, wSlot = getSlot(emuPtr, baseOff, s + 1)
      local p4, _          = getSlot(emuPtr, baseOff, s + 4)
      if p0 and p1 and (sz1 == 0x10000 or sz1 == 0x4000) and not p4 then
        local p2, sz2 = getSlot(emuPtr, baseOff, s + 2)
        local p3, _   = getSlot(emuPtr, baseOff, s + 3)

        clearConsoleSyms()
        regHostSym("WsROM",  p0)
        regHostSym("WsWRAM", p1)
        regHostSym("WsSRAM", p2)
        regHostSym("WsBIOS", p3)

        emuRegions[#emuRegions + 1] = { note = TF("note_ws_wram", "WS Main RAM (WsWRAM)"), base = p1, addr = 0x0000, size = sz1, enable = true }
        if p2 and sz2 > 0 then
          emuRegions[#emuRegions + 1] = { note = TF("note_ws_sram", "WS Save RAM (WsSRAM)"), base = p2, addr = 0x10000, size = sz2, enable = false }
        end

        detectedConsole = "WonderSwan (WS / WSC)"
        scanProfile     = ConsoleScanProfiles.WS
        mainRamPtr      = p1
        mainSlotAddr    = wSlot
        sramPtr         = p2
        romPtr          = p0
        break
      end
    end
  end

  if mainRamPtr then
    state.consoleName = detectedConsole or "Unknown"
    regHostSym("GameROM",  romPtr)
    regHostSym("GameRAM",  mainRamPtr)
    regHostSym("GameSRAM", sramPtr)
    regHostSym("GameVRAM", vramPtr)

    local newSig = getClusterSignature(emuPtr, mainSlotAddr)
    return "sync", emuRegions, scanProfile, mainRamPtr, mainSlotAddr, newSig
  else
    return "closed"
  end
end

function adapter.match(procKey, is64, modSet)
  if not is64 then return false end
  if procKey:find("mesen", 1, true) then return true end
  if modSet and modSet["mesencore.dll"] then return true end
  return false
end

function adapter.scanOnce(previewOnly)
  if state.isScanning then return 0 end

  local curPid = getOpenedProcessID()
  if curPid == 0 or (not targetIs64Bit()) then
    if not previewOnly then
      handleGameClosed()
      state.lastPid        = 0
      state.globalAddr     = nil
      state.coreFailCount  = 0
      state.coreFailLogged = false
      pcall(unregisterSymbol, "pMesenEmu")
    end
    return 0
  end

  if curPid ~= state.lastPid then
    if (not previewOnly) and state.lastPid ~= 0 then
      handleGameClosed()
      resetGameCache()
      state.globalAddr     = nil
      state.coreFailCount  = 0
      state.coreFailLogged = false
      pcall(unregisterSymbol, "pMesenEmu")
      state.lastPid        = 0
      return 0
    end
    resetGameCache()
    state.lastPid        = curPid
    state.globalAddr     = nil
    state.coreFailCount  = 0
    state.coreFailLogged = false
    pcall(unregisterSymbol, "pMesenEmu")
  end

  if not state.globalAddr then
    if (not previewOnly) and state.coreFailCount >= 5 and (state.coreFailCount % 5) ~= 0 then
      state.coreFailCount = state.coreFailCount + 1
      return 0
    end
    state.isScanning = true
    local okRe, newGlobal, newOff = pcall(withNativeMemory, analyzeMesenCore)
    state.isScanning = false
    if okRe and newGlobal then
      state.globalAddr     = newGlobal
      state.tableOffset    = newOff or 0x2D0
      state.coreFailCount  = 0
      state.coreFailLogged = false
      regHostSym("pMesenEmu", state.globalAddr)
    else
      state.coreFailCount = state.coreFailCount + 1
      if not state.coreFailLogged then
        state.coreFailLogged = true
        log("[Mesen] Failed to locate MesenCore.GetMemoryValue / Emulator*; backing off retries...")
      end
      return 0
    end
  end

  state.isScanning = true
  local ok, action, emuRegions, scanProfile, mainRamPtr, mainSlotAddr, newSig = pcall(withNativeMemory, function()
    return scanMesenTables(previewOnly == true)
  end)
  state.isScanning = false

  if not ok then
    log(T("log_adapter_error", adapter.name, tostring(action)))
    return 0
  end

  if action == "sync" then
    if previewOnly then
      return emurpm.syncAdapterRegions(adapter, emuRegions, scanProfile, true)
    end

    local activeCount = 0
    for _, r in ipairs(emuRegions) do
      if r.enable ~= false then activeCount = activeCount + 1 end
    end

    log("==================================================================")
    log(string.format("[Mesen] Console: %s (pMesenEmu = 0x%X)", state.consoleName, state.globalAddr or 0))
    for i, r in ipairs(emuRegions) do
      local vStart = r.addr or 0
      local vEnd   = vStart + (r.size or 0)
      local tag    = "[" .. (r.note or "") .. "]"
      log(string.format("  ├─ Region %d %-28s : Host=0x%X -> Virt=[0x%X - 0x%X] (Size: 0x%X | %s)",
        i, tag, r.base, vStart, vEnd, r.size or 0, (r.enable ~= false) and "Active" or "Standby"))
    end
    log(T("log_syncing", #emuRegions, activeCount))
    log("==================================================================")

    local slots = emurpm.syncAdapterRegions(adapter, emuRegions, scanProfile, false)
    state.lastRam        = mainRamPtr
    state.lastSlotAddr   = mainSlotAddr
    state.lastClusterSig = newSig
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
  state.coreFailCount  = 0
  state.coreFailLogged = false
  if getOpenedProcessID() ~= state.lastPid then
    state.globalAddr = nil
    state.lastPid    = getOpenedProcessID()
  end
  adapter.scanOnce(false)

  if state.lastClusterSig == nil then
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
    pcall(adapter.scanOnce, false)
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
  state.isScanning     = false
  state.lastPid        = 0
  state.globalAddr     = nil
  state.coreFailCount  = 0
  state.coreFailLogged = false
  resetGameCache()
  clearConsoleSyms()
  pcall(unregisterSymbol, "pMesenEmu")
end

return adapter