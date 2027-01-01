-- ============================================================================
-- EmuRPM Core Module [2/5]: Native Memory Helpers & RPM/WPM/VQE Assembly Hooks
-- Isolated hook engine (128 dynamic slots, thread-scoped native bypass, 32-bit
-- pointer normalization, 64-bit read-only page write-through)
-- ============================================================================
if not emurpm then return nil end

local VERSION = "3.4.0"

-- ==================== 1. 公共底层工具库与线程旁路 ====================
function emurpm.isValidPtr(addr, is64)
  if addr == nil then return false end
  if is64 == nil then is64 = targetIs64Bit() end
  if is64 then
    return addr > 0x10000 and addr < emurpm.MAX_HOST_ADDR_64
  else
    return addr > 0x10000 and addr < emurpm.MAX_HOST_ADDR_32
  end
end

function emurpm.alignUp(val, align)
  local rem = val % align
  return (rem == 0) and val or (val + (align - rem))
end

function emurpm.readSignedInt32(addr)
  local v = readInteger(addr)
  if not v then return nil end
  if v >= 0x80000000 then v = v - 0x100000000 end
  return v
end

function emurpm.readU32FromBytes(b, idx)
  return b[idx] + b[idx + 1] * 0x100 + b[idx + 2] * 0x10000 + b[idx + 3] * 0x1000000
end

function emurpm.readU64FromBytes(b, idx)
  return emurpm.readU32FromBytes(b, idx) + emurpm.readU32FromBytes(b, idx + 4) * 0x100000000
end

function emurpm.regSym(name, addr)
  if addr ~= nil and addr >= 0 and addr < emurpm.MAX_HOST_ADDR_64 then
    pcall(registerSymbol, name, addr, true)
  else
    pcall(unregisterSymbol, name)
  end
end

-- 供所有模拟器插件复用的原生内存按线程旁路执行器（仅当前线程走 Windows 原生 API，支持嵌套且无全局摘钩竞态）
local function getCurrentThreadIdSafe()
  local fn = getAddressSafe("kernel32.GetCurrentThreadId", true)
  if fn and fn ~= 0 and executeCodeLocal then
    local tid = executeCodeLocal(fn)
    if type(tid) == "number" and tid > 0 then return tid end
  end
  return nil
end

emurpm.mainTid = getCurrentThreadIdSafe()

function emurpm.withNativeMemory(fn)
  -- Must be called from CE main thread
  local bypassAddr = getAddressSafe("EmuBypassTid", true)
  local tid = getCurrentThreadIdSafe()
  if emurpm.mainTid and tid and tid ~= emurpm.mainTid then
    error("[EmuRPM] withNativeMemory must only be called from CE main thread")
  end
  if bypassAddr and bypassAddr ~= 0 and tid then
    local prevDepth = emurpm.bypassDepth or 0
    if prevDepth > 0 and emurpm.bypassOwnerTid ~= tid then
      error("[EmuRPM] withNativeMemory must only be called from CE main thread")
    end
    emurpm.bypassDepth = prevDepth + 1
    if prevDepth == 0 then
      emurpm.bypassOwnerTid = tid
      writeIntegerLocal(bypassAddr, tid)
    end
    local ok, r1, r2, r3, r4, r5, r6, r7, r8 = pcall(fn)
    emurpm.bypassDepth = math.max(0, (emurpm.bypassDepth or 1) - 1)
    if emurpm.bypassDepth == 0 then
      emurpm.bypassOwnerTid = nil
      writeIntegerLocal(bypassAddr, 0)
    end
    if not ok then error(r1) end
    return r1, r2, r3, r4, r5, r6, r7, r8
  end
  return fn()
end

-- ==================== 2. 分配动态区域表 (128 槽位) 与 RPM/WPM/VQE 底层汇编钩子 ====================
if windows_ReadProcessMemory then
  if getAddressSafe("EmuRPM", true) ~= nil then
    if onAPIPointerChange then onAPIPointerChange(nil) end
    if windows_ReadProcessMemory then
      setAPIPointer(1, windows_ReadProcessMemory)
      setAPIPointer(2, windows_WriteProcessMemory)
      setAPIPointer(3, windows_VirtualQueryEx)
      emurpm.hasHookedAPI = false
    end
  end
end

if getAddressSafe("EmuRPM", true) or getAddressSafe("EmuHookMem", true) then
  if getAddressSafe("EmuHookMem", true) then
    pcall(autoAssemble, "dealloc(EmuHookMem)", true)
  end
  for _, sym in ipairs({
    "EmuHookMem", "EmuRegions", "EmuRegionCount", "EmuPtr32Mode",
    "EmuBypassTid", "EmuWpmRestoreFailCount",
    "EmuBaseAddress", "EmuVirtualBaseAddress", "EmuSize",
    "EmuRPM", "EmuWPM", "EmuVQE"
  }) do
    pcall(unregisterSymbol, sym)
  end
