-- ============================================================================
-- EmuRPM Core Module [1/5]: Localization & Logging (i18n)
-- Dynamic scanner for autorun/emurpm/lang/*.lua with English fallback
-- ============================================================================
if not emurpm then return nil end

local VERSION = "3.4.0"

local ctx = emurpm._ctx or {}
local MainFormRef = ctx.MainFormRef or getMainForm()
local listLuaFilesInDir = ctx.listLuaFilesInDir

local BUILTIN_EN_FALLBACK = {
  menu_root                 = "Emulator Memory",
  menu_apply_no_proc        = "Apply Emu Mapping [No Process]",
  menu_apply_need_manual    = "Apply Emu Mapping [Manual Setup]",
  menu_apply_manual_ready   = "Apply Emu Mapping [Manual: Ready]",
  menu_apply_manual_active  = "Apply Emu Mapping [Manual | Regions: %d]",
  menu_apply_adapter_ready  = "Apply Emu Mapping [Ready: %s]",
  menu_apply_adapter_wait   = "Apply Emu Mapping [%s | Waiting for Game...]",
  menu_apply_adapter_active = "Apply Emu Mapping [%s | Regions: %d]",
  menu_apply_adapter_manual = "Apply Emu Mapping [%s·Manual | Regions: %d]",
  menu_config               = "Configure Memory Mapping",
  menu_restore              = "Restore Native Memory Mode",
  menu_language             = "Language",
  menu_lang_auto            = "Auto (CE / System)",
  menu_about                = "About & Updates",
  menu_about_new            = "About & Updates [New Version]",
  form_title_12             = "Emulator Memory Mapper (12 Regions)",
  form_title_n              = "Emulator Memory Mapper (%d Regions)",
  status_native             = "○ Status: Native CE Memory Mode [Inactive]",
  btn_auto_addr             = "Auto Address",
  btn_preset                = "Preset Vars",
  btn_clear_all             = "Clear All",
  col_enable                = "Enable / Region",
  col_base                  = "Host Base Address",
  col_virt                  = "Virtual Start (default 0x0)",
  col_size                  = "Region Size (blank = unlimited)",
  col_note                  = "Region Note (EmuNote)",
  row_region                = "Region %d",
  val_prefix                = "Val: 0x%X",
  val_prefix_reason         = "Val: 0x%X (%s)",
  skip_invalid_virt         = "Invalid virtual address",
  skip_invalid_size         = "Invalid region size",
  lbl_ext_types             = "Extra Value Types:",
  lbl_ptr_mode              = "32-bit Pointer Mode:",
  ptr_mode_auto             = "Auto",
  ptr_mode_auto_fmt         = "Auto [%s]",
  ptr_mode_off              = "Off (64-bit / 8-16 bit)",
  ptr_mode_arm_le           = "32-bit LE (ARM / x86)",
  ptr_mode_mips_le          = "32-bit MIPS LE (Mirror)",
  ptr_mode_be               = "32-bit Big Endian (bswap)",
  ptr_short_off             = "Off",
  ptr_short_arm             = "ARM LE",
  ptr_short_mips            = "MIPS LE",
  ptr_short_be              = "Big Endian",
  cb_no_fastscan            = "Disable Fast Scan",
  cb_ext_all_scan           = "Expand 'All' Scan",
  status_allscan_fail       = "⚠ Failed to update CE 'All' scan settings (check Debug Log).",
  cb_auto_activate          = "Auto-apply mapping on process attach",
  lbl_vmod                  = "Virtual Modules:",
  about_update_unchecked    = "Not checked yet. Click 'Check for Updates' to check.",
  btn_save                  = "Save",
  btn_apply                 = "Apply",
  btn_restore               = "Restore Native",
  btn_close                 = "Close"
}

function emurpm.loadLanguagePacks()
  emurpm.langPacks = {}
  emurpm.langOrder = {}

  local files = listLuaFilesInDir and listLuaFilesInDir(emurpm.LANG_DIR) or {}
  for _, filePath in ipairs(files) do
    local chunk, loadErr = loadfile(filePath)
    if chunk then
      local ok, pack = pcall(chunk)
      if ok and type(pack) == "table" and type(pack.code) == "string" and type(pack.strings) == "table" then
        local code = pack.code:lower()
        pack.code = code
        pack.name = pack.name or code
        pack.version = pack.version or "1.0.0"
        emurpm.langPacks[code] = pack
        emurpm.langOrder[#emurpm.langOrder + 1] = code
      end
    else
      print("[EmuRPM] Language load error (" .. tostring(filePath) .. "): " .. tostring(loadErr))
    end
  end

  if not emurpm.langPacks["en"] then
    emurpm.langPacks["en"] = {
      code        = "en",
      name        = "English",
      version     = "1.0.0",
      winLangIds  = { 0x09 },
      ceFolderPat = { "en_", "en-", "english" },
      strings     = BUILTIN_EN_FALLBACK
    }
    emurpm.langOrder[#emurpm.langOrder + 1] = "en"
  end

  table.sort(emurpm.langOrder, function(a, b)
    if a == "en" then return true end
    if b == "en" then return false end
    return a < b
  end)
end

-- Auto 语言检测 (策略 B)：优先 CE 界面语言 -> 再查 Windows 系统 UI 语言 -> 无法判断一律兜底英文 "en"
function emurpm.detectAutoLang()
  -- 1. 检测 CE 翻译目录
  local ceTrans = ""
  pcall(function()
    if getTranslationFolder then
      ceTrans = tostring(getTranslationFolder() or ""):lower()
    end
  end)
  if ceTrans ~= "" then
    local ceTransLeaf = ceTrans:gsub("[\\/]+$", ""):match("([^\\/]+)$") or ceTrans
    for _, code in ipairs(emurpm.langOrder) do
      local pack = emurpm.langPacks[code]
      if pack and type(pack.ceFolderPat) == "table" then
        for _, pat in ipairs(pack.ceFolderPat) do
          if ceTransLeaf:find(pat:lower(), 1, true) then
            return code
          end
        end
      end
    end
  end

  -- 2. 检测 CE 主菜单中的中文菜单名称（兼容改名翻译目录）
  if emurpm.langPacks["zh_cn"] then
    local hasZhMenu = false
    pcall(function()
      if MainFormRef and MainFormRef.Menu and MainFormRef.Menu.Items and MainFormRef.Menu.Items.Count > 0 then
        local cap = tostring(MainFormRef.Menu.Items[0].Caption or ""):gsub("&", "")
        if cap:find("文件", 1, true) or cap:find("檔案", 1, true) then
          hasZhMenu = true
        end
      end
    end)
    if hasZhMenu then return "zh_cn" end
  end

  -- 3. 若 CE 为英文原版，检测 Windows 用户界面主语言 (GetUserDefaultUILanguage)
  local matchedWinCode = nil
  pcall(function()
    local fn = getAddressSafe("kernel32.GetUserDefaultUILanguage", true)
    if fn and fn ~= 0 and executeCodeLocal then
      local langId = executeCodeLocal(fn)
      if type(langId) == "number" and langId > 0 then
        local primaryId = langId & 0x3FF
        for _, code in ipairs(emurpm.langOrder) do
          local pack = emurpm.langPacks[code]
          if pack and type(pack.winLangIds) == "table" then
            for _, wid in ipairs(pack.winLangIds) do
              if primaryId == wid then
                matchedWinCode = code
                return
              end
            end
          end
        end
      end
    end
  end)
  if matchedWinCode then return matchedWinCode end

  -- 4. 无法判断或未知语言，一律默认英文
  return "en"
end

function emurpm.resolveActiveLang()
  local pref = tostring(emurpm.langSetting or "auto"):lower()
  if pref ~= "auto" and emurpm.langPacks[pref] then
    emurpm.activeLang = pref
  else
    emurpm.langSetting = "auto"
    emurpm.activeLang = emurpm.detectAutoLang()
  end
  if not emurpm.langPacks[emurpm.activeLang] then
    emurpm.activeLang = "en"
  end
  return emurpm.activeLang
end

function emurpm.T(key, ...)
  local pack = emurpm.langPacks[emurpm.activeLang]
  local tpl = (pack and pack.strings and pack.strings[key])
           or (emurpm.langPacks["en"] and emurpm.langPacks["en"].strings and emurpm.langPacks["en"].strings[key])
           or BUILTIN_EN_FALLBACK[key]
           or tostring(key)
  if select("#", ...) > 0 then
    local ok, formatted = pcall(string.format, tpl, ...)
    if ok then return formatted end
  end
  return tpl
end

-- 供适配器使用的带英文回退翻译函数（增量新增新模拟器时，旧语言包缺键也能优雅展示英文）
function emurpm.TF(key, fallbackEn, ...)
  local pack = emurpm.langPacks[emurpm.activeLang]
  local tpl = (pack and pack.strings and pack.strings[key])
           or (emurpm.langPacks["en"] and emurpm.langPacks["en"].strings and emurpm.langPacks["en"].strings[key])
           or fallbackEn
           or tostring(key)
  if select("#", ...) > 0 then
    local ok, formatted = pcall(string.format, tpl, ...)
    if ok then return formatted end
  end
  return tpl
end

function emurpm.getPtrModeShortName(modeVal)
  local m = tonumber(modeVal) or 0
  if m == 1 then return emurpm.T("ptr_short_arm") end
  if m == 2 then return emurpm.T("ptr_short_mips") end
  if m == 3 then return emurpm.T("ptr_short_be") end
  return emurpm.T("ptr_short_off")
end

function emurpm.isLogEnabled()
  return emurpm.settings and emurpm.settings.Value["enable_log"] == "1"
end

function emurpm.log(msg)
  if emurpm.isLogEnabled() and msg ~= nil then
    print(msg)
  end
end

return { VERSION = VERSION }
