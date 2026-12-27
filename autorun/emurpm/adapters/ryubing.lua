-- EmuRPM Adapter: Ryubing / Ryujinx (Nintendo Switch, 64-bit AArch64 Horizon OS + x64 Fast ASM Scanner)
if not emurpm then return nil end

-- ============================================================================
-- [用户自定义配置] 主堆 / 扩展堆 (NsHeap / NsAlias) 内部空隙合并阈值
-- 1. 留空 "" (默认)：启用 1MB 起步的精确最小间隙自适应合并（自动将每簇收敛至 <= 6 块，并在配置窗状态栏显示实际 Gap）
-- 2. 自定义填写：无空格非负数，可选单位 K/KB/M/MB (不区分大小写)；省略单位默认按 MB 处理
--    示例："16MB"、"512KB"、"32" (即32MB)、"0" 或 "0MB" (显式关闭跨空隙合并)；手动值同时作用于 Heap 与 Alias，不自动放宽
-- ============================================================================
local CUSTOM_HEAP_MERGE_GAP = ""

local adapter = {
  id                     = "ryubing",
  name                   = "Ryubing",
  version                = "2.3.0",
  priority               = 50,
  supportsVirtualModules = true
}

local isValidPtr       = emurpm.isValidPtr
local alignUp          = emurpm.alignUp
local readSignedInt32  = emurpm.readSignedInt32
local readU32FromBytes = emurpm.readU32FromBytes
local readU64FromBytes = emurpm.readU64FromBytes
local withNativeMemory = emurpm.withNativeMemory
local regSym           = emurpm.regSym
local T                = emurpm.T
local TF               = emurpm.TF
local log              = emurpm.log

