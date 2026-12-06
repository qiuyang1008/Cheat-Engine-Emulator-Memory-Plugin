-- ============================================================================
-- EmuRPM Auto-Updater Module (GitHub + jsDelivr Dual-Source Fallback)
-- Supports:
--   1. Existing file updates (version compare: semver major.minor.patch)
--   2. Incremental new files (auto-detects brand-new adapters & language packs)
--   3. Non-blocking background thread check + Lua syntax pre-check + atomic replace
--   4. Hot-reload for adapters/lang packs; restart prompt for core engine updates
-- ============================================================================
if not emurpm then return nil end

local updater = {
  VERSION = "1.0.0",
  BRANCH  = "main",
  isBusy  = false
}

local TF  = emurpm.TF
local log = emurpm.log

local function trim(s)
  return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

-- 解析主版本号 x.y.z，比较 vA 与 vB (返回 1 / 0 / -1)
local function compareSemver(vA, vB)
  local function parse(v)
    local a, b, c = tostring(v or "0.0.0"):match("^(%d+)%.?(%d*)%.?(%d*)")
    return tonumber(a) or 0, tonumber(b) or 0, tonumber(c) or 0
  end
  local a1, a2, a3 = parse(vA)
  local b1, b2, b3 = parse(vB)
  if a1 ~= b1 then return (a1 > b1) and 1 or -1 end
  if a2 ~= b2 then return (a2 > b2) and 1 or -1 end
  if a3 ~= b3 then return (a3 > b3) and 1 or -1 end
  return 0
end

-- 安全路径白名单：仅允许 autorun/ 内部的相对 .lua 文件路径，杜绝路径穿越
local function isSafeRelLuaPath(relPath)
  if type(relPath) ~= "string" or relPath == "" then return false end
  if relPath:find("..", 1, true) or relPath:find(":", 1, true) then return false end
  if relPath:sub(1, 1) == "/" or relPath:sub(1, 1) == "\\" then return false end
  if not relPath:match("^[%w%._/%-]+%.lua$") then return false end
  return true
end

local function isHtmlOrErrorPage(body)
  if type(body) ~= "string" or #body == 0 then return true end
  local head = body:sub(1, 256):lower()
  if head:match("^%s*<!doctype") or head:match("^%s*<html")
     or head:match("^%s*404:") or head:match("^%s*not found")
     or head:match("^%s*package size exceeded") then
    return true
  end
  return false
end

-- 双源拉取：优先 GitHub Raw (带时间戳防缓存)，国内超时/受阻时自动切 jsDelivr CDN
local function fetchRemoteText(repo, remotePath, validator)
  if not getInternet then return nil, nil end
  local urls = {
    {
      tag = "github",
      url = string.format("https://raw.githubusercontent.com/%s/%s/%s?t=%d", repo, updater.BRANCH, remotePath, os.time())
    },
    {
      tag = "jsdelivr",
      url = string.format("https://cdn.jsdelivr.net/gh/%s@%s/%s", repo, updater.BRANCH, remotePath)
    }
  }

  for _, src in ipairs(urls) do
    local inet = nil
    local ok, body = pcall(function()
      inet = getInternet()
      if not inet then return nil end
      return inet.getURL(src.url)
    end)
    if inet then pcall(function() inet.destroy() end) end

    if ok and type(body) == "string" and #body > 0 and (not isHtmlOrErrorPage(body)) then
      if (not validator) or validator(body) then
        return body, src.tag
      end
    end
  end

  return nil, nil
end

-- 解析纯文本清单 manifest.txt（每行: rel_path|version|category）
local function parseManifest(text)
  local entries = {}
  if type(text) ~= "string" then return entries end

  for rawLine in text:gmatch("[^\r\n]+") do
    local line = trim(rawLine)
    if line ~= "" and line:sub(1, 1) ~= "#" then
      local relPath, ver, cat = line:match("^([^|]+)|([^|]+)|([^|]+)$")
      if relPath and ver then
        relPath = trim(relPath):gsub("\\", "/")
        ver     = trim(ver)
        cat     = trim(cat or "other"):lower()
        if isSafeRelLuaPath(relPath) and ver:match("^%d+%.%d+") then
          entries[#entries + 1] = {
            relPath  = relPath,
            version  = ver,
            category = cat
          }
        end
      end
    end
  end

  return entries
end

local function isValidManifestText(text)
  return #parseManifest(text) > 0
end

-- 从本地磁盘文件读取当前版本号；文件不存在返回 nil（自动判定为“增量新增”）
local function getLocalFileVersion(relPath)
  local fullPath = emurpm.AUTORUN_DIR .. relPath:gsub("/", "\\")
  local f = io.open(fullPath, "rb")
  if not f then return nil, false end
  local content = f:read("*a") or ""
  f:close()

  local ver = content:match('emurpm%.VERSION%s*=%s*"([%d%.]+)"')
           or content:match('VERSION%s*=%s*"([%d%.]+)"')
           or content:match('version%s*=%s*"([%d%.]+)"')
  return ver or "0.0.0", true
