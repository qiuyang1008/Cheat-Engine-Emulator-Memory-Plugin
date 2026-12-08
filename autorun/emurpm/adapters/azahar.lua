-- EmuRPM Adapter: Azahar / Citra / Lime3DS (Nintendo 3DS, 32-bit ARM11 MPCore)
if not emurpm then return nil end

local adapter = {
  id       = "azahar",
  name     = "Azahar",
  version  = "2.1.0",
  priority = 50
}

local readU64FromBytes = emurpm.readU64FromBytes
local withNativeMemory = emurpm.withNativeMemory
local regSym           = emurpm.regSym
local T                = emurpm.T
local TF               = emurpm.TF
local log              = emurpm.log
local MAX_HOST_ADDR_64 = emurpm.MAX_HOST_ADDR_64 or 0x00007FFFFFFF0000

-- 3DS 页表与 FCRAM 严格 64 位宿主机指针范围校验
local function isValidPtr(addr)
  return addr ~= nil and addr > 0x10000000 and addr < MAX_HOST_ADDR_64
end

-- 3DS 扫描配置 (32位 ARM11 小端对齐架构，保持 FastScan，显式指定 ptrMode = 1)
local AzaharScanProfile = {
  type3B     = false,
  be2        = false,
  be3        = false,
  be4        = false,
  noFastScan = false,
  ptrMode    = 1
}

local BASE_SYMS = {
  "CtrPageTable", "CtrFcramHost",
  "CtrCode", "CtrCodeSize", "CtrCodeHost",
  "CtrHeap", "CtrHeapSize", "CtrHeapHost",
  "CtrLinear", "CtrLinearSize", "CtrLinearHost",
  "GameROM", "GameRAM", "GameSRAM"
}

local state = {
  timer         = nil,
  isScanning    = false,
  lastPid       = 0,
  lastPtBase    = 0,
  lastCodeHost  = 0,
  lastCodeEntry = 0,
  lastCoreSig   = nil,
  tickCounter   = 0,
  lastTimerErr  = nil,
  idleMisses    = 0,
  idleTick      = 0,
  maxCodeReg    = 8,
  maxHeapReg    = 16,
  maxLinearReg  = 8,
  maxCroReg     = 8
}

local IDLE_BACKOFF_DIV = 3

local function isIdleState()
  return state.lastPtBase == 0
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
  for i = 2, math.max(8, state.maxCodeReg) do
    pcall(unregisterSymbol, "CtrCode" .. i)
    pcall(unregisterSymbol, "CtrCode" .. i .. "Size")
  end
  for i = 2, math.max(16, state.maxHeapReg) do
    pcall(unregisterSymbol, "CtrHeap" .. i)
    pcall(unregisterSymbol, "CtrHeap" .. i .. "Size")
  end
  for i = 2, math.max(8, state.maxLinearReg) do
    pcall(unregisterSymbol, "CtrLinear" .. i)
    pcall(unregisterSymbol, "CtrLinear" .. i .. "Size")
  end
  for i = 1, math.max(8, state.maxCroReg) do
    pcall(unregisterSymbol, "CtrCRO" .. i)
    pcall(unregisterSymbol, "CtrCRO" .. i .. "Size")
  end
end

local function resetCache()
  state.lastPtBase    = 0
  state.lastCodeHost  = 0
  state.lastCodeEntry = 0
  state.lastCoreSig   = nil
  state.tickCounter   = 0
end

local function handleGameClosed()
  if state.lastCoreSig ~= nil or state.lastPtBase ~= 0 then
    resetCache()
    clearSyms()
    emurpm.onAdapterGameClosed(adapter)
    log(T("log_adapter_closed", adapter.name))
  end
end

