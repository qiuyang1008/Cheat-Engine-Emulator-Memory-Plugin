-- EmuRPM Adapter: Eden / Yuzu Forks (Nintendo Switch, 64-bit AArch64 Horizon OS)
if not emurpm then return nil end

-- ============================================================================
-- [用户自定义配置] 主堆 (NsHeap) 内部空隙合并阈值
-- 1. 留空 "" (默认)：按自动识别的游戏引擎匹配 (Unity=64MB, UE虚幻=64MB, 其他游戏=32MB)
-- 2. 自定义填写：无空格非负数，可选单位 K/KB/M/MB (不区分大小写)；省略单位默认按 MB 处理
--    示例："64MB"、"512KB"、"32" (即32MB)、"0" 或 "0MB" (显式关闭跨空隙合并)
-- ============================================================================
local CUSTOM_HEAP_MERGE_GAP = ""

local adapter = {
  id       = "eden",
  name     = "Eden",
  version  = "2.1.0",
  priority = 50
}

local isValidPtr       = emurpm.isValidPtr
local alignUp          = emurpm.alignUp
local readSignedInt32  = emurpm.readSignedInt32
local withNativeMemory = emurpm.withNativeMemory
local regSym           = emurpm.regSym
local T                = emurpm.T
local TF               = emurpm.TF
local log              = emurpm.log

-- Switch 扫描配置 (64位 AArch64 架构，显式指定 ptrMode = 0)
local EdenScanProfile = {
  type3B     = false,
  be2        = false,
  be3        = false,
  be4        = false,
  noFastScan = false,
  ptrMode    = 0
}

local BASE_SYMS = {
  "NsArenaBase",
  "NsMain", "NsMainData", "NsMainSize", "NsMainHost",
  "NsHeap", "NsHeapBody", "NsHeapSize", "NsHeapHost",
  "NsAlias", "NsAliasSize", "NsAliasHost",
  "GameROM", "GameRAM", "GameSRAM"
}

local state = {
  timer             = nil,
  isScanning        = false,
  lastPid           = 0,
  lastMainHost      = 0,
  lastMainSize      = 0,
  lastMod0Off       = 0,
  lastCoreSig       = nil,
  lockedOriginBlock = nil,
  lockedIntervals   = {},
  cachedEngineHost  = 0,
  cachedEngineName  = "Other",
  customGapBytes    = nil,
  customGapDesc     = nil,
  tickCounter       = 0,
  lastTimerErr      = nil,
  idleMisses        = 0,
  idleTick          = 0,
  maxHeapReg        = 8,
  maxAliasReg       = 8,
  maxSubSdkReg      = 4
}

local IDLE_BACKOFF_DIV = 3

local function isIdleState()
  return state.lastMainHost == 0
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
  for _, s in ipairs(BASE_SYMS) do
    pcall(unregisterSymbol, s)
  end
  for i = 2, math.max(8, state.maxHeapReg) do
    pcall(unregisterSymbol, "NsHeap" .. i)
    pcall(unregisterSymbol, "NsHeap" .. i .. "Size")
  end
  for i = 2, math.max(8, state.maxAliasReg) do
    pcall(unregisterSymbol, "NsAlias" .. i)
    pcall(unregisterSymbol, "NsAlias" .. i .. "Size")
  end
  for i = 0, math.max(4, state.maxSubSdkReg) do
    pcall(unregisterSymbol, "NsSubSdk" .. i)
    pcall(unregisterSymbol, "NsSubSdk" .. i .. "Size")
  end
end

local function resetCache()
  state.lastMainHost      = 0
  state.lastMainSize      = 0
  state.lastMod0Off       = 0
  state.lastCoreSig       = nil
  state.lockedOriginBlock = nil
  state.lockedIntervals   = {}
  state.cachedEngineHost  = 0
  state.cachedEngineName  = "Other"
  state.tickCounter       = 0
end

local function handleGameClosed()
  if state.lastCoreSig ~= nil or state.lastMainHost ~= 0 then
    resetCache()
    clearSyms()
    emurpm.onAdapterGameClosed(adapter)
    log(T("log_adapter_closed", adapter.name))
  end
end

