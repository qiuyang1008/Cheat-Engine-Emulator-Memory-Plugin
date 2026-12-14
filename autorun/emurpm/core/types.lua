-- ============================================================================
-- EmuRPM Core Module [3/5]: Custom Value Types & Fast Scan Guard
-- Registers/unloads plugin-owned console types:
--   3 Bytes, 2/3/4 Byte Big Endian, Float Big Endian, Double Big Endian (SSE)
-- ============================================================================
if not emurpm then return nil end

local VERSION = "3.2.0"

local ctx = emurpm._ctx or {}
local MainFormRef = ctx.MainFormRef or getMainForm()

-- ==================== 1. 扩展数值类型动态注册与安全卸载管理 ====================
local CustomTypeOrder = {
  "3 Bytes",
  "2 Byte Big Endian",
  "3 Byte Big Endian",
  "4 Byte Big Endian",
  "Float Big Endian",
  "Double Big Endian"
}

-- CallMethod=1 (cdecl) 下：
-- [64-bit] ECX = 输入数值 (含 UsesFloat=1 时的 32 位 float 位模式), RDX = 目标虚拟地址, R8 = 输出缓冲区指针
-- [32-bit] [ebp+8] = 输入数值, [ebp+c] = 目标虚拟地址, [ebp+10] = 输出缓冲区指针
local CustomTypeDefs = {
  ["3 Bytes"] = [[
    alloc(TypeName, 32)
    alloc(ByteSize, 4)
    alloc(ConvertRoutine, 64)
    alloc(ConvertBackRoutine, 64)
    alloc(UsesFloat, 1)
    alloc(CallMethod, 1)

    TypeName:
    db '3 Bytes',0
    ByteSize:
    dd 3
    UsesFloat:
    db 0
    CallMethod:
    db 1

    ConvertRoutine:
    [64-bit]
    movzx eax, word ptr [rcx]
    movzx edx, byte ptr [rcx+2]
    shl edx, 10
    or eax, edx
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov ecx, [ebp+8]
    movzx eax, word ptr [ecx]
    movzx edx, byte ptr [ecx+2]
    shl edx, 10
    or eax, edx
    pop ebp
    ret
    [/32-bit]

    ConvertBackRoutine:
    [64-bit]
    mov [r8], cx
    shr ecx, 10
    mov [r8+2], cl
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov ecx, [ebp+8]
    mov edx, [ebp+10]
    mov [edx], cx
    shr ecx, 10
    mov [edx+2], cl
    pop ebp
    ret
    [/32-bit]
  ]],

  ["2 Byte Big Endian"] = [[
    alloc(TypeName, 32)
    alloc(ByteSize, 4)
    alloc(ConvertRoutine, 64)
    alloc(ConvertBackRoutine, 64)
    alloc(UsesFloat, 1)
    alloc(CallMethod, 1)

    TypeName:
    db '2 Byte Big Endian',0
    ByteSize:
    dd 2
    UsesFloat:
    db 0
    CallMethod:
    db 1

    ConvertRoutine:
    [64-bit]
    movzx eax, word ptr [rcx]
    xchg al, ah
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov ecx, [ebp+8]
    movzx eax, word ptr [ecx]
    xchg al, ah
    pop ebp
    ret
    [/32-bit]

    ConvertBackRoutine:
    [64-bit]
    mov eax, ecx
    xchg al, ah
    mov [r8], ax
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov eax, [ebp+8]
    mov edx, [ebp+10]
    xchg al, ah
    mov [edx], ax
    pop ebp
    ret
    [/32-bit]
  ]],

  ["3 Byte Big Endian"] = [[
    alloc(TypeName, 32)
    alloc(ByteSize, 4)
    alloc(ConvertRoutine, 64)
    alloc(ConvertBackRoutine, 64)
    alloc(UsesFloat, 1)
    alloc(CallMethod, 1)

    TypeName:
    db '3 Byte Big Endian',0
    ByteSize:
    dd 3
    UsesFloat:
    db 0
    CallMethod:
    db 1

    ConvertRoutine:
    [64-bit]
    movzx eax, byte ptr [rcx]
    shl eax, 10
    movzx edx, byte ptr [rcx+1]
    shl edx, 8
    or eax, edx
    movzx edx, byte ptr [rcx+2]
    or eax, edx
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov ecx, [ebp+8]
    movzx eax, byte ptr [ecx]
    shl eax, 10
    movzx edx, byte ptr [ecx+1]
    shl edx, 8
    or eax, edx
    movzx edx, byte ptr [ecx+2]
    or eax, edx
    pop ebp
    ret
    [/32-bit]

    ConvertBackRoutine:
    [64-bit]
    mov [r8+2], cl
    shr ecx, 8
    mov [r8+1], cl
    shr ecx, 8
    mov [r8], cl
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov ecx, [ebp+8]
    mov edx, [ebp+10]
    mov [edx+2], cl
    shr ecx, 8
    mov [edx+1], cl
    shr ecx, 8
    mov [edx], cl
    pop ebp
    ret
    [/32-bit]
  ]],

  ["4 Byte Big Endian"] = [[
    alloc(TypeName, 32)
    alloc(ByteSize, 4)
    alloc(ConvertRoutine, 64)
    alloc(ConvertBackRoutine, 64)
    alloc(UsesFloat, 1)
    alloc(CallMethod, 1)

    TypeName:
    db '4 Byte Big Endian',0
    ByteSize:
    dd 4
    UsesFloat:
    db 0
    CallMethod:
    db 1

    ConvertRoutine:
    [64-bit]
    mov eax, [rcx]
    bswap eax
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov ecx, [ebp+8]
    mov eax, [ecx]
    bswap eax
    pop ebp
    ret
    [/32-bit]

    ConvertBackRoutine:
    [64-bit]
    mov eax, ecx
    bswap eax
    mov [r8], eax
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov eax, [ebp+8]
    mov edx, [ebp+10]
    bswap eax
    mov [edx], eax
    pop ebp
    ret
    [/32-bit]
  ]],

  ["Float Big Endian"] = [[
    alloc(TypeName, 32)
    alloc(ByteSize, 4)
    alloc(ConvertRoutine, 64)
    alloc(ConvertBackRoutine, 64)
    alloc(UsesFloat, 1)
    alloc(CallMethod, 1)

    TypeName:
    db 'Float Big Endian',0
    ByteSize:
    dd 4
    UsesFloat:
    db 1
    CallMethod:
    db 1

    ConvertRoutine:
    [64-bit]
    mov eax, [rcx]
    bswap eax
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov ecx, [ebp+8]
    mov eax, [ecx]
    bswap eax
    pop ebp
    ret
    [/32-bit]

    ConvertBackRoutine:
    [64-bit]
    mov eax, ecx
    bswap eax
    mov [r8], eax
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    mov eax, [ebp+8]
    mov edx, [ebp+10]
    bswap eax
    mov [edx], eax
    pop ebp
    ret
    [/32-bit]
  ]],

  -- 纯 SSE 寄存器/栈槽实现，零共享变量 100% 多线程安全；
  -- CE Custom Type 经 32 位 float 桥接，扫描高精度小数建议使用区间扫描 (Value Between)。
  ["Double Big Endian"] = [[
    alloc(TypeName, 32)
    alloc(ByteSize, 4)
    alloc(PreferedAlignment, 4)
    alloc(ConvertRoutine, 128)
    alloc(ConvertBackRoutine, 128)
    alloc(UsesFloat, 1)
    alloc(CallMethod, 1)

    TypeName:
    db 'Double Big Endian',0
    ByteSize:
    dd 8
    PreferedAlignment:
    dd 4
    UsesFloat:
    db 1
    CallMethod:
    db 1

    ConvertRoutine:
    [64-bit]
    mov rax, [rcx]
    bswap rax
    movq xmm0, rax
    cvtsd2ss xmm0, xmm0
    movd eax, xmm0
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    sub esp, 8
    mov ecx, [ebp+8]
    mov eax, [ecx]
    mov edx, [ecx+4]
    bswap eax
    bswap edx
    mov [esp], edx
    mov [esp+4], eax
    movsd xmm0, qword ptr [esp]
    cvtsd2ss xmm0, xmm0
    movd eax, xmm0
    mov esp, ebp
    pop ebp
    ret
    [/32-bit]

    ConvertBackRoutine:
    [64-bit]
    movd xmm0, ecx
    cvtss2sd xmm0, xmm0
    movq rax, xmm0
    bswap rax
    mov [r8], rax
    ret
    [/64-bit]
    [32-bit]
    push ebp
    mov ebp, esp
    sub esp, 8
    movss xmm0, dword ptr [ebp+8]
    cvtss2sd xmm0, xmm0
    movsd qword ptr [esp], xmm0
    mov edx, [ebp+10]
    mov eax, [esp+4]
    mov ecx, [esp]
    bswap eax
    bswap ecx
    mov [edx], eax
    mov [edx+4], ecx
    mov esp, ebp
    pop ebp
    ret
    [/32-bit]
  ]]
}

