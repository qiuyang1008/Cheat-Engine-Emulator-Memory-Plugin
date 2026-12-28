-- EmuRPM Adapter: Ryubing / Ryujinx (Nintendo Switch, 64-bit AArch64 Horizon OS + x64 Fast ASM Scanner)
-- v2.4.2: Zero enumMemoryRegions in PT scan, split MEM_PRIVATE/MEM_MAPPED ASM walker (2M cap + 2MB stride), multi-arena live match, fix TotK & same-process game switch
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
  version                = "2.4.2",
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
  timer                = nil,
  isScanning           = false,
  lastPid              = 0,
  lastMainHost         = 0,
  lastMainGuest        = 0,
  lastMainSize         = 0,
  lastMod0Off          = 0,
  lastCoreSig          = nil,
  -- .NET 内核 KPageTable 高速缓存（GC 迁移或换游戏时自动校验并自愈重扫）
  lastPtAslrHost       = 0,
  lastPtFieldsBase     = 0,
  lastMgrSlot          = 0,
  lastTreeOff          = 0,
  lastNodeMT           = 0,
  lastArenaBase        = 0,
  lastBlueprintArena   = 0,
  lastAsEnd            = 0,
  lastAddrBits         = 39,
  -- 防抖单调锁定区间（Heap 与 Alias 严格隔离）
  lockedOriginBlock    = nil,
  lockedIntervals      = {},
  lockedHeapIntervals  = {},
  lockedAliasIntervals = {},
  autoHeapGap          = BASE_AUTO_GAP,
  autoAliasGap         = BASE_AUTO_GAP,
  customGapBytes       = nil,
  customGapDesc        = nil,
  tickCounter          = 0,
  lastTimerErr         = nil,
  idleMisses           = 0,
  idleTick             = 0,
  lastDiagMsg          = "",
  maxHeapReg           = 8,
  maxAliasReg          = 8,
  maxSubSdkReg         = 4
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