-- Switch 扫描配置 (64位 AArch64 架构，显式指定 ptrMode = 0)
local RyuScanProfile = {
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

local CLUSTER_SPLIT_GAP  = 0x80000000 -- 2GB：区分 Horizon OS 独立大区 (Heap vs Alias)
local BASE_AUTO_GAP      = 0x00100000 -- 1MB：自动模式精细起步值
local MAX_CLUSTER_BLOCKS = 6          -- 单簇自动收敛目标上限
local AUTO_GAP_TIERS = {
  0x00100000, 0x00200000, 0x00400000, 0x00800000,
  0x01000000, 0x02000000, 0x04000000, 0x08000000,
  0x10000000, 0x20000000, 0x40000000, 0x80000000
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
  autoHeapGap       = BASE_AUTO_GAP,
  autoAliasGap      = BASE_AUTO_GAP,
  customGapBytes    = nil,
  customGapDesc     = nil,
  tickCounter       = 0,
  lastTimerErr      = nil,
  idleMisses        = 0,
  idleTick          = 0,
  lastDiagMsg       = "",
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

-- ==================== 0. 按需分配 / 释放 x64 高速内存岛遍历汇编器 ====================
local function ensureFastScanner()
  if getAddressSafe("RyuFastEnumRegions", true) then
    return true
  end

  local aaOk, aaErr = autoAssemble([[
    alloc(RyuFastScanMem, 262144)
    label(RyuFastEnumRegions)
    label(RyuMbiBuf)
    label(RyuRegionList)
    label(ryu_vqe_loop)
    label(ryu_type_ok)
    label(ryu_prot_ok)
    label(ryu_coalesce_ok)
    label(ryu_stride_64k)
    label(ryu_new_entry)
    label(ryu_noaccess_commit)
    label(ryu_not_commit)
    label(ryu_not_commit_step)
    label(ryu_force_step)
    label(ryu_advance_rdx)
    label(ryu_set_r13)
    label(ryu_vqe_done)

    registersymbol(RyuFastEnumRegions)
    registersymbol(RyuMbiBuf)
    registersymbol(RyuRegionList)

    RyuFastScanMem:
    RyuFastEnumRegions:
    [64-bit]
    push rbx
    push rsi
    push rdi
    push r12
    push r13
    push r14
    push r15
    sub rsp,30

    mov r12,rcx
    mov r13,0000000000010000
    mov r14,00007FFFFFFF0000
    lea r15,[RyuRegionList]
    xor ebx,ebx
    mov esi,#150000

    ryu_vqe_loop:
    cmp r13,r14
    jae ryu_vqe_done
    dec esi
    jz ryu_vqe_done

    mov rcx,r12
    mov rdx,r13
    lea r8,[RyuMbiBuf]
    mov r9,#48
    call kernel32.VirtualQueryEx
    test rax,rax
    jz ryu_vqe_done

    lea rdi,[RyuMbiBuf]
    mov rax,[rdi+00]
    mov rcx,[rdi+18]
    test rcx,rcx
    jz ryu_vqe_done

    lea rdx,[rax+rcx]
    cmp rdx,r13
    jbe ryu_force_step

    cmp dword ptr [rdi+20],1000
    jne ryu_not_commit

    mov r8d,[rdi+28]
    cmp r8d,40000
    je ryu_type_ok
    cmp r8d,20000
    jne ryu_not_commit

    ryu_type_ok:
    mov r9d,[rdi+24]
    test r9d,100
    jnz ryu_noaccess_commit
    and r9d,FF
    cmp r9d,02
    je ryu_prot_ok
    cmp r9d,04
    je ryu_prot_ok
    cmp r9d,20
    je ryu_prot_ok
    cmp r9d,40
    je ryu_prot_ok

    ryu_noaccess_commit:
    test ebx,ebx
    jz ryu_not_commit_step
    cmp qword ptr [r15-08],0
    je ryu_not_commit_step
    cmp rcx,200000
    ja ryu_not_commit
    mov qword ptr [r15-08],200000
    jmp ryu_not_commit_step

    ryu_prot_ok:
    test ebx,ebx
    jz ryu_new_entry

    cmp [r15-0C],r8d
    jne ryu_new_entry
    mov r10,[r15-20]
    add r10,[r15-18]
    cmp rax,r10
    jb ryu_coalesce_ok
    mov r11,rax
    sub r11,r10
    cmp r11,[r15-08]
    ja ryu_new_entry

    ryu_coalesce_ok:
    mov r10,rdx
    sub r10,[r15-20]
    mov [r15-18],r10
    or [r15-10],r9d
    mov qword ptr [r15-08],0

    cmp rcx,80000
    jae ryu_advance_rdx

    cmp r10,200000
    jb ryu_stride_64k
    mov qword ptr [r15-08],80000
    add rdx,80000
    and rdx,FFFFFFFFFFF80000
    jmp ryu_advance_rdx

    ryu_stride_64k:
    cmp r10,40000
    jb ryu_advance_rdx
    mov qword ptr [r15-08],10000
    add rdx,10000
    and rdx,FFFFFFFFFFFF0000
    jmp ryu_advance_rdx

    ryu_new_entry:
    cmp ebx,#7000
    jae ryu_vqe_done
    mov [r15+00],rax
    mov [r15+08],rcx
    mov [r15+10],r9d
    mov [r15+14],r8d
    mov qword ptr [r15+18],0
    add r15,20
    inc ebx
    jmp ryu_advance_rdx

    ryu_not_commit:
    test ebx,ebx
    jz ryu_not_commit_step
    mov qword ptr [r15-08],0

    ryu_not_commit_step:
    cmp rcx,10000
    jae ryu_advance_rdx
    add rdx,FFFF
    and rdx,FFFFFFFFFFFF0000
    jmp ryu_advance_rdx

    ryu_force_step:
    lea rdx,[r13+10000]

    ryu_advance_rdx:
    cmp rdx,r13
    ja ryu_set_r13
    lea rdx,[r13+10000]
    ryu_set_r13:
    mov r13,rdx
    jmp ryu_vqe_loop

    ryu_vqe_done:
    mov eax,ebx
    add rsp,30
    pop r15
    pop r14
    pop r13
    pop r12
    pop rdi
    pop rsi
    pop rbx
    ret
    [/64-bit]

    align 10
    RyuMbiBuf:
    dq 0,0,0,0,0,0,0,0

    align 10
    RyuRegionList:
    db 0
  ]], true)

  if not aaOk then
    error("Ryubing FastScanner init failed: " .. tostring(aaErr))
  end
  return true
end

local function freeFastScanner()
  if getAddressSafe("RyuFastEnumRegions", true) then
    pcall(function()
      autoAssemble([[
        unregistersymbol(RyuFastEnumRegions)
        unregistersymbol(RyuMbiBuf)
        unregistersymbol(RyuRegionList)
        dealloc(RyuFastScanMem)
      ]], true)
    end)
  end
end

local function fastEnumMergedRegions()
  local fnAddr   = getAddressSafe("RyuFastEnumRegions", true)
  local listAddr = getAddressSafe("RyuRegionList", true)
  local hProc    = getOpenedProcessHandle()
  if not fnAddr or not listAddr or not hProc or hProc == 0 then return nil end
  local count = executeCodeLocal(fnAddr, hProc)
  if not count or count <= 0 then return nil end
  if count > 7000 then count = 7000 end
  local rawBytes = readBytesLocal(listAddr, count * 32, true)
  if not rawBytes then return nil end
  local regions = {}
  for i = 0, count - 1 do
    local off = i * 32 + 1
    regions[#regions + 1] = {
      BaseAddress = readU64FromBytes(rawBytes, off),
      RegionSize  = readU64FromBytes(rawBytes, off + 8),
      ProtectMask = readU32FromBytes(rawBytes, off + 16),
      Type        = readU32FromBytes(rawBytes, off + 20)
    }
  end
  return regions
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
  state.autoHeapGap       = BASE_AUTO_GAP
  state.autoAliasGap      = BASE_AUTO_GAP
  state.tickCounter       = 0
  state.lastDiagMsg       = ""
end

local function printDiagOnce(msg)
  if msg and msg ~= state.lastDiagMsg then
    state.lastDiagMsg = msg
    log(msg)
  end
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

-- ==================== 2. 解析 NSO 的 MOD0 头与真实 Guest 虚拟基址 ====================
local function resolveGuestNsoBase(hostBase, totalSize, mod0Off, dynOff, modObjOff)
  local dynRel    = mod0Off + dynOff
  local modObjRel = mod0Off + modObjOff
  if modObjRel > 0 and (modObjRel + 0x70) <= totalSize then
    local roAddr = hostBase + modObjRel
    for off = 0x08, 0x58, 8 do
      local qBase = readQword(roAddr + off)
      if qBase and qBase >= 0x100000 and qBase < 0x8000000000 and (qBase % 0x1000) == 0 then
        local qDyn1 = readQword(roAddr + off + 8)
        local qDyn2 = readQword(roAddr + off + 16)
        if (qDyn1 and (qDyn1 - qBase) == dynRel) or (qDyn2 and (qDyn2 - qBase) == dynRel) then
          return qBase
        end
      end
    end
  end

  if dynRel > 0 and (dynRel + 0x100) <= totalSize then
    local dynAddr = hostBase + dynRel
    local relaOff = nil
    for i = 0, 32 do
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

local function probeNsoAt(baseAddr, protMask, mType)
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
    protMask    = protMask or 0x06,
    mType       = mType or 0x40000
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
local function scanRyuMemory(forceResync)
  if not forceResync then
    state.tickCounter = (state.tickCounter + 1) % 4
    if state.lastMainHost ~= 0 and state.lastCoreSig ~= nil and state.tickCounter ~= 1 then
      if readInteger(state.lastMainHost + state.lastMod0Off) == 0x30444F4D then
        return "unchanged"
      end
    end
  end

  local rawRegions = fastEnumMergedRegions()
  if not rawRegions or #rawRegions == 0 then return "closed" end

  local mergedRwBlocks, discoveredNsos, seenNsoAddrs = {}, {}, {}

  local function chainFromNso(firstNso)
    if firstNso.totalSize >= 0x40000 then
      for backOff = 0x1000, 0x20000, 0x1000 do
        local prevCand = firstNso.hostBase - backOff
        if not seenNsoAddrs[prevCand] then
          local rtldCand = probeNsoAt(prevCand, firstNso.protMask, firstNso.mType)
          if rtldCand and (prevCand + rtldCand.totalSize) <= (firstNso.hostBase + 0x4000) then
            seenNsoAddrs[prevCand] = true
            discoveredNsos[#discoveredNsos + 1] = rtldCand
            break
          end
        end
      end
    end
    local currNso = firstNso
    for _ = 1, 12 do
      if not seenNsoAddrs[currNso.hostBase] then
        seenNsoAddrs[currNso.hostBase] = true
        discoveredNsos[#discoveredNsos + 1] = currNso
      end
      local nextBase, foundNext = currNso.hostBase + currNso.totalSize, nil
      for gap = 0, 0x20000, 0x1000 do
        local candAddr = nextBase + gap
        if not seenNsoAddrs[candAddr] then
          local nextNso = probeNsoAt(candAddr, currNso.protMask, currNso.mType)
          if nextNso then foundNext = nextNso; break end
        end
      end
      if not foundNext then break end
      currNso = foundNext
    end
  end

  local nsoLeadOffsets = { 0x0, 0x4000, 0x6000, 0x2000, 0x8000, 0x1000, 0x3000, 0x5000, 0x7000, 0xA000, 0xC000 }

  for i = 1, #rawRegions do
    local r        = rawRegions[i]
    local mType    = r.Type
    local protMask = r.ProtectMask
    local rBase    = r.BaseAddress
    local rSize    = r.RegionSize

    if rSize >= 0x3000 then
      if rSize < 0x80000000 then
        local hit = nil
        for _, leadOff in ipairs(nsoLeadOffsets) do
          if leadOff < rSize then
            local cand = rBase + leadOff
            if not seenNsoAddrs[cand] then
              hit = probeNsoAt(cand, protMask, mType)
              if hit then chainFromNso(hit); break end
            end
          end
        end
        if (not hit) and rSize >= 0x400000 then
          local maxOff = math.min(rSize - 0x10000, 0x1000000)
          for off = 0x100000, maxOff, 0x100000 do
            for _, subOff in ipairs({ 0x0, 0x4000, 0x6000, 0x2000, 0x8000, 0x3000 }) do
              local cand = rBase + off + subOff
              if not seenNsoAddrs[cand] then
                local subHit = probeNsoAt(cand, protMask, mType)
                if subHit then hit = subHit; chainFromNso(subHit); break end
              end
            end
            if hit then break end
          end
        end
      end
      if (protMask & 0x44) ~= 0 then
        mergedRwBlocks[#mergedRwBlocks + 1] = {
          BaseAddress = rBase,
          RegionSize  = rSize,
          ProtectMask = protMask,
          Type        = mType
        }
      end
    end
  end

  if #discoveredNsos == 0 then
    printDiagOnce(string.format("[Ryubing] Scanned %d memory islands, waiting for Switch NSO modules...", #rawRegions))
    return "closed"
  end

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

  local codeRanges     = {}
  local fullestCluster = codeClusters[1]
  local fullestSpan    = 0

  for _, cluster in ipairs(codeClusters) do
    codeRanges[#codeRanges + 1] = {
      startAddr = cluster[1].hostBase - 0x10000000,
      endAddr   = cluster[#cluster].hostBase + cluster[#cluster].totalSize + 0x10000000
    }
    local span = (cluster[#cluster].hostBase + cluster[#cluster].totalSize) - cluster[1].hostBase
    if #cluster > #fullestCluster or (#cluster == #fullestCluster and span > fullestSpan) then
      fullestCluster = cluster
      fullestSpan    = span
    end
  end

  local function isInsideAnyCodeCluster(addr)
    for _, cr in ipairs(codeRanges) do
      if addr >= cr.startAddr and addr < cr.endAddr then return true end
    end
    return false
  end

  local bestCluster, bestArenaBase, bestScore = nil, nil, -1000000

  for _, cluster in ipairs(codeClusters) do
    local arenaVotes, resolvedArena, maxNsoSize = {}, nil, 0
    local hasReadOnlyCode, isMemMapped = false, false

    for _, nso in ipairs(cluster) do
      if nso.totalSize > maxNsoSize then maxNsoSize = nso.totalSize end
      if (nso.protMask & 0x02) ~= 0 then hasReadOnlyCode = true end
      if nso.mType == 0x40000 then isMemMapped = true end
      if nso.arenaBase and (nso.arenaBase % 0x10000) == 0 then
        arenaVotes[nso.arenaBase] = (arenaVotes[nso.arenaBase] or 0) + 1
        if not resolvedArena or arenaVotes[nso.arenaBase] > arenaVotes[resolvedArena] then
          resolvedArena = nso.arenaBase
        end
      end
    end

    if not resolvedArena then
      local alignedStart = cluster[1].hostBase & ~0xFFFF
      if alignedStart > 0x08500000 then
        resolvedArena = alignedStart - 0x08500000
      end
    end

    if resolvedArena and resolvedArena > 0 then
      local score = (maxNsoSize // 0x10000)
      if isMemMapped then score = score + 100000 end
      if hasReadOnlyCode then score = score + 80000 end
      if (resolvedArena % 0x100000) == 0 then score = score + 30000 end
      if #cluster >= 2 then score = score + 10000 end

      local minHighHeap = resolvedArena + 0x100000000
      local aLim        = resolvedArena + 0x8000000000
      for _, rw in ipairs(mergedRwBlocks) do
        if rw.BaseAddress >= minHighHeap and rw.BaseAddress < aLim
           and rw.RegionSize >= 0x1000000 and (not isInsideAnyCodeCluster(rw.BaseAddress)) then
          score = score + 500000
          break
        end
      end

      if score > bestScore then
        bestScore, bestCluster, bestArenaBase = score, cluster, resolvedArena
      end
    end
  end

  if not bestCluster or not bestArenaBase or bestArenaBase <= 0 then
    printDiagOnce(string.format("[Ryubing] Found %d NSO modules, waiting for relocation...", #discoveredNsos))
    return "loading"
  end

  local bpVotes, blueprintArena, bpBestVotes = {}, nil, 0
  for _, nso in ipairs(fullestCluster) do
    if nso.arenaBase and (nso.arenaBase % 0x10000) == 0 then
      local v = (bpVotes[nso.arenaBase] or 0) + 1
      bpVotes[nso.arenaBase] = v
      if v > bpBestVotes then bpBestVotes = v; blueprintArena = nso.arenaBase end
    end
  end
  if not blueprintArena then
    blueprintArena = (fullestCluster[1].hostBase & ~0xFFFF) - 0x08500000
  end

  local isBlueprintFastmem = (fullestCluster == bestCluster)
  for _, nso in ipairs(fullestCluster) do
    if (not nso.guestBase) or (isBlueprintFastmem and (nso.hostBase - nso.guestBase) ~= blueprintArena) then
      nso.guestBase = nso.hostBase - blueprintArena
    end
  end

  local activeNsoList = {}
  for _, bNso in ipairs(fullestCluster) do
    activeNsoList[#activeNsoList + 1] = {
      hostBase    = bestArenaBase + bNso.guestBase,
      guestBase   = bNso.guestBase,
      totalSize   = bNso.totalSize,
      mod0Off     = bNso.mod0Off,
      dynOff      = bNso.dynOff,
      bssStartRel = bNso.bssStartRel,
      mType       = bestCluster[1].mType
    }
  end

  local mainIdx           = (#activeNsoList >= 2 and activeNsoList[1].totalSize < 0x40000) and 2 or 1
  local mainNso           = activeNsoList[mainIdx]
  local probeMainNso      = fullestCluster[mainIdx]
  local probeHostForAlive = probeMainNso.hostBase
  local probeMod0ForAlive = probeMainNso.mod0Off

  local subSdkList = {}
  local sdkIdx = (#activeNsoList > mainIdx) and #activeNsoList or -1
  for i = mainIdx + 1, #activeNsoList do
    if i ~= sdkIdx then subSdkList[#subSdkList + 1] = activeNsoList[i] end
  end

  local mainSymGuest = mainNso.guestBase
  local mainMapHost  = mainNso.hostBase
  local mainMapGuest = mainNso.guestBase
  local mainMapSize  = mainNso.totalSize
  local mainDataVirt = mainNso.guestBase + mainNso.bssStartRel

  if probeHostForAlive ~= state.lastMainHost or mainMapSize ~= state.lastMainSize then
    state.lockedOriginBlock = nil
    state.lockedIntervals   = {}
    state.autoHeapGap       = BASE_AUTO_GAP
    state.autoAliasGap      = BASE_AUTO_GAP
  end

  local isCustomGap   = (state.customGapBytes ~= nil)
  local heapFloorGap  = isCustomGap and state.customGapBytes or state.autoHeapGap
  local aliasFloorGap = isCustomGap and state.customGapBytes or state.autoAliasGap
  local effHeapGap    = heapFloorGap
  local effAliasGap   = aliasFloorGap

  local minDynHost   = bestArenaBase + 0x100000000
  local arenaLimit   = bestArenaBase + 0x8000000000
  local arenaMemType = bestCluster[1].mType

  local function filterArenaRwBlocks(requireSameType)
    local list = {}
    for _, rw in ipairs(mergedRwBlocks) do
      local blkStart = rw.BaseAddress
      local blkSize  = rw.RegionSize
      if blkStart >= minDynHost and blkStart < arenaLimit
         and blkSize < 0x400000000
         and ((not requireSameType) or (rw.Type == arenaMemType))
         and (not isInsideAnyCodeCluster(blkStart)) then
        local guestAddr = blkStart - bestArenaBase
        local is2MbOriginHeader = ((guestAddr % 0x200000) == 0) and (blkSize >= 0x4000)
        if (blkSize >= 0x200000 or is2MbOriginHeader) and (guestAddr % 0x1000) == 0 then
          list[#list + 1] = { hostBase = blkStart, guestAddr = guestAddr, size = blkSize }
        end
      end
    end
    return list
  end

  local currentScanBlocks = filterArenaRwBlocks(true)
  if #currentScanBlocks == 0 then currentScanBlocks = filterArenaRwBlocks(false) end

  local dataBlocks = mergeIntoLockedIntervals(currentScanBlocks, bestArenaBase)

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

  local heapBlocks, largestHeapBlock, aliasCandidates = {}, nil, {}

  if heapClusterIdx then
    local rawHCluster = rwClusters[heapClusterIdx]

    if state.lockedOriginBlock then
      local lockEnd = state.lockedOriginBlock.guestAddr + state.lockedOriginBlock.size
      local sameCluster = (rawHCluster[1].guestAddr >= state.lockedOriginBlock.guestAddr
                           and (rawHCluster[1].guestAddr - lockEnd) < CLUSTER_SPLIT_GAP)
                       or (state.lockedOriginBlock.guestAddr >= rawHCluster[1].guestAddr
                           and (state.lockedOriginBlock.guestAddr - rawHCluster[1].guestAddr) < CLUSTER_SPLIT_GAP)
      if not sameCluster then
        state.lockedOriginBlock = nil
      end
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
    if not isCustomGap then
      state.autoHeapGap = math.max(state.autoHeapGap, effHeapGap)
    end

    for _, blk in ipairs(heapBlocks) do
      if (not largestHeapBlock) or (blk.size > largestHeapBlock.size) then largestHeapBlock = blk end
    end

    for cIdx, cl in ipairs(rwClusters) do
      if cIdx ~= heapClusterIdx then
        local rawAliasCluster = {}
        for _, b in ipairs(cl) do
          if b.size >= 0x200000 then rawAliasCluster[#rawAliasCluster + 1] = b end
        end
        if #rawAliasCluster > 0 then
          local mergedAlias, cGap = coalesceCluster(rawAliasCluster, aliasFloorGap, isCustomGap)
          if (not isCustomGap) and cGap > effAliasGap then
            effAliasGap = cGap
          end
          for _, aBlk in ipairs(mergedAlias) do
            aliasCandidates[#aliasCandidates + 1] = aBlk
          end
        end
      end
    end

    if (not isCustomGap) and #aliasCandidates > 0 then
      state.autoAliasGap = math.max(state.autoAliasGap, effAliasGap)
    end

    local allMergedToLock = {}
    for _, blk in ipairs(heapBlocks) do allMergedToLock[#allMergedToLock + 1] = blk end
    for _, blk in ipairs(aliasCandidates) do allMergedToLock[#allMergedToLock + 1] = blk end
    if #allMergedToLock > 0 then mergeIntoLockedIntervals(allMergedToLock, bestArenaBase) end
  end

  if #heapBlocks == 0 then
    printDiagOnce(string.format("[Ryubing] Found Main=0x%X (Size=0x%X), waiting for >=4GB Heap...", mainSymGuest or 0, mainMapSize or 0))
    return "loading"
  end

  if not largestHeapBlock then largestHeapBlock = heapBlocks[1] end
  table.sort(aliasCandidates, function(a, b) return a.guestAddr < b.guestAddr end)

  local hardMaxRegions = emurpm.HARD_MAX_REGIONS or 128
  local emuRegions     = {}
  local unpackFn = table.unpack or unpack
  local function pushRegion(noteKey, noteFallback, noteArgs, hostBase, guestAddr, size, enable, moduleName, moduleCat)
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
        moduleIs64   = true
      }
    end
  end

  pushRegion("note_ns_main", "Switch Main (NsMain)", nil, mainMapHost, mainMapGuest, mainMapSize, true, "NsMain", "main")

  if #heapBlocks == 1 then
    pushRegion("note_ns_heap", "Switch Heap (NsHeap)", nil, heapBlocks[1].hostBase, heapBlocks[1].guestAddr, heapBlocks[1].size, true, "NsHeap", "heap")
  else
    for idx, hBlk in ipairs(heapBlocks) do
      local symName = (idx == 1) and "NsHeap" or ("NsHeap" .. idx)
      pushRegion("note_ns_heap_n", "Switch Heap %d (%s)", { idx, symName }, hBlk.hostBase, hBlk.guestAddr, hBlk.size, true, "NsHeap", "heap")
    end
  end

  for idx, aBlk in ipairs(aliasCandidates) do
    local symName = (idx == 1) and "NsAlias" or ("NsAlias" .. idx)
    pushRegion("note_ns_alias_n", "Switch Alias %d (%s)", { idx, symName }, aBlk.hostBase, aBlk.guestAddr, aBlk.size, true, "NsAlias", "alias")
  end

  for idx = 1, #subSdkList do
    local sub = subSdkList[idx]
    local symName = "NsSubSdk" .. (idx - 1)
    pushRegion("note_ns_subsdk_n", "Switch SubSdk %d (%s)", { idx - 1, symName }, sub.hostBase, sub.guestBase, sub.totalSize, false, symName, "subsdk")
  end

  local coreSigParts = {
    string.format("A:%X", bestArenaBase),
    string.format("M:%X:%X", mainSymGuest, mainMapSize),
    string.format("GAP:%X:%X", effHeapGap, effAliasGap),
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

  local isIncrementalUpdate = (state.lastCoreSig ~= nil and state.lastMainHost == probeHostForAlive and state.lastMainSize == mainMapSize)
  local heapFirst           = heapBlocks[1]
  local heapLast            = heapBlocks[#heapBlocks]
  local heapTotalSpan       = (heapLast.guestAddr + heapLast.size) - heapFirst.guestAddr

  clearSyms()
  state.maxHeapReg   = math.max(8, #heapBlocks)
  state.maxAliasReg  = math.max(8, #aliasCandidates)
  state.maxSubSdkReg = math.max(4, #subSdkList)

  regSym("NsArenaBase", bestArenaBase)
  regSym("NsMain",      mainSymGuest)
  regSym("NsMainData",  mainDataVirt)
  regSym("NsMainSize",  mainMapSize)
  regSym("NsMainHost",  mainMapHost)
  regSym("GameROM",     mainSymGuest)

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

  local statusTip, mergeGapDesc
  if isCustomGap then
    mergeGapDesc = state.customGapDesc
    statusTip    = string.format(" | Gap: %s", state.customGapDesc)
  elseif #aliasCandidates > 0 then
    mergeGapDesc = string.format("Auto (Base: %s | Heap: %s | Alias: %s)",
      formatGapLabel(BASE_AUTO_GAP), formatGapLabel(effHeapGap), formatGapLabel(effAliasGap))
    statusTip    = string.format(" | Gap: Heap=%s Alias=%s",
      formatGapLabel(effHeapGap), formatGapLabel(effAliasGap))
  else
    mergeGapDesc = string.format("Auto (Base: %s | Heap: %s)",
      formatGapLabel(BASE_AUTO_GAP), formatGapLabel(effHeapGap))
    statusTip    = string.format(" | Gap: Heap=%s", formatGapLabel(effHeapGap))
  end

  local summaryInfo = {
    arenaBase     = bestArenaBase,
    mergeGapDesc  = mergeGapDesc,
    statusTip     = statusTip,
    mainGuest     = mainSymGuest,
    mainData      = mainDataVirt,
    mainSize      = mainMapSize,
    heapGuest     = heapFirst.guestAddr,
    heapCount     = #heapBlocks,
    heapTotalSpan = heapTotalSpan,
    aliasGuest    = (#aliasCandidates > 0) and aliasCandidates[1].guestAddr or nil,
    aliasCount    = #aliasCandidates,
    subSdkCount   = #subSdkList,
    activeCount   = activeCount,
    isUpdate      = isIncrementalUpdate
  }

  return "sync", emuRegions, probeHostForAlive, probeMod0ForAlive, newCoreSig, summaryInfo
end

function adapter.match(procKey, is64, modSet)
  if not is64 then return false end
  return procKey:find("ryujinx", 1, true) ~= nil
      or procKey:find("ryubing", 1, true) ~= nil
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
  local scannerOk, scannerErr = pcall(ensureFastScanner)
  if not scannerOk then
    state.isScanning = false
    updateIdleBackoff(previewOnly, nil, wasLocked)
    emurpm.log(string.format("[EmuRPM] %s fast scanner initialization failed: %s", adapter.name, tostring(scannerErr)))
    return 0
  end

  state.isScanning = true
  local ok, action, emuRegions, mainHost, mod0Off, newCoreSig, info = pcall(withNativeMemory, function()
    return scanRyuMemory(previewOnly == true)
  end)
  state.isScanning = false
  updateIdleBackoff(previewOnly, ok and action or nil, wasLocked)

  -- 若仅在配置窗口点过预览且尚未启动为活跃适配器，预览完毕顺手释放 262KB 汇编扫描器
  if previewOnly and emurpm.activeAdapter ~= adapter then
    freeFastScanner()
  end

  if not ok then
    log(T("log_adapter_error", adapter.name, tostring(action)))
    return 0
  end

  if action == "sync" and info then
    if previewOnly then
      return emurpm.syncAdapterRegions(adapter, emuRegions, makeScanProfileWithTip(RyuScanProfile, info.statusTip), true)
    end

    state.lastDiagMsg = ""
    local titleTag = info.isUpdate
      and TF("ns_title_update", "Detected dynamic heap growth, refreshed mapping")
      or  TF("ns_title_lock",   "Locked Fastmem Arena")

    log("==================================================================")
    log(string.format("[Ryubing] %s (NsArenaBase): 0x%X", titleTag, info.arenaBase))
    log(string.format("  ├─ Merge Gap = %s", info.mergeGapDesc))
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

    local slots = emurpm.syncAdapterRegions(adapter, emuRegions, makeScanProfileWithTip(RyuScanProfile, info.statusTip), false)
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
  ensureFastScanner()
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
  freeFastScanner()
end

return adapter