local function unloadSingleCustomType(typeName)
  pcall(function()
    if not emurpm.ownedCustomTypes[typeName] then return end
    local ct = getCustomType and getCustomType(typeName) or nil
    if not ct then return end

    local al = getAddressList()
    if al and al.Count then
      for i = 0, al.Count - 1 do
        local rec = al.getMemoryRecord(i)
        if rec and rec.CustomTypeName == typeName then
          return
        end
      end
    end
    local mf = MainFormRef or getMainForm()
    if mf and mf.VarType and mf.VarType.Text == typeName then return end
    ct.destroy()
    emurpm.ownedCustomTypes[typeName] = nil
  end)
end

local function registerSingleCustomType(typeName)
  pcall(function()
    local ct = getCustomType and getCustomType(typeName) or nil
    if not ct and CustomTypeDefs[typeName] then
      local newCt = registerCustomTypeAutoAssembler(CustomTypeDefs[typeName])
      if not newCt and getCustomType then
        newCt = getCustomType(typeName)
      end
      if newCt then emurpm.ownedCustomTypes[typeName] = true end
    end
  end)
end

function emurpm.syncCustomTypes(isApplying)
  if not frmEmuMemory then return end
  if isApplying then
    local enableMap = {
      ["3 Bytes"]           = frmEmuMemory.cbType3B  and frmEmuMemory.cbType3B.Checked  or false,
      ["2 Byte Big Endian"] = frmEmuMemory.cbTypeBE2 and frmEmuMemory.cbTypeBE2.Checked or false,
      ["3 Byte Big Endian"] = frmEmuMemory.cbTypeBE3 and frmEmuMemory.cbTypeBE3.Checked or false,
      ["4 Byte Big Endian"] = frmEmuMemory.cbTypeBE4 and frmEmuMemory.cbTypeBE4.Checked or false,
      ["Float Big Endian"]  = frmEmuMemory.cbTypeFBE and frmEmuMemory.cbTypeFBE.Checked or false,
      ["Double Big Endian"] = frmEmuMemory.cbTypeDBE and frmEmuMemory.cbTypeDBE.Checked or false
    }
    for _, tName in ipairs(CustomTypeOrder) do
      if enableMap[tName] then
        registerSingleCustomType(tName)
      else
        unloadSingleCustomType(tName)
      end
    end
  else
    -- Keep plugin-owned custom types in CE dropdown across process/native transitions.
  end