-- ==================== 0. 按需分配 / 释放 x64 高速分流遍历器 + 1MB .NET 页表扫描器 ====================
local function ensureFastScanner()
  if not getAddressSafe("RyuFastEnumRegions", true) then
    local aaOk, aaErr = autoAssemble([[
      alloc(RyuFastScanMem, 524288)
      label(RyuFastEnumRegions)
      label(RyuMbiBuf)
      label(RyuRegionList)
      label(ryu_vqe_loop)
      label(ryu_priv_check)
      label(ryu_priv_ok)
      label(ryu_mapped_check)
      label(ryu_prot_ok)
      label(ryu_coalesce_ok)
      label(ryu_stride_512k)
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
      mov esi,#2000000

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
      cmp r8d,20000
      je ryu_priv_check
      cmp r8d,40000
      je ryu_mapped_check
      jmp ryu_not_commit

      // MEM_PRIVATE (0x20000): 严格无缝且同保护位合并，绝不跨空洞/绝不混保护位，供 .NET 页表直扫（免 enumMemoryRegions）
      ryu_priv_check:
      mov r9d,[rdi+24]
      test r9d,100
      jnz ryu_not_commit
      and r9d,FF
      cmp r9d,02
      je ryu_priv_ok
      cmp r9d,04
      je ryu_priv_ok
      cmp r9d,20
      je ryu_priv_ok
      cmp r9d,40
      je ryu_priv_ok
      jmp ryu_not_commit

      ryu_priv_ok:
      test ebx,ebx
      jz ryu_new_entry
      cmp dword ptr [r15-0C],20000
      jne ryu_new_entry
      cmp [r15-10],r9d
      jne ryu_new_entry
      mov r10,[r15-20]
      add r10,[r15-18]
      cmp rax,r10
      jne ryu_new_entry
      mov r10,rdx
      sub r10,[r15-20]
      mov [r15-18],r10
      mov qword ptr [r15-08],0
      jmp ryu_advance_rdx

      // MEM_MAPPED (0x40000): Fastmem 碎片页高速步进（>=4MB 岛直接 2MB 跨步，轻松越过王国之泪 30 万页）
      ryu_mapped_check:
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
      cmp dword ptr [r15-0C],40000
      jne ryu_not_commit
      cmp qword ptr [r15-08],0
      je ryu_not_commit_step
      cmp rcx,200000
      ja ryu_not_commit
      mov qword ptr [r15-08],200000
      cmp rcx,80000
      jae ryu_advance_rdx
      add rdx,80000
      and rdx,FFFFFFFFFFF80000
      jmp ryu_advance_rdx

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

      cmp rcx,200000
      jae ryu_advance_rdx

      cmp r10,400000
      jb ryu_stride_512k
      mov qword ptr [r15-08],200000
      add rdx,200000
      and rdx,FFFFFFFFFFE00000
      jmp ryu_advance_rdx

      ryu_stride_512k:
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
      cmp ebx,#15000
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
  end

  if not getAddressSafe("RyuPtScan", true) then
    local outSlotsAsm = string.rep("    dq 0,0,0,0,0,0,0,0\n", 32)
    local ptOk, ptErr = autoAssemble([[
      alloc(RyuPtScanMem, 1056768)
      label(RyuPtScan)
      label(RyuPtOut)
      label(RyuPtBuf)
      label(rpt_chunk_loop)
      label(rpt_len_ok)
      label(rpt_scan_loop)
      label(rpt_hit)
      label(rpt_scan_next)
      label(rpt_scan_done)
      label(rpt_advance_full)
      label(rpt_done)

      registersymbol(RyuPtScan)
      registersymbol(RyuPtOut)

      RyuPtScanMem:
      RyuPtScan:
      [64-bit]
      // rcx=hProc, rdx=startAddr, r8=size, r9=outBuf (max 256 qwords, 1MB read chunks)
      push rbx
      push rsi
      push rdi
      push r12
      push r13
      push r14
      push r15
      sub rsp,30

      mov r12,rcx
      mov r13,rdx
      lea r14,[rdx+r8]
      mov r15,r9
      lea rsi,[RyuPtBuf]
      xor ebx,ebx

      rpt_chunk_loop:
      cmp r13,r14
      jae rpt_done
      cmp ebx,#256
      jae rpt_done

      mov r9,r14
      sub r9,r13
      cmp r9,100000
      jbe rpt_len_ok
      mov r9,100000

      rpt_len_ok:
      mov rcx,r12
      mov rdx,r13
      mov r8,rsi
      lea rax,[rsp+28]
      mov qword ptr [rax],0
      mov [rsp+20],rax
      call kernel32.ReadProcessMemory
      test eax,eax
      jz rpt_advance_full

      mov rcx,[rsp+28]
      cmp rcx,10
      jb rpt_advance_full
      sub rcx,10
      xor rdi,rdi

      rpt_scan_loop:
      cmp rdi,rcx
      ja rpt_scan_done
      cmp qword ptr [rsi+rdi],08000000
      jne rpt_scan_next

      mov rax,[rsi+rdi+08]
      mov rdx,0000008000000000
      cmp rax,rdx
      je rpt_hit
      mov rdx,0000001000000000
      cmp rax,rdx
      je rpt_hit
      mov rdx,0000000100000000
      cmp rax,rdx
      jne rpt_scan_next

      rpt_hit:
      cmp ebx,#256
      jae rpt_done
      lea rax,[r13+rdi]
      mov [r15+rbx*8],rax
      inc ebx

      rpt_scan_next:
      add rdi,8
      jmp rpt_scan_loop

      rpt_scan_done:
      mov rax,[rsp+28]
      cmp rax,100000
      jb rpt_done
      add r13,FFFF0
      jmp rpt_chunk_loop

      rpt_advance_full:
      add r13,100000
      jmp rpt_chunk_loop

      rpt_done:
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
      RyuPtOut:
]] .. outSlotsAsm .. [[
      align 1000
      RyuPtBuf:
      db 0
    ]], true)
    if not ptOk then
      log("[Ryubing] PtScanner init skipped (will use fallback): " .. tostring(ptErr))
    end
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
  if getAddressSafe("RyuPtScan", true) then
    pcall(function()
      autoAssemble([[
        unregistersymbol(RyuPtScan)
        unregistersymbol(RyuPtOut)
        dealloc(RyuPtScanMem)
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
  if count > 15000 then count = 15000 end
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

local function resetKernelCache()
  state.lastPtAslrHost     = 0
  state.lastPtFieldsBase   = 0
  state.lastMgrSlot        = 0
  state.lastTreeOff        = 0
  state.lastNodeMT         = 0
  state.lastArenaBase      = 0
  state.lastBlueprintArena = 0
  state.lastAsEnd          = 0
  state.lastAddrBits       = 39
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
  state.lastDiagMsg          = ""
  resetKernelCache()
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

-- ==================== 2. 解析 NSO 的 MOD0 头、内嵌名与真实 Guest 虚拟基址 ====================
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

local function probeNsoAt(baseAddr, protMask, mType, skipGuestResolve)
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
    protMask    = protMask or 0x06,
    mType       = mType or 0x40000
  }
end

-- ==================== 3. 枚举全部候选 ArenaBase（防同进程切游戏跨集群串味） ====================
local function discoverArenaAndNsos(rawRegions)
  local mergedRwBlocks, discoveredNsos, seenNsoAddrs = {}, {}, {}

  local function chainFromNso(firstNso)
    if firstNso.totalSize >= 0x40000 then
      for backOff = 0x1000, 0x20000, 0x1000 do
        local prevCand = firstNso.hostBase - backOff
        if not seenNsoAddrs[prevCand] then
          local rtldCand = probeNsoAt(prevCand, firstNso.protMask, firstNso.mType, false)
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
          local nextNso = probeNsoAt(candAddr, currNso.protMask, currNso.mType, false)
          if nextNso then foundNext = nextNso; break end
        end
      end
      if not foundNext then break end
      currNso = foundNext
    end
  end

  local nsoLeadOffsets = { 0x0, 0x4000, 0x5000, 0x6000, 0x2000, 0x8000, 0x1000, 0x3000, 0x7000, 0xA000, 0xC000 }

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
              hit = probeNsoAt(cand, protMask, mType, false)
              if hit then chainFromNso(hit); break end
            end
          end
        end
        if (not hit) and rSize >= 0x400000 then
          local maxOff = math.min(rSize - 0x10000, 0x1000000)
          for off = 0x100000, maxOff, 0x100000 do
            for _, subOff in ipairs({ 0x0, 0x4000, 0x5000, 0x6000, 0x2000, 0x8000, 0x3000 }) do
              local cand = rBase + off + subOff
              if not seenNsoAddrs[cand] then
                local subHit = probeNsoAt(cand, protMask, mType, false)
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
    return nil, "closed"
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

  local codeRanges = {}
  for _, cluster in ipairs(codeClusters) do
    codeRanges[#codeRanges + 1] = {
      startAddr = cluster[1].hostBase - 0x10000000,
      endAddr   = cluster[#cluster].hostBase + cluster[#cluster].totalSize + 0x10000000
    }
  end

  local function isInsideAnyCodeCluster(addr)
    for _, cr in ipairs(codeRanges) do
      if addr >= cr.startAddr and addr < cr.endAddr then return true end
    end
    return false
  end

  local arenaCands = {}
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
      for _, nso in ipairs(cluster) do
        if (not nso.guestBase) or ((nso.hostBase - nso.guestBase) ~= resolvedArena) then
          nso.guestBase = nso.hostBase - resolvedArena
        end
      end

      local score = (maxNsoSize // 0x10000)
      if isMemMapped then score = score + 100000 end
      if hasReadOnlyCode then score = score + 80000 end
      if (resolvedArena % 0x100000) == 0 then score = score + 30000 end
      if #cluster >= 2 then score = score + 10000 end

      local minHighHeap = resolvedArena + 0x100000000
      local aLim        = resolvedArena + 0x8000000000
      for _, rw in ipairs(mergedRwBlocks) do
        if rw.BaseAddress >= minHighHeap and rw.BaseAddress < aLim
           and rw.RegionSize >= 0x200000 and (not isInsideAnyCodeCluster(rw.BaseAddress)) then
          score = score + 500000
          break
        end
      end

      local cMainIdx = (#cluster >= 2 and cluster[1].totalSize < 0x40000) and 2 or 1
      local guestSet = {}
      for _, nso in ipairs(cluster) do guestSet[nso.guestBase] = true end

      arenaCands[#arenaCands + 1] = {
        arenaBase = resolvedArena,
        cluster   = cluster,
        mainIdx   = cMainIdx,
        mainNso   = cluster[cMainIdx],
        mainGuest = cluster[cMainIdx].guestBase,
        guestSet  = guestSet,
        score     = score
      }
    end
  end

  if #arenaCands == 0 then
    printDiagOnce(string.format("[Ryubing] Found %d NSO modules, waiting for relocation...", #discoveredNsos))
    return nil, "loading"
  end

  table.sort(arenaCands, function(a, b) return a.score > b.score end)
  local best = arenaCands[1]

  -- 仅为兜底模式寻找同款游戏的完整蓝图（必须共享同一 Main Guest，杜绝把旧游戏残留簇套到新游戏上）
  local blueprintCluster = best.cluster
  local blueprintArena   = best.arenaBase
  for i = 2, #arenaCands do
    local c = arenaCands[i]
    if c.guestSet[best.mainGuest] and #c.cluster > #blueprintCluster then
      blueprintCluster = c.cluster
      blueprintArena   = c.arenaBase
    end
  end

  local activeNsoList = {}
  for _, bNso in ipairs(blueprintCluster) do
    activeNsoList[#activeNsoList + 1] = {
      hostBase    = best.arenaBase + bNso.guestBase,
      guestBase   = bNso.guestBase,
      totalSize   = bNso.totalSize,
      mod0Off     = bNso.mod0Off,
      dynOff      = bNso.dynOff,
      bssStartRel = bNso.bssStartRel,
      mType       = best.cluster[1].mType
    }
  end

  local mainIdx      = (#activeNsoList >= 2 and activeNsoList[1].totalSize < 0x40000) and 2 or 1
  local probeMainNso = blueprintCluster[mainIdx]
  local liveMainHost = activeNsoList[mainIdx].hostBase
  local aliveHost    = (readInteger(liveMainHost + probeMainNso.mod0Off) == 0x30444F4D) and liveMainHost or probeMainNso.hostBase

  return {
    mergedRwBlocks         = mergedRwBlocks,
    codeRanges             = codeRanges,
    isInsideAnyCodeCluster = isInsideAnyCodeCluster,
    arenaCands             = arenaCands,
    bestCluster            = best.cluster,
    bestArenaBase          = best.arenaBase,
    blueprintArena         = blueprintArena,
    activeNsoList          = activeNsoList,
    mainIdx                = mainIdx,
    mainNso                = activeNsoList[mainIdx],
    probeHostForAlive      = aliveHost,
    probeMod0ForAlive      = probeMainNso.mod0Off
  }, "ok"
end

-- ==================== 4. 内核主路：.NET KPageTable + KMemoryBlock 双向链表 ====================
local function walkRyuBlocks(rbRoot, nodeMT, asEnd)
  local cur, depth, seenL = rbRoot, 0, {}
  while isValidPtr(cur, true) and (not seenL[cur]) and depth < 64 do
    seenL[cur] = true
    local left = readQword(cur + 0x08)
    if (not isValidPtr(left, true)) or readQword(left) ~= nodeMT then break end
    cur = left
    depth = depth + 1
  end
  local back = 0
  while back < 16 do
    local prev = readQword(cur + 0x20)
    if (not isValidPtr(prev, true)) or readQword(prev) ~= nodeMT then break end
    cur = prev
    back = back + 1
  end

  local blocks, seenF, total = {}, {}, 0
  while isValidPtr(cur, true) and (not seenF[cur]) and total < 50000 do
    seenF[cur] = true
    local buf = readBytes(cur, 0x50, true)
    if (not buf) or readU64FromBytes(buf, 1) ~= nodeMT then break end
    total = total + 1
    local gAddr = readU64FromBytes(buf, 0x38 + 1)
    local pages = readU64FromBytes(buf, 0x40 + 1)
    local mStat = readU64FromBytes(buf, 0x48 + 1)
    local mType = mStat & 0xFF
    if mType ~= 0 and gAddr < asEnd and pages > 0 then
      blocks[#blocks + 1] = { addr = gAddr, size = pages * 0x1000, mType = mType }
    end
    cur = readU64FromBytes(buf, 0x28 + 1)
  end
  return blocks
end

local function rbTreeHasExactCodeStart(rbRoot, nodeMT, targetGuest, asEnd)
  if (not targetGuest) or targetGuest == 0 then return true end
  if not isValidPtr(rbRoot, true) then return false end
  local cur, depth, visited = rbRoot, 0, {}
  while cur ~= 0 and isValidPtr(cur, true) and (not visited[cur]) and depth < 64 do
    visited[cur] = true
    depth = depth + 1
    local node = readBytes(cur, 0x50, true)
    if not node or #node < 0x50 or readU64FromBytes(node, 1) ~= nodeMT then return false end
    local gAddr = readU64FromBytes(node, 0x38 + 1)
    local pages = readU64FromBytes(node, 0x40 + 1)
    if gAddr >= asEnd or pages == 0 or pages > 0x80000000 then return false end
    if targetGuest < gAddr then
      cur = readU64FromBytes(node, 0x08 + 1) -- Left
    elseif targetGuest > gAddr then
      cur = readU64FromBytes(node, 0x10 + 1) -- Right
    else
      local mType = readU64FromBytes(node, 0x48 + 1) & 0xFF
      return mType == 0x03
    end
  end
  return false
end

local function verifyPtLiveInArena(pt, arenaBase)
  if pt.curHeapAddr > pt.heapStart then
    return (readInteger(arenaBase + pt.heapStart) ~= nil) and "live" or "stale"
  end
  if readInteger(arenaBase + pt.aliasStart) ~= nil then
    return "live"
  end
  local blocks = walkRyuBlocks(pt.rbRoot, pt.nodeMT, pt.asEnd)
  for _, blk in ipairs(blocks) do
    local mt = blk.mType
    if mt == 0x05 or mt == 0x07 or mt == 0x0D or mt == 0x0E then
      if (blk.addr >= pt.heapStart and blk.addr < pt.heapEnd)
         or (blk.addr >= pt.aliasStart and blk.addr < pt.aliasEnd) then
        return (readInteger(arenaBase + blk.addr) ~= nil) and "live" or "stale"
      end
    end
  end
  return "booting"
end

local function readRyuPageTableFields(fieldsBase, asEnd)
  local buf = readBytes(fieldsBase, 0x58, true)
  if not buf or #buf < 0x58 then return nil end
  if readU64FromBytes(buf, 1) ~= 0 or readU64FromBytes(buf, 9) ~= asEnd then return nil end

  local codeS   = readU64FromBytes(buf, 17)
  local codeE   = readU64FromBytes(buf, 25)
  local heapS   = readU64FromBytes(buf, 33)
  local heapE   = readU64FromBytes(buf, 41)
  local curHeap = readU64FromBytes(buf, 49)
  local aliasS  = readU64FromBytes(buf, 57)
  local aliasE  = readU64FromBytes(buf, 65)
  local stackS  = readU64FromBytes(buf, 73)
  local stackE  = readU64FromBytes(buf, 81)

  local heapSz  = heapE - heapS
  local aliasSz = aliasE - aliasS
  local stackSz = stackE - stackS

  if codeS >= 0x08000000 and codeE > codeS and codeE <= asEnd
     and heapS >= 0x08000000 and heapE <= asEnd and heapSz >= 0x10000000 and heapSz <= 0x400000000
     and curHeap >= heapS and curHeap <= heapE
     and aliasS >= 0x08000000 and aliasE <= asEnd and aliasSz >= 0x40000000 and aliasSz <= 0x2000000000
     and stackS >= 0x08000000 and stackE <= asEnd and stackSz >= 0x01000000 and stackSz <= 0x400000000
     and (heapS & 0x1FFFFF) == 0 and (aliasS & 0x1FFFFF) == 0 and (stackS & 0x1FFFFF) == 0 then
    return {
      ptFieldsBase = fieldsBase,
      asEnd        = asEnd,
      codeStart    = codeS,  codeEnd  = codeE,
      heapStart    = heapS,  heapEnd  = heapE,  curHeapAddr = curHeap,
      aliasStart   = aliasS, aliasEnd = aliasE,
      stackStart   = stackS, stackEnd = stackE
    }
  end
  return nil
end

local function parseGamePageTableAt(aslrHost)
  local asEnd = readQword(aslrHost + 8)
  if asEnd ~= 0x8000000000 and asEnd ~= 0x1000000000 and asEnd ~= 0x100000000 then
    return nil
  end
  local addrBits = (asEnd == 0x8000000000) and 39 or ((asEnd == 0x1000000000) and 36 or 32)

  local backLen = 0xB0
  local buf = readBytes(aslrHost - backLen, backLen + 0x10, true)
  if not buf or #buf < backLen + 0x10 then return nil end

  local layout = nil
  for off = backLen - 0x58, 0, -8 do
    if readU64FromBytes(buf, off + 1) == 0 and readU64FromBytes(buf, off + 9) == asEnd then
      local ptCand = readRyuPageTableFields(aslrHost - backLen + off, asEnd)
      -- 瞬间剔除 29 个 2MB HLE 系统服务假页表，仅保留真实游戏进程
      if ptCand and (ptCand.codeEnd - ptCand.codeStart) > 0x200000 then
        layout = ptCand
        layout.aslrHost = aslrHost
        layout.addrBits = addrBits
        break
      end
    end
  end
  if not layout then return nil end

  local hdrBuf = readBytes(layout.ptFieldsBase - 0x38, 0x38, true)
  if not hdrBuf or #hdrBuf < 0x38 then return nil end

  for off = 0x30, 0, -8 do
    local mgr = readU64FromBytes(hdrBuf, off + 1)
    if isValidPtr(mgr, true) and (mgr & 7) == 0 then
      local mBuf = readBytes(mgr, 0x28, true)
      if mBuf and #mBuf == 0x28 then
        for mOff = 0x08, 0x18, 8 do
          local tree = readU64FromBytes(mBuf, mOff + 1)
          if isValidPtr(tree, true) and (tree & 7) == 0 then
            local tBuf = readBytes(tree, 0x18, true)
            if tBuf and #tBuf == 0x18 then
              local root  = readU64FromBytes(tBuf, 9)
              local count = readU64FromBytes(tBuf, 17)
              if isValidPtr(root, true) and (root & 7) == 0 and count >= 16 and count < 100000 then
                local nBuf = readBytes(root, 0x50, true)
                if nBuf and #nBuf == 0x50 then
                  local nodeMT = readU64FromBytes(nBuf, 1)
                  local par    = readU64FromBytes(nBuf, 0x18 + 1)
                  local gAddr  = readU64FromBytes(nBuf, 0x38 + 1)
                  local pages  = readU64FromBytes(nBuf, 0x40 + 1)
                  if par == 0 and nodeMT > 0x100000000 and (nodeMT & 7) == 0
                     and gAddr < asEnd and (gAddr & 0xFFF) == 0 and pages > 0 and pages <= 0x80000000 then
                    layout.mgrSlot   = layout.ptFieldsBase - 0x38 + off
                    layout.treeOff   = mOff
                    layout.rbRoot    = root
                    layout.nodeCount = count
                    layout.nodeMT    = nodeMT
                    return layout
                  end
                end
              end
            end
          end
        end
      end
    end
  end
  return nil
end

-- 直接复用 fastEnumMergedRegions 产出的精确 MEM_PRIVATE 段（零 enumMemoryRegions，优先扫 1MB~256MB .NET Gen2 堆）
local function locateRyuPageTable(rawRegions, arenaCands)
  if not executeCodeLocalEx then return nil, nil end
  local hProc  = getOpenedProcessHandle()
  local fnScan = getAddressSafe("RyuPtScan", true)
  local outBuf = getAddressSafe("RyuPtOut", true)
  if (not hProc) or hProc == 0 or (not fnScan) or (not outBuf) then return nil, nil end

  local function isInsideAnyArena(addr)
    for _, c in ipairs(arenaCands) do
      if addr >= c.arenaBase and addr < c.arenaBase + 0x8000000000 then return true end
    end
    return false
  end

  local tier1Gen2, tier2Small, tier3Huge, tier4Rwx = {}, {}, {}, {}
  for _, r in ipairs(rawRegions) do
    if r.Type == 0x20000 and (not isInsideAnyArena(r.BaseAddress)) then
      local sz = r.RegionSize or 0
      if r.ProtectMask == 0x04 then
        if sz >= 0x100000 and sz <= 0x10000000 then
          tier1Gen2[#tier1Gen2 + 1] = r
        elseif sz >= 0x1000 and sz < 0x100000 then
          tier2Small[#tier2Small + 1] = r
        elseif sz > 0x10000000 and sz <= 0x40000000 then
          tier3Huge[#tier3Huge + 1] = r
        end
      elseif r.ProtectMask == 0x40 and sz >= 0x1000 and sz <= 0x10000000 then
        tier4Rwx[#tier4Rwx + 1] = r
      end
    end
  end

  local bootingPt, bootingArena = nil, nil

  local function matchPtWithArenas(pt)
    for _, c in ipairs(arenaCands) do
      if c.mainGuest >= pt.codeStart and c.mainGuest < pt.codeEnd
         and rbTreeHasExactCodeStart(pt.rbRoot, pt.nodeMT, c.mainGuest, pt.asEnd) then
        local liveStatus = verifyPtLiveInArena(pt, c.arenaBase)
        if liveStatus == "live" then
          return c.arenaBase, "live"
        elseif liveStatus == "booting" and (not bootingPt) then
          bootingPt, bootingArena = pt, c.arenaBase
        end
      end
    end
    -- 二级兜底：若某个候选 Arena 仅检出了 SubSdk/nnSdk，允许凭任意同簇 NSO 起址交叉命中
    for _, c in ipairs(arenaCands) do
      for gAddr, _ in pairs(c.guestSet) do
        if gAddr >= pt.codeStart and gAddr < pt.codeEnd
           and rbTreeHasExactCodeStart(pt.rbRoot, pt.nodeMT, gAddr, pt.asEnd) then
          if verifyPtLiveInArena(pt, c.arenaBase) == "live" then
            return c.arenaBase, "live"
          end
        end
      end
    end
    return nil, nil
  end

  local function scanTier(list)
    for _, r in ipairs(list) do
      local cnt = executeCodeLocalEx(fnScan, hProc, r.BaseAddress, r.RegionSize, outBuf)
      if cnt and cnt > 0 then
        if cnt > 256 then cnt = 256 end
        local rawHits = readBytesLocal(outBuf, cnt * 8, true)
        if rawHits then
          for i = 0, cnt - 1 do
            local hAddr = readU64FromBytes(rawHits, i * 8 + 1)
            local pt = parseGamePageTableAt(hAddr)
            if pt then
              local matchedArena = matchPtWithArenas(pt)
              if matchedArena then
                return pt, matchedArena
              end
            end
          end
        end
      end
    end
    return nil, nil
  end

  local pt, arena = scanTier(tier1Gen2)
  if pt then return pt, arena end
  pt, arena = scanTier(tier2Small)
  if pt then return pt, arena end
  pt, arena = scanTier(tier3Huge)
  if pt then return pt, arena end
  pt, arena = scanTier(tier4Rwx)
  if pt then return pt, arena end
  return bootingPt, bootingArena
end

local function tryReuseCachedPageTable()
  if state.lastPtAslrHost == 0 or state.lastPtFieldsBase == 0
     or state.lastMgrSlot == 0 or state.lastNodeMT == 0 or state.lastArenaBase == 0 then
    return nil
  end
  if readQword(state.lastPtAslrHost) ~= 0x08000000
     or readQword(state.lastPtAslrHost + 8) ~= state.lastAsEnd then
    return nil
  end
  local pt = readRyuPageTableFields(state.lastPtFieldsBase, state.lastAsEnd)
  if not pt then return nil end
  if state.lastMainGuest ~= 0 and (state.lastMainGuest < pt.codeStart or state.lastMainGuest >= pt.codeEnd) then
    return nil
  end

  local mgr = readQword(state.lastMgrSlot)
  if not isValidPtr(mgr, true) or (mgr & 7) ~= 0 then return nil end
  local tree = readQword(mgr + state.lastTreeOff)
  if not isValidPtr(tree, true) or (tree & 7) ~= 0 then return nil end
  local root  = readQword(tree + 0x08)
  local count = readQword(tree + 0x10)
  if (not isValidPtr(root, true)) or (root & 7) ~= 0 or (not count) or count < 16 or count >= 100000 then
    return nil
  end
  local nBuf = readBytes(root, 0x50, true)
  if (not nBuf) or #nBuf < 0x50 or readU64FromBytes(nBuf, 1) ~= state.lastNodeMT
     or readU64FromBytes(nBuf, 0x18 + 1) ~= 0 then
    return nil
  end
  if state.lastMainGuest ~= 0 and (not rbTreeHasExactCodeStart(root, state.lastNodeMT, state.lastMainGuest, state.lastAsEnd)) then
    return nil
  end

  pt.aslrHost  = state.lastPtAslrHost
  pt.addrBits  = state.lastAddrBits
  pt.mgrSlot   = state.lastMgrSlot
  pt.treeOff   = state.lastTreeOff
  pt.rbRoot    = root
  pt.nodeCount = count
  pt.nodeMT    = state.lastNodeMT
  if verifyPtLiveInArena(pt, state.lastArenaBase) == "stale" then
    return nil
  end
  return pt, state.lastArenaBase, state.lastBlueprintArena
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
  local bestArenaBase   = ctxData.arenaBase
  local mainNso         = ctxData.mainNso
  local mainDataVirt    = ctxData.mainDataVirt
  local subSdkList      = ctxData.subSdkList
  local sdkNso          = ctxData.sdkNso
  local heapBlocks      = ctxData.heapBlocks
  local aliasCandidates = ctxData.aliasCandidates
  local effHeapGap      = ctxData.effHeapGap
  local effAliasGap     = ctxData.effAliasGap
  local isCustomGap     = ctxData.isCustomGap
  local heapBaseSym     = ctxData.heapBaseSym
  local aliasBaseSym    = ctxData.aliasBaseSym
  local kernelPt        = ctxData.kernelPt
  local aliveHost       = ctxData.aliveHost or mainNso.hostBase
  local aliveMod0       = ctxData.aliveMod0 or mainNso.mod0Off

  if #heapBlocks == 0 and #aliasCandidates == 0 then
    printDiagOnce(string.format("[Ryubing] Found Main=0x%X (Size=0x%X), waiting for Heap/Alias...",
      mainNso.guestBase or 0, mainNso.totalSize or 0))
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

  local isIncrementalUpdate = (state.lastCoreSig ~= nil and state.lastMainHost == aliveHost and state.lastMainSize == mainNso.totalSize)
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
    arenaBase      = bestArenaBase,
    blueprintArena = ctxData.blueprintArena or bestArenaBase,
    isKernelExact  = (kernelPt ~= nil),
    addrBits       = kernelPt and kernelPt.addrBits or 39,
    mergeGapDesc   = mergeGapDesc,
    statusTip      = statusTip,
    mainGuest      = mainNso.guestBase,
    mainName       = mainNso.name,
    mainData       = mainDataVirt,
    mainSize       = mainNso.totalSize,
    heapGuest      = heapBaseSym,
    heapCount      = #heapBlocks,
    heapTotalSpan  = heapTotalSpan,
    aliasGuest     = aliasBaseSym,
    aliasCount     = #aliasCandidates,
    aliasTotalSpan = aliasTotalSpan,
    subSdkCount    = #subSdkList,
    sdkGuest       = sdkNso and sdkNso.guestBase or nil,
    sdkSize        = sdkNso and sdkNso.totalSize or 0,
    sdkName        = sdkNso and sdkNso.name or nil,
    activeCount    = activeCount,
    isUpdate       = isIncrementalUpdate
  }

  return "sync", emuRegions, aliveHost, aliveMod0, newCoreSig, summaryInfo, kernelPt
end

-- ==================== 6. 内核链表解析 & VQE 兜底构建 ====================
local function buildFromKernelPageTable(pt, arenaBase, blueprintArena, forceResync)
  local blocks = walkRyuBlocks(pt.rbRoot, pt.nodeMT, pt.asEnd)
  if #blocks == 0 then
    resetKernelCache()
    return nil
  end

  local readBase  = (blueprintArena and blueprintArena ~= 0) and blueprintArena or arenaBase
  local modules   = {}
  local skipUntil = 0

  for _, blk in ipairs(blocks) do
    if blk.mType == 0x03 and blk.addr >= skipUntil then
      local probeBase = arenaBase
      local nso = probeNsoAt(arenaBase + blk.addr, 0x02, 0x40000, true)
      if (not nso) and readBase ~= arenaBase then
        nso = probeNsoAt(readBase + blk.addr, 0x02, 0x40000, true)
        probeBase = readBase
      end
      if nso then
        local nsoS, nsoE = blk.addr, blk.addr + nso.totalSize
        local modName    = nil
        for _, sub in ipairs(blocks) do
          if sub.addr > nsoS and sub.addr < nsoE then
            local n = tryReadNsoNameAtPage(probeBase + sub.addr)
            if n then modName = n; break end
          end
        end
        nso.probeHost = probeBase + nsoS
        nso.hostBase  = arenaBase + nsoS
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

  -- 优先以 Fastmem 实时区地址做心跳存活探针，确保停止游戏后 1.5s 内立刻卸载
  local aliveHost = (readInteger(mainNso.hostBase + mainNso.mod0Off) == 0x30444F4D)
                    and mainNso.hostBase or (mainNso.probeHost or mainNso.hostBase)
  if aliveHost ~= state.lastMainHost or mainNso.totalSize ~= state.lastMainSize then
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
    blueprintArena  = readBase,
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
    kernelPt        = pt,
    aliveHost       = aliveHost,
    aliveMod0       = mainNso.mod0Off
  }, forceResync)
end

local function buildFromFallbackProbe(probe, forceResync)
  local mergedRwBlocks         = probe.mergedRwBlocks
  local isInsideAnyCodeCluster = probe.isInsideAnyCodeCluster
  local bestCluster            = probe.bestCluster
  local bestArenaBase          = probe.bestArenaBase
  local activeNsoList          = probe.activeNsoList
  local mainIdx                = probe.mainIdx
  local mainNso                = probe.mainNso
  local probeHostForAlive      = probe.probeHostForAlive
  local probeMod0ForAlive      = probe.probeMod0ForAlive

  local subSdkList = {}
  local sdkIdx = (#activeNsoList > mainIdx) and #activeNsoList or -1
  local sdkNso = (sdkIdx > mainIdx) and activeNsoList[sdkIdx] or nil
  for i = mainIdx + 1, #activeNsoList do
    if i ~= sdkIdx then subSdkList[#subSdkList + 1] = activeNsoList[i] end
  end

  local mainDataVirt = mainNso.guestBase + mainNso.bssStartRel

  if probeHostForAlive ~= state.lastMainHost or mainNso.totalSize ~= state.lastMainSize then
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
    blueprintArena  = probe.blueprintArena,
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
    kernelPt        = nil,
    aliveHost       = probeHostForAlive,
    aliveMod0       = probeMod0ForAlive
  }, forceResync)
end

local function scanRyuMemory(forceResync)
  if not forceResync then
    state.tickCounter = (state.tickCounter + 1) % 4
    if state.lastMainHost ~= 0 and state.lastCoreSig ~= nil and state.tickCounter ~= 1 then
      if readInteger(state.lastMainHost + state.lastMod0Off) == 0x30444F4D then
        if state.lastPtAslrHost == 0 or readQword(state.lastPtAslrHost) == 0x08000000 then
          return "unchanged"
        end
      end
    end
  end

  -- 1. 热缓存快路（每 6s 扩容巡检仅遍历双向链表，约 16 ms，免全堆扫描）
  local cachedPt, cachedArena, cachedBp = tryReuseCachedPageTable()
  if cachedPt then
    local act, r2, r3, r4, r5, r6, r7 = buildFromKernelPageTable(cachedPt, cachedArena, cachedBp, forceResync)
    if act and act ~= "loading" then return act, r2, r3, r4, r5, r6, r7 end
  end

  -- 2. 冷启动 / GC 迁移 / 切换游戏：一次高速 ASM 扫齐 MEM_MAPPED(NSO) + 精确 MEM_PRIVATE(.NET 堆)
  local rawRegions = fastEnumMergedRegions()
  if not rawRegions or #rawRegions == 0 then return "closed" end

  local probe, status = discoverArenaAndNsos(rawRegions)
  if not probe then return status end

  local pt, matchedArena = locateRyuPageTable(rawRegions, probe.arenaCands)
  if pt and matchedArena then
    local bpArena = (matchedArena == probe.bestArenaBase) and probe.blueprintArena or matchedArena
    local act, r2, r3, r4, r5, r6, r7 = buildFromKernelPageTable(pt, matchedArena, bpArena, forceResync)
    if act and act ~= "loading" then return act, r2, r3, r4, r5, r6, r7 end
  end

  -- 3. 静默兜底：兼容未命中的极老/魔改 Ryujinx 分支
  return buildFromFallbackProbe(probe, forceResync)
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
  local ok, action, emuRegions, mainHost, mod0Off, newCoreSig, info, kernelPt = pcall(withNativeMemory, function()
    return scanRyuMemory(previewOnly == true)
  end)
  state.isScanning = false
  updateIdleBackoff(previewOnly, ok and action or nil, wasLocked)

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
    local modeTag = info.isKernelExact
      and string.format("Kernel KPageTable %d-bit", info.addrBits or 39)
      or  "Fallback VQE"

    log("==================================================================")
    log(string.format("[Ryubing] %s (NsArenaBase): 0x%X [%s]", titleTag, info.arenaBase, modeTag))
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

    local slots = emurpm.syncAdapterRegions(adapter, emuRegions, makeScanProfileWithTip(RyuScanProfile, info.statusTip), false)
    state.lastMainHost  = mainHost
    state.lastMainGuest = info.mainGuest
    state.lastMainSize  = info.mainSize
    state.lastMod0Off   = mod0Off
    state.lastCoreSig   = newCoreSig
    if kernelPt then
      state.lastPtAslrHost     = kernelPt.aslrHost
      state.lastPtFieldsBase   = kernelPt.ptFieldsBase
      state.lastMgrSlot        = kernelPt.mgrSlot
      state.lastTreeOff        = kernelPt.treeOff
      state.lastNodeMT         = kernelPt.nodeMT
      state.lastArenaBase      = info.arenaBase
      state.lastBlueprintArena = info.blueprintArena
      state.lastAsEnd          = kernelPt.asEnd
      state.lastAddrBits       = kernelPt.addrBits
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
  state.isScanning   = false
  state.lastTimerErr = nil
  resetIdleBackoff()
  state.lastPid      = 0
  resetCache()
  clearSyms()
  freeFastScanner()
end

return adapter