end

local is64Bit = targetIs64Bit()
local function resolveOriginalApiAddresses()
  return windows_ReadProcessMemory or getAddressSafe("kernel32.ReadProcessMemory", true),
         windows_WriteProcessMemory or getAddressSafe("kernel32.WriteProcessMemory", true),
         windows_VirtualQueryEx or getAddressSafe("kernel32.VirtualQueryEx", true),
         getAddressSafe("kernel32.VirtualProtectEx", true)
end

local pOrigRPM, pOrigWPM, pOrigVQE, pOrigVPX = resolveOriginalApiAddresses()
if pOrigRPM == nil or pOrigWPM == nil or pOrigVQE == nil or pOrigVPX == nil then
  if reinitializeSelfSymbolhandler then
    pcall(reinitializeSelfSymbolhandler, true)
  end
  pOrigRPM, pOrigWPM, pOrigVQE, pOrigVPX = resolveOriginalApiAddresses()
  if pOrigVPX == nil then
    pOrigVPX = getAddressSafe("kernelbase.VirtualProtectEx", true)
  end
  if emurpm.mainTid == nil then
    emurpm.mainTid = getCurrentThreadIdSafe()
  end
end

local missingApis = {}
if type(pOrigRPM) ~= "number" or pOrigRPM <= 0 then
  missingApis[#missingApis + 1] = "kernel32.ReadProcessMemory"
end
if type(pOrigWPM) ~= "number" or pOrigWPM <= 0 then
  missingApis[#missingApis + 1] = "kernel32.WriteProcessMemory"
end
if type(pOrigVQE) ~= "number" or pOrigVQE <= 0 then
  missingApis[#missingApis + 1] = "kernel32.VirtualQueryEx"
end
if is64Bit and (type(pOrigVPX) ~= "number" or pOrigVPX <= 0) then
  missingApis[#missingApis + 1] = "kernel32.VirtualProtectEx"
end
if #missingApis > 0 then
  error("[EmuRPM] Unable to resolve native API address(es): " .. table.concat(missingApis, ", "))
end

local originalApiSlotsAsm = table.concat({
  string.format("  EmuOrigRPM:\n  dq %X\n", pOrigRPM),
  string.format("  EmuOrigWPM:\n  dq %X\n", pOrigWPM),
  string.format("  EmuOrigVQE:\n  dq %X\n", pOrigVQE),
  string.format("  EmuOrigVPX:\n  dq %X\n", pOrigVPX or 0)
})

local extraSlotsAsm = string.rep("  dq 0,0,0,0\n", emurpm.HARD_MAX_REGIONS - 1)
local hookMemSize = math.max(8192, emurpm.HARD_MAX_REGIONS * 0x20 + 0x1000)

local aaOk, aaErr = autoAssemble([[
  alloc(EmuHookMem, ]] .. tostring(hookMemSize) .. [[)
  label(EmuRegions)
  label(EmuRegionCount)
  label(EmuPtr32Mode)
  label(EmuBypassTid)
  label(EmuWpmRestoreFailCount)
  label(EmuBaseAddress)
  label(EmuVirtualBaseAddress)
  label(EmuSize)
  label(EmuRPM)
  label(EmuWPM)
  label(EmuVQE)
  label(EmuOrigRPM)
  label(EmuOrigWPM)
  label(EmuOrigVQE)
  label(EmuOrigVPX)
  label(rpm_loop)
  label(rpm_next)
  label(rpm_hit)
  label(rpm_done)
  label(rpm_chk_tail_ptr32)
  label(rpm_chk_partial)
  label(rpm_oob)
  label(rpm_oob_ret)
  label(rpm_ptr32_process)
  label(rpm_ptr32_le)
  label(rpm_chk_raw)
  label(rpm_raw_lo_ok)
  label(rpm_chk_raw_next)
  label(rpm_raw_hit)
  label(rpm_chk_mir)
  label(rpm_mir_lo_ok)
  label(rpm_chk_mir_next)
  label(rpm_clean_hi32)
  label(rpm_ptr32_miss)
  label(rpm_tail_fail)
  label(rpm_ptr32_exit)
  label(wpm_loop)
  label(wpm_next)
  label(wpm_hit)
  label(wpm_done)
  label(wpm_oob)
  label(wpm_oob_ret)
  label(wpm_set_rw)
  label(wpm_prot_ok)
  label(wpm_do_retry)
  label(wpm_restore_fail)
  label(wpm_restore_done)
  label(wpm_ret_zero)
  label(wpm_exit)
  label(vqe_loop)
  label(vqe_before_region)
  label(vqe_free_aligned)
  label(vqe_inside_region)
  label(vqe_commit_aligned)
  label(vqe_passthrough)
  label(vqe_pt_vstart_ok)
  label(vqe_pt_vend_clamp)
  label(vqe_pt_vend_ok)
  label(vqe_mark_free)
  label(vqe_pt_done)
  label(vqe_fail_pop)
  label(invalidlength)
  label(rpm_native)
  label(wpm_native)
  label(vqe_native)

  registersymbol(EmuHookMem)
  registersymbol(EmuRegions)
  registersymbol(EmuRegionCount)
  registersymbol(EmuPtr32Mode)
  registersymbol(EmuBypassTid)
  registersymbol(EmuWpmRestoreFailCount)
  registersymbol(EmuBaseAddress)
  registersymbol(EmuVirtualBaseAddress)
  registersymbol(EmuSize)
  registersymbol(EmuRPM)
  registersymbol(EmuWPM)
  registersymbol(EmuVQE)

  EmuHookMem:
  EmuRegions:
  EmuVirtualBaseAddress:
  dq 80000000
  EmuBaseAddress:
  dq 0
  EmuSize:
  dq 0
  dq 80100000
]] .. extraSlotsAsm .. [[
  EmuRegionCount:
  dd 0
  // EmuPtr32Mode: 0=关闭, 1=32位ARM小端, 2=32位MIPS小端+镜像剥离(&3FFFFFFF), 3=32位大端(bswap)
  EmuPtr32Mode:
  dd 0
  // EmuBypassTid: 非零时仅该线程走 Windows 原生 API（零全局摘钩竞态）
  EmuBypassTid:
  dd 0
  // EmuWpmRestoreFailCount: 64位只读页写穿后 VirtualProtectEx 保护恢复失败的原子诊断计数
  EmuWpmRestoreFailCount:
  dd 0
]] .. originalApiSlotsAsm .. [[

  // ==================== ReadProcessMemory Hook ====================
  EmuRPM:
  [64-bit]
  cmp rcx,-1
  je rpm_native
  mov eax,gs:[48]
  cmp eax,[EmuBypassTid]
  je rpm_native
  push rsi
  push rdi
  lea rsi,[EmuRegions]
  mov edi,[EmuRegionCount]
  test edi,edi
  jz rpm_done

  rpm_loop:
  cmp rdx,[rsi+00]
  jb rpm_next
  cmp rdx,[rsi+18]
  jae rpm_next

  // 完整区间边界检查：确保 [rdx, rdx + r9) 不溢出且不越过当前区域末尾 [rsi+18]
  mov rax,rdx
  add rax,r9
  jc rpm_chk_tail_ptr32
  cmp rax,[rsi+18]
  ja rpm_chk_tail_ptr32

  sub rdx,[rsi+00]
  add rdx,[rsi+08]
  jmp rpm_hit

  rpm_next:
  add rsi,20
  dec edi
  jnz rpm_loop

  rpm_done:
  pop rdi
  pop rsi
  rpm_native:
  jmp qword ptr [EmuOrigRPM]

  // 区域尾 4 字节 32 位指针特例，以及 >8 字节大块读取 (Memory Viewer / HexView) 安全截断部分读取：
  rpm_chk_tail_ptr32:
  cmp r9,8
  ja rpm_chk_partial
  jne rpm_oob
  cmp dword ptr [EmuPtr32Mode],0
  je rpm_oob
  mov rax,[rsi+18]
  sub rax,rdx
  cmp rax,4
  jb rpm_oob

  sub rdx,[rsi+00]
  add rdx,[rsi+08]
  push rbx
  sub rsp,30
  mov rbx,r8
  mov r9,4
  mov rax,[rsp+70]
  mov [rsp+20],rax
  call qword ptr [EmuOrigRPM]
  test eax,eax
  jz rpm_ptr32_exit
  mov r10d,1
  jmp rpm_ptr32_process

  rpm_chk_partial:
  mov r9,[rsi+18]
  sub r9,rdx
  sub rdx,[rsi+00]
  add rdx,[rsi+08]
  jmp rpm_done

  rpm_oob:
  mov rax,[rsp+38]
  test rax,rax
  jz rpm_oob_ret
  mov qword ptr [rax],0
  rpm_oob_ret:
  pop rdi
  pop rsi
  xor eax,eax
  ret

  rpm_hit:
  cmp r9,8
  jne rpm_done
  cmp dword ptr [EmuPtr32Mode],0
  je rpm_done

  push rbx
  sub rsp,30
  mov rbx,r8
  mov rax,[rsp+70]
  mov [rsp+20],rax
  call qword ptr [EmuOrigRPM]
  test eax,eax
  jz rpm_ptr32_exit
  xor r10d,r10d

  rpm_ptr32_process:
  // 以下路径严格保持 rax (ReadProcessMemory BOOL 返回值) 与 r10d (0=常规8B读, 1=尾部4B特例) 不被破坏
  mov ecx,[rbx]
  // [IEEE-754 整数 Double 护栏] 绝对值 <= 2^21 的精确整数 Double (如 1.0/2.0/100.0) 低 32 位全为 0，直接放行
  test ecx,ecx
  jz rpm_ptr32_miss

  cmp dword ptr [EmuPtr32Mode],3
  jne rpm_ptr32_le
  bswap ecx

  rpm_ptr32_le:
  lea rsi,[EmuRegions]
  mov edi,[EmuRegionCount]
  test edi,edi
  jz rpm_ptr32_miss

  rpm_chk_raw:
  mov r8,[rsi+00]
  sub r8,10000
  jae rpm_raw_lo_ok
  xor r8,r8
  rpm_raw_lo_ok:
  cmp rcx,r8
  jb rpm_chk_raw_next
  mov r8,[rsi+18]
  add r8,10000
  cmp rcx,r8
  jb rpm_raw_hit
  rpm_chk_raw_next:
  add rsi,20
  dec edi
  jnz rpm_chk_raw

  cmp dword ptr [EmuPtr32Mode],2
  jne rpm_ptr32_miss

  mov edx,ecx
  and edx,3FFFFFFF
  // [IEEE-754 特定 Float 护栏] 拦截 2.0f(0x40000000)/-0.0f(0x80000000)/-2.0f(0xC0000000) 剥离高两位后归零误判
  test edx,edx
  jz rpm_ptr32_miss
  cmp edx,ecx
  je rpm_ptr32_miss
  lea rsi,[EmuRegions]
  mov edi,[EmuRegionCount]

  rpm_chk_mir:
  mov r8,[rsi+00]
  sub r8,10000
  jae rpm_mir_lo_ok
  xor r8,r8
  rpm_mir_lo_ok:
  cmp rdx,r8
  jb rpm_chk_mir_next
  mov r8,[rsi+18]
  add r8,10000
  cmp rdx,r8
  jae rpm_chk_mir_next
  mov [rbx],edx
  jmp rpm_clean_hi32
  rpm_chk_mir_next:
  add rsi,20
  dec edi
  jnz rpm_chk_mir
  jmp rpm_ptr32_miss

  rpm_raw_hit:
  cmp dword ptr [EmuPtr32Mode],3
  jne rpm_clean_hi32
  mov [rbx],ecx

  rpm_clean_hi32:
  mov dword ptr [rbx+04],0
  test r10d,r10d
  jz rpm_ptr32_exit
  mov rcx,[rsp+70]
  test rcx,rcx
  jz rpm_ptr32_exit
  mov qword ptr [rcx],8
  jmp rpm_ptr32_exit

  rpm_ptr32_miss:
  test r10d,r10d
  jz rpm_ptr32_exit
  mov rcx,[rsp+70]
  test rcx,rcx
  jz rpm_tail_fail
  mov qword ptr [rcx],0
  rpm_tail_fail:
  xor eax,eax

  rpm_ptr32_exit:
  add rsp,30
  pop rbx
  pop rdi
  pop rsi
  ret
  [/64-bit]

  [32-bit]
  cmp dword ptr [esp+04],-1
  je rpm_native
  mov eax,fs:[24]
  cmp eax,[EmuBypassTid]
  je rpm_native
  push esi
  push edi
  push edx
  mov edx,[esp+14]
  lea esi,[EmuRegions]
  mov edi,[EmuRegionCount]
  test edi,edi
  jz rpm_done

  rpm_loop:
  cmp edx,[esi+00]
  jb rpm_next
  cmp edx,[esi+18]
  jae rpm_next

  mov eax,edx
  add eax,[esp+1C]
  jc rpm_chk_partial
  cmp eax,[esi+18]
  ja rpm_chk_partial

  sub edx,[esi+00]
  add edx,[esi+08]
  mov [esp+14],edx
  jmp rpm_done

  rpm_next:
  add esi,20
  dec edi
  jnz rpm_loop

  rpm_done:
  pop edx
  pop edi
  pop esi
  rpm_native:
  jmp dword ptr [EmuOrigRPM]

  rpm_chk_partial:
  cmp dword ptr [esp+1C],8
  jbe rpm_oob
  mov eax,[esi+18]
  sub eax,edx
  mov [esp+1C],eax
  sub edx,[esi+00]
  add edx,[esi+08]
  mov [esp+14],edx
  jmp rpm_done

  rpm_oob:
  mov eax,[esp+20]
  test eax,eax
  jz rpm_oob_ret
  mov dword ptr [eax],0
  rpm_oob_ret:
  pop edx
  pop edi
  pop esi
  xor eax,eax
  ret 14
  [/32-bit]

  // ==================== WriteProcessMemory Hook ====================
  EmuWPM:
  [64-bit]
  cmp rcx,-1
  je wpm_native
  mov eax,gs:[48]
  cmp eax,[EmuBypassTid]
  je wpm_native
  push rsi
  push rdi
  lea rsi,[EmuRegions]
  mov edi,[EmuRegionCount]
  test edi,edi
  jz wpm_done

  wpm_loop:
  cmp rdx,[rsi+00]
  jb wpm_next
  cmp rdx,[rsi+18]
  jae wpm_next

  // 完整区间边界检查：严禁跨区域写入污染相邻宿主机内存
  mov rax,rdx
  add rax,r9
  jc wpm_oob
  cmp rax,[rsi+18]
  ja wpm_oob

  sub rdx,[rsi+00]
  add rdx,[rsi+08]
  jmp wpm_hit

  wpm_next:
  add rsi,20
  dec edi
  jnz wpm_loop

  wpm_done:
  pop rdi
  pop rsi
  wpm_native:
  jmp qword ptr [EmuOrigWPM]

  wpm_oob:
  mov rax,[rsp+38]
  test rax,rax
  jz wpm_oob_ret
  mov qword ptr [rax],0
  wpm_oob_ret:
  pop rdi
  pop rsi
  xor eax,eax
  ret

  // 64 位只读页安全写穿路径：按原保护最小提权 (0x02->0x04, 0x20->0x40)，还原前复查当前保护防覆盖模拟器状态
  // 栈槽：[rsp+28]=oldProt | [rsp+2C]=dummyProt | [rsp+30..5F]=MBI | [rsp+60]=retryRet | [rsp+68]=tempProt | [rsp+D0]=arg5
  wpm_hit:
  push rbx
  push r12
  push r13
  push r14
  push r15
  sub rsp,70

  mov r12,rcx
  mov r13,rdx
  mov r14,r8
  mov r15,r9
  mov rbx,[rsp+D0]

  mov [rsp+20],rbx
  call qword ptr [EmuOrigWPM]
  test eax,eax
  jnz wpm_exit

  test r15,r15
  jz wpm_ret_zero

  mov rcx,r12
  mov rdx,r13
  lea r8,[rsp+30]
  mov r9,#48
  call qword ptr [EmuOrigVQE]
  test rax,rax
  jz wpm_ret_zero

  cmp dword ptr [rsp+50],1000
  jne wpm_ret_zero
  mov ecx,[rsp+54]
  test ecx,100
  jnz wpm_ret_zero
  and ecx,FF
  cmp ecx,02
  je wpm_set_rw
  cmp ecx,20
  jne wpm_ret_zero
  mov dword ptr [rsp+68],40
  jmp wpm_prot_ok

  wpm_set_rw:
  mov dword ptr [rsp+68],04

  wpm_prot_ok:
  mov rax,[rsp+30]
  add rax,[rsp+48]
  jc wpm_ret_zero
  cmp rax,r13
  jbe wpm_ret_zero
  sub rax,r13
  cmp r15,rax
  ja wpm_ret_zero

  mov rcx,r12
  mov rdx,r13
  mov r8,r15
  mov r9d,[rsp+68]
  lea rax,[rsp+28]
  mov [rsp+20],rax
  call qword ptr [EmuOrigVPX]
  test eax,eax
  jnz wpm_do_retry

  // 仅当 0x04 罕见失败时尝试回退至 0x40 (RWX)
  cmp dword ptr [rsp+68],40
  je wpm_ret_zero
  mov dword ptr [rsp+68],40
  mov rcx,r12
  mov rdx,r13
  mov r8,r15
  mov r9d,40
  lea rax,[rsp+28]
  mov [rsp+20],rax
  call qword ptr [EmuOrigVPX]
  test eax,eax
  jz wpm_ret_zero

  wpm_do_retry:
  mov rcx,r12
  mov rdx,r13
  mov r8,r14
  mov r9,r15
  mov [rsp+20],rbx
  call qword ptr [EmuOrigWPM]
  mov [rsp+60],rax

  // 还原前复查保护属性：若该页仍为我们刚设置的临时保护才还原，防止覆盖模拟器并发改写的新状态
  mov rcx,r12
  mov rdx,r13
  lea r8,[rsp+30]
  mov r9,#48
  call qword ptr [EmuOrigVQE]
  test rax,rax
  jz wpm_restore_fail
  cmp dword ptr [rsp+50],1000
  jne wpm_restore_done
  mov ecx,[rsp+54]
  and ecx,FF
  cmp ecx,[rsp+68]
  jne wpm_restore_done

  mov rcx,r12
  mov rdx,r13
  mov r8,r15
  mov r9d,[rsp+28]
  lea rax,[rsp+2C]
  mov [rsp+20],rax
  call qword ptr [EmuOrigVPX]
  test eax,eax
  jnz wpm_restore_done

  wpm_restore_fail:
  lock inc dword ptr [EmuWpmRestoreFailCount]

  wpm_restore_done:
  mov rax,[rsp+60]
  jmp wpm_exit

  wpm_ret_zero:
  xor eax,eax

  wpm_exit:
  add rsp,70
  pop r15
  pop r14
  pop r13
  pop r12
  pop rbx
  pop rdi
  pop rsi
  ret
  [/64-bit]

  // 注：32 位 CE 分支仅执行完整区间边界检查与地址转换；只读页穿透提权仅在 64 位 CE 分支启用
  [32-bit]
  cmp dword ptr [esp+04],-1
  je wpm_native
  mov eax,fs:[24]
  cmp eax,[EmuBypassTid]
  je wpm_native
  push esi
  push edi
  push edx
  mov edx,[esp+14]
  lea esi,[EmuRegions]
  mov edi,[EmuRegionCount]
  test edi,edi
  jz wpm_done

  wpm_loop:
  cmp edx,[esi+00]
  jb wpm_next
  cmp edx,[esi+18]
  jae wpm_next

  mov eax,edx
  add eax,[esp+1C]
  jc wpm_oob
  cmp eax,[esi+18]
  ja wpm_oob

  sub edx,[esi+00]
  add edx,[esi+08]
  mov [esp+14],edx
  jmp wpm_done

  wpm_next:
  add esi,20
  dec edi
  jnz wpm_loop

  wpm_done:
  pop edx
  pop edi
  pop esi
  wpm_native:
  jmp dword ptr [EmuOrigWPM]

  wpm_oob:
  mov eax,[esp+20]
  test eax,eax
  jz wpm_oob_ret
  mov dword ptr [eax],0
  wpm_oob_ret:
  pop edx
  pop edi
  pop esi
  xor eax,eax
  ret 14
  [/32-bit]

  // ==================== VirtualQueryEx Hook ====================
  EmuVQE:
  [64-bit]
  cmp rcx,-1
  je vqe_native
  mov eax,gs:[48]
  cmp eax,[EmuBypassTid]
  je vqe_native
  cmp dword ptr [EmuRegionCount],0
  je vqe_native
  cmp r9,#48
  jb invalidlength

  mov eax,[EmuRegionCount]
  push rsi
  push rdi
  push rbx
  sub rsp,20

  lea rsi,[EmuRegions]
  mov edi,eax
  xor rbx,rbx

  vqe_loop:
  cmp rdx,[rsi+00]
  jb vqe_before_region
  cmp rdx,[rsi+18]
  jb vqe_inside_region

  mov rbx,[rsi+18]
  add rsi,20
  dec edi
  jnz vqe_loop

  jmp vqe_fail_pop

  vqe_before_region:
  mov rax,rdx
  and rax,fffffffffffff000
  cmp rax,rbx
  jae vqe_free_aligned
  mov rax,rbx
  vqe_free_aligned:
  mov [r8+00],rax
  mov qword ptr [r8+08],0
  mov qword ptr [r8+10],1
  mov rcx,[rsi+00]
  sub rcx,rax
  mov [r8+18],rcx
  mov dword ptr [r8+20],10000
  mov dword ptr [r8+24],1
  mov dword ptr [r8+28],0
  add rsp,20
  pop rbx
  pop rdi
  pop rsi
  mov rax,#48
  ret

  vqe_inside_region:
  cmp qword ptr [rsi+10],0
  je vqe_passthrough
  mov rax,[rsi+00]
  or rax,[rsi+08]
  or rax,[rsi+10]
  test eax,FFF
  jz vqe_passthrough

  mov rax,rdx
  and rax,fffffffffffff000
  cmp rax,[rsi+00]
  jae vqe_commit_aligned
  mov rax,[rsi+00]
  vqe_commit_aligned:
  mov [r8+00],rax
  mov rcx,[rsi+00]
  mov [r8+08],rcx
  mov qword ptr [r8+10],40
  mov rcx,[rsi+18]
  sub rcx,rax
  mov [r8+18],rcx
  mov dword ptr [r8+20],1000
  mov dword ptr [r8+24],40
  mov dword ptr [r8+28],20000
  add rsp,20
  pop rbx
  pop rdi
  pop rsi
  mov rax,#48
  ret

  vqe_passthrough:
  mov rdi,r8
  mov rbx,rdx
  sub rdx,[rsi+00]
  add rdx,[rsi+08]
  mov rax,00007FFFFFFF0000
  cmp rdx,rax
  jae vqe_fail_pop

  call qword ptr [EmuOrigVQE]
  test rax,rax
  jz vqe_fail_pop

  mov r8,rbx
  and r8,fffffffffffff000
  cmp r8,[rsi+00]
  jae vqe_pt_vstart_ok
  mov r8,[rsi+00]
  vqe_pt_vstart_ok:

  mov r9,[rdi+00]
  add r9,[rdi+18]
  jc vqe_pt_vend_clamp
  cmp r9,[rsi+08]
  jbe vqe_fail_pop
  sub r9,[rsi+08]
  add r9,[rsi+00]
  jc vqe_pt_vend_clamp
  cmp r9,[rsi+18]
  jbe vqe_pt_vend_ok
  vqe_pt_vend_clamp:
  mov r9,[rsi+18]
  vqe_pt_vend_ok:

  cmp r9,r8
  jbe vqe_fail_pop

  mov [rdi+00],r8
  sub r9,r8
  mov [rdi+18],r9

  cmp dword ptr [rdi+20],1000
  jne vqe_mark_free
  mov ecx,[rdi+24]
  test ecx,100
  jnz vqe_mark_free
  and ecx,FF
  cmp ecx,1
  jbe vqe_mark_free

  mov rcx,[rsi+00]
  mov [rdi+08],rcx
  mov qword ptr [rdi+10],40
  mov dword ptr [rdi+20],1000
  mov dword ptr [rdi+24],40
  mov dword ptr [rdi+28],20000
  jmp vqe_pt_done

  vqe_mark_free:
  mov qword ptr [rdi+08],0
  mov qword ptr [rdi+10],1
  mov dword ptr [rdi+20],10000
  mov dword ptr [rdi+24],1
  mov dword ptr [rdi+28],0

  vqe_pt_done:
  add rsp,20
  pop rbx
  pop rdi
  pop rsi
  mov rax,#48
  ret

  vqe_fail_pop:
  add rsp,20
  pop rbx
  pop rdi
  pop rsi
  invalidlength:
  xor rax,rax
  ret
  vqe_native:
  jmp qword ptr [EmuOrigVQE]
  [/64-bit]

  [32-bit]
  cmp dword ptr [esp+04],-1
  je vqe_native
  mov eax,fs:[24]
  cmp eax,[EmuBypassTid]
  je vqe_native
  cmp dword ptr [EmuRegionCount],0
  je vqe_native
  push ebp
  mov ebp,esp
  cmp dword ptr [ebp+14],#28
  jb invalidlength

  mov eax,[EmuRegionCount]
  push esi
  push edi
  push ebx
  lea esi,[EmuRegions]
  mov edi,eax
  xor ebx,ebx
  mov edx,[ebp+c]
  mov ecx,[ebp+10]

  vqe_loop:
  cmp edx,[esi+00]
  jb vqe_before_region
  cmp edx,[esi+18]
  jb vqe_inside_region

  mov ebx,[esi+18]
  add esi,20
  dec edi
  jnz vqe_loop

  jmp vqe_fail_pop

  vqe_before_region:
  mov eax,edx
  and eax,fffff000
  cmp eax,ebx
  jae vqe_free_aligned
  mov eax,ebx
  vqe_free_aligned:
  mov [ecx+00],eax
  mov dword ptr [ecx+04],0
  mov dword ptr [ecx+08],1
  mov edx,[esi+00]
  sub edx,eax
  mov [ecx+0c],edx
  mov dword ptr [ecx+10],10000
  mov dword ptr [ecx+14],1
  mov dword ptr [ecx+18],0
  pop ebx
  pop edi
  pop esi
  mov eax,#28
  pop ebp
  ret 10

  vqe_inside_region:
  cmp dword ptr [esi+10],0
  je vqe_passthrough
  mov eax,[esi+00]
  or eax,[esi+08]
  or eax,[esi+10]
  test eax,FFF
  jz vqe_passthrough

  mov eax,edx
  and eax,fffff000
  cmp eax,[esi+00]
  jae vqe_commit_aligned
  mov eax,[esi+00]
  vqe_commit_aligned:
  mov [ecx+00],eax
  mov edx,[esi+00]
  mov [ecx+04],edx
  mov dword ptr [ecx+08],40
  mov edx,[esi+18]
  sub edx,eax
  mov [ecx+0c],edx
  mov dword ptr [ecx+10],1000
  mov dword ptr [ecx+14],40
  mov dword ptr [ecx+18],20000
  pop ebx
  pop edi
  pop esi
  mov eax,#28
  pop ebp
  ret 10

  vqe_passthrough:
  mov edi,ecx
  mov ebx,edx
  sub edx,[esi+00]
  add edx,[esi+08]
  cmp edx,7FFF0000
  jae vqe_fail_pop

  push [ebp+14]
  push edi
  push edx
  push [ebp+08]
  call dword ptr [EmuOrigVQE]
  test eax,eax
  jz vqe_fail_pop

  mov eax,ebx
  and eax,fffff000
  cmp eax,[esi+00]
  jae vqe_pt_vstart_ok
  mov eax,[esi+00]
  vqe_pt_vstart_ok:

  mov edx,[edi+00]
  add edx,[edi+0c]
  jc vqe_pt_vend_clamp
  cmp edx,[esi+08]
  jbe vqe_fail_pop
  sub edx,[esi+08]
  add edx,[esi+00]
  jc vqe_pt_vend_clamp
  cmp edx,[esi+18]
  jbe vqe_pt_vend_ok
  vqe_pt_vend_clamp:
  mov edx,[esi+18]
  vqe_pt_vend_ok:

  cmp edx,eax
  jbe vqe_fail_pop

  mov [edi+00],eax
  sub edx,eax
  mov [edi+0c],edx

  cmp dword ptr [edi+10],1000
  jne vqe_mark_free
  mov ecx,[edi+14]
  test ecx,100
  jnz vqe_mark_free
  and ecx,FF
  cmp ecx,1
  jbe vqe_mark_free

  mov ecx,[esi+00]
  mov [edi+04],ecx
  mov dword ptr [edi+08],40
  mov dword ptr [edi+10],1000
  mov dword ptr [edi+14],40
  mov dword ptr [edi+18],20000
  jmp vqe_pt_done

  vqe_mark_free:
  mov dword ptr [edi+04],0
  mov dword ptr [edi+08],1
  mov dword ptr [edi+10],10000
  mov dword ptr [edi+14],1
  mov dword ptr [edi+18],0

  vqe_pt_done:
  pop ebx
  pop edi
  pop esi
  mov eax,#28
  pop ebp
  ret 10

  vqe_fail_pop:
  pop ebx
  pop edi
  pop esi
  invalidlength:
  xor eax,eax
  pop ebp
  ret 10
  vqe_native:
  jmp dword ptr [EmuOrigVQE]
  [/32-bit]
]], true)

if not aaOk then
  error("[EmuRPM] Hook assembly failed: " .. tostring(aaErr))
end

-- ==================== 3. API 指针挂接与 0ms 紧急断钩 ====================
function emurpm.setEmuPointer()
  local pRpm = getAddressSafe("EmuRPM", true)
  local pWpm = getAddressSafe("EmuWPM", true)
  local pVqe = getAddressSafe("EmuVQE", true)
  if pRpm and pWpm and pVqe and pRpm ~= 0 and pWpm ~= 0 and pVqe ~= 0 then
    setAPIPointer(1, pRpm)
    setAPIPointer(2, pWpm)
    setAPIPointer(3, pVqe)
    emurpm.hasHookedAPI = true
  end
end

function emurpm.emergencyUnhook()
  emurpm.pausedForPreview = false
  if emurpm.pauseActiveAdapterTimer then
    emurpm.pauseActiveAdapterTimer()
  end
  if emurpm.hasHookedAPI or emurpm.isActive then
    if onAPIPointerChange then pcall(onAPIPointerChange, nil) end
    if windows_ReadProcessMemory then
      setAPIPointer(1, windows_ReadProcessMemory)
      setAPIPointer(2, windows_WriteProcessMemory)
      setAPIPointer(3, windows_VirtualQueryEx)
    end
    emurpm.hasHookedAPI = false
  end
  local countAddr = getAddressSafe("EmuRegionCount", true)
  if countAddr and countAddr ~= 0 then writeIntegerLocal(countAddr, 0) end
  local ptr32Addr = getAddressSafe("EmuPtr32Mode", true)
  if ptr32Addr and ptr32Addr ~= 0 then writeIntegerLocal(ptr32Addr, 0) end
  local bypassAddr = getAddressSafe("EmuBypassTid", true)
  if bypassAddr and bypassAddr ~= 0 then writeIntegerLocal(bypassAddr, 0) end
  emurpm.bypassDepth = 0
  emurpm.bypassOwnerTid = nil
  if emurpm.isActive then emurpm.pendingNativeCleanup = true end
  emurpm.isActive    = false
  emurpm.activeCount = 0
end

return { VERSION = VERSION }