end

-- ==================== 2. 快速扫描保存/还原与守护定时器 ====================
function emurpm.setFastScanState(disableFastScan)
  pcall(function()
    local mf = MainFormRef or getMainForm()
    if not mf then return end
    if disableFastScan then
      if emurpm.savedFastScanState == nil then
        emurpm.savedFastScanState = {
          checked = mf.cbFastScan and mf.cbFastScan.Checked or false,
          alignment = mf.edtAlignment and mf.edtAlignment.Text or "4"
        }
      end
      if mf.cbFastScan and mf.cbFastScan.Checked then
        mf.cbFastScan.Checked = false
        if mf.cbFastScan.OnClick then mf.cbFastScan.OnClick(mf.cbFastScan) end
      end
    elseif emurpm.savedFastScanState ~= nil then
      local saved = emurpm.savedFastScanState
      if mf.cbFastScan and mf.cbFastScan.Checked ~= saved.checked then
        mf.cbFastScan.Checked = saved.checked
        if mf.cbFastScan.OnClick then mf.cbFastScan.OnClick(mf.cbFastScan) end
      end
      if mf.edtAlignment then mf.edtAlignment.Text = saved.alignment end
      emurpm.savedFastScanState = nil
    end
  end)
end

local function enforceFastScanGuard()
  if emurpm.isActive and frmEmuMemory and frmEmuMemory.cbNoFastScan and frmEmuMemory.cbNoFastScan.Checked then
    local mf = MainFormRef
    if mf and mf.cbFastScan and mf.cbFastScan.Checked then
      emurpm.setFastScanState(true)
    end
  end
