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
  VERSION = "1.1.0",
  BRANCH  = "main",
  isBusy  = false
}

local TF  = emurpm.TF
local log = emurpm.log

local function trim(s)
  return (tostring(s or ""):gsub("^%s+", ""):gsub("%s+$", ""))
end

local SHA256_K = {
  0x428a2f98,0x71374491,0xb5c0fbcf,0xe9b5dba5,0x3956c25b,0x59f111f1,0x923f82a4,0xab1c5ed5,
  0xd807aa98,0x12835b01,0x243185be,0x550c7dc3,0x72be5d74,0x80deb1fe,0x9bdc06a7,0xc19bf174,
  0xe49b69c1,0xefbe4786,0x0fc19dc6,0x240ca1cc,0x2de92c6f,0x4a7484aa,0x5cb0a9dc,0x76f988da,
  0x983e5152,0xa831c66d,0xb00327c8,0xbf597fc7,0xc6e00bf3,0xd5a79147,0x06ca6351,0x14292967,
  0x27b70a85,0x2e1b2138,0x4d2c6dfc,0x53380d13,0x650a7354,0x766a0abb,0x81c2c92e,0x92722c85,
  0xa2bfe8a1,0xa81a664b,0xc24b8b70,0xc76c51a3,0xd192e819,0xd6990624,0xf40e3585,0x106aa070,
  0x19a4c116,0x1e376c08,0x2748774c,0x34b0bcb5,0x391c0cb3,0x4ed8aa4a,0x5b9cca4f,0x682e6ff3,
  0x748f82ee,0x78a5636f,0x84c87814,0x8cc70208,0x90befffa,0xa4506ceb,0xbef9a3f7,0xc67178f2
}

local function rrot(x, n)
  return ((x >> n) | (x << (32 - n))) & 0xFFFFFFFF
end

local function sha256HexLF(rawStr)
  local msg    = (rawStr or ""):gsub("\r\n", "\n")
  local bitLen = #msg * 8
  local padLen = (56 - ((#msg + 1) % 64)) % 64
  local lenBytes = {}
  for i = 7, 0, -1 do
    lenBytes[#lenBytes + 1] = string.char((bitLen >> (i * 8)) & 0xFF)
  end
  msg = msg .. "\128" .. string.rep("\0", padLen) .. table.concat(lenBytes)

  local h0, h1, h2, h3 = 0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a
  local h4, h5, h6, h7 = 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19
  local W = {}

  for blk = 1, #msg, 64 do
    for j = 1, 16 do
      local idx = blk + (j - 1) * 4
      local b1, b2, b3, b4 = msg:byte(idx, idx + 3)
      W[j] = (b1 << 24) | (b2 << 16) | (b3 << 8) | b4
    end
    for j = 17, 64 do
      local w15, w2 = W[j - 15], W[j - 2]
      local s0 = rrot(w15, 7) ~ rrot(w15, 18) ~ (w15 >> 3)
      local s1 = rrot(w2, 17) ~ rrot(w2, 19) ~ (w2 >> 10)
      W[j] = (W[j - 16] + s0 + W[j - 7] + s1) & 0xFFFFFFFF
    end

    local a, b, c, d, e, f, g, h = h0, h1, h2, h3, h4, h5, h6, h7
    for j = 1, 64 do
      local S1    = rrot(e, 6) ~ rrot(e, 11) ~ rrot(e, 25)
      local ch    = (e & f) ~ (((~e) & 0xFFFFFFFF) & g)
      local temp1 = (h + S1 + ch + SHA256_K[j] + W[j]) & 0xFFFFFFFF
      local S0    = rrot(a, 2) ~ rrot(a, 13) ~ rrot(a, 22)
      local maj   = (a & b) ~ (a & c) ~ (b & c)
      local temp2 = (S0 + maj) & 0xFFFFFFFF
      h, g, f, e, d, c, b, a = g, f, e, (d + temp1) & 0xFFFFFFFF, c, b, a, (temp1 + temp2) & 0xFFFFFFFF
    end

    h0 = (h0 + a) & 0xFFFFFFFF; h1 = (h1 + b) & 0xFFFFFFFF
    h2 = (h2 + c) & 0xFFFFFFFF; h3 = (h3 + d) & 0xFFFFFFFF
    h4 = (h4 + e) & 0xFFFFFFFF; h5 = (h5 + f) & 0xFFFFFFFF
    h6 = (h6 + g) & 0xFFFFFFFF; h7 = (h7 + h) & 0xFFFFFFFF
  end

  return string.format("%08x%08x%08x%08x%08x%08x%08x%08x", h0, h1, h2, h3, h4, h5, h6, h7)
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
      local relPath, ver, cat, sha = line:match("^([^|]+)|([^|]+)|([^|]+)|([^|]+)$")
      if not relPath then
        relPath, ver, cat = line:match("^([^|]+)|([^|]+)|([^|]+)$")
        sha = nil
      end
      if relPath and ver then
        relPath = trim(relPath):gsub("\\", "/")
        ver     = trim(ver)
        cat     = trim(cat or "other"):lower()
        sha     = sha and trim(sha):lower() or nil
        if sha and (#sha ~= 64 or not sha:match("^%x+$")) then sha = nil end
        if isSafeRelLuaPath(relPath) and ver:match("^%d+%.%d+") then
          local entry = { relPath = relPath, version = ver, category = cat }
          if sha then entry.sha256 = sha end
          entries[#entries + 1] = entry
        end
      end
    end
  end

  return entries
end

local function isValidManifestText(text)
  return #parseManifest(text) > 0
end

local function extractVersionFromContent(content)
  if type(content) ~= "string" then return nil end
  return content:match('emurpm%.VERSION%s*=%s*"([%d%.]+)"')
      or content:match('VERSION%s*=%s*"([%d%.]+)"')
      or content:match('version%s*=%s*"([%d%.]+)"')
end

-- 从本地磁盘文件读取当前版本号；文件不存在返回 nil（自动判定为“增量新增”）
local function getLocalFileVersion(relPath)
  local fullPath = emurpm.AUTORUN_DIR .. relPath:gsub("/", "\\")
  local f = io.open(fullPath, "rb")
  if not f then return nil, false end
  local content = f:read("*a") or ""
  f:close()

  local ver = extractVersionFromContent(content)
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
        sha256   = item.sha256,
        isNew    = true
      }
    elseif compareSemver(item.version, localVer) > 0 then
      pending[#pending + 1] = {
        relPath  = item.relPath,
        remoteV  = item.version,
        localV   = localVer,
        category = item.category,
        sha256   = item.sha256,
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
    local staged      = {}
    local failures    = {}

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

      if not body then
        failCount = failCount + 1
        failures[#failures + 1] = item.relPath .. ": download or Lua syntax check failed"
        synchronize(function()
          log(string.format("[EmuRPM Updater] Download or Lua syntax check failed for %s", item.relPath))
        end)
      else
        local codeVersion = extractVersionFromContent(body) or "0.0.0"
        if compareSemver(codeVersion, item.remoteV) < 0 then
          failCount = failCount + 1
          failures[#failures + 1] = item.relPath .. ": content version " .. codeVersion .. " is older than " .. item.remoteV
          synchronize(function()
            log(string.format("[EmuRPM Updater] Version mismatch for %s: content=%s manifest=%s", item.relPath, codeVersion, item.remoteV))
          end)
        elseif item.sha256 and sha256HexLF(body) ~= item.sha256 then
          failCount = failCount + 1
          failures[#failures + 1] = item.relPath .. ": SHA-256 mismatch"
          synchronize(function()
            log(string.format("[EmuRPM Updater] SHA-256 mismatch for %s", item.relPath))
          end)
        else
          staged[#staged + 1] = {
            item = item,
            body = body,
            srcTag = srcTag
          }
        end
      end
    end

    if failCount == 0 then
      for _, entry in ipairs(staged) do
        local item = entry.item
        local fullPath = emurpm.AUTORUN_DIR .. item.relPath:gsub("/", "\\")
        local okWrite, wErr = writeFileAtomic(fullPath, entry.body)
        if okWrite then
          okCount = okCount + 1
          if item.category == "core" or item.relPath == "emurpm.lua" or item.relPath == "emurpm/updater.lua" then
            coreUpdated = true
          end
          synchronize(function()
            log(string.format("[EmuRPM Updater] Installed %s v%s (via %s)", item.relPath, item.remoteV, tostring(entry.srcTag)))
          end)
        else
          failCount = failCount + 1
          failures[#failures + 1] = item.relPath .. ": write failed: " .. tostring(wErr)
          synchronize(function()
            log(string.format("[EmuRPM Updater] Write error for %s: %s", item.relPath, tostring(wErr)))
          end)
        end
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
        local reason = (#failures > 0) and ("\n\n" .. table.concat(failures, "\n")) or ""
        local msg = TF("upd_partial_fail",
          "Update aborted with %d error(s) (succeeded: %d). Check Debug Log for details.", failCount, okCount) .. reason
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

      local ans = messageDialog and messageDialog(prompt, mtConfirmation, mbYes, mbNo) or mrNo
      if ans == mrYes then
        downloadAndInstall(repo, pending, aboutForm)
      else
        setAboutStatus(aboutForm, emurpm.T("about_update_available"), 0x0055CC)
      end
    end)
  end)
end

return updater