end

-- 对比远程清单与本地文件，筛选出全部“存量更新 + 增量新增”条目
local function computePendingUpdates(entries)
  local pending = {}
  for _, item in ipairs(entries) do
    local localVer, exists = getLocalFileVersion(item.relPath)
    if not exists then
      pending[#pending + 1] = {
        relPath  = item.relPath,
        remoteV  = item.version,
        localV   = nil,
        category = item.category,
        isNew    = true
      }
    elseif compareSemver(item.version, localVer) > 0 then
      pending[#pending + 1] = {
        relPath  = item.relPath,
        remoteV  = item.version,
        localV   = localVer,
        category = item.category,
        isNew    = false
      }
    end
  end
  return pending
end

-- 探测 autorun/emurpm 目录是否具备写入权限（拦截 Program Files 无管理员写失败）
local function hasAutorunWritePermission()
  local probePath = emurpm.BASE_DIR .. ".write_test.tmp"
  local f = io.open(probePath, "wb")
  if not f then return false end
  f:write("ok")
  f:close()
  os.remove(probePath)
  return true
end

-- 原子写入：.tmp 落盘校验 -> 旧文件备份 .bak -> 替换 -> 删除 .bak（失败自动回滚）
local function writeFileAtomic(fullPath, content)
  local tmpPath = fullPath .. ".tmp"
  local bakPath = fullPath .. ".bak"

  local f = io.open(tmpPath, "wb")
  if not f then return false, "Cannot open temp file for writing" end
  local okW = f:write(content)
  f:close()
  if not okW then
    os.remove(tmpPath)
    return false, "Write failed"
  end

  os.remove(bakPath)
  local hadOld = false
  local testOld = io.open(fullPath, "rb")
  if testOld then
    testOld:close()
    hadOld = true
    local okBak = os.rename(fullPath, bakPath)
    if not okBak then
      os.remove(tmpPath)
      return false, "Backup rename failed"
    end
  end

  local okMove = os.rename(tmpPath, fullPath)
  if not okMove then
    if hadOld then os.rename(bakPath, fullPath) end
    os.remove(tmpPath)
    return false, "Replace rename failed"
  end

  if hadOld then os.remove(bakPath) end
  return true, nil
end

local function setAboutStatus(aboutForm, msg, color)
  if aboutForm and aboutForm.lblUpdateStatus then
    aboutForm.lblUpdateStatus.Caption = msg
    aboutForm.lblUpdateStatus.Font.Color = color or 0x555555
  end
end

-- 执行后台下载并原子替换（需用户确认后调用）
local function downloadAndInstall(repo, pendingList, aboutForm)
  updater.isBusy = true

  createThread(function()
    local okCount     = 0
    local failCount   = 0
    local coreUpdated = false
    local total       = #pendingList

    for idx, item in ipairs(pendingList) do
      synchronize(function()
        setAboutStatus(aboutForm,
          TF("upd_downloading", "Downloading %d/%d: %s...", idx, total, item.relPath),
          0x804000)
      end)

      local remotePath = "autorun/" .. item.relPath
      local body, srcTag = fetchRemoteText(repo, remotePath, function(code)
        local chunk = load(code, "@" .. item.relPath)
        return chunk ~= nil
      end)

      if body then
        local fullPath = emurpm.AUTORUN_DIR .. item.relPath:gsub("/", "\\")
        local okWrite, wErr = writeFileAtomic(fullPath, body)
        if okWrite then
          okCount = okCount + 1
          if item.category == "core" or item.relPath == "emurpm.lua" or item.relPath == "emurpm/updater.lua" then
            coreUpdated = true
          end
          synchronize(function()
            log(string.format("[EmuRPM Updater] Installed %s v%s (via %s)", item.relPath, item.remoteV, tostring(srcTag)))
          end)
        else
          failCount = failCount + 1
          synchronize(function()
            log(string.format("[EmuRPM Updater] Write error for %s: %s", item.relPath, tostring(wErr)))
          end)
        end
      else
        failCount = failCount + 1
        synchronize(function()
          log(string.format("[EmuRPM Updater] Download or Lua syntax check failed for %s", item.relPath))
        end)
      end
    end

    synchronize(function()
      updater.isBusy = false
      if failCount == 0 and okCount > 0 then
        emurpm.hasUpdateAvailable = false
        if coreUpdated then
          emurpm.updateStatusUI()
          if emurpm.refreshAboutForm then emurpm.refreshAboutForm() end
          local msg = TF("upd_done_restart",
            "Updated %d file(s) successfully! Core engine was updated — please restart Cheat Engine.", okCount)
          setAboutStatus(aboutForm, msg, 0x1B7F2A)
          if messageDialog then messageDialog(msg, mtInformation, mbOK) end
        else
          emurpm.reloadPlugins()
          if emurpm.refreshAboutForm then emurpm.refreshAboutForm() end
          local msg = TF("upd_done_hot",
            "Updated %d file(s) successfully! Plugins and language packs have been hot-reloaded.", okCount)
          setAboutStatus(aboutForm, msg, 0x1B7F2A)
          if messageDialog then messageDialog(msg, mtInformation, mbOK) end
        end
      else
        local msg = TF("upd_partial_fail",
          "Update finished with %d error(s) (succeeded: %d). Check Debug Log for details.", failCount, okCount)
        setAboutStatus(aboutForm, msg, 0x0000CC)
        if messageDialog then messageDialog(msg, mtWarning, mbOK) end
      end
    end)
  end)
end

-- 1. 启动时静默后台检查（仅亮起菜单“[新版本] / [New Version]”提示，绝不自动下载覆盖）
function updater.checkStartup()
  if updater.isBusy then return end
  local repo = trim(emurpm.META and emurpm.META.repo or "")
  if repo == "" then return end

  updater.isBusy = true
  createThread(function()
    local text = fetchRemoteText(repo, "manifest.txt", isValidManifestText)
    local hasUp = false
    if text then
      local pending = computePendingUpdates(parseManifest(text))
      hasUp = (#pending > 0)
    end

    synchronize(function()
      updater.isBusy = false
      emurpm.hasUpdateAvailable = hasUp
      if emurpm.updateStatusUI then emurpm.updateStatusUI() end
      if frmEmuAbout and frmEmuAbout.Visible and emurpm.refreshAboutForm then
        emurpm.refreshAboutForm()
      end
      if hasUp then
        log("[EmuRPM Updater] New version detected in repository: " .. repo)
      end
    end)
  end)
end

-- 2. 用户在“关于与更新”弹窗主动点击“检查更新”
function updater.checkManual(aboutForm)
  if updater.isBusy then
    setAboutStatus(aboutForm, TF("upd_busy", "An update check is already in progress..."), 0x804000)
    return
  end

  local repo = trim(emurpm.META and emurpm.META.repo or "")
  if repo == "" then
    setAboutStatus(aboutForm, TF("upd_no_repo", "GitHub repository is not configured in emurpm.lua."), 0x0055CC)
    return
  end

  updater.isBusy = true
  setAboutStatus(aboutForm, TF("upd_checking", "Checking for updates..."), 0x804000)

  createThread(function()
    local text, srcTag = fetchRemoteText(repo, "manifest.txt", isValidManifestText)
    local pending = text and computePendingUpdates(parseManifest(text)) or nil

    synchronize(function()
      updater.isBusy = false

      if not pending then
        setAboutStatus(aboutForm,
          TF("upd_net_error", "Unable to connect to GitHub / CDN. Check your network and try again."),
          0x0000CC)
        return
      end

      if #pending == 0 then
        emurpm.hasUpdateAvailable = false
        emurpm.updateStatusUI()
        setAboutStatus(aboutForm, emurpm.T("about_update_latest"), 0x1B7F2A)
        return
      end

      emurpm.hasUpdateAvailable = true
      emurpm.updateStatusUI()

      -- 写盘前先验证目录写权限
      if not hasAutorunWritePermission() then
        local noPermMsg = TF("upd_no_perm",
          "No write permission to autorun/. Please run CE as Administrator or download manually from GitHub.")
        setAboutStatus(aboutForm, noPermMsg, 0x0000CC)
        if messageDialog then messageDialog(noPermMsg, mtWarning, mbOK) end
        return
      end

      local listLines = {}
      for _, item in ipairs(pending) do
        if item.isNew then
          listLines[#listLines + 1] = string.format("  %s %s (v%s)",
            TF("upd_tag_new", "[New]"), item.relPath, item.remoteV)
        else
          listLines[#listLines + 1] = string.format("  %s %s (v%s -> v%s)",
            TF("upd_tag_update", "[Update]"), item.relPath, item.localV, item.remoteV)
        end
      end

      local prompt = TF("upd_confirm_prompt",
        "Found %d update(s):\n\n%s\n\nDownload and install now?",
        #pending, table.concat(listLines, "\n"))

      local ans = messageDialog and messageDialog(prompt, mtConfirmation, mbYes, mbNo) or mrYes
      if ans == mrYes then
        downloadAndInstall(repo, pending, aboutForm)
      else
        setAboutStatus(aboutForm, emurpm.T("about_update_available"), 0x0055CC)
      end
    end)
  end)
end

return updater