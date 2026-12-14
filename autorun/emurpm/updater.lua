-- ============================================================================
-- EmuRPM Auto-Updater Module (GitHub + jsDelivr Dual-Source Fallback)
-- Supports:
--   1. Existing file updates (version compare: semver major.minor.patch)
--   2. Incremental new files & subdirectories (auto-creates missing folders via CreateDirectoryW / lfs)
--   3. Non-blocking background thread check + strict 4-column SHA-256 + 3-stage rollback commit
--   4. Hot-reload for adapters/lang packs; restart prompt for core engine (emurpm.lua, core/*, updater.lua)
-- ============================================================================
if not emurpm then return nil end

local updater = {
  VERSION = "2.2.0",
  BRANCH  = "main",
  isBusy  = false
}

local TF  = emurpm.TF
local log = emurpm.log

local function isUpdaterBusy()
  return (emurpm.updaterBusy == true) or (updater.isBusy == true)
end

local function setUpdaterBusy(flag)
  flag = (flag == true)
  updater.isBusy = flag
  emurpm.updaterBusy = flag
end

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

-- 安全路径白名单：仅允许 autorun/ 内部的 emurpm.lua 与 emurpm/ 子目录相对 .lua 文件
local function isSafeRelLuaPath(relPath)
  if type(relPath) ~= "string" or relPath == "" then return false end
  if relPath:find("..", 1, true) or relPath:find(":", 1, true) then return false end
  if relPath:sub(1, 1) == "/" or relPath:sub(1, 1) == "\\" then return false end
  if not relPath:match("^[%w%._/%-]+%.lua$") then return false end
  if relPath ~= "emurpm.lua" and not relPath:match("^emurpm/") then return false end
  return true
end

local function isExistingDir(dirPath)
  local okLfs, lfs = pcall(require, "lfs")
  if not okLfs or type(lfs) ~= "table" or type(lfs.attributes) ~= "function" then
    return false
  end
  local okAttr, mode = pcall(lfs.attributes, dirPath, "mode")
  return okAttr and mode == "directory"
end

local function isWinDirAttr(attr)
  if type(attr) ~= "number" then return false end
  local u32 = attr & 0xFFFFFFFF
  return u32 ~= 0xFFFFFFFF and (u32 & 0x10) ~= 0
end

-- 逐级创建缺失目录（必须在主线程调用）：优先 Windows Unicode API，必要时回退 lfs.mkdir
local function createSingleDir(dirPath)
  -- 1. 优先使用 Windows 原生 Unicode API (GetFileAttributesW + CreateDirectoryW)，100% 支持中文路径且不依赖 lfs
  local okWin, winCreated = pcall(function()
    local fnCreate = getAddressSafe("kernel32.CreateDirectoryW", true)
    local fnAttr   = getAddressSafe("kernel32.GetFileAttributesW", true)
    if not (executeCodeLocalEx and createMemoryStream and writeStringLocal and writeBytesLocal) then
      return false
    end
    if (not fnCreate or fnCreate == 0) and (not fnAttr or fnAttr == 0) then
      return false
    end

    local ms = createMemoryStream()
    local okRun, res = pcall(function()
      local bufSize = (#dirPath + 4) * 2
      ms.Size = bufSize
      local zeros = {}
      for i = 1, bufSize do zeros[i] = 0 end
      writeBytesLocal(ms.Memory, zeros)
      writeStringLocal(ms.Memory, dirPath, true)

      -- 先查目录是否已存在（天然支持中文路径，无需猜 GetLastError）
      if fnAttr and fnAttr ~= 0 then
        local attr = executeCodeLocalEx(fnAttr, ms.Memory)
        if isWinDirAttr(attr) then return true end
      end

      -- 目录不存在则创建
      if fnCreate and fnCreate ~= 0 then
        local ret = executeCodeLocalEx(fnCreate, ms.Memory, 0)
        if type(ret) == "number" and ret ~= 0 then return true end
        -- 并发场景再复查一次属性
        if fnAttr and fnAttr ~= 0 then
          local attr2 = executeCodeLocalEx(fnAttr, ms.Memory)
          if isWinDirAttr(attr2) then return true end
        end
      end

      return false
    end)
    pcall(function() ms.destroy() end)
    return okRun and res == true
  end)
  if okWin and winCreated == true then return true end

  -- 2. 兜底：当 WinAPI 路径不可用时尝试 lfs.mkdir (适合 ASCII 路径)
  if isExistingDir(dirPath) then return true end
  local okLfs, lfsRes = pcall(function()
    local lfs = require("lfs")
    if lfs and lfs.mkdir then
      local okMk = lfs.mkdir(dirPath)
      if okMk then return true end
      return isExistingDir(dirPath)
    end
    return false
  end)
  if okLfs and lfsRes == true then return true end
  return isExistingDir(dirPath)
end

local function ensureRelParentDirs(relPath)
  local norm = tostring(relPath or ""):gsub("\\", "/")
  local parts = {}
  for seg in norm:gmatch("[^/]+") do
    parts[#parts + 1] = seg
  end
  if #parts <= 1 then return true end

  local cur = emurpm.AUTORUN_DIR
  if cur:sub(-1) == "\\" or cur:sub(-1) == "/" then
    cur = cur:sub(1, -2)
  end
  for i = 1, #parts - 1 do
    cur = cur .. "\\" .. parts[i]
    if not createSingleDir(cur) then return false, cur end
  end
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

-- 解析纯文本清单 manifest.txt（严格 4 列: rel_path|version|category|sha256）
local function parseManifest(text)
  if type(text) ~= "string" then return nil end
  local entries = {}
  local seen = {}
  local hasCore = false

  for rawLine in text:gmatch("[^\r\n]+") do
    local line = trim(rawLine)
    if line ~= "" and line:sub(1, 1) ~= "#" then
      local relPath, ver, cat, sha = line:match("^([^|]+)|([^|]+)|([^|]+)|([^|]+)$")
      if not relPath then return nil end
      relPath = trim(relPath):gsub("\\", "/")
      ver     = trim(ver)
      cat     = trim(cat):lower()
      sha     = trim(sha):lower()

      if not isSafeRelLuaPath(relPath)
         or not (ver:match("^%d+%.%d+%.%d+$") or ver:match("^%d+%.%d+$"))
         or cat == ""
         or #sha ~= 64
         or not sha:match("^%x+$") then
        return nil
      end

      local lowerKey = relPath:lower()
      if seen[lowerKey] then return nil end
      seen[lowerKey] = true
      if lowerKey == "emurpm.lua" then hasCore = true end
      entries[#entries + 1] = { relPath = relPath, version = ver, category = cat, sha256 = sha }
    end
  end

  if #entries == 0 or (not hasCore) then return nil end
  return entries
end

local function isValidManifestText(text)
  return parseManifest(text) ~= nil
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
  if not f then
    pcall(os.remove, probePath)
    return false
  end
  local writeOk, writeResult = pcall(f.write, f, "ok")
  local closeOk, closeResult = pcall(f.close, f)
  pcall(os.remove, probePath)
  return writeOk and writeResult ~= nil and closeOk and closeResult ~= nil
end

local function setAboutStatus(aboutForm, msg, color)
  if aboutForm and aboutForm.lblUpdateStatus then
    aboutForm.lblUpdateStatus.Caption = msg
    aboutForm.lblUpdateStatus.Font.Color = color or 0x555555
  end
end

local function reportWorkerError(aboutForm, err)
  local errorText = tostring(err)
  local syncOk = pcall(synchronize, function()
    setUpdaterBusy(false)
    log("[EmuRPM Updater] Worker error: " .. errorText)
    if aboutForm then
      setAboutStatus(aboutForm,
        TF("upd_worker_error", "Update worker failed: %s", errorText),
        0x0000CC)
    end
  end)
  if not syncOk then
    setUpdaterBusy(false)
    log("[EmuRPM Updater] Worker error: " .. errorText .. " (main-thread synchronization failed)")
  end
end

local function reportThreadStartError(aboutForm, err)
  local errorText = tostring(err)
  setUpdaterBusy(false)
  log("[EmuRPM Updater] Worker thread creation failed: " .. errorText)
  if aboutForm then
    setAboutStatus(aboutForm,
      TF("upd_worker_error", "Update worker failed: %s", errorText),
      0x0000CC)
  end
end

-- 执行后台下载并三阶段事务原子替换（需用户确认后调用）
local function downloadAndInstall(repo, pendingList, aboutForm)
  setUpdaterBusy(true)

  local threadOk, threadErr = pcall(createThread, function()
    local ok, err = pcall(function()
      local okCount          = 0
      local failCount        = 0
      local coreUpdated      = false
      local total            = #pendingList
      local staged           = {}
      local failures         = {}
      local didRollback      = false
      local rollbackErrCount = 0

      for idx, item in ipairs(pendingList) do
        synchronize(function()
          setAboutStatus(aboutForm,
            TF("upd_downloading", "Downloading %d/%d: %s...", idx, total, item.relPath),
            0x804000)
        end)

        local remotePath = "autorun/" .. item.relPath
        local validationError
        local body, srcTag = fetchRemoteText(repo, remotePath, function(code)
          local chunk = load(code, "@" .. item.relPath)
          if not chunk then
            validationError = "Lua syntax check failed"
            return false
          end

          local codeVersion = extractVersionFromContent(code) or "0.0.0"
          if compareSemver(codeVersion, item.remoteV) < 0 then
            validationError = "content version " .. codeVersion .. " is older than " .. item.remoteV
            return false
          end

          if (not item.sha256) or sha256HexLF(code) ~= item.sha256 then
            validationError = "SHA-256 mismatch"
            return false
          end

          return true
        end)

        if not body then
          failCount = failCount + 1
          local reason = validationError or "download failed"
          failures[#failures + 1] = item.relPath .. ": " .. reason
          synchronize(function()
            log(string.format("[EmuRPM Updater] Download or validation failed for %s: %s", item.relPath, reason))
          end)
        else
          staged[#staged + 1] = {
            item   = item,
            body   = body:gsub("\r\n", "\n"),
            srcTag = srcTag
          }
        end
      end

      if failCount == 0 then
        for _, entry in ipairs(staged) do
          local fullPath = emurpm.AUTORUN_DIR .. entry.item.relPath:gsub("/", "\\")
          entry.fullPath = fullPath
          entry.tmpPath  = fullPath .. ".tmp"
          entry.bakPath  = fullPath .. ".bak"
        end
      end

      local dirError = nil
      if failCount == 0 then
        -- 落盘前在主线程为所有新增子目录逐级建文件夹（支持中文路径）
        synchronize(function()
          for _, entry in ipairs(staged) do
            local existingF = io.open(entry.fullPath, "rb")
            if existingF then
              existingF:close()
            else
              local created, failedDir = ensureRelParentDirs(entry.item.relPath)
              if not created then
                dirError = entry.item.relPath .. ": cannot create directory: " .. tostring(failedDir)
                break
              end
            end
          end
        end)
      end

      if dirError then
        failCount = 1
        failures[#failures + 1] = dirError
        synchronize(function()
          log("[EmuRPM Updater] " .. dirError)
        end)
      end

      if failCount == 0 then
        local stage1Error = nil
        for _, entry in ipairs(staged) do
          local f, openErr = io.open(entry.tmpPath, "wb")
          if not f then
            stage1Error = entry.item.relPath .. ": cannot open temp file: " .. tostring(openErr)
            break
          end
          entry.tmpCreated = true

          local writeOk, writeResult, writeErr = pcall(f.write, f, entry.body)
          local closeOk, closeResult, closeErr = pcall(f.close, f)
          if not writeOk or not writeResult or not closeOk or not closeResult then
            local reason = (not writeOk and writeResult)
              or (not writeResult and writeErr)
              or (not closeOk and closeResult)
              or closeErr
            stage1Error = entry.item.relPath .. ": temp write failed: " .. tostring(reason)
            break
          end
        end

        if stage1Error then
          for _, entry in ipairs(staged) do
            if entry.tmpCreated then
              local removed, removeErr = os.remove(entry.tmpPath)
              if not removed then
                failures[#failures + 1] = entry.item.relPath .. ": temp cleanup failed: " .. tostring(removeErr)
              end
            end
          end
          failCount = 1
          failures[#failures + 1] = stage1Error
          synchronize(function()
            log("[EmuRPM Updater] " .. stage1Error)
          end)
        else
          local committed = {}
          local commitFailure = nil
          local rbErr = 0

          for _, entry in ipairs(staged) do
            local hadOld = false
            local oldFile = io.open(entry.fullPath, "rb")
            if oldFile then
              oldFile:close()
              hadOld = true
            end

            if hadOld then
              local oldBackup = io.open(entry.bakPath, "rb")
              local hadBackup = oldBackup ~= nil
              if oldBackup then oldBackup:close() end
              local removedBackup, removeBackupErr = os.remove(entry.bakPath)
              if hadBackup and not removedBackup then
                commitFailure = entry.item.relPath .. ": stale backup cleanup failed: " .. tostring(removeBackupErr)
                break
              end
              local movedOld, backupErr = os.rename(entry.fullPath, entry.bakPath)
              if not movedOld then
                commitFailure = entry.item.relPath .. ": backup rename failed: " .. tostring(backupErr)
                break
              end
            end

            local movedNew, moveErr = os.rename(entry.tmpPath, entry.fullPath)
            if not movedNew then
              commitFailure = entry.item.relPath .. ": replacement rename failed: " .. tostring(moveErr)
              if hadOld then
                local restored, restoreErr = os.rename(entry.bakPath, entry.fullPath)
                if not restored then
                  rbErr = rbErr + 1
                  synchronize(function()
                    log(string.format("[EmuRPM Updater] Failed to restore %s: %s", entry.item.relPath, tostring(restoreErr)))
                  end)
                end
              end
              break
            end
            entry.tmpCreated = false

            committed[#committed + 1] = {
              fullPath = entry.fullPath,
              bakPath  = entry.bakPath,
              hadOld   = hadOld
            }
          end

          if commitFailure then
            for idx = #committed, 1, -1 do
              local c = committed[idx]
              local removed, removeErr = os.remove(c.fullPath)
              if not removed then
                rbErr = rbErr + 1
                synchronize(function()
                  log(string.format("[EmuRPM Updater] Failed to remove committed file %s: %s", c.fullPath, tostring(removeErr)))
                end)
              end
              if c.hadOld then
                local restored, restoreErr = os.rename(c.bakPath, c.fullPath)
                if not restored then
                  rbErr = rbErr + 1
                  synchronize(function()
                    log(string.format("[EmuRPM Updater] Failed to restore backup %s: %s", c.fullPath, tostring(restoreErr)))
                  end)
                end
              end
            end
            for _, entry in ipairs(staged) do
              if entry.tmpCreated then
                local removed, removeErr = os.remove(entry.tmpPath)
                if not removed then
                  rbErr = rbErr + 1
                  synchronize(function()
                    log(string.format("[EmuRPM Updater] Failed to remove temp file %s: %s", entry.tmpPath, tostring(removeErr)))
                  end)
                end
                entry.tmpCreated = false
              end
            end

            failCount = math.max(failCount, 1)
            okCount = 0
            failures[#failures + 1] = commitFailure
            didRollback = true
            rollbackErrCount = rbErr
            synchronize(function()
              log(string.format("[EmuRPM Updater] %s (rollback errors: %d)", commitFailure, rbErr))
            end)
          else
            for idx, c in ipairs(committed) do
              local entry = staged[idx]
              if c.hadOld then
                local removed, removeErr = os.remove(c.bakPath)
                if not removed then
                  synchronize(function()
                    log(string.format("[EmuRPM Updater] Could not remove backup %s: %s", c.bakPath, tostring(removeErr)))
                  end)
                end
              end

              local item = entry.item
              okCount = okCount + 1
              if item.category == "core"
                 or item.relPath == "emurpm.lua"
                 or item.relPath == "emurpm/updater.lua"
                 or item.relPath:match("^emurpm/core/") then
                coreUpdated = true
              end
              synchronize(function()
                log(string.format("[EmuRPM Updater] Installed %s v%s (via %s)", item.relPath, item.remoteV, tostring(entry.srcTag)))
              end)
            end
          end
        end
      end

      synchronize(function()
        setUpdaterBusy(false)
        if failCount == 0 and okCount > 0 then
          emurpm.hasUpdateAvailable = false
          emurpm.updateCheckState = "latest"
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
          local msg
          if didRollback then
            msg = (rollbackErrCount == 0)
              and TF("upd_rollback_done", "Write failed; all files were rolled back to previous versions.")
              or TF("upd_rollback_warn", "Write failed and rollback had %d error(s). Please reinstall from Release ZIP.", rollbackErrCount)
          else
            msg = TF("upd_partial_fail",
              "Update aborted with %d error(s) (succeeded: %d). Check Debug Log for details.", failCount, okCount)
          end
          msg = msg .. reason
          setAboutStatus(aboutForm, msg, 0x0000CC)
          if messageDialog then messageDialog(msg, mtWarning, mbOK) end
        end
      end)
    end)
    if not ok then
      reportWorkerError(aboutForm, err)
    end
  end)
  if not threadOk then
    reportThreadStartError(aboutForm, threadErr)
  end
end

-- 1. 启动时静默后台检查（仅亮起菜单“[新版本] / [New Version]”提示，绝不自动下载覆盖）
function updater.checkStartup()
  if isUpdaterBusy() then return end
  local repo = trim(emurpm.META and emurpm.META.repo or "")
  if repo == "" then return end

  setUpdaterBusy(true)
  local threadOk, threadErr = pcall(createThread, function()
    local ok, err = pcall(function()
      local text = fetchRemoteText(repo, "manifest.txt", isValidManifestText)
      local entries = text and parseManifest(text) or nil
      local pending = entries and computePendingUpdates(entries) or nil
      local hasUp = pending and (#pending > 0) or false

      synchronize(function()
        setUpdaterBusy(false)
        if not entries then
          emurpm.updateCheckState = "error"
        elseif hasUp then
          emurpm.updateCheckState = "available"
        else
          emurpm.updateCheckState = "latest"
        end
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
    if not ok then
      reportWorkerError(nil, err)
    end
  end)
  if not threadOk then
    reportThreadStartError(nil, threadErr)
  end
end

-- 2. 用户在“关于与更新”弹窗主动点击“检查更新”
function updater.checkManual(aboutForm)
  if isUpdaterBusy() then
    setAboutStatus(aboutForm, TF("upd_busy", "An update check is already in progress..."), 0x804000)
    return
  end

  local repo = trim(emurpm.META and emurpm.META.repo or "")
  if repo == "" then
    setAboutStatus(aboutForm, TF("upd_no_repo", "GitHub repository is not configured in emurpm.lua."), 0x0055CC)
    return
  end

  setUpdaterBusy(true)
  setAboutStatus(aboutForm, TF("upd_checking", "Checking for updates..."), 0x804000)

  local threadOk, threadErr = pcall(createThread, function()
    local ok, err = pcall(function()
      local text, srcTag = fetchRemoteText(repo, "manifest.txt", isValidManifestText)
      local entries = text and parseManifest(text) or nil
      local pending = entries and computePendingUpdates(entries) or nil

      synchronize(function()
        setUpdaterBusy(false)

        if not pending then
          emurpm.updateCheckState = "error"
          setAboutStatus(aboutForm,
            TF("upd_net_error", "Unable to connect to GitHub / CDN. Check your network and try again."),
            0x0000CC)
          return
        end

        if #pending == 0 then
          emurpm.updateCheckState = "latest"
          emurpm.hasUpdateAvailable = false
          emurpm.updateStatusUI()
          setAboutStatus(aboutForm, emurpm.T("about_update_latest"), 0x1B7F2A)
          return
        end

        emurpm.updateCheckState = "available"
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
    if not ok then
      reportWorkerError(aboutForm, err)
    end
  end)
  if not threadOk then
    reportThreadStartError(aboutForm, threadErr)
  end
end

return updater