end

ctx.enforceFastScanGuard = enforceFastScanGuard

pcall(function()
  if MainFormRef and MainFormRef.VarType then
    emurpm.OldVarTypeOnChange = MainFormRef.VarType.OnChange
    MainFormRef.VarType.OnChange = function(sender)
      if emurpm.OldVarTypeOnChange then
        emurpm.OldVarTypeOnChange(sender)
      end
      enforceFastScanGuard()
    end
  end
end)

emurpm.fastScanGuardTimer = createTimer(MainFormRef, false)
emurpm.fastScanGuardTimer.Interval = 200
emurpm.fastScanGuardTimer.OnTimer = enforceFastScanGuard

-- ==================== 3. All 类型搜索扩展的无损接管、即时切换与崩溃自愈 ====================
local function readCeAllScanFlags()
  local ok, flags = pcall(function()
    if not getSettings then error("getSettings unavailable") end
    local ceReg = getSettings()
    if not ceReg then error("CE settings unavailable") end
    local function isOn(v)
      return v == "1" or v == 1 or v == true
    end
    return {
      byte   = isOn(ceReg.Value["AllByte"]),
      word   = isOn(ceReg.Value["AllWord"]),
      custom = isOn(ceReg.Value["AllCustom"])
    }
  end)
  if ok and type(flags) == "table" then
    return true, flags
  end
  return false, nil
end

local function syncCeSettingsFormAllCheckboxes(b, w, c)
  pcall(function()
    if not getSettingsForm then return end
    local sf = getSettingsForm()
    if not sf then return end
    if sf.cbAllByte then sf.cbAllByte.Checked = b end
    if sf.cbAllWord then sf.cbAllWord.Checked = w end
    if sf.cbAllCustom then sf.cbAllCustom.Checked = c end
  end)
end

local function logAllScanStateError(message)
  if emurpm.log then pcall(emurpm.log, message) end
end

function emurpm.setAllScanExtState(enableExt)
  if enableExt == true then
    local okRead, cur = readCeAllScanFlags()
    if not okRead or not cur then
      logAllScanStateError("[EmuRPM] Unable to read CE scan settings; skipped All-scan expansion.")
      return false
    end

    local allEnabled = cur.byte and cur.word and cur.custom
    local settingsValue = emurpm.settings and emurpm.settings.Value or nil
    if emurpm.savedAllScanState == nil and settingsValue
       and settingsValue["all_backup_active"] == "1" then
      emurpm.savedAllScanState = {
        byte   = settingsValue["all_backup_byte"] == "1",
        word   = settingsValue["all_backup_word"] == "1",
        custom = settingsValue["all_backup_custom"] == "1",
        noop   = false
      }
    end

    if emurpm.savedAllScanState == nil and allEnabled then
      emurpm.savedAllScanState = { noop = true }
      return true
    end
    if emurpm.savedAllScanState ~= nil and allEnabled then
      return true
    end
    if emurpm.savedAllScanState ~= nil and emurpm.savedAllScanState.noop == true then
      emurpm.savedAllScanState = nil
    end

    local okReg, ceReg = pcall(function()
      return getSettings and getSettings() or nil
    end)
    if not okReg or not ceReg or not ceReg.Value then
      logAllScanStateError("[EmuRPM] Unable to access CE scan settings; skipped All-scan expansion.")
      return false
    end

    local newBackup = false
    local pendingSaved = nil
    if emurpm.savedAllScanState == nil then
      settingsValue = emurpm.settings and emurpm.settings.Value or nil
      if not settingsValue then
        logAllScanStateError("[EmuRPM] Unable to access the All-scan recovery settings; skipped expansion.")
        return false
      end
      pendingSaved = { byte = cur.byte, word = cur.word, custom = cur.custom, noop = false }
      local backupOk = pcall(function()
        settingsValue["all_backup_byte"] = pendingSaved.byte and "1" or "0"
        settingsValue["all_backup_word"] = pendingSaved.word and "1" or "0"
        settingsValue["all_backup_custom"] = pendingSaved.custom and "1" or "0"
        settingsValue["all_backup_active"] = "1"
      end)
      if not backupOk then
        pcall(function() settingsValue["all_backup_active"] = "0" end)
        logAllScanStateError("[EmuRPM] Failed to save the All-scan recovery backup; skipped expansion.")
        return false
      end
      newBackup = true
    end

    local okWrite = pcall(function()
      ceReg.Value["AllByte"] = 1
      ceReg.Value["AllWord"] = 1
      ceReg.Value["AllCustom"] = 1
    end)
    if not okWrite then
      local rbOk = pcall(function()
        ceReg.Value["AllByte"] = cur.byte and 1 or 0
        ceReg.Value["AllWord"] = cur.word and 1 or 0
        ceReg.Value["AllCustom"] = cur.custom and 1 or 0
      end)
      if rbOk and newBackup and settingsValue then
        pcall(function() settingsValue["all_backup_active"] = "0" end)
      elseif not rbOk then
        logAllScanStateError("[EmuRPM] Failed to roll back CE All-scan settings; kept the recovery backup.")
      end
      logAllScanStateError("[EmuRPM] Failed to write CE All-scan settings; skipped All-scan expansion.")
      return false
    end

    if newBackup then
      emurpm.savedAllScanState = pendingSaved
    end

    local refreshOk = pcall(function()
      if reloadSettingsFromRegistry then reloadSettingsFromRegistry() end
      syncCeSettingsFormAllCheckboxes(true, true, true)
    end)
    if not refreshOk then
      logAllScanStateError("[EmuRPM] Failed to refresh CE All-scan settings.")
      return false
    end

    if emurpm.isActive then
      pcall(function()
        if emurpm.setEmuPointer then emurpm.setEmuPointer() end
        if ctx.enforceFastScanGuard then ctx.enforceFastScanGuard() end
      end)
    end
    return true
  end

  local saved = emurpm.savedAllScanState
  local settingsValue = emurpm.settings and emurpm.settings.Value or nil
  if saved == nil and settingsValue and settingsValue["all_backup_active"] == "1" then
    saved = {
      byte = settingsValue["all_backup_byte"] == "1",
      word = settingsValue["all_backup_word"] == "1",
      custom = settingsValue["all_backup_custom"] == "1",
      noop = false
    }
  end
  if saved == nil then return true end

  if not saved.noop then
    local okReg, ceReg = pcall(function()
      return getSettings and getSettings() or nil
    end)
    if not okReg or not ceReg or not ceReg.Value then
      logAllScanStateError("[EmuRPM] Unable to access CE scan settings; kept the All-scan backup.")
      return false
    end

    local okWrite = pcall(function()
      ceReg.Value["AllByte"] = saved.byte and 1 or 0
      ceReg.Value["AllWord"] = saved.word and 1 or 0
      ceReg.Value["AllCustom"] = saved.custom and 1 or 0
    end)
    if not okWrite then
      logAllScanStateError("[EmuRPM] Failed to restore CE All-scan settings; kept the backup.")
      return false
    end

    local refreshOk = pcall(function()
      if reloadSettingsFromRegistry then reloadSettingsFromRegistry() end
      syncCeSettingsFormAllCheckboxes(saved.byte, saved.word, saved.custom)
    end)
    if not refreshOk then
      logAllScanStateError("[EmuRPM] Failed to refresh restored CE All-scan settings; kept the backup.")
      return false
    end
  end

  if settingsValue then
    local clearOk = pcall(function()
      settingsValue["all_backup_byte"] = "0"
      settingsValue["all_backup_word"] = "0"
      settingsValue["all_backup_custom"] = "0"
      settingsValue["all_backup_active"] = "0"
    end)
    if not clearOk then
      logAllScanStateError("[EmuRPM] Failed to clear the All-scan recovery backup.")
      return false
    end
  end
  emurpm.savedAllScanState = nil

  if emurpm.isActive then
    pcall(function()
      if emurpm.setEmuPointer then emurpm.setEmuPointer() end
      if ctx.enforceFastScanGuard then ctx.enforceFastScanGuard() end
    end)
  end
  return true
end

function emurpm.recoverAllScanExtBackup()
  pcall(function()
    if (not emurpm.isActive)
       and (emurpm.savedAllScanState ~= nil
         or (emurpm.settings and emurpm.settings.Value["all_backup_active"] == "1")) then
      emurpm.setAllScanExtState(false)
    end
  end)
end

return { VERSION = VERSION }
