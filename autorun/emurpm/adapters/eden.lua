-- EmuRPM Adapter: Eden / Yuzu Forks (Nintendo Switch, 64-bit AArch64 Horizon OS)
-- v2.4.1: Fix cold-start ArenaBase discovery (MOD0 -> KPageTableBase -> RB-Tree live verify)
if not emurpm then return nil end

-- ============================================================================
-- [用户自定义配置] 主堆 / 扩展堆 (NsHeap / NsAlias) 内部空隙合并阈值
-- 1. 留空 "" (默认)：启用 1MB 起步的精确最小间隙自适应合并（自动将每簇收敛至 <= 6 块，并在配置窗状态栏显示实际 Gap）
-- 2. 自定义填写：无空格非负数，可选单位 K/KB/M/MB (不区分大小写)；省略单位默认按 MB 处理
--    示例："16MB"、"512KB"、"32" (即32MB)、"0" 或 "0MB" (显式关闭跨空隙合并)；手动值同时作用于 Heap 与 Alias，不自动放宽
-- ============================================================================
local CUSTOM_HEAP_MERGE_GAP = ""

local adapter = {
  id                     = "eden",
  name                   = "Eden",
  version                = "2.4.1",
  priority               = 50,
  supportsVirtualModules = true
}

local isValidPtr       = emurpm.isValidPtr
local alignUp          = emurpm.alignUp
local readU32FromBytes = emurpm.readU32FromBytes
local readU64FromBytes = emurpm.readU64FromBytes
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
  "NsSdk", "NsSdkSize", "NsSdkHost",
  "GameROM", "GameRAM", "GameSRAM"
}

local CLUSTER_SPLIT_GAP  = 0x80000000 -- 2GB：兜底模式区分 Horizon OS 独立大区 (Heap vs Alias)
local BASE_AUTO_GAP      = 0x00100000 -- 1MB：自动模式精细起步值
local MAX_CLUSTER_BLOCKS = 6          -- 单簇自动收敛目标上限
local AUTO_GAP_TIERS = {
  0x00100000, 0x00200000, 0x00400000, 0x00800000,
  0x01000000, 0x02000000, 0x04000000, 0x08000000,
  0x10000000, 0x20000000, 0x40000000, 0x80000000
}

local state = {
  timer               = nil,
  isScanning          = false,
  lastPid             = 0,
  lastMainHost        = 0,
  lastMainGuest       = 0,
  lastMainSize        = 0,
  lastMod0Off         = 0,
  lastCoreSig         = nil,
  -- 内核页表高速缓存（免去每 6s 全进程 enumMemoryRegions）
  lastPtHost          = 0,
  lastPtAnchor        = 0,
  lastRbRootSlot      = 0,
  lastArenaBase       = 0,
  lastAsEnd           = 0,
  lastAddrBits        = 39,
  -- 防抖单调锁定区间（Heap 与 Alias 严格隔离）
  lockedOriginBlock   = nil,
  lockedIntervals     = {},
  lockedHeapIntervals = {},
  lockedAliasIntervals= {},
  autoHeapGap         = BASE_AUTO_GAP,
  autoAliasGap        = BASE_AUTO_GAP,
  customGapBytes      = nil,
  customGapDesc       = nil,
  tickCounter         = 0,
  lastTimerErr        = nil,
  idleMisses          = 0,
  idleTick            = 0,
  maxHeapReg          = 8,
  maxAliasReg         = 8,
  maxSubSdkReg        = 4
}

local IDLE_BACKOFF_DIV = 3

local function isIdleState()
  return state.lastMainHost == 0
end

local function resetIdleBackoff()
  state.idleMisses = 0
  state.idleTick   = 0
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

local function resetKernelCache()
  state.lastPtHost     = 0
  state.lastPtAnchor   = 0
  state.lastRbRootSlot = 0
  state.lastArenaBase  = 0
  state.lastAsEnd      = 0
  state.lastAddrBits   = 39
end

local function resetCache()
  state.lastMainHost         = 0
  state.lastMainGuest        = 0
  state.lastMainSize         = 0
  state.lastMod0Off          = 0
  state.lastCoreSig          = nil
  state.lockedOriginBlock    = nil
  state.lockedIntervals      = {}
  state.lockedHeapIntervals  = {}
  state.lockedAliasIntervals = {}
  state.autoHeapGap          = BASE_AUTO_GAP
  state.autoAliasGap         = BASE_AUTO_GAP
  state.tickCounter          = 0
  resetKernelCache()
end

local function handleGameClosed()
  if state.lastCoreSig ~= nil or state.lastMainHost ~= 0 then
    resetCache()
    clearSyms()
    emurpm.onAdapterGameClosed(adapter)
    log(T("log_adapter_closed", adapter.name))
  end
end

-- ==================== 1. 自定义合并阈值校验与自适应最小间隙合并 ====================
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

local function formatGapLabel(bytes)
  if (not bytes) or bytes <= 0 then return "0MB" end
  if bytes >= 0x40000000 and (bytes % 0x40000000) == 0 then
    return string.format("%dGB", bytes // 0x40000000)
  end
  if bytes >= 0x100000 then
    if (bytes % 0x100000) == 0 then
      return string.format("%dMB", bytes // 0x100000)
    end
    return string.format("%.1fMB", bytes / 0x100000)
  end
  return string.format("%dKB", math.max(1, bytes // 0x400))
end

local function roundUpGapTier(needGap)
  if (not needGap) or needGap <= BASE_AUTO_GAP then
    return BASE_AUTO_GAP
  end
  for _, tier in ipairs(AUTO_GAP_TIERS) do
    if tier >= needGap then return tier end
  end
  return AUTO_GAP_TIERS[#AUTO_GAP_TIERS]
end

local function mergeBlocksWithGap(blocks, gapBytes)
  if (not blocks) or #blocks == 0 then return {} end
  local sorted = {}
  for i = 1, #blocks do
    local b = blocks[i]
    sorted[i] = { hostBase = b.hostBase, guestAddr = b.guestAddr, size = b.size }
  end
  table.sort(sorted, function(a, b)
    if a.guestAddr ~= b.guestAddr then return a.guestAddr < b.guestAddr end
    return a.size > b.size
  end)

  local merged = { sorted[1] }
  for i = 2, #sorted do
    local prev = merged[#merged]
    local curr = sorted[i]
    if (curr.guestAddr - (prev.guestAddr + prev.size)) <= gapBytes then
      local newEnd = math.max(prev.guestAddr + prev.size, curr.guestAddr + curr.size)
      prev.size = newEnd - prev.guestAddr
    else
      merged[#merged + 1] = curr
    end
  end
  return merged
end

local function coalesceCluster(blocks, floorGap, isCustom)
  if (not blocks) or #blocks == 0 then
    return {}, (isCustom and (floorGap or 0) or math.max(BASE_AUTO_GAP, floorGap or BASE_AUTO_GAP))
  end
  if isCustom then
    local g = floorGap or 0
    return mergeBlocksWithGap(blocks, g), g
  end

  local startGap = math.max(BASE_AUTO_GAP, floorGap or BASE_AUTO_GAP)
  local merged = mergeBlocksWithGap(blocks, startGap)
  if #merged <= MAX_CLUSTER_BLOCKS then
    return merged, startGap
  end

  local gaps = {}
  for i = 2, #merged do
    local prev = merged[i - 1]
    local curr = merged[i]
    gaps[#gaps + 1] = math.max(0, curr.guestAddr - (prev.guestAddr + prev.size))
  end
  table.sort(gaps)
  local needIdx = #merged - MAX_CLUSTER_BLOCKS
  local exactNeedGap = gaps[needIdx] or gaps[#gaps] or startGap
  local chosenGap = math.max(startGap, roundUpGapTier(exactNeedGap))
  local finalMerged = mergeBlocksWithGap(merged, chosenGap)
  return finalMerged, chosenGap
end

local function makeScanProfileWithTip(baseProfile, statusTip)
  local p = {}
  for k, v in pairs(baseProfile) do
    p[k] = v
  end
  p.statusTip = statusTip or ""
  return p
end

local function mergeIntoIntervalPool(pool, currentBlocks, bestArenaBase)
  local combined = {}
  for _, iv in ipairs(pool or {}) do
    combined[#combined + 1] = { guestStart = iv.guestStart, guestEnd = iv.guestEnd }
  end
  for _, b in ipairs(currentBlocks or {}) do
    combined[#combined + 1] = { guestStart = b.guestAddr, guestEnd = b.guestAddr + b.size }
  end
  if #combined == 0 then return {}, {} end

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

  local resultBlocks = {}
  for _, iv in ipairs(merged) do
    resultBlocks[#resultBlocks + 1] = {
      hostBase  = bestArenaBase + iv.guestStart,
      guestAddr = iv.guestStart,
      size      = iv.guestEnd - iv.guestStart
    }
  end
  return resultBlocks, merged
end

-- ==================== 2. NSO 头部与内嵌模块名解析 ====================
local function readS32FromBytes(b, idx)
  local v = readU32FromBytes(b, idx)
  if v >= 0x80000000 then v = v - 0x100000000 end
  return v
end

local function extractLeafName(rawName)
  if type(rawName) ~= "string" or rawName == "" then return nil end
  local leaf = rawName:match("([^\\/]+)$") or rawName
  return (leaf ~= "") and leaf or rawName
end

local function tryReadNsoNameAtPage(pageHost)
  local buf = readBytes(pageHost, 272, true)
  if not buf or #buf < 16 then return nil end
  if buf[1] == 0 and buf[2] == 0 and buf[3] == 0 and buf[4] == 0 then
    local slen = readU32FromBytes(buf, 5)
    if slen >= 2 and slen <= 256 and (8 + slen) < #buf and buf[9 + slen] == 0 then
      local chars, letters = {}, 0
      for k = 0, slen - 1 do
        local c = buf[9 + k]
        if c < 0x20 or c > 0x7E then return nil end
        if (c >= 0x41 and c <= 0x5A) or (c >= 0x61 and c <= 0x7A) then letters = letters + 1 end
        chars[k + 1] = string.char(c)
      end
      if letters >= 2 then
        return extractLeafName(table.concat(chars))
      end
    end
  end
  return nil
end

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

local function probeNsoAt(baseAddr, protect, skipGuestResolve)
  if (baseAddr % 0x1000) ~= 0 then return nil end
  local firstWord = readInteger(baseAddr)
  if not firstWord or firstWord == 0x30444F4D then return nil end

  local mod0Off = readInteger(baseAddr + 4)
  if not mod0Off or mod0Off < 8 or mod0Off > 0x10000000 or (mod0Off % 4) ~= 0 then return nil end
  if readInteger(baseAddr + mod0Off) ~= 0x30444F4D then return nil end

  local hdr = readBytes(baseAddr + mod0Off, 0x1C, true)
  if not hdr or #hdr < 0x1C then return nil end
  local dynOff      = readS32FromBytes(hdr, 5)
  local bssStartOff = readS32FromBytes(hdr, 9)
  local bssEndOff   = readS32FromBytes(hdr, 13)
  local modObjOff   = readS32FromBytes(hdr, 25)

  local bssStartRel = mod0Off + bssStartOff
  local bssEndRel   = (bssEndOff > 0) and (mod0Off + bssEndOff) or 0x4000
  if bssEndRel <= 0 or bssEndRel < bssStartRel then return nil end

  local totalSize = alignUp(bssEndRel, 0x1000)
  if totalSize < 0x1000 or totalSize > 0x40000000 then return nil end

  local guestBase, arenaBase = nil, nil
  if not skipGuestResolve then
    guestBase = resolveGuestNsoBase(baseAddr, totalSize, mod0Off, dynOff, modObjOff)
    arenaBase = (guestBase and baseAddr > guestBase) and (baseAddr - guestBase) or nil
  end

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

-- ==================== 3. NSO 快速定位 ArenaBase（绕过 CE enumMemoryRegions 缺 MEM_RESERVE 限制） ====================
local function discoverArenaAndNsos(rawRegions)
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

  if #candidateRegions == 0 then return nil, "closed" end
  table.sort(candidateRegions, function(a, b) return a.BaseAddress < b.BaseAddress end)

  local discoveredNsos, seenNsoAddrs = {}, {}
  local function addAndChainNso(startAddr, prot)
    local currAddr = startAddr
    for _ = 1, 14 do
      if seenNsoAddrs[currAddr] then break end
      local nso = probeNsoAt(currAddr, prot, false)
      if not nso then break end

      seenNsoAddrs[currAddr] = true
      discoveredNsos[#discoveredNsos + 1] = nso

      local nextBase, foundNext = currAddr + nso.totalSize, nil
      for gap = 0, 0x4000, 0x1000 do
        if not seenNsoAddrs[nextBase + gap] and probeNsoAt(nextBase + gap, prot, false) then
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

  if #discoveredNsos == 0 then return nil, "closed" end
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

  if not bestCluster or not bestArenaBase or bestArenaBase <= 0 then
    return nil, "loading"
  end

  for _, nso in ipairs(bestCluster) do
    if not nso.guestBase or (nso.hostBase - nso.guestBase) ~= bestArenaBase then
      nso.guestBase = nso.hostBase - bestArenaBase
    end
  end

  local mainIdx = (#bestCluster >= 2 and bestCluster[1].totalSize < 0x40000) and 2 or 1
  return {
    candidateRegions = candidateRegions,
    codeClusters     = codeClusters,
    bestCluster      = bestCluster,
    bestClusterIdx   = bestClusterIdx,
    bestArenaBase    = bestArenaBase,
    mainIdx          = mainIdx,
    mainNso          = bestCluster[mainIdx]
  }, "ok"
end

-- ==================== 4. 内核主路：KPageTableBase + KMemoryBlock 红黑树 ====================
local function isValidRbRootNode(nodePtr, asEnd)
  if not isValidPtr(nodePtr, true) or (nodePtr & 7) ~= 0 then return false end
  local node = readBytes(nodePtr, 0x40, true)
  if not node or #node < 0x40 then return false end
  local par   = readU64FromBytes(node, 17)
  local gAddr = readU64FromBytes(node, 33)
  local pages = readU64FromBytes(node, 41)
  return par == 0 and gAddr < asEnd and (gAddr & 0xFFF) == 0 and pages > 0 and pages <= 0x80000000
end

-- O(log N) 红黑树活体核验：确保命中的 KPageTableBase 确实归属当前游戏，排除换游戏后的残留页表
local function rbTreeContainsCode(rbRoot, targetGuest, asEnd)
  if (not targetGuest) or targetGuest == 0 then return true end
  if not isValidPtr(rbRoot, true) then return false end
  local cur, depth, visited = rbRoot, 0, {}
  while cur ~= 0 and isValidPtr(cur, true) and (not visited[cur]) and depth < 64 do
    visited[cur] = true
    depth = depth + 1
    local node = readBytes(cur, 0x40, true)
    if not node or #node < 0x40 then return false end
    local gAddr = readU64FromBytes(node, 33)
    local pages = readU64FromBytes(node, 41)
    if gAddr >= asEnd or pages == 0 or pages > 0x80000000 then return false end
    local gEnd = gAddr + pages * 0x1000
    if targetGuest < gAddr then
      cur = readU64FromBytes(node, 1) -- left
    elseif targetGuest >= gEnd then
      cur = readU64FromBytes(node, 9) -- right
    else
      local mType = readU64FromBytes(node, 49) & 0xFF
      return mType == 0x03
    end
  end
  return false
end

local function readPageTableLayout(ptHost, asEnd)
  local buf = readBytes(ptHost, 0x40, true)
  if not buf or #buf < 0x40 then return nil end
  if readU64FromBytes(buf, 1) ~= asEnd then return nil end

  local heapS   = readU64FromBytes(buf, 9)
  local heapE   = readU64FromBytes(buf, 17)
  local curHeap = readU64FromBytes(buf, 25)
  local aliasS  = readU64FromBytes(buf, 33)
  local aliasE  = readU64FromBytes(buf, 41)
  local stackS  = readU64FromBytes(buf, 49)
  local stackE  = readU64FromBytes(buf, 57)

  local heapSz  = heapE - heapS
  local aliasSz = aliasE - aliasS
  local stackSz = stackE - stackS

  if heapS >= 0x08000000 and heapE <= asEnd and heapSz >= 0x10000000 and heapSz <= 0x400000000
     and curHeap >= heapS and curHeap <= heapE
     and aliasS >= 0x08000000 and aliasE <= asEnd and aliasSz >= 0x40000000 and aliasSz <= 0x2000000000
     and stackS >= 0x08000000 and stackE <= asEnd and stackSz >= 0x10000000 and stackSz <= 0x400000000
     and (heapS & 0x1FFFFF) == 0 and (aliasS & 0x1FFFFF) == 0 and (stackS & 0x1FFFFF) == 0 then
    return {
      ptHost     = ptHost,
      asEnd      = asEnd,
      heapStart  = heapS,  heapEnd  = heapE,  curHeapEnd = curHeap,
      aliasStart = aliasS, aliasEnd = aliasE,
      stackStart = stackS, stackEnd = stackE
    }
  end
  return nil
end

local function tryParsePageTableAtAnchor(anchorHost, arenaBase, addrBits)
  local asEnd   = (1 << addrBits)
  local backLen = 0x200
  local buf = readBytes(anchorHost - backLen, backLen + 0x80, true)
  if not buf or #buf < backLen + 0x80 then return nil end

  local layout = nil
  for off = backLen - 0x48, 0, -8 do
    if readU64FromBytes(buf, off + 1) == asEnd then
      local ptCand = readPageTableLayout(anchorHost - backLen + off, asEnd)
      if ptCand then
        layout = ptCand
        layout.anchor   = anchorHost
        layout.addrBits = addrBits
        break
      end
    end
  end
  if not layout then return nil end

  for fwd = 0x18, 0x60, 8 do
    local p = readU64FromBytes(buf, backLen + fwd + 1)
    if isValidRbRootNode(p, asEnd) then
      layout.rbRootSlot = anchorHost + fwd
      layout.rbRoot     = p
      break
    end
  end
  if not layout.rbRoot then return nil end
  return layout
end

local function locateKPageTable(rawRegions, arenaBase, expectedMainGuest)
  local b0 = arenaBase & 0xFF
  local b1 = (arenaBase >> 8) & 0xFF
  local b2 = (arenaBase >> 16) & 0xFF
  local b3 = (arenaBase >> 24) & 0xFF
  local arenaEnd39 = arenaBase + 0x8000000000
  local arenaEnd36 = arenaBase + 0x1000000000

  -- Pass 1: 优先扫描 Fastmem (512GB) 之外的大型 MEM_MAPPED (DeviceMemory 4GB/6GB/8GB 前 64MB)
  -- Pass 2: 兜底兼容 36-bit (64GB) Fastmem 时 DeviceMemory 落在 +64GB..+512GB 之间的罕见布局
  local pass1, pass2 = {}, {}
  for _, r in ipairs(rawRegions) do
    local lp = (r.Protect or 0) & 0xFF
    if r.State == 0x1000 and r.Type == 0x40000
       and ((r.Protect or 0) & 0x100) == 0 and (lp == 0x04 or lp == 0x40) then
      local sz = r.RegionSize or 0
      local inArena39 = (r.BaseAddress >= arenaBase and r.BaseAddress < arenaEnd39)
      if not inArena39 then
        if sz >= 0x40000000 then
          table.insert(pass1, 1, { start = r.BaseAddress, len = math.min(sz, 0x4000000) })
        elseif sz >= 0x10000 then
          pass1[#pass1 + 1] = { start = r.BaseAddress, len = sz }
        end
      elseif r.BaseAddress >= arenaEnd36 and sz >= 0x40000000 then
        pass2[#pass2 + 1] = { start = r.BaseAddress, len = math.min(sz, 0x4000000) }
      end
    end
  end

  local fallbackPt = nil
  local function scanTargets(targets)
    for _, t in ipairs(targets) do
      local cur     = t.start
      local endAddr = t.start + t.len
      while cur < endAddr do
        local len = math.min(0x400000, endAddr - cur)
        local buf = readBytes(cur, len, true)
        if buf and #buf >= 24 then
          for i = 1, #buf - 23, 8 do
            if buf[i] == b0 and buf[i + 1] == b1 and buf[i + 2] == b2 and buf[i + 3] == b3 then
              if readU64FromBytes(buf, i) == arenaBase then
                local bits  = readU64FromBytes(buf, i + 8)
                local pbits = readU64FromBytes(buf, i + 16)
                if (bits == 39 or bits == 36 or bits == 32) and pbits == 12 then
                  local pt = tryParsePageTableAtAnchor(cur + i - 1, arenaBase, bits)
                  if pt then
                    if rbTreeContainsCode(pt.rbRoot, expectedMainGuest, pt.asEnd) then
                      return pt
                    elseif not fallbackPt then
                      fallbackPt = pt
                    end
                  end
                end
              end
            end
          end
        end
        cur = cur + len
      end
    end
    return nil
  end

  return scanTargets(pass1) or scanTargets(pass2) or fallbackPt
end

local function tryReuseCachedPageTable()
  if state.lastPtHost == 0 or state.lastPtAnchor == 0 or state.lastRbRootSlot == 0 or state.lastArenaBase == 0 then
    return nil
  end
  if readQword(state.lastPtAnchor) ~= state.lastArenaBase then return nil end
  local pt = readPageTableLayout(state.lastPtHost, state.lastAsEnd)
  if not pt then return nil end
  local rbRoot = readQword(state.lastRbRootSlot)
  if not isValidRbRootNode(rbRoot, state.lastAsEnd) then return nil end
  if state.lastMainGuest ~= 0 and (not rbTreeContainsCode(rbRoot, state.lastMainGuest, state.lastAsEnd)) then
    return nil
  end
  pt.anchor     = state.lastPtAnchor
  pt.addrBits   = state.lastAddrBits
  pt.rbRootSlot = state.lastRbRootSlot
  pt.rbRoot     = rbRoot
  return pt, state.lastArenaBase
end

local function walkMemoryBlocks(rbRoot, asEnd)
  if not isValidPtr(rbRoot, true) then return {} end
  local blocks, stack, visited = {}, {}, {}
  local cur, count = rbRoot, 0

  while (cur ~= 0 or #stack > 0) and count < 40000 do
    while cur ~= 0 and isValidPtr(cur, true) and (not visited[cur]) and count < 40000 do
      visited[cur] = true
      stack[#stack + 1] = cur
      cur = readQword(cur) or 0
    end
    if #stack == 0 then break end
    local nodeAddr = stack[#stack]
    stack[#stack] = nil
    count = count + 1

    local node = readBytes(nodeAddr, 0x40, true)
    if node and #node == 0x40 then
      local right = readU64FromBytes(node, 9)
      local gAddr = readU64FromBytes(node, 33)
      local pages = readU64FromBytes(node, 41)
      local mStat = readU64FromBytes(node, 49)
      local mType = mStat & 0xFF
      if mType ~= 0 and gAddr < asEnd and pages > 0 then
        blocks[#blocks + 1] = {
          addr  = gAddr,
          size  = pages * 0x1000,
          mType = mType
        }
      end
      cur = right
    else
      cur = 0
    end
  end
  return blocks
end

local function appendContiguous(list, arenaBase, guestAddr, size)
  local prev = list[#list]
  if prev and (prev.guestAddr + prev.size == guestAddr) then
    prev.size = prev.size + size
  else
    list[#list + 1] = {
      hostBase  = arenaBase + guestAddr,
      guestAddr = guestAddr,
      size      = size
    }
  end
end

-- ==================== 5. 统一构建映射槽位与符号同步 ====================
local function buildSyncResult(ctxData, forceResync)
  local bestArenaBase  = ctxData.arenaBase
  local mainNso        = ctxData.mainNso
  local mainDataVirt   = ctxData.mainDataVirt
  local subSdkList     = ctxData.subSdkList
  local sdkNso         = ctxData.sdkNso
  local heapBlocks     = ctxData.heapBlocks
  local aliasCandidates= ctxData.aliasCandidates
  local effHeapGap     = ctxData.effHeapGap
  local effAliasGap    = ctxData.effAliasGap
  local isCustomGap    = ctxData.isCustomGap
  local heapBaseSym    = ctxData.heapBaseSym
  local aliasBaseSym   = ctxData.aliasBaseSym
  local kernelPt       = ctxData.kernelPt

  if #heapBlocks == 0 and #aliasCandidates == 0 then
    return "loading"
  end

  local largestHeapBlock = nil
  for _, blk in ipairs(heapBlocks) do
    if (not largestHeapBlock) or (blk.size > largestHeapBlock.size) then
      largestHeapBlock = blk
    end
  end

  local hardMaxRegions = emurpm.HARD_MAX_REGIONS or 128
  local emuRegions     = {}
  local unpackFn       = table.unpack or unpack

  local function pushRegion(noteKey, noteFallback, noteArgs, hostBase, guestAddr, size, enable, moduleName, moduleCat, moduleBase)
    if #emuRegions < hardMaxRegions then
      emuRegions[#emuRegions + 1] = {
        note         = TF(noteKey, noteFallback, unpackFn(noteArgs or {})),
        noteKey      = noteKey,
        noteFallback = noteFallback,
        noteArgs     = noteArgs,
        base         = hostBase,
        addr         = guestAddr,
        size         = size,
        enable       = (enable ~= false),
        moduleName   = moduleName,
        moduleCat    = moduleCat,
        moduleBase   = moduleBase,
        moduleIs64   = true
      }
    end
  end

  pushRegion("note_ns_main", "Switch Main (NsMain)", nil,
    mainNso.hostBase, mainNso.guestBase, mainNso.totalSize, true, "NsMain", "main", mainNso.guestBase)

  if #heapBlocks == 1 then
    pushRegion("note_ns_heap", "Switch Heap (NsHeap)", nil,
      heapBlocks[1].hostBase, heapBlocks[1].guestAddr, heapBlocks[1].size, true, "NsHeap", "heap", heapBaseSym)
  else
    for idx, hBlk in ipairs(heapBlocks) do
      local symName = (idx == 1) and "NsHeap" or ("NsHeap" .. idx)
      pushRegion("note_ns_heap_n", "Switch Heap %d (%s)", { idx, symName },
        hBlk.hostBase, hBlk.guestAddr, hBlk.size, true, "NsHeap", "heap", (idx == 1) and heapBaseSym or nil)
    end
  end

  for idx, aBlk in ipairs(aliasCandidates) do
    local symName = (idx == 1) and "NsAlias" or ("NsAlias" .. idx)
    pushRegion("note_ns_alias_n", "Switch Alias %d (%s)", { idx, symName },
      aBlk.hostBase, aBlk.guestAddr, aBlk.size, true, "NsAlias", "alias", (idx == 1) and aliasBaseSym or nil)
  end

  for idx = 1, #subSdkList do
    local sub = subSdkList[idx]
    local symName = "NsSubSdk" .. (idx - 1)
    pushRegion("note_ns_subsdk_n", "Switch SubSdk %d (%s)", { idx - 1, symName },
      sub.hostBase, sub.guestBase, sub.totalSize, false, symName, "subsdk", sub.guestBase)
  end

  if sdkNso then
    pushRegion("note_ns_sdk", "Switch SDK (NsSdk)", nil,
      sdkNso.hostBase, sdkNso.guestBase, sdkNso.totalSize, false, "NsSdk", "sdk", sdkNso.guestBase)
  end

  local coreSigParts = {
    string.format("MODE:%s", kernelPt and "KPT" or "VQE"),
    string.format("A:%X", bestArenaBase),
    string.format("M:%X:%X", mainNso.guestBase, mainNso.totalSize),
    string.format("HB:%X|AB:%X", heapBaseSym or 0, aliasBaseSym or 0),
    string.format("GAP:%X:%X", effHeapGap, effAliasGap),
    string.format("SUB:%d|SDK:%X", #subSdkList, sdkNso and sdkNso.guestBase or 0)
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
  local heapTotalSpan = 0
  if #heapBlocks > 0 then
    heapTotalSpan = (heapBlocks[#heapBlocks].guestAddr + heapBlocks[#heapBlocks].size) - (heapBaseSym or heapBlocks[1].guestAddr)
  end
  local aliasTotalSpan = 0
  if #aliasCandidates > 0 then
    aliasTotalSpan = (aliasCandidates[#aliasCandidates].guestAddr + aliasCandidates[#aliasCandidates].size) - (aliasBaseSym or aliasCandidates[1].guestAddr)
  end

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

  if heapBaseSym then
    regSym("NsHeap",     heapBaseSym)
    regSym("NsHeapHost", bestArenaBase + heapBaseSym)
    regSym("NsHeapSize", heapTotalSpan)
    regSym("NsHeapBody", largestHeapBlock and largestHeapBlock.guestAddr or heapBaseSym)
    regSym("GameRAM",    (#heapBlocks > 0) and heapBaseSym or (aliasBaseSym or heapBaseSym))
  elseif aliasBaseSym then
    regSym("GameRAM", aliasBaseSym)
  end

  for idx = 2, #heapBlocks do
    regSym("NsHeap" .. idx, heapBlocks[idx].guestAddr)
    regSym("NsHeap" .. idx .. "Size", heapBlocks[idx].size)
  end

  if aliasBaseSym then
    regSym("NsAlias",     aliasBaseSym)
    regSym("NsAliasSize", (#aliasCandidates > 0) and aliasTotalSpan or 0)
    regSym("NsAliasHost", bestArenaBase + aliasBaseSym)
    regSym("GameSRAM",    aliasBaseSym)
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

  if sdkNso then
    regSym("NsSdk",     sdkNso.guestBase)
    regSym("NsSdkSize", sdkNso.totalSize)
    regSym("NsSdkHost", sdkNso.hostBase)
  end

  local activeCount = 0
  for _, r in ipairs(emuRegions) do
    if r.enable ~= false then activeCount = activeCount + 1 end
  end

  local statusTip, mergeGapDesc
  if isCustomGap then
    mergeGapDesc = state.customGapDesc
    statusTip    = string.format(" | Gap: %s", state.customGapDesc)
  elseif #heapBlocks > 0 and #aliasCandidates > 0 then
    mergeGapDesc = string.format("Auto (Base: %s | Heap: %s | Alias: %s)",
      formatGapLabel(BASE_AUTO_GAP), formatGapLabel(effHeapGap), formatGapLabel(effAliasGap))
    statusTip    = string.format(" | Gap: Heap=%s Alias=%s",
      formatGapLabel(effHeapGap), formatGapLabel(effAliasGap))
  elseif #heapBlocks > 0 then
    mergeGapDesc = string.format("Auto (Base: %s | Heap: %s)",
      formatGapLabel(BASE_AUTO_GAP), formatGapLabel(effHeapGap))
    statusTip    = string.format(" | Gap: Heap=%s", formatGapLabel(effHeapGap))
  else
    mergeGapDesc = string.format("Auto (Base: %s | Alias: %s)",
      formatGapLabel(BASE_AUTO_GAP), formatGapLabel(effAliasGap))
    statusTip    = string.format(" | Gap: Alias=%s", formatGapLabel(effAliasGap))
  end

  local summaryInfo = {
    arenaBase     = bestArenaBase,
    isKernelExact = (kernelPt ~= nil),
    addrBits      = kernelPt and kernelPt.addrBits or 39,
    mergeGapDesc  = mergeGapDesc,
    statusTip     = statusTip,
    mainGuest     = mainNso.guestBase,
    mainName      = mainNso.name,
    mainData      = mainDataVirt,
    mainSize      = mainNso.totalSize,
    heapGuest     = heapBaseSym,
    heapCount     = #heapBlocks,
    heapTotalSpan = heapTotalSpan,
    aliasGuest    = aliasBaseSym,
    aliasCount    = #aliasCandidates,
    aliasTotalSpan= aliasTotalSpan,
    subSdkCount   = #subSdkList,
    sdkGuest      = sdkNso and sdkNso.guestBase or nil,
    sdkSize       = sdkNso and sdkNso.totalSize or 0,
    sdkName       = sdkNso and sdkNso.name or nil,
    activeCount   = activeCount,
    isUpdate      = isIncrementalUpdate
  }

  return "sync", emuRegions, mainNso.hostBase, mainNso.mod0Off, newCoreSig, summaryInfo, kernelPt
end

-- ==================== 6. 内核红黑树解析 & VQE 兜底构建 ====================
local function buildFromKernelPageTable(pt, arenaBase, forceResync)
  local blocks = walkMemoryBlocks(pt.rbRoot, pt.asEnd)
  if #blocks == 0 then
    resetKernelCache()
    return nil
  end

  local modules   = {}
  local skipUntil = 0
  for _, blk in ipairs(blocks) do
    if blk.mType == 0x03 and blk.addr >= skipUntil then
      local nso = probeNsoAt(arenaBase + blk.addr, 0x02, true)
      if nso then
        local nsoS, nsoE = blk.addr, blk.addr + nso.totalSize
        local modName    = nil
        for _, sub in ipairs(blocks) do
          if sub.addr > nsoS and sub.addr < nsoE then
            local n = tryReadNsoNameAtPage(arenaBase + sub.addr)
            if n then modName = n; break end
          end
        end
        nso.guestBase = nsoS
        nso.arenaBase = arenaBase
        nso.name      = modName
        modules[#modules + 1] = nso
        skipUntil = nsoE
      end
    end
  end

  if #modules == 0 then
    resetKernelCache()
    return nil
  end

  local firstLow = (modules[1].name or ""):lower()
  local hasRtld  = (#modules >= 2) and (firstLow:find("rtld", 1, true) ~= nil or modules[1].totalSize < 0x40000)
  local mainIdx  = hasRtld and 2 or 1
  local mainNso  = modules[mainIdx]

  if mainNso.hostBase ~= state.lastMainHost or mainNso.totalSize ~= state.lastMainSize then
    state.lockedOriginBlock    = nil
    state.lockedIntervals      = {}
    state.lockedHeapIntervals  = {}
    state.lockedAliasIntervals = {}
    state.autoHeapGap          = BASE_AUTO_GAP
    state.autoAliasGap         = BASE_AUTO_GAP
  end

  local sdkIdx = -1
  for i = #modules, mainIdx + 1, -1 do
    local low = (modules[i].name or ""):lower()
    if low == "nnsdk" or low == "sdk" or low:find("nnsdk", 1, true) then
      sdkIdx = i
      break
    end
  end
  if sdkIdx == -1 and #modules > mainIdx then
    local lastLow = (modules[#modules].name or ""):lower()
    if lastLow == "" or (not lastLow:find("subsdk", 1, true)) then
      sdkIdx = #modules
    end
  end

  local sdkNso     = (sdkIdx > mainIdx) and modules[sdkIdx] or nil
  local subSdkList = {}
  for i = mainIdx + 1, #modules do
    if i ~= sdkIdx then
      subSdkList[#subSdkList + 1] = modules[i]
    end
  end

  local mainDataVirt = mainNso.guestBase + mainNso.bssStartRel
  local mainEnd      = mainNso.guestBase + mainNso.totalSize
  for _, blk in ipairs(blocks) do
    if blk.mType == 0x04 and blk.addr > mainNso.guestBase and blk.addr < mainEnd then
      mainDataVirt = blk.addr
      break
    end
  end

  local rawHeap, rawAlias = {}, {}
  for _, blk in ipairs(blocks) do
    local mt = blk.mType
    if mt == 0x05 or mt == 0x07 or mt == 0x0D or mt == 0x0E then
      if blk.addr >= pt.heapStart and blk.addr < pt.heapEnd then
        appendContiguous(rawHeap, arenaBase, blk.addr, blk.size)
      elseif blk.addr >= pt.aliasStart and blk.addr < pt.aliasEnd then
        appendContiguous(rawAlias, arenaBase, blk.addr, blk.size)
      end
    end
  end

  local isCustomGap   = (state.customGapBytes ~= nil)
  local heapFloorGap  = isCustomGap and state.customGapBytes or state.autoHeapGap
  local aliasFloorGap = isCustomGap and state.customGapBytes or state.autoAliasGap

  local lockedHeap, newHeapPool = mergeIntoIntervalPool(state.lockedHeapIntervals, rawHeap, arenaBase)
  local heapBlocks, effHeapGap  = coalesceCluster(lockedHeap, heapFloorGap, isCustomGap)
  if #heapBlocks > 0 then
    _, newHeapPool = mergeIntoIntervalPool(newHeapPool, heapBlocks, arenaBase)
    state.lockedHeapIntervals = newHeapPool
    if not isCustomGap then
      state.autoHeapGap = math.max(state.autoHeapGap, effHeapGap)
    end
  end

  local lockedAlias, newAliasPool    = mergeIntoIntervalPool(state.lockedAliasIntervals, rawAlias, arenaBase)
  local aliasCandidates, effAliasGap = coalesceCluster(lockedAlias, aliasFloorGap, isCustomGap)
  if #aliasCandidates > 0 then
    _, newAliasPool = mergeIntoIntervalPool(newAliasPool, aliasCandidates, arenaBase)
    state.lockedAliasIntervals = newAliasPool
    if not isCustomGap then
      state.autoAliasGap = math.max(state.autoAliasGap, effAliasGap)
    end
  end

  return buildSyncResult({
    arenaBase       = arenaBase,
    mainNso         = mainNso,
    mainDataVirt    = mainDataVirt,
    subSdkList      = subSdkList,
    sdkNso          = sdkNso,
    heapBlocks      = heapBlocks,
    aliasCandidates = aliasCandidates,
    effHeapGap      = effHeapGap,
    effAliasGap     = effAliasGap,
    isCustomGap     = isCustomGap,
    heapBaseSym     = pt.heapStart,
    aliasBaseSym    = pt.aliasStart,
    kernelPt        = pt
  }, forceResync)
end

local function buildFromFallbackProbe(probe, forceResync)
  local candidateRegions = probe.candidateRegions
  local codeClusters     = probe.codeClusters
  local bestCluster      = probe.bestCluster
  local bestClusterIdx   = probe.bestClusterIdx
  local bestArenaBase    = probe.bestArenaBase
  local mainIdx          = probe.mainIdx
  local mainNso          = probe.mainNso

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

  if mainNso.hostBase ~= state.lastMainHost or mainNso.totalSize ~= state.lastMainSize then
    state.lockedOriginBlock = nil
    state.lockedIntervals   = {}
    state.autoHeapGap       = BASE_AUTO_GAP
    state.autoAliasGap      = BASE_AUTO_GAP
  end

  local subSdkList = {}
  local sdkIdx = (#bestCluster > mainIdx) and #bestCluster or -1
  local sdkNso = (sdkIdx > mainIdx) and bestCluster[sdkIdx] or nil
  for i = mainIdx + 1, #bestCluster do
    if i ~= sdkIdx then subSdkList[#subSdkList + 1] = bestCluster[i] end
  end

  local mainDataVirt   = mainNso.guestBase + mainNso.bssStartRel
  local lastCodeNso    = bestCluster[#bestCluster]
  local codeClusterEnd = lastCodeNso.hostBase + lastCodeNso.totalSize

  for _, r in ipairs(candidateRegions) do
    if r.Protect == 0x04 and r.BaseAddress > mainNso.hostBase and r.BaseAddress < (mainNso.hostBase + mainNso.totalSize) then
      mainDataVirt = mainNso.guestBase + (r.BaseAddress - mainNso.hostBase)
      break
    end
  end

  local isCustomGap   = (state.customGapBytes ~= nil)
  local heapFloorGap  = isCustomGap and state.customGapBytes or state.autoHeapGap
  local aliasFloorGap = isCustomGap and state.customGapBytes or state.autoAliasGap
  local effHeapGap    = heapFloorGap
  local effAliasGap   = aliasFloorGap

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

  local dataBlocks, mergedIv = mergeIntoIntervalPool(state.lockedIntervals, currentScanBlocks, bestArenaBase)
  state.lockedIntervals = mergedIv

  local rwClusters = {}
  for _, b in ipairs(dataBlocks) do
    local lastC = rwClusters[#rwClusters]
    if (not lastC) or (b.guestAddr - (lastC[#lastC].guestAddr + lastC[#lastC].size) >= CLUSTER_SPLIT_GAP) then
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

  local heapBlocks, aliasCandidates = {}, {}
  if heapClusterIdx then
    local rawHCluster = rwClusters[heapClusterIdx]
    if state.lockedOriginBlock then
      local lockEnd = state.lockedOriginBlock.guestAddr + state.lockedOriginBlock.size
      local sameCluster = (rawHCluster[1].guestAddr >= state.lockedOriginBlock.guestAddr
                           and (rawHCluster[1].guestAddr - lockEnd) < CLUSTER_SPLIT_GAP)
                       or (state.lockedOriginBlock.guestAddr >= rawHCluster[1].guestAddr
                           and (state.lockedOriginBlock.guestAddr - rawHCluster[1].guestAddr) < CLUSTER_SPLIT_GAP)
      if not sameCluster then state.lockedOriginBlock = nil end
    end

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
    if state.lockedOriginBlock
       and (state.lockedOriginBlock.guestAddr + state.lockedOriginBlock.size) <= rawHCluster[1].guestAddr
       and (rawHCluster[1].guestAddr - (state.lockedOriginBlock.guestAddr + state.lockedOriginBlock.size)) < CLUSTER_SPLIT_GAP then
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

    heapBlocks, effHeapGap = coalesceCluster(preHeapList, heapFloorGap, isCustomGap)
    if not isCustomGap then state.autoHeapGap = math.max(state.autoHeapGap, effHeapGap) end

    for cIdx, cl in ipairs(rwClusters) do
      if cIdx ~= heapClusterIdx then
        local rawAliasCluster = {}
        for _, b in ipairs(cl) do
          if b.size >= 0x200000 then rawAliasCluster[#rawAliasCluster + 1] = b end
        end
        if #rawAliasCluster > 0 then
          local mergedAlias, cGap = coalesceCluster(rawAliasCluster, aliasFloorGap, isCustomGap)
          if (not isCustomGap) and cGap > effAliasGap then effAliasGap = cGap end
          for _, aBlk in ipairs(mergedAlias) do aliasCandidates[#aliasCandidates + 1] = aBlk end
        end
      end
    end
    if (not isCustomGap) and #aliasCandidates > 0 then
      state.autoAliasGap = math.max(state.autoAliasGap, effAliasGap)
    end

    local allMergedToLock = {}
    for _, blk in ipairs(heapBlocks) do allMergedToLock[#allMergedToLock + 1] = blk end
    for _, blk in ipairs(aliasCandidates) do allMergedToLock[#allMergedToLock + 1] = blk end
    if #allMergedToLock > 0 then
      _, state.lockedIntervals = mergeIntoIntervalPool(state.lockedIntervals, allMergedToLock, bestArenaBase)
    end
  end

  table.sort(aliasCandidates, function(a, b) return a.guestAddr < b.guestAddr end)

  return buildSyncResult({
    arenaBase       = bestArenaBase,
    mainNso         = mainNso,
    mainDataVirt    = mainDataVirt,
    subSdkList      = subSdkList,
    sdkNso          = sdkNso,
    heapBlocks      = heapBlocks,
    aliasCandidates = aliasCandidates,
    effHeapGap      = effHeapGap,
    effAliasGap     = effAliasGap,
    isCustomGap     = isCustomGap,
    heapBaseSym     = (#heapBlocks > 0) and heapBlocks[1].guestAddr or nil,
    aliasBaseSym    = (#aliasCandidates > 0) and aliasCandidates[1].guestAddr or nil,
    kernelPt        = nil
  }, forceResync)
end

local function scanEdenMemory(forceResync)
  if not forceResync then
    state.tickCounter = (state.tickCounter + 1) % 4
    if state.lastMainHost ~= 0 and state.lastCoreSig ~= nil and state.tickCounter ~= 1 then
      if readInteger(state.lastMainHost + state.lastMod0Off) == 0x30444F4D then
        if state.lastPtAnchor == 0 or readQword(state.lastPtAnchor) == state.lastArenaBase then
          return "unchanged"
        end
      end
    end
  end

  -- 1. 热缓存快路（每 6s 扩容巡检，免 enumMemoryRegions）
  local cachedPt, cachedArena = tryReuseCachedPageTable()
  if cachedPt then
    local act, r2, r3, r4, r5, r6, r7 = buildFromKernelPageTable(cachedPt, cachedArena, forceResync)
    if act then return act, r2, r3, r4, r5, r6, r7 end
  end

  -- 2. 冷启动/切换游戏：先用 NSO MOD0 精准锁定 ArenaBase 与 live Main，再查内核 KPageTableBase
  local rawRegions = enumMemoryRegions()
  if not rawRegions or #rawRegions == 0 then return "closed" end

  local probe, status = discoverArenaAndNsos(rawRegions)
  if not probe then return status end

  local pt = locateKPageTable(rawRegions, probe.bestArenaBase, probe.mainNso.guestBase)
  if pt then
    local act, r2, r3, r4, r5, r6, r7 = buildFromKernelPageTable(pt, probe.bestArenaBase, forceResync)
    if act then return act, r2, r3, r4, r5, r6, r7 end
  end

  -- 3. 静默兜底：兼容未命中的极老/魔改分支
  return buildFromFallbackProbe(probe, forceResync)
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
  local ok, action, emuRegions, mainHost, mod0Off, newCoreSig, info, kernelPt = pcall(withNativeMemory, function()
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
      return emurpm.syncAdapterRegions(adapter, emuRegions, makeScanProfileWithTip(EdenScanProfile, info.statusTip), true)
    end

    local titleTag = info.isUpdate
      and TF("ns_title_update", "Detected dynamic heap growth, refreshed mapping")
      or  TF("ns_title_lock",   "Locked Fastmem Arena")
    local modeTag = info.isKernelExact
      and string.format("Kernel KPageTable %d-bit", info.addrBits or 39)
      or  "Fallback VQE"

    log("==================================================================")
    log(string.format("[Eden] %s (NsArenaBase): 0x%X [%s]", titleTag, info.arenaBase, modeTag))
    log(string.format("  ├─ Merge Gap = %s", info.mergeGapDesc))
    log(string.format("  ├─ [040] NsMain  = 0x%X (Size: 0x%X | NsMainData = 0x%X%s)",
      info.mainGuest, info.mainSize, info.mainData,
      info.mainName and (" | " .. info.mainName) or ""))
    if info.heapGuest then
      log(string.format("  ├─ [041] NsHeap  = 0x%X (%d segs, Span: 0x%X)",
        info.heapGuest, info.heapCount, info.heapTotalSpan))
    end
    if info.aliasGuest then
      log(string.format("  ├─ [042] NsAlias = 0x%X (%d blocks, Span: 0x%X)",
        info.aliasGuest, info.aliasCount, info.aliasTotalSpan))
    end
    if info.subSdkCount > 0 then
      log(string.format("  ├─ [Standby] NsSubSdk = %d modules (unchecked by default)", info.subSdkCount))
    end
    if info.sdkGuest then
      log(string.format("  ├─ [Standby] NsSdk = 0x%X (Size: 0x%X%s, unchecked by default)",
        info.sdkGuest, info.sdkSize, info.sdkName and (" | " .. info.sdkName) or ""))
    end
    log(T("log_syncing", #emuRegions, info.activeCount))
    log("==================================================================")

    local slots = emurpm.syncAdapterRegions(adapter, emuRegions, makeScanProfileWithTip(EdenScanProfile, info.statusTip), false)
    state.lastMainHost  = mainHost
    state.lastMainGuest = info.mainGuest
    state.lastMainSize  = info.mainSize
    state.lastMod0Off   = mod0Off
    state.lastCoreSig   = newCoreSig
    if kernelPt then
      state.lastPtHost     = kernelPt.ptHost
      state.lastPtAnchor   = kernelPt.anchor
      state.lastRbRootSlot = kernelPt.rbRootSlot
      state.lastArenaBase  = info.arenaBase
      state.lastAsEnd      = kernelPt.asEnd
      state.lastAddrBits   = kernelPt.addrBits
    end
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
  state.isScanning   = false
  state.lastTimerErr = nil
  resetIdleBackoff()
  state.lastPid      = 0
  resetCache()
  clearSyms()
end

return adapter