local function extractPageTableSegments(ptBase, startPage, endPage, maxZeroBridgePages)
  local segments   = {}
  local currSeg    = nil
  local chunkPages = 8192
  local p = startPage

  while p <= endPage do
    local count = math.min(chunkPages, endPage - p + 1)
    local b = readBytes(ptBase + p * 8, count * 8, true)
    if type(b) == "table" and #b >= 8 then
      local actualCount = math.min(count, math.floor(#b / 8))
      for i = 0, actualCount - 1 do
        local off = i * 8 + 1
        if b[off + 7] == 0 and (b[off + 3] ~= 0 or b[off + 4] ~= 0 or b[off + 5] ~= 0 or b[off + 6] ~= 0) then
          local ptr = readU64FromBytes(b, off)
          if ptr > 0x10000000 and ptr < MAX_HOST_ADDR_64 then
            local pageIdx = p + i
            if currSeg then
              local gapPages     = pageIdx - currSeg.endPage
              local expectedHost = currSeg.hostBase + (pageIdx - currSeg.startPage) * 0x1000
              if ptr == expectedHost and gapPages <= maxZeroBridgePages then
                currSeg.endPage = pageIdx + 1
              else
                segments[#segments + 1] = {
                  virtAddr = currSeg.startPage * 0x1000,
                  hostBase = currSeg.hostBase,
                  size     = (currSeg.endPage - currSeg.startPage) * 0x1000
                }
                currSeg = { startPage = pageIdx, endPage = pageIdx + 1, hostBase = ptr }
              end
            else
              currSeg = { startPage = pageIdx, endPage = pageIdx + 1, hostBase = ptr }
            end
          end
        end
      end
    end
    p = p + count
  end

  if currSeg then
    segments[#segments + 1] = {
      virtAddr = currSeg.startPage * 0x1000,
      hostBase = currSeg.hostBase,
      size     = (currSeg.endPage - currSeg.startPage) * 0x1000
    }
  end

  return segments
end

local function scorePageTableCandidate(ptBase)
  local q0  = readQword(ptBase + 0x000)
  local q80 = readQword(ptBase + 0x400)
  local qf  = readQword(ptBase + 0x7F8)
  if q0 ~= 0 or q80 ~= 0 or qf ~= 0 then return nil end

  local q100 = readQword(ptBase + 0x00100 * 8)
  local q101 = readQword(ptBase + 0x00101 * 8)
  local q102 = readQword(ptBase + 0x00102 * 8)
  if not (isValidPtr(q100) and isValidPtr(q101) and isValidPtr(q102)) then return nil end
  if (q101 - q100) ~= 0x1000 or (q102 - q101) ~= 0x1000 then return nil end

  local entryWord = readInteger(q100)
  if not entryWord or entryWord == 0 then return nil end

  -- 优先 O(1) 快查首页；若首页恰好被 Vulkan 帧缓冲置 0，则沿区间前端步长抽样（严格保留 diff < 0x20000000 同池校验）
  local function checkAnchor(startPage, maxScanPages)
    local function checkPair(pg)
      local a0 = readQword(ptBase + pg * 8)
      local a1 = readQword(ptBase + (pg + 1) * 8)
      if isValidPtr(a0) and isValidPtr(a1) and (a1 - a0) == 0x1000 then
        local diff = (a0 > q100) and (a0 - q100) or (q100 - a0)
        if diff < 0x20000000 then return true end
      end
      return false
    end

    if checkPair(startPage) then return true end
    if maxScanPages and maxScanPages > 0 then
      for off = 0x40, maxScanPages, 0x40 do
        if checkPair(startPage + off) then return true end
      end
    end
    return false
  end

  local hasHeap  = checkAnchor(0x08000, 0x01000)
  local hasLin14 = checkAnchor(0x14000, 0x02000)
  local hasLin30 = checkAnchor(0x30000, 0x02000)
  if not (hasHeap or hasLin14 or hasLin30) then return nil end

  local score = 0
  if hasHeap  then score = score + 1000 end
  if hasLin14 then score = score + 1000 end
  if hasLin30 then score = score + 1000 end

  local sampleRanges = {
    { 0x00100, 0x04000, 0x40 },
    { 0x08000, 0x0FFFF, 0x40 },
    { 0x14000, 0x1BFFF, 0x80 },
    { 0x30000, 0x3FFFF, 0x80 }
  }
  for _, sr in ipairs(sampleRanges) do
    for pg = sr[1], sr[2], sr[3] do
      local v = readQword(ptBase + pg * 8)
      if isValidPtr(v) then score = score + 10 end
    end
  end

  return score, q100, entryWord
end

local function findActivePageTable()
  local rawRegions = enumMemoryRegions()
  if not rawRegions or #rawRegions == 0 then return nil end

  local bestPt, bestScore, bestCodeHost, bestCodeEntry = nil, -1, 0, 0

  for _, r in ipairs(rawRegions) do
    local st  = r.State or 0
    local pr  = (r.Protect or 0) & 0xFF
    local isG = ((r.Protect or 0) & 0x100) ~= 0
    local sz  = r.RegionSize or 0

    if st == 0x1000 and (not isG) and (pr == 0x04 or pr == 0x40)
       and sz >= 0x00800000 and sz <= 0x10000000 then
      local checkOffsets = {}
      local maxHead = math.min(0x400, sz - 0x800000)
      for off = 0, maxHead, 8 do
        checkOffsets[#checkOffsets + 1] = off
      end
      local maxPageOff = math.min(sz - 0x800000, 0x200000)
      for off = 0x1000, maxPageOff, 0x1000 do
        checkOffsets[#checkOffsets + 1] = off
      end

      for _, off in ipairs(checkOffsets) do
        local candPt = r.BaseAddress + off
        local sc, cHost, cEntry = scorePageTableCandidate(candPt)
        if sc and sc > bestScore then
          bestScore     = sc
          bestPt        = candPt
          bestCodeHost  = cHost
          bestCodeEntry = cEntry
        end
      end
    end
  end

  if bestPt then return bestPt, bestCodeHost, bestCodeEntry end
  return nil
end

local function getAzaharWindowTitle()
  local title = "3DS Game"
  pcall(function()
    if getOpenedProcessID and getWindowlist then
      local pid = getOpenedProcessID()
      local wl  = getWindowlist()
      if wl and wl[pid] then
        for _, cap in ipairs(wl[pid]) do
          if cap and (cap:find("Azahar", 1, true) or cap:find("Citra", 1, true) or cap:find("Lime3DS", 1, true)) then
            local sub = cap:match("|%s*([^|]+)$")
            if sub and sub ~= "" then
              title = sub:match("^%s*(.-)%s*$")
              break
            end
          end
        end
      end
    end
  end)
  return title
end

local function scanAzaharMemory(forceResync)
  if not forceResync then
    state.tickCounter = (state.tickCounter + 1) % 4
    if state.lastPtBase ~= 0 and state.lastCoreSig ~= nil and state.tickCounter ~= 1 then
      local curCodeHost = readQword(state.lastPtBase + 0x00100 * 8)
      if curCodeHost == state.lastCodeHost and isValidPtr(curCodeHost) then
        local curEntry = readInteger(curCodeHost)
        if curEntry == state.lastCodeEntry and curEntry ~= 0 then
          return "unchanged"
        end
      end
    end
  end

  local ptBase, codeHost, codeEntry = nil, 0, 0
  if state.lastPtBase ~= 0 then
    local sc, cHost, cEntry = scorePageTableCandidate(state.lastPtBase)
    if sc then ptBase, codeHost, codeEntry = state.lastPtBase, cHost, cEntry end
  end

  if not ptBase then
    ptBase, codeHost, codeEntry = findActivePageTable()
  end
  if not ptBase then return "closed" end

  -- 1. [00] 主程序 (.code: 0x00100000+) 与动态 .cro 模块
  local codeAndCroSegs = extractPageTableSegments(ptBase, 0x00100, 0x07FFF, 0x400)
  local codeSegs, croSegs = {}, {}
  local mainCodeEnd = 0x00100000

  for _, seg in ipairs(codeAndCroSegs) do
    if #codeSegs == 0 then
      if seg.virtAddr == 0x00100000 then
        codeSegs[#codeSegs + 1] = seg
        mainCodeEnd = seg.virtAddr + seg.size
      else
        croSegs[#croSegs + 1] = seg
      end
    else
      if (seg.virtAddr - mainCodeEnd) < 0x10000 then
        codeSegs[#codeSegs + 1] = seg
        mainCodeEnd = math.max(mainCodeEnd, seg.virtAddr + seg.size)
      else
        croSegs[#croSegs + 1] = seg
      end
    end
  end

  if #codeSegs == 0 then return "closed" end

  -- 2. [08] 常规主堆 (剔除 0x10000000 封顶主线程栈)
  local rawHeapSegs = extractPageTableSegments(ptBase, 0x08000, 0x0FFFF, 0x400)
  local heapSegs, stackSegs = {}, {}
  for _, seg in ipairs(rawHeapSegs) do
    if seg.virtAddr >= 0x0FE00000 and (seg.virtAddr + seg.size) == 0x10000000 then
      stackSegs[#stackSegs + 1] = seg
    else
      heapSegs[#heapSegs + 1] = seg
    end
  end

  -- 3. [14 / 30] 线性堆：锚定 [fcramHost, minTopDownHost) 防段首/段尾 Vulkan 置 0 页抖动且杜绝物理镜像重影
  local lin30Segs = extractPageTableSegments(ptBase, 0x30000, 0x3FFFF, 0x10000)
  local lin14Segs = extractPageTableSegments(ptBase, 0x14000, 0x1BFFF, 0x10000)

  local rawLinearSegs, linearVirtBase, linearMaxSize, linearMode, fcramHost = {}, nil, nil, nil, nil
  if #lin30Segs > 0 then
    rawLinearSegs  = lin30Segs
    linearVirtBase = 0x30000000
    linearMaxSize  = 0x10000000
    linearMode     = "New 3DS (0x30000000)"
    fcramHost      = lin30Segs[1].hostBase - (lin30Segs[1].virtAddr - 0x30000000)
  elseif #lin14Segs > 0 then
    rawLinearSegs  = lin14Segs
    linearVirtBase = 0x14000000
    linearMaxSize  = 0x08000000
    linearMode     = "Old 3DS (0x14000000)"
    fcramHost      = lin14Segs[1].hostBase - (lin14Segs[1].virtAddr - 0x14000000)
  end

  local linearSegs = {}
  if #rawLinearSegs > 0 then
    local anchorHost     = isValidPtr(fcramHost) and fcramHost or rawLinearSegs[1].hostBase
    local minTopDownHost = nil

    local function considerTopDownList(list)
      for _, seg in ipairs(list or {}) do
        if seg.hostBase > anchorHost and (seg.hostBase - anchorHost) <= 0x10000000 then
          if (not minTopDownHost) or (seg.hostBase < minTopDownHost) then
            minTopDownHost = seg.hostBase
          end
        end
      end
    end

    considerTopDownList(codeSegs)
    considerTopDownList(croSegs)
    considerTopDownList(stackSegs)
    considerTopDownList(heapSegs)

    if isValidPtr(fcramHost) and readInteger(fcramHost) ~= nil and minTopDownHost and minTopDownHost > fcramHost then
      local anchoredSize = math.min(minTopDownHost - fcramHost, linearMaxSize)
      if anchoredSize >= 0x1000 then
        linearSegs[1] = {
          virtAddr = linearVirtBase,
          hostBase = fcramHost,
          size     = anchoredSize
        }
      end
    end

    if #linearSegs == 0 then
      for _, seg in ipairs(rawLinearSegs) do
        local segHostStart = seg.hostBase
        local segHostEnd   = seg.hostBase + seg.size
        if minTopDownHost and segHostStart >= minTopDownHost then
          -- 剔除顶部重叠镜像区
        elseif minTopDownHost and segHostEnd > minTopDownHost then
          local clippedSize = minTopDownHost - segHostStart
          if clippedSize >= 0x1000 then
            linearSegs[#linearSegs + 1] = {
              virtAddr = seg.virtAddr,
              hostBase = seg.hostBase,
              size     = clippedSize
            }
          end
        else
          linearSegs[#linearSegs + 1] = seg
        end
      end
    end
  end

  local hardMaxRegions = emurpm.HARD_MAX_REGIONS or 128
  local emuRegions     = {}

  local unpackFn = table.unpack or unpack
  local function pushRegion(noteKey, noteFallback, noteArgs, hostBase, virtAddr, size, enable)
    if #emuRegions < hardMaxRegions then
      emuRegions[#emuRegions + 1] = {
        note         = TF(noteKey, noteFallback, unpackFn(noteArgs or {})),
        noteKey      = noteKey,
        noteFallback = noteFallback,
        noteArgs     = noteArgs,
        base         = hostBase,
        addr         = virtAddr,
        size         = size,
        enable       = (enable ~= false)
      }
    end
  end

  if #codeSegs == 1 then
    pushRegion("note_ctr_code", "3DS Code (CtrCode)", nil, codeSegs[1].hostBase, codeSegs[1].virtAddr, codeSegs[1].size, true)
  else
    for idx, seg in ipairs(codeSegs) do
      local sym = (idx == 1) and "CtrCode" or ("CtrCode" .. idx)
      pushRegion("note_ctr_code_n", "3DS Code %d (%s)", { idx, sym }, seg.hostBase, seg.virtAddr, seg.size, true)
    end
  end

  if #heapSegs == 1 then
    pushRegion("note_ctr_heap", "3DS Heap (CtrHeap)", nil, heapSegs[1].hostBase, heapSegs[1].virtAddr, heapSegs[1].size, true)
  else
    for idx, seg in ipairs(heapSegs) do
      local sym = (idx == 1) and "CtrHeap" or ("CtrHeap" .. idx)
      pushRegion("note_ctr_heap_n", "3DS Heap %d (%s)", { idx, sym }, seg.hostBase, seg.virtAddr, seg.size, true)
    end
  end

  if #linearSegs == 1 then
    pushRegion("note_ctr_linear", "3DS LinearHeap (CtrLinear)", nil, linearSegs[1].hostBase, linearSegs[1].virtAddr, linearSegs[1].size, true)
  else
    for idx, seg in ipairs(linearSegs) do
      local sym = (idx == 1) and "CtrLinear" or ("CtrLinear" .. idx)
      pushRegion("note_ctr_linear_n", "3DS LinearHeap %d (%s)", { idx, sym }, seg.hostBase, seg.virtAddr, seg.size, true)
    end
  end

  for idx, seg in ipairs(croSegs) do
    pushRegion("note_ctr_cro_n", "3DS Module %d (CtrCRO%d)", { idx, idx }, seg.hostBase, seg.virtAddr, seg.size, false)
  end

  local sigParts = { string.format("PT:%X|E:%X", ptBase, codeEntry) }
  for _, r in ipairs(emuRegions) do
    sigParts[#sigParts + 1] = string.format("%X:%X:%X:%d", r.addr, r.base, r.size, r.enable and 1 or 0)
  end
  local newCoreSig = table.concat(sigParts, "|")
  if (not forceResync) and newCoreSig == state.lastCoreSig then
    return "unchanged"
  end

  local isIncrementalUpdate = (state.lastCoreSig ~= nil and state.lastPtBase == ptBase and state.lastCodeHost == codeHost)

  clearSyms()
  state.maxCodeReg   = math.max(8, #codeSegs)
  state.maxHeapReg   = math.max(16, #heapSegs)
  state.maxLinearReg = math.max(8, #linearSegs)
  state.maxCroReg    = math.max(8, #croSegs)

  regSym("CtrPageTable", ptBase)
  if fcramHost then regSym("CtrFcramHost", fcramHost) end

  local codeTotalSize = 0
  for idx, seg in ipairs(codeSegs) do
    codeTotalSize = codeTotalSize + seg.size
    if idx == 1 then
      regSym("CtrCode",     seg.virtAddr)
      regSym("CtrCodeHost", seg.hostBase)
      regSym("GameROM",     seg.virtAddr)
    else
      regSym("CtrCode" .. idx, seg.virtAddr)
      regSym("CtrCode" .. idx .. "Size", seg.size)
    end
  end
  regSym("CtrCodeSize", codeTotalSize)

  local heapTotalSize = 0
  for idx, seg in ipairs(heapSegs) do
    heapTotalSize = heapTotalSize + seg.size
    if idx == 1 then
      regSym("CtrHeap",     seg.virtAddr)
      regSym("CtrHeapHost", seg.hostBase)
      regSym("GameRAM",     seg.virtAddr)
    else
      regSym("CtrHeap" .. idx, seg.virtAddr)
      regSym("CtrHeap" .. idx .. "Size", seg.size)
    end
  end
  if #heapSegs > 0 then regSym("CtrHeapSize", heapTotalSize) end

  local linearTotalSize = 0
  for idx, seg in ipairs(linearSegs) do
    linearTotalSize = linearTotalSize + seg.size
    if idx == 1 then
      regSym("CtrLinear",     seg.virtAddr)
      regSym("CtrLinearHost", seg.hostBase)
      regSym("GameSRAM",      seg.virtAddr)
    else
      regSym("CtrLinear" .. idx, seg.virtAddr)
      regSym("CtrLinear" .. idx .. "Size", seg.size)
    end
  end
  if #linearSegs > 0 then regSym("CtrLinearSize", linearTotalSize) end

  for idx, seg in ipairs(croSegs) do
    regSym("CtrCRO" .. idx, seg.virtAddr)
    regSym("CtrCRO" .. idx .. "Size", seg.size)
  end

  local activeCount = 0
  for _, r in ipairs(emuRegions) do
    if r.enable ~= false then activeCount = activeCount + 1 end
  end

  local summaryInfo = {
    gameTitle       = getAzaharWindowTitle(),
    ptBase          = ptBase,
    fcramHost       = fcramHost,
    codeCount       = #codeSegs,
    codeTotalSize   = codeTotalSize,
    heapCount       = #heapSegs,
    heapTotalSize   = heapTotalSize,
    linearVirt      = (#linearSegs > 0) and linearSegs[1].virtAddr or nil,
    linearCount     = #linearSegs,
    linearTotalSize = linearTotalSize,
    linearMode      = linearMode,
    croCount        = #croSegs,
    activeCount     = activeCount,
    isUpdate        = isIncrementalUpdate
  }

  return "sync", emuRegions, ptBase, codeHost, codeEntry, newCoreSig, summaryInfo
end

function adapter.match(procKey, is64, modSet)
  if not is64 then return false end
  return procKey:find("azahar", 1, true) ~= nil
      or procKey:find("citra", 1, true) ~= nil
      or procKey:find("lime3ds", 1, true) ~= nil
end

function adapter.scanOnce(previewOnly)
  if state.isScanning then return 0 end

  local curPid = getOpenedProcessID()
  if curPid == 0 or (not targetIs64Bit()) then
    if not previewOnly then
      local wasLocked = state.lastPtBase ~= 0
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

  local wasLocked = state.lastPtBase ~= 0
  state.isScanning = true
  local ok, action, emuRegions, ptBase, codeHost, codeEntry, newCoreSig, info = pcall(withNativeMemory, function()
    return scanAzaharMemory(previewOnly == true)
  end)
  state.isScanning = false
  updateIdleBackoff(previewOnly, ok and action or nil, wasLocked)

  if not ok then
    log(T("log_adapter_error", adapter.name, tostring(action)))
    return 0
  end

  if action == "sync" and info then
    if previewOnly then
      return emurpm.syncAdapterRegions(adapter, emuRegions, AzaharScanProfile, true)
    end

    local titleTag = info.isUpdate
      and TF("ctr_title_update", "Detected 3DS memory expansion/new module, refreshed mapping")
      or  TF("ctr_title_lock",   "Locked 3DS PageTable")

    log("==================================================================")
    log(string.format("[Azahar] %s | Game: %s (PT = 0x%X)", titleTag, info.gameTitle, info.ptBase))
    log(string.format("  ├─ [00] CtrCode    = 0x00100000 (%d segs, Total: 0x%X)", info.codeCount, info.codeTotalSize))
    if info.heapCount > 0 then
      log(string.format("  ├─ [08] CtrHeap    = 0x08000000 (%d segs, Total: 0x%X)", info.heapCount, info.heapTotalSize))
    end
    if info.linearVirt then
      log(string.format("  ├─ [%02X] CtrLinear  = 0x%08X [%s] (%d segs, Clipped Size: 0x%X)",
        info.linearVirt >> 24, info.linearVirt, info.linearMode or "Linear", info.linearCount, info.linearTotalSize))
    end
    if info.croCount > 0 then
      log(string.format("  ├─ [Standby] CtrCRO = %d modules (unchecked by default)", info.croCount))
    end
    log(T("log_syncing", #emuRegions, info.activeCount))
    log("==================================================================")

    local slots = emurpm.syncAdapterRegions(adapter, emuRegions, AzaharScanProfile, false)
    state.lastPtBase    = ptBase
    state.lastCodeHost  = codeHost
    state.lastCodeEntry = codeEntry
    state.lastCoreSig   = newCoreSig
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