-- ==================== 1. 自定义合并阈值校验与游戏引擎自动识别 ====================
local function initCustomHeapMergeGap()
  state.customGapBytes = nil
  state.customGapDesc  = nil

  local regGap = emurpm.settings and emurpm.settings.Value["switch_heap_merge_gap"] or ""
  local effectiveCfg = (regGap ~= nil and regGap ~= "") and regGap or CUSTOM_HEAP_MERGE_GAP
  if effectiveCfg == nil or effectiveCfg == "" then return end

  local valType = type(effectiveCfg)
  local rawStr  = nil
  if valType == "string" then
    rawStr = effectiveCfg
  elseif valType == "number" then
    if effectiveCfg >= 0 and effectiveCfg == effectiveCfg and effectiveCfg < math.huge then
      rawStr = tostring(effectiveCfg)
    end
  end

  local numStr, unitStr = nil, nil
  if rawStr then
    numStr, unitStr = rawStr:match("^(%d+%.?%d*)([kKmM]?[bB]?)$")
    if unitStr and unitStr ~= "" and (not unitStr:match("^[kKmM][bB]?$")) then
      numStr, unitStr = nil, nil
    end
  end

  local hasTrailingDot = numStr and (numStr:sub(-1) == ".") or false
  local numVal         = (numStr and (not hasTrailingDot)) and tonumber(numStr) or nil

  if (not numVal) or (numVal < 0) then
    log(TF("ns_gap_invalid",
      "[%s] Invalid CUSTOM_HEAP_MERGE_GAP = %q (use non-negative number + optional K/KB/M/MB); using engine default.",
      adapter.name, tostring(effectiveCfg)))
    return
  end

  if (not unitStr) or unitStr == "" then
    state.customGapBytes = math.floor(numVal * 0x100000)
    state.customGapDesc  = TF("ns_gap_custom_mb", "%sMB (Custom)", numStr)
  else
    local uPrefix = unitStr:upper():sub(1, 1)
    if uPrefix == "M" then
      state.customGapBytes = math.floor(numVal * 0x100000)
      state.customGapDesc  = TF("ns_gap_custom_mb", "%sMB (Custom)", numStr)
    elseif uPrefix == "K" then
      state.customGapBytes = math.floor(numVal * 0x400)
      state.customGapDesc  = TF("ns_gap_custom_kb", "%sKB (Custom)", numStr)
    end
  end
end

local function resolveHeapMergeGap(engineName)
  if state.customGapBytes ~= nil then
    return state.customGapBytes, state.customGapDesc
  end
  local defaultMb   = (engineName == "Unity" or engineName == "UE") and 64 or 32
  local displayEng  = (engineName == "Other") and TF("ns_engine_other", "Other") or engineName
  return defaultMb * 0x100000, TF("ns_gap_auto", "%dMB (Auto: %s)", defaultMb, displayEng)
end

local function bytesToAsciiLower(bList)
  if not bList or #bList == 0 then return "" end
  local chars = {}
  for i = 1, #bList do
    local b = bList[i]
    if b >= 0x41 and b <= 0x5A then
      chars[i] = string.char(b + 32)
    elseif (b >= 0x61 and b <= 0x7A) or (b >= 0x30 and b <= 0x39)
           or b == 0x2B or b == 0x2D or b == 0x5F or b == 0x2E or b == 0x5C or b == 0x2F then
      chars[i] = string.char(b)
    else
      chars[i] = " "
    end
  end
  return table.concat(chars)
end

local function matchEngineFromText(txt)
  if not txt or txt == "" then return nil end
  if txt:find("unitytechnologies", 1, true)
     or txt:find("gameassembly", 1, true)
     or txt:find("il2cpp_", 1, true)
     or txt:find("switchplayer", 1, true)
     or txt:find("unityengine", 1, true) then
    return "Unity"
  end
  if txt:find("unrealengine", 1, true)
     or txt:find("epicgames", 1, true)
     or txt:find("-switch-shipping", 1, true)
     or txt:find("fmallocbinned", 1, true)
     or txt:find("ue4-", 1, true)
     or txt:find("ue5-", 1, true) then
    return "UE"
  end
  return nil
end

local function detectSwitchGameEngine(mainNso, candidateRegions, mainDataHost)
  if state.cachedEngineHost == mainNso.hostBase and state.cachedEngineName then
    return state.cachedEngineName
  end

  local hostBase  = mainNso.hostBase
  local totalSize = mainNso.totalSize
  local detected  = nil

  local dynRel      = mainNso.mod0Off + (mainNso.dynOff or 0)
  local minElfRoOff = nil
  if dynRel > 0 and (dynRel + 0x100) <= totalSize then
    local dynAddr   = hostBase + dynRel
    local strtabOff = nil
    local strtabSz  = 0
    for i = 0, 48 do
      local dTag = readQword(dynAddr + i * 16)
      local dVal = readQword(dynAddr + i * 16 + 8)
      if not dTag or dTag == 0 then break end
      if dTag == 5 then strtabOff = dVal end
      if dTag == 10 then strtabSz = dVal end
      if (dTag == 4 or dTag == 5 or dTag == 6 or dTag == 7) and dVal and dVal > 0 and dVal < totalSize then
        if (not minElfRoOff) or (dVal < minElfRoOff) then minElfRoOff = dVal end
      end
    end
    if strtabOff and strtabOff > 0 and strtabOff < totalSize then
      local readLen = math.min(strtabSz > 0 and strtabSz or 0x10000, 0x10000, totalSize - strtabOff)
      if readLen > 64 then
        detected = matchEngineFromText(bytesToAsciiLower(readBytes(hostBase + strtabOff, readLen, true)))
      end
    end
  end

  local firstRoAddr = nil
  if not detected then
    local roCandidates = {}
    if minElfRoOff then
      local alignedRo = minElfRoOff & ~0xFFF
      for back = 0, 0x4000, 0x1000 do
        if alignedRo >= back and (alignedRo - back) > 0 then
          roCandidates[#roCandidates + 1] = hostBase + alignedRo - back
        end
      end
    end
    for _, r in ipairs(candidateRegions or {}) do
      if r.BaseAddress > hostBase and r.BaseAddress < (hostBase + totalSize) and r.Protect == 0x02 then
        roCandidates[#roCandidates + 1] = r.BaseAddress
      end
    end
    for _, roAddr in ipairs(roCandidates) do
      if not firstRoAddr then firstRoAddr = roAddr end
      local z    = readInteger(roAddr)
      local pLen = readInteger(roAddr + 4)
      if z == 0 and pLen and pLen >= 4 and pLen <= 512 then
        firstRoAddr = roAddr
        detected = matchEngineFromText(bytesToAsciiLower(readBytes(roAddr + 8, math.min(pLen, 256), true)))
        if detected then break end
      end
    end
  end

  if not detected and firstRoAddr and firstRoAddr > hostBase and firstRoAddr < (hostBase + totalSize) then
    local frontLen = math.min(0x40000, (hostBase + totalSize) - firstRoAddr)
    if frontLen > 0x1000 then
      detected = matchEngineFromText(bytesToAsciiLower(readBytes(firstRoAddr, frontLen, true)))
    end
  end
  if not detected and mainDataHost and mainDataHost > hostBase then
    local scanSize = math.min(0x80000, mainDataHost - hostBase)
    if scanSize > 0x1000 then
      detected = matchEngineFromText(bytesToAsciiLower(readBytes(mainDataHost - scanSize, scanSize, true)))
    end
  end

  state.cachedEngineHost = mainNso.hostBase
  state.cachedEngineName = detected or "Other"
  return state.cachedEngineName
end

-- ==================== 2. 解析 NSO 的 MOD0 头与真实 Guest 虚拟基址 ====================
local function resolveGuestNsoBase(hostBase, totalSize, mod0Off, dynOff, modObjOff)
  local dynRel    = mod0Off + dynOff
  local modObjRel = mod0Off + modObjOff
  if modObjRel > 0 and (modObjRel + 0x48) <= totalSize then
    local roAddr = hostBase + modObjRel
    for off = 0x10, 0x38, 8 do
      local qBase = readQword(roAddr + off)
      local qDyn  = readQword(roAddr + off + 8)
      if qBase and qDyn and qBase >= 0x100000 and qBase < 0x8000000000
         and (qBase % 0x1000) == 0 and (qDyn - qBase) == dynRel then
        return qBase
      end
    end
  end

  if dynRel > 0 and (dynRel + 0x100) <= totalSize then
    local dynAddr = hostBase + dynRel
    local relaOff = nil
    for i = 0, 48 do
      local dTag = readQword(dynAddr + i * 16)
      local dVal = readQword(dynAddr + i * 16 + 8)
      if not dTag or dTag == 0 then break end
      if dTag == 7 then relaOff = dVal; break end
    end
    if relaOff and relaOff > 0 and (relaOff + 24) <= totalSize then
      local relaAddr  = hostBase + relaOff
      local candVotes = {}
      local bestCand, bestVotes = nil, 0
      for i = 0, 511 do
        if (relaOff + (i + 1) * 24) > totalSize then break end
        local rOffset = readQword(relaAddr + i * 24)
        local rInfo   = readQword(relaAddr + i * 24 + 8)
        local rAddend = readQword(relaAddr + i * 24 + 16)
        if not rOffset or not rInfo or not rAddend then break end
        if (rInfo & 0xFFFFFFFF) == 0x403
           and rOffset > 0 and (rOffset + 8) <= totalSize
           and rAddend > 0 and rAddend < totalSize then
          local targetVal = readQword(hostBase + rOffset)
          if targetVal and targetVal > rAddend then
            local candBase = targetVal - rAddend
            if candBase >= 0x100000 and candBase < 0x8000000000 and (candBase % 0x1000) == 0 then
              local v = (candVotes[candBase] or 0) + 1
              candVotes[candBase] = v
              if v > bestVotes then bestVotes = v; bestCand = candBase end
              if v >= 3 then return candBase end
            end
          end
        end
      end
      if bestCand then return bestCand end
    end
  end

  return nil
end

local function probeNsoAt(baseAddr, protect)
  if (baseAddr % 0x1000) ~= 0 then return nil end
  local firstWord = readInteger(baseAddr)
  if not firstWord or firstWord == 0x30444F4D then return nil end

  local mod0Off = readInteger(baseAddr + 4)
  if not mod0Off or mod0Off < 8 or mod0Off > 0x10000000 or (mod0Off % 4) ~= 0 then return nil end
  if readInteger(baseAddr + mod0Off) ~= 0x30444F4D then return nil end

  local dynOff      = readSignedInt32(baseAddr + mod0Off + 0x04)
  local bssStartOff = readSignedInt32(baseAddr + mod0Off + 0x08)
  local bssEndOff   = readSignedInt32(baseAddr + mod0Off + 0x0C)
  local modObjOff   = readSignedInt32(baseAddr + mod0Off + 0x18)
  if not dynOff or not bssStartOff or not bssEndOff or not modObjOff then return nil end

  local bssStartRel = mod0Off + bssStartOff
  local bssEndRel   = mod0Off + bssEndOff
  if bssEndRel <= 0 or bssEndRel < bssStartRel then return nil end

  local totalSize = alignUp(bssEndRel, 0x1000)
  if totalSize < 0x1000 or totalSize > 0x40000000 then return nil end

  local guestBase = resolveGuestNsoBase(baseAddr, totalSize, mod0Off, dynOff, modObjOff)
  local arenaBase = (guestBase and baseAddr > guestBase) and (baseAddr - guestBase) or nil

  return {
    hostBase    = baseAddr,
    totalSize   = totalSize,
    mod0Off     = mod0Off,
    dynOff      = dynOff,
    bssStartRel = math.max(0, bssStartRel),
    guestBase   = guestBase,
    arenaBase   = arenaBase,
    protect     = protect or 0x02
  }
end

local function mergeIntoLockedIntervals(currentBlocks, bestArenaBase)
  local combined = {}
  for _, iv in ipairs(state.lockedIntervals or {}) do
    combined[#combined + 1] = { guestStart = iv.guestStart, guestEnd = iv.guestEnd }
  end
  for _, b in ipairs(currentBlocks or {}) do
    combined[#combined + 1] = { guestStart = b.guestAddr, guestEnd = b.guestAddr + b.size }
  end
  if #combined == 0 then return {} end

  table.sort(combined, function(a, b)
    if a.guestStart ~= b.guestStart then return a.guestStart < b.guestStart end
    return a.guestEnd < b.guestEnd
  end)

  local merged = { combined[1] }
  for i = 2, #combined do
    local prev = merged[#merged]
    local curr = combined[i]
    if curr.guestStart <= prev.guestEnd then
      if curr.guestEnd > prev.guestEnd then prev.guestEnd = curr.guestEnd end
    else
      merged[#merged + 1] = curr
    end
  end

  state.lockedIntervals = merged

  local resultBlocks = {}
  for _, iv in ipairs(merged) do
    resultBlocks[#resultBlocks + 1] = {
      hostBase  = bestArenaBase + iv.guestStart,
      guestAddr = iv.guestStart,
      size      = iv.guestEnd - iv.guestStart
    }
  end
  return resultBlocks
end

-- ==================== 3. 枚举并识别 [040]NsMain / [041]NsHeap1..K / [042]NsAlias1..N / NsSubSdk0..M ====================
local function scanEdenMemory(forceResync)
  if not forceResync then
    state.tickCounter = (state.tickCounter + 1) % 4
    if state.lastMainHost ~= 0 and state.lastCoreSig ~= nil and state.tickCounter ~= 1 then
      if readInteger(state.lastMainHost + state.lastMod0Off) == 0x30444F4D then
        return "unchanged"
      end
    end
  end

  local rawRegions = enumMemoryRegions()
  if not rawRegions or #rawRegions == 0 then return "closed" end

  local candidateRegions = {}
  for _, r in ipairs(rawRegions) do
    local st      = r.State or 0x1000
    local mType   = r.Type or 0x40000
    local prot    = r.Protect or 0
    local lowProt = prot & 0xFF
    local isGuard = (prot & 0x100) ~= 0

    if st == 0x1000 and (not isGuard)
       and (mType == 0x40000 or mType == 0x20000)
       and (lowProt == 0x02 or lowProt == 0x04 or lowProt == 0x20 or lowProt == 0x40)
       and r.RegionSize and r.RegionSize >= 0x1000 then
      candidateRegions[#candidateRegions + 1] = {
        BaseAddress = r.BaseAddress,
        RegionSize  = r.RegionSize,
        Protect     = lowProt,
        Type        = mType
      }
    end
  end

  if #candidateRegions == 0 then return "closed" end
  table.sort(candidateRegions, function(a, b) return a.BaseAddress < b.BaseAddress end)

  local discoveredNsos, seenNsoAddrs = {}, {}
  local function addAndChainNso(startAddr, prot)
    local currAddr = startAddr
    for _ = 1, 14 do
      if seenNsoAddrs[currAddr] then break end
      local nso = probeNsoAt(currAddr, prot)
      if not nso then break end

      seenNsoAddrs[currAddr] = true
      discoveredNsos[#discoveredNsos + 1] = nso

      local nextBase, foundNext = currAddr + nso.totalSize, nil
      for gap = 0, 0x4000, 0x1000 do
        if not seenNsoAddrs[nextBase + gap] and probeNsoAt(nextBase + gap, prot) then
          foundNext = nextBase + gap
          break
        end
      end
      if not foundNext then break end
      currAddr = foundNext
    end
  end

  for _, r in ipairs(candidateRegions) do
    if r.RegionSize >= 0x1000 and (r.Protect == 0x02 or r.Protect == 0x04) then
      addAndChainNso(r.BaseAddress, r.Protect)
    end
  end

  if #discoveredNsos == 0 then return "closed" end
  table.sort(discoveredNsos, function(a, b) return a.hostBase < b.hostBase end)

  local codeClusters = {}
  for _, nso in ipairs(discoveredNsos) do
    local lastCluster = codeClusters[#codeClusters]
    if (not lastCluster) or (nso.hostBase - lastCluster[#lastCluster].hostBase > 0x20000000) then
      codeClusters[#codeClusters + 1] = { nso }
    else
      lastCluster[#lastCluster + 1] = nso
    end
  end

  local bestCluster, bestClusterIdx, bestArenaBase, bestScore = nil, nil, nil, -1
  for cIdx, cluster in ipairs(codeClusters) do
    local arenaVotes, resolvedArena, maxNsoSize, hasReadOnlyCode = {}, nil, 0, false
    for _, nso in ipairs(cluster) do
      if nso.totalSize > maxNsoSize then maxNsoSize = nso.totalSize end
      if nso.protect == 0x02 then hasReadOnlyCode = true end
      if nso.arenaBase and (nso.arenaBase % 0x10000) == 0 then
        arenaVotes[nso.arenaBase] = (arenaVotes[nso.arenaBase] or 0) + 1
        if not resolvedArena or arenaVotes[nso.arenaBase] > arenaVotes[resolvedArena] then
          resolvedArena = nso.arenaBase
        end
      end
    end

    if resolvedArena then
      local score = (maxNsoSize // 0x10000)
      if hasReadOnlyCode then score = score + 100000 end
      if resolvedArena > 0 and (resolvedArena % 0x10000000) == 0 then score = score + 50000 end
      if #cluster >= 2 then score = score + 10000 end
      if score > bestScore then
        bestScore, bestCluster, bestClusterIdx, bestArenaBase = score, cluster, cIdx, resolvedArena
      end
    end
  end

  if not bestCluster or not bestArenaBase or bestArenaBase <= 0 then return "loading" end

  local backingRanges = {}
  for cIdx, cluster in ipairs(codeClusters) do
    if cIdx ~= bestClusterIdx then
      backingRanges[#backingRanges + 1] = {
        startAddr = cluster[1].hostBase - 0x10000000,
        endAddr   = cluster[#cluster].hostBase + 0x200000000
      }
    end
  end
  local function isInBackingPool(addr)
    for _, br in ipairs(backingRanges) do
      if addr >= br.startAddr and addr < br.endAddr then return true end
    end
    return false
  end

  for _, nso in ipairs(bestCluster) do
    if not nso.guestBase or (nso.hostBase - nso.guestBase) ~= bestArenaBase then
      nso.guestBase = nso.hostBase - bestArenaBase
    end
  end

  local mainIdx = (#bestCluster >= 2 and bestCluster[1].totalSize < 0x40000) and 2 or 1
  local mainNso = bestCluster[mainIdx]

  if mainNso.hostBase ~= state.lastMainHost or mainNso.totalSize ~= state.lastMainSize then
    state.lockedOriginBlock = nil
    state.lockedIntervals   = {}
    state.cachedEngineHost  = 0
  end

  local subSdkList = {}
  local sdkIdx = (#bestCluster > mainIdx) and #bestCluster or -1
  for i = mainIdx + 1, #bestCluster do
    if i ~= sdkIdx then subSdkList[#subSdkList + 1] = bestCluster[i] end
  end

  local mainDataVirt   = mainNso.guestBase + mainNso.bssStartRel
  local mainDataHost   = mainNso.hostBase + mainNso.bssStartRel
  local lastCodeNso    = bestCluster[#bestCluster]
  local codeClusterEnd = lastCodeNso.hostBase + lastCodeNso.totalSize

  for _, r in ipairs(candidateRegions) do
    if r.Protect == 0x04 and r.BaseAddress > mainNso.hostBase and r.BaseAddress < (mainNso.hostBase + mainNso.totalSize) then
      mainDataHost = r.BaseAddress
      mainDataVirt = mainNso.guestBase + (r.BaseAddress - mainNso.hostBase)
      break
    end
  end

  local engineName = detectSwitchGameEngine(mainNso, candidateRegions, mainDataHost)
  local heapMergeGapBytes, mergeGapDesc = resolveHeapMergeGap(engineName)

  local minDynHost      = math.max(codeClusterEnd, bestArenaBase + 0x100000000)
  local arenaLimit      = bestArenaBase + 0x8000000000
  local rawMergedBlocks = {}

  for _, r in ipairs(candidateRegions) do
    if r.BaseAddress >= minDynHost and r.BaseAddress < arenaLimit and (not isInBackingPool(r.BaseAddress)) then
      local isWritable = (r.Protect == 0x04 or r.Protect == 0x40)
      local prev = rawMergedBlocks[#rawMergedBlocks]
      if prev and (prev.hostBase + prev.size == r.BaseAddress) then
        prev.size = prev.size + r.RegionSize
        if isWritable then prev.hasRw = true end
      else
        rawMergedBlocks[#rawMergedBlocks + 1] = {
          hostBase  = r.BaseAddress,
          guestAddr = r.BaseAddress - bestArenaBase,
          size      = r.RegionSize,
          hasRw     = isWritable
        }
      end
    end
  end

  local currentScanBlocks = {}
  for _, b in ipairs(rawMergedBlocks) do
    if b.hasRw then
      local is2MbOriginHeader = ((b.guestAddr % 0x200000) == 0) and (b.size >= 0x4000)
      if (b.size >= 0x200000 or is2MbOriginHeader) and (b.guestAddr % 0x1000) == 0 then
        currentScanBlocks[#currentScanBlocks + 1] = b
      end
    end
  end

  local dataBlocks = mergeIntoLockedIntervals(currentScanBlocks, bestArenaBase)

  local rwClusters = {}
  for _, b in ipairs(dataBlocks) do
    local lastC = rwClusters[#rwClusters]
    if (not lastC) or (b.guestAddr - (lastC[#lastC].guestAddr + lastC[#lastC].size) >= 0x20000000) then
      rwClusters[#rwClusters + 1] = { b }
    else
      lastC[#lastC + 1] = b
    end
  end

  local heapClusterIdx, bestHeapBlockSize = nil, -1
  for cIdx, cl in ipairs(rwClusters) do
    for _, b in ipairs(cl) do
      if b.size > bestHeapBlockSize then bestHeapBlockSize = b.size; heapClusterIdx = cIdx end
    end
  end

  local heapBlocks, largestHeapBlock, aliasCandidates = {}, nil, {}

  if heapClusterIdx then
    local rawHCluster = rwClusters[heapClusterIdx]

    if (rawHCluster[1].guestAddr % 0x200000) == 0 then
      if (not state.lockedOriginBlock) or (rawHCluster[1].guestAddr < state.lockedOriginBlock.guestAddr) then
        state.lockedOriginBlock = {
          hostBase  = rawHCluster[1].hostBase,
          guestAddr = rawHCluster[1].guestAddr,
          size      = math.max(rawHCluster[1].size, 0x10000)
        }
      elseif rawHCluster[1].guestAddr == state.lockedOriginBlock.guestAddr and rawHCluster[1].size > state.lockedOriginBlock.size then
        state.lockedOriginBlock.size = rawHCluster[1].size
      end
    end

    local preHeapList = {}
    if state.lockedOriginBlock and (state.lockedOriginBlock.guestAddr + state.lockedOriginBlock.size) <= rawHCluster[1].guestAddr then
      preHeapList[#preHeapList + 1] = {
        hostBase  = state.lockedOriginBlock.hostBase,
        guestAddr = state.lockedOriginBlock.guestAddr,
        size      = state.lockedOriginBlock.size
      }
    end
    for i = 1, #rawHCluster do
      local blk = rawHCluster[i]
      if (#preHeapList == 0) or (blk.size >= 0x200000) then
        preHeapList[#preHeapList + 1] = { hostBase = blk.hostBase, guestAddr = blk.guestAddr, size = blk.size }
      end
    end

    for _, blk in ipairs(preHeapList) do
      local prev = heapBlocks[#heapBlocks]
      if prev and (blk.guestAddr - (prev.guestAddr + prev.size) <= heapMergeGapBytes) then
        local newEnd = math.max(prev.guestAddr + prev.size, blk.guestAddr + blk.size)
        prev.size = newEnd - prev.guestAddr
      else
        heapBlocks[#heapBlocks + 1] = blk
      end
    end

    if #heapBlocks > 0 then mergeIntoLockedIntervals(heapBlocks, bestArenaBase) end

    for _, blk in ipairs(heapBlocks) do
      if (not largestHeapBlock) or (blk.size > largestHeapBlock.size) then largestHeapBlock = blk end
    end

    for cIdx, cl in ipairs(rwClusters) do
      if cIdx ~= heapClusterIdx then
        for _, b in ipairs(cl) do
          if b.size >= 0x200000 then aliasCandidates[#aliasCandidates + 1] = b end
        end
      end
    end
  end

  if #heapBlocks == 0 then return "loading" end
  if not largestHeapBlock then largestHeapBlock = heapBlocks[1] end
  table.sort(aliasCandidates, function(a, b) return a.guestAddr < b.guestAddr end)

  local hardMaxRegions = emurpm.HARD_MAX_REGIONS or 128
  local emuRegions     = {}
  local unpackFn = table.unpack or unpack
  local function pushRegion(noteKey, noteFallback, noteArgs, hostBase, guestAddr, size, enable)
    if #emuRegions < hardMaxRegions then
      emuRegions[#emuRegions + 1] = {
        note         = TF(noteKey, noteFallback, unpackFn(noteArgs or {})),
        noteKey      = noteKey,
        noteFallback = noteFallback,
        noteArgs     = noteArgs,
        base         = hostBase,
        addr         = guestAddr,
        size         = size,
        enable       = (enable ~= false)
      }
    end
  end

  pushRegion("note_ns_main", "Switch Main (NsMain)", nil, mainNso.hostBase, mainNso.guestBase, mainNso.totalSize, true)

  if #heapBlocks == 1 then
    pushRegion("note_ns_heap", "Switch Heap (NsHeap)", nil, heapBlocks[1].hostBase, heapBlocks[1].guestAddr, heapBlocks[1].size, true)
  else
    for idx, hBlk in ipairs(heapBlocks) do
      local symName = (idx == 1) and "NsHeap" or ("NsHeap" .. idx)
      pushRegion("note_ns_heap_n", "Switch Heap %d (%s)", { idx, symName }, hBlk.hostBase, hBlk.guestAddr, hBlk.size, true)
    end
  end

  for idx, aBlk in ipairs(aliasCandidates) do
    local symName = (idx == 1) and "NsAlias" or ("NsAlias" .. idx)
    pushRegion("note_ns_alias_n", "Switch Alias %d (%s)", { idx, symName }, aBlk.hostBase, aBlk.guestAddr, aBlk.size, true)
  end

  for idx = 1, #subSdkList do
    local sub = subSdkList[idx]
    local symName = "NsSubSdk" .. (idx - 1)
    pushRegion("note_ns_subsdk_n", "Switch SubSdk %d (%s)", { idx - 1, symName }, sub.hostBase, sub.guestBase, sub.totalSize, false)
  end

  local coreSigParts = {
    string.format("A:%X", bestArenaBase),
    string.format("M:%X:%X", mainNso.guestBase, mainNso.totalSize),
    string.format("GAP:%X", heapMergeGapBytes),
    string.format("SUB:%d", #subSdkList)
  }
  for idx, hBlk in ipairs(heapBlocks) do
    coreSigParts[#coreSigParts + 1] = string.format("HP%d:%X:%X", idx, hBlk.guestAddr, hBlk.size)
  end
  for idx, aBlk in ipairs(aliasCandidates) do
    coreSigParts[#coreSigParts + 1] = string.format("AL%d:%X:%X", idx, aBlk.guestAddr, aBlk.size)
  end

  local newCoreSig = table.concat(coreSigParts, "|")
  if (not forceResync) and newCoreSig == state.lastCoreSig then return "unchanged" end

  local isIncrementalUpdate = (state.lastCoreSig ~= nil and state.lastMainHost == mainNso.hostBase and state.lastMainSize == mainNso.totalSize)
  local heapFirst           = heapBlocks[1]
  local heapLast            = heapBlocks[#heapBlocks]
  local heapTotalSpan       = (heapLast.guestAddr + heapLast.size) - heapFirst.guestAddr

  clearSyms()
  state.maxHeapReg   = math.max(8, #heapBlocks)
  state.maxAliasReg  = math.max(8, #aliasCandidates)
  state.maxSubSdkReg = math.max(4, #subSdkList)

  regSym("NsArenaBase", bestArenaBase)
  regSym("NsMain",      mainNso.guestBase)
  regSym("NsMainData",  mainDataVirt)
  regSym("NsMainSize",  mainNso.totalSize)
  regSym("NsMainHost",  mainNso.hostBase)
  regSym("GameROM",     mainNso.guestBase)

  regSym("NsHeap",     heapFirst.guestAddr)
  regSym("NsHeapSize", heapTotalSpan)
  regSym("NsHeapHost", heapFirst.hostBase)
  regSym("NsHeapBody", largestHeapBlock.guestAddr)
  regSym("GameRAM",    heapFirst.guestAddr)

  for idx = 2, #heapBlocks do
    regSym("NsHeap" .. idx, heapBlocks[idx].guestAddr)
    regSym("NsHeap" .. idx .. "Size", heapBlocks[idx].size)
  end

  if #aliasCandidates > 0 then
    regSym("NsAlias",     aliasCandidates[1].guestAddr)
    regSym("NsAliasSize", aliasCandidates[1].size)
    regSym("NsAliasHost", aliasCandidates[1].hostBase)
    regSym("GameSRAM",    aliasCandidates[1].guestAddr)
    for idx = 2, #aliasCandidates do
      regSym("NsAlias" .. idx, aliasCandidates[idx].guestAddr)
      regSym("NsAlias" .. idx .. "Size", aliasCandidates[idx].size)
    end
  end

  for idx = 1, #subSdkList do
    local sub = subSdkList[idx]
    regSym("NsSubSdk" .. (idx - 1), sub.guestBase)
    regSym("NsSubSdk" .. (idx - 1) .. "Size", sub.totalSize)
  end

  local activeCount = 0
  for _, r in ipairs(emuRegions) do
    if r.enable ~= false then activeCount = activeCount + 1 end
  end

  local summaryInfo = {
    arenaBase     = bestArenaBase,
    engineName    = engineName,
    mergeGapDesc  = mergeGapDesc,
    mainGuest     = mainNso.guestBase,
    mainData      = mainDataVirt,
    mainSize      = mainNso.totalSize,
    heapGuest     = heapFirst.guestAddr,
    heapCount     = #heapBlocks,
    heapTotalSpan = heapTotalSpan,
    aliasGuest    = (#aliasCandidates > 0) and aliasCandidates[1].guestAddr or nil,
    aliasCount    = #aliasCandidates,
    subSdkCount   = #subSdkList,
    activeCount   = activeCount,
    isUpdate      = isIncrementalUpdate
  }

  return "sync", emuRegions, mainNso.hostBase, mainNso.mod0Off, newCoreSig, summaryInfo
end

function adapter.match(procKey, is64, modSet)
  if not is64 then return false end
  return procKey:match("^eden[%._%-]") ~= nil or procKey == "eden"
      or procKey:match("^yuzu[%._%-]") ~= nil or procKey == "yuzu"
      or procKey:match("^citron[%._%-]") ~= nil or procKey == "citron"
      or procKey:match("^sudachi[%._%-]") ~= nil or procKey == "sudachi"
      or procKey:match("^suyu[%._%-]") ~= nil or procKey == "suyu"
end

function adapter.scanOnce(previewOnly)
  if state.isScanning then return 0 end

  local curPid = getOpenedProcessID()
  if curPid == 0 or (not targetIs64Bit()) then
    if not previewOnly then
      local wasLocked = state.lastMainHost ~= 0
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

  if previewOnly then initCustomHeapMergeGap() end

  local wasLocked = state.lastMainHost ~= 0
  state.isScanning = true
  local ok, action, emuRegions, mainHost, mod0Off, newCoreSig, info = pcall(withNativeMemory, function()
    return scanEdenMemory(previewOnly == true)
  end)
  state.isScanning = false
  updateIdleBackoff(previewOnly, ok and action or nil, wasLocked)

  if not ok then
    log(T("log_adapter_error", adapter.name, tostring(action)))
    return 0
  end

  if action == "sync" and info then
    if previewOnly then
      return emurpm.syncAdapterRegions(adapter, emuRegions, EdenScanProfile, true)
    end

    local titleTag = info.isUpdate
      and TF("ns_title_update", "Detected dynamic heap growth, refreshed mapping")
      or  TF("ns_title_lock",   "Locked Fastmem Arena")

    log("==================================================================")
    log(string.format("[Eden] %s (NsArenaBase): 0x%X", titleTag, info.arenaBase))
    log(string.format("  ├─ Engine = %s | Heap Merge Gap = %s", info.engineName, info.mergeGapDesc))
    log(string.format("  ├─ [040] NsMain  = 0x%X (Size: 0x%X | NsMainData = 0x%X)",
      info.mainGuest, info.mainSize, info.mainData))
    if info.heapGuest then
      log(string.format("  ├─ [041] NsHeap  = 0x%X (%d segs, Span: 0x%X)",
        info.heapGuest, info.heapCount, info.heapTotalSpan))
    end
    if info.aliasGuest then
      log(string.format("  ├─ [042] NsAlias = 0x%X (%d blocks)", info.aliasGuest, info.aliasCount))
    end
    if info.subSdkCount > 0 then
      log(string.format("  ├─ [Standby] NsSubSdk = %d modules (unchecked by default)", info.subSdkCount))
    end
    log(T("log_syncing", #emuRegions, info.activeCount))
    log("==================================================================")

    local slots = emurpm.syncAdapterRegions(adapter, emuRegions, EdenScanProfile, false)
    state.lastMainHost = mainHost
    state.lastMainSize = info.mainSize
    state.lastMod0Off  = mod0Off
    state.lastCoreSig  = newCoreSig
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

  initCustomHeapMergeGap()
  resetCache()
  resetIdleBackoff()
  state.lastPid = getOpenedProcessID()
  adapter.scanOnce(false)

  if state.lastCoreSig == nil then
    log(T("log_adapter_started", adapter.name))
  end

  if state.timer then
    pcall(function() state.timer.Enabled = false; state.timer.destroy() end)
    state.timer = nil
  end
  state.timer = createTimer(getMainForm())
  state.timer.Interval = 1500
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