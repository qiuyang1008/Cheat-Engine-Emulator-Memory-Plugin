-- ============================================================================
-- EmuRPM Core Module [5/5]: UI Forms, Menus, Profiles & Process Lifecycle
-- High-DPI mapper dialog (12..128 pooled rows, 6 custom types with auto-wrap,
-- explicit 32-bit pointer mode selector), About dialog, and process hooks.
-- ============================================================================
if not emurpm then return nil end

local VERSION = "3.5.0"

local ctx = emurpm._ctx or {}
local CA_HIDE = ctx.CA_HIDE or caHide or 1
local MainFormRef = ctx.MainFormRef or getMainForm()
local listLuaFilesInDir = ctx.listLuaFilesInDir

-- ==================== 1. 状态反馈定时器与指针下拉框映射工具 ====================
emurpm.statusFeedbackTimer = createTimer(MainFormRef, false)
emurpm.statusFeedbackTimer.Interval = 2200
emurpm.statusFeedbackTimer.OnTimer = function(timer)
  timer.Enabled = false
  if emurpm.updateStatusUI then emurpm.updateStatusUI() end
end

function emurpm.showTempStatusFeedback(msg, color)
  if frmEmuMemory and frmEmuMemory.lblStatus then
    frmEmuMemory.lblStatus.Caption = msg
    frmEmuMemory.lblStatus.Font.Color = color or 0x804000
    if emurpm.statusFeedbackTimer then
      emurpm.statusFeedbackTimer.Enabled = false
      emurpm.statusFeedbackTimer.Enabled = true
    end
  end
end

function emurpm.ptrModeToIndex(modeVal)
  local s = tostring(modeVal or "auto"):lower()
  if s == "0" then return 1 end
  if s == "1" then return 2 end
  if s == "2" then return 3 end
  if s == "3" then return 4 end
  return 0
end

function emurpm.indexToPtrMode(idx)
  if idx == 1 then return "0" end
  if idx == 2 then return "1" end
  if idx == 3 then return "2" end
  if idx == 4 then return "3" end
  return "auto"
end

function emurpm.setPtrModeComboSelection(modeVal)
  local norm = tostring(modeVal or "auto"):lower()
  if norm ~= "0" and norm ~= "1" and norm ~= "2" and norm ~= "3" then
    norm = "auto"
  end
  emurpm.userPtrMode = norm
  if frmEmuMemory and frmEmuMemory.cbPtrMode then
    local prevPop = emurpm.isPopulatingForm
    emurpm.isPopulatingForm = true
    local targetIdx = emurpm.ptrModeToIndex(norm)
    if frmEmuMemory.cbPtrMode.Items.Count < 5 and emurpm.updatePtrModeComboDisplay then
      emurpm.updatePtrModeComboDisplay()
    end
    if frmEmuMemory.cbPtrMode.ItemIndex ~= targetIdx then
      frmEmuMemory.cbPtrMode.ItemIndex = targetIdx
    end
    emurpm.isPopulatingForm = prevPop
  end
end

function emurpm.updatePtrModeComboDisplay()
  if not frmEmuMemory or not frmEmuMemory.cbPtrMode then return end
  local cb = frmEmuMemory.cbPtrMode
  local prevPop = emurpm.isPopulatingForm
  emurpm.isPopulatingForm = true

  local savedIdx    = emurpm.ptrModeToIndex(emurpm.userPtrMode)
  local shortName   = emurpm.getPtrModeShortName(emurpm.effectivePtrMode)
  local autoCaption = emurpm.T("ptr_mode_auto_fmt", shortName)
  local capOff      = emurpm.T("ptr_mode_off")
  local capArm      = emurpm.T("ptr_mode_arm_le")
  local capMips     = emurpm.T("ptr_mode_mips_le")
  local capBe       = emurpm.T("ptr_mode_be")

  if cb.Items.Count < 5 then
    cb.Items.clear()
    cb.Items.add(autoCaption)
    cb.Items.add(capOff)
    cb.Items.add(capArm)
    cb.Items.add(capMips)
    cb.Items.add(capBe)
  else
    if cb.Items[0] ~= autoCaption then cb.Items[0] = autoCaption end
    if cb.Items[1] ~= capOff      then cb.Items[1] = capOff      end
    if cb.Items[2] ~= capArm      then cb.Items[2] = capArm      end
    if cb.Items[3] ~= capMips     then cb.Items[3] = capMips     end
    if cb.Items[4] ~= capBe       then cb.Items[4] = capBe       end
  end

  if cb.ItemIndex ~= savedIdx then
    cb.ItemIndex = savedIdx
  end
  emurpm.isPopulatingForm = prevPop
end

-- ==================== 2. 表单行池化、滚动与清屏工具 ====================
local function bindCopyOnClick(lbl, isNoteLabel)
  if not lbl then return end
  pcall(function() lbl.Cursor = -21 end)
  lbl.OnClick = function(sender)
    local cap = sender.Caption or ""
    if cap == "" then return end
    local copyStr
    if isNoteLabel then
      copyStr = cap:match("^%s*(.-)%s*$")
    else
      copyStr = cap:match("0[xX][0-9a-fA-F]+")
    end
    if copyStr and copyStr ~= "" then
      writeToClipboard(copyStr)
      emurpm.showTempStatusFeedback(emurpm.T("status_copied", copyStr))
    end
  end
end

function emurpm.markManualDirty()
  if (not emurpm.isBuildingForm) and (not emurpm.isPopulatingForm) then
    emurpm.formDirtyManual = true
  end
end

function emurpm.markManualTextDirty()
  if (not emurpm.isBuildingForm) and (not emurpm.isPopulatingForm) then
    emurpm.formDirtyManual = true
    emurpm.formTextDirty = true
  end
end

function emurpm.syncGroupCheckboxState(i)
  if not frmEmuMemory or not frmEmuMemory.groups or not frmEmuMemory.groups[i] then return end
  local grp = frmEmuMemory.groups[i]
  local prevPop = emurpm.isPopulatingForm
  emurpm.isPopulatingForm = true
  if emurpm.isGroupAllEmpty(grp) then
    grp.cbEnable.Checked = false
    grp.cbEnable.Enabled = false
  else
    grp.cbEnable.Enabled = true
  end
  emurpm.isPopulatingForm = prevPop
end

function emurpm.syncAllCheckboxStates()
  if not frmEmuMemory or not frmEmuMemory.groups then return end
  for i = 1, emurpm.MAX_REGIONS do
    emurpm.syncGroupCheckboxState(i)
  end
end

function emurpm.clearSingleRow(i, preserveMeta)
  if (not preserveMeta) and emurpm.adapterModuleMeta then emurpm.adapterModuleMeta[i] = nil end
  if not frmEmuMemory or not frmEmuMemory.groups or not frmEmuMemory.groups[i] then return end
  local grp = frmEmuMemory.groups[i]
  local prevPop = emurpm.isPopulatingForm
  emurpm.isPopulatingForm = true
  grp.edtAddress.Text    = ""
  grp.edtVirtual0.Text   = ""
  grp.edtMemsize.Text    = ""
  grp.edtNote.Text       = ""
  grp.cbEnable.Checked   = false
  grp.cbEnable.Enabled   = false
  grp.lblBaseVal.Caption = ""
  grp.lblVirtVal.Caption = ""
  grp.lblSizeVal.Caption = ""
  grp.lblNoteVal.Caption = ""
  emurpm.isPopulatingForm = prevPop
end

function emurpm.setScrollOffset(newOffset)
  local visRows = emurpm.currentVisibleRows or emurpm.VISIBLE_ROWS
  local maxOffset = math.max(0, emurpm.MAX_REGIONS - visRows)
  local clamped = math.max(0, math.min(maxOffset, math.floor(tonumber(newOffset) or 0)))
  if clamped ~= emurpm.scrollOffset then
    emurpm.scrollOffset = clamped
    if frmEmuMemory and frmEmuMemory.relayout then
      frmEmuMemory.relayout()
    end
  end
end

local function handleFormMouseWheel(sender, shift, wheelDelta, x, y)
  local visRows = emurpm.currentVisibleRows or emurpm.VISIBLE_ROWS
  if emurpm.MAX_REGIONS <= visRows then return end
  local d = tonumber(wheelDelta) or 0
  if d > 0 then
    emurpm.setScrollOffset(emurpm.scrollOffset - 1)
  elseif d < 0 then
    emurpm.setScrollOffset(emurpm.scrollOffset + 1)
  end
end

local function bindWheelSafe(ctrl)
  if not ctrl then return end
  pcall(function() ctrl.OnMouseWheel = handleFormMouseWheel end)
end

function emurpm.createSingleRowControls(i)
  if not frmEmuMemory or not frmEmuMemory.groups then return end
  if frmEmuMemory.groups[i] then return frmEmuMemory.groups[i] end

  local cbEnable = createCheckBox(frmEmuMemory)
  cbEnable.Caption = emurpm.T("row_region", i)
  cbEnable.Checked = false
  cbEnable.Enabled = false
  cbEnable.OnClick = function()
    emurpm.markManualDirty()
  end

  local edtBase = createEdit(frmEmuMemory)
  edtBase.Text = ""
  local lblBaseVal = createLabel(frmEmuMemory)
  lblBaseVal.Caption = ""
  bindCopyOnClick(lblBaseVal, false)

  local edtVirt = createEdit(frmEmuMemory)
  edtVirt.Text = ""
  local lblVirtVal = createLabel(frmEmuMemory)
  lblVirtVal.Caption = ""
  bindCopyOnClick(lblVirtVal, false)

  local edtSize = createEdit(frmEmuMemory)
  edtSize.Text = ""
  local lblSizeVal = createLabel(frmEmuMemory)
  lblSizeVal.Caption = ""
  bindCopyOnClick(lblSizeVal, false)

  local edtNote = createEdit(frmEmuMemory)
  edtNote.Text = ""
  local lblNoteVal = createLabel(frmEmuMemory)
  lblNoteVal.Caption = ""
  bindCopyOnClick(lblNoteVal, true)

  local btnRowClear = createButton(frmEmuMemory)
  btnRowClear.Caption = "×"
  btnRowClear.OnClick = function()
    emurpm.clearSingleRow(i)
    emurpm.markManualTextDirty()
  end

  local function onEditChanged()
    emurpm.syncGroupCheckboxState(i)
    emurpm.markManualTextDirty()
  end
  edtBase.OnChange = onEditChanged
  edtVirt.OnChange = onEditChanged
  edtSize.OnChange = onEditChanged
  edtNote.OnChange = onEditChanged

  bindWheelSafe(cbEnable)
  bindWheelSafe(edtBase)
  bindWheelSafe(edtVirt)
  bindWheelSafe(edtSize)
  bindWheelSafe(edtNote)
  bindWheelSafe(btnRowClear)
  bindWheelSafe(lblBaseVal)
  bindWheelSafe(lblVirtVal)
  bindWheelSafe(lblSizeVal)
  bindWheelSafe(lblNoteVal)

  local grp = {
    cbEnable    = cbEnable,
    edtAddress  = edtBase,
    edtVirtual0 = edtVirt,
    edtMemsize  = edtSize,
    edtNote     = edtNote,
    btnRowClear = btnRowClear,
    lblBaseVal  = lblBaseVal,
    lblVirtVal  = lblVirtVal,
    lblSizeVal  = lblSizeVal,
    lblNoteVal  = lblNoteVal
  }
  frmEmuMemory.groups[i] = grp
  return grp
end

function emurpm.ensureGroupRows(targetCount)
  if not frmEmuMemory or not frmEmuMemory.groups then return end
  local limit = math.min(emurpm.HARD_MAX_REGIONS, math.max(emurpm.DEFAULT_MAX_REGIONS, tonumber(targetCount) or 12))
  for i = #frmEmuMemory.groups + 1, limit do
    emurpm.createSingleRowControls(i)
  end
end

function emurpm.setRegionCapacity(newMax, skipRelayout, preserveMeta)
  local targetMax = math.floor(tonumber(newMax) or emurpm.DEFAULT_MAX_REGIONS)
  if targetMax < emurpm.DEFAULT_MAX_REGIONS then targetMax = emurpm.DEFAULT_MAX_REGIONS end
  if targetMax > emurpm.HARD_MAX_REGIONS then targetMax = emurpm.HARD_MAX_REGIONS end

  if frmEmuMemory and frmEmuMemory.groups then
    emurpm.ensureGroupRows(targetMax)
    if targetMax < #frmEmuMemory.groups then
      for i = targetMax + 1, #frmEmuMemory.groups do
        emurpm.clearSingleRow(i, preserveMeta)
      end
    end
  end

  emurpm.MAX_REGIONS = targetMax
  local visRows = emurpm.currentVisibleRows or emurpm.VISIBLE_ROWS
  local maxOffset = math.max(0, emurpm.MAX_REGIONS - visRows)
  if emurpm.scrollOffset > maxOffset then emurpm.scrollOffset = maxOffset end
  if emurpm.scrollOffset < 0 then emurpm.scrollOffset = 0 end

  if frmEmuMemory then
    if emurpm.MAX_REGIONS > visRows then
      frmEmuMemory.Caption = emurpm.T("form_title_n", emurpm.MAX_REGIONS)
    else
      frmEmuMemory.Caption = emurpm.T("form_title_12")
    end
    if (not skipRelayout) and frmEmuMemory.relayout then
      frmEmuMemory.relayout()
    end
  end
end

-- 清空全部表单输入与预览（preserveActiveState=true 时保留运行中的虚拟模块上下文，不改动全局偏好）
function emurpm.clearAll(preserveActiveState)
  emurpm.adapterNoteSpecs = {}
  if not preserveActiveState then
    emurpm.adapterModuleMeta = {}
    emurpm.activeValidRegions = {}
    if emurpm.clearVirtualModules then emurpm.clearVirtualModules() end
  end
  emurpm.adapterStatusTip = ""
  emurpm.forcedPtrMode    = nil
  emurpm.userPtrMode      = "auto"
  emurpm.effectivePtrMode = 0
  if not frmEmuMemory then
    emurpm.MAX_REGIONS  = emurpm.DEFAULT_MAX_REGIONS
    emurpm.scrollOffset = 0
    return
  end
  local prevPop = emurpm.isPopulatingForm
  emurpm.isPopulatingForm = true
  local totalPooled = frmEmuMemory.groups and #frmEmuMemory.groups or emurpm.MAX_REGIONS
  for i = 1, totalPooled do
    emurpm.clearSingleRow(i, preserveActiveState)
  end
  emurpm.scrollOffset = 0
  emurpm.setRegionCapacity(emurpm.DEFAULT_MAX_REGIONS, false, preserveActiveState)

  if frmEmuMemory.cbType3B     then frmEmuMemory.cbType3B.Checked     = false end
  if frmEmuMemory.cbTypeBE2    then frmEmuMemory.cbTypeBE2.Checked    = false end
  if frmEmuMemory.cbTypeBE3    then frmEmuMemory.cbTypeBE3.Checked    = false end
  if frmEmuMemory.cbTypeBE4    then frmEmuMemory.cbTypeBE4.Checked    = false end
  if frmEmuMemory.cbTypeFBE    then frmEmuMemory.cbTypeFBE.Checked    = false end
  if frmEmuMemory.cbTypeDBE    then frmEmuMemory.cbTypeDBE.Checked    = false end
  if frmEmuMemory.cbNoFastScan then frmEmuMemory.cbNoFastScan.Checked = false end
  emurpm.setPtrModeComboSelection("auto")
  emurpm.updatePtrModeComboDisplay()
  emurpm.isPopulatingForm = prevPop
end

function emurpm.saveWindowSize()
  if not frmEmuMemory or emurpm.isBuildingForm then return end
  if frmEmuMemory.Width and frmEmuMemory.Width > 400 then
    emurpm.settings.Value["win_width"] = tostring(frmEmuMemory.Width)
  end
  if frmEmuMemory.Height and frmEmuMemory.Height > 350 then
    emurpm.settings.Value["win_height"] = tostring(frmEmuMemory.Height)
  end
end

function emurpm.applySavedWindowSize()
  if not frmEmuMemory then return end
  local savedW = tonumber(emurpm.settings.Value["win_width"])
  local savedH = tonumber(emurpm.settings.Value["win_height"])
  if savedW and savedW > 400 then frmEmuMemory.Width  = savedW end
  if savedH and savedH > 350 then frmEmuMemory.Height = savedH end
end

-- ==================== 3. 构建动态区域配置器窗口 (高 DPI 自适应流式底栏 + 指针下拉框) ====================
function emurpm.getDpiScale()
  local dpiScale = 1.0
  pcall(function()
    if MainFormRef and MainFormRef.PixelsPerInch and MainFormRef.PixelsPerInch > 96 then
      dpiScale = MainFormRef.PixelsPerInch / 96.0
    end
  end)
  pcall(function()
    local h = MainFormRef.Canvas.getTextHeight("测Ag")
    if h and (h / 15.0) > dpiScale then
      dpiScale = h / 15.0
    end
  end)
  return dpiScale
end

function emurpm.getScreenDimensions()
  local sw, sh = 1920, 1000
  pcall(function()
    if Screen and Screen.WorkAreaHeight and Screen.WorkAreaHeight > 400 then
      sh = Screen.WorkAreaHeight
      sw = Screen.WorkAreaWidth or sw
    elseif getScreenHeight then
      local h = getScreenHeight()
      local w = getScreenWidth and getScreenWidth() or sw
      if h and h > 400 then sh = h; sw = w end
    end
  end)
  return sw, sh
end

function emurpm.shouldShowVirtualModuleBar()
  return (emurpm.matchedAdapter ~= nil and emurpm.matchedAdapter.supportsVirtualModules == true)
      or (emurpm.activeAdapter  ~= nil and emurpm.activeAdapter.supportsVirtualModules == true)
end

function emurpm.buildEmuForm()
  if frmEmuMemory then
    pcall(function() frmEmuMemory.OnClose = nil; frmEmuMemory.destroy() end)
    frmEmuMemory = nil
  end

  emurpm.isBuildingForm = true
  local dpiScale = emurpm.getDpiScale()
  local screenW, screenH = emurpm.getScreenDimensions()
  local defaultW = math.min(math.floor(1040 * dpiScale), math.floor(screenW * 0.88))
  local defaultH = math.floor(screenH * 0.78)
  if defaultH < 540 then defaultH = 540 end

  frmEmuMemory = createForm(false)
  pcall(function()
    frmEmuMemory.Constraints.MinWidth  = math.min(math.floor(680 * dpiScale), math.floor(screenW * 0.85))
    frmEmuMemory.Constraints.MinHeight = math.min(math.floor(460 * dpiScale), math.floor(screenH * 0.80))
  end)
  frmEmuMemory.Caption = emurpm.T("form_title_12")
  frmEmuMemory.BorderStyle = "bsSizeable"
  frmEmuMemory.Position = "poScreenCenter"
  frmEmuMemory.Width = defaultW
  frmEmuMemory.Height = defaultH
  bindWheelSafe(frmEmuMemory)

  frmEmuMemory.OnClose = function(sender)
    emurpm.isDraggingScroll = false
    emurpm.saveWindowSize()
    emurpm.resumePreviewPausedAdapter()
    return CA_HIDE
  end

  local lblStatus = createLabel(frmEmuMemory)
  lblStatus.Caption = emurpm.T("status_native")
  lblStatus.Font.Color = 0x555555
  frmEmuMemory.lblStatus = lblStatus

  local btnAutoAddr = createButton(frmEmuMemory)
  btnAutoAddr.Caption = emurpm.T("btn_auto_addr")
  frmEmuMemory.btnAutoAddr = btnAutoAddr

  local btnPreset = createButton(frmEmuMemory)
  btnPreset.Caption = emurpm.T("btn_preset")
  frmEmuMemory.btnPreset = btnPreset

  local btnClear = createButton(frmEmuMemory)
  btnClear.Caption = emurpm.T("btn_clear_all")
  frmEmuMemory.btnClear = btnClear

  local lblGroup = createLabel(frmEmuMemory)
  lblGroup.Caption = emurpm.T("col_enable")
  frmEmuMemory.lblGroup = lblGroup

  local lblBase = createLabel(frmEmuMemory)
  lblBase.Caption = emurpm.T("col_base")
  frmEmuMemory.lblBase = lblBase

  local lblVirt = createLabel(frmEmuMemory)
  lblVirt.Caption = emurpm.T("col_virt")
  frmEmuMemory.lblVirt = lblVirt

  local lblSize = createLabel(frmEmuMemory)
  lblSize.Caption = emurpm.T("col_size")
  frmEmuMemory.lblSize = lblSize

  local lblNote = createLabel(frmEmuMemory)
  lblNote.Caption = emurpm.T("col_note")
  frmEmuMemory.lblNote = lblNote

  frmEmuMemory.groups = {}
  local initRows = math.max(emurpm.DEFAULT_MAX_REGIONS, emurpm.MAX_REGIONS)
  for i = 1, initRows do
    emurpm.createSingleRowControls(i)
  end

  frmEmuMemory.edtAddress  = frmEmuMemory.groups[1].edtAddress
  frmEmuMemory.edtVirtual0 = frmEmuMemory.groups[1].edtVirtual0
  frmEmuMemory.edtMemsize  = frmEmuMemory.groups[1].edtMemsize
  frmEmuMemory.edtNote     = frmEmuMemory.groups[1].edtNote

  local btnScrollUp = createButton(frmEmuMemory)
  btnScrollUp.Caption = "▲"
  btnScrollUp.Visible = false
  btnScrollUp.OnClick = function()
    emurpm.setScrollOffset(emurpm.scrollOffset - 1)
  end
  frmEmuMemory.btnScrollUp = btnScrollUp

  local btnScrollDown = createButton(frmEmuMemory)
  btnScrollDown.Caption = "▼"
  btnScrollDown.Visible = false
  btnScrollDown.OnClick = function()
    emurpm.setScrollOffset(emurpm.scrollOffset + 1)
  end
  frmEmuMemory.btnScrollDown = btnScrollDown

  local pnlScrollTrack = createPanel(frmEmuMemory)
  pnlScrollTrack.Caption = ""
  pnlScrollTrack.BevelOuter = "bvLowered"
  pnlScrollTrack.Color = 0xE6E6E6
  pnlScrollTrack.Visible = false
  bindWheelSafe(pnlScrollTrack)
  frmEmuMemory.pnlScrollTrack = pnlScrollTrack

  local pnlScrollThumb = createPanel(pnlScrollTrack)
  pnlScrollThumb.Caption = ""
  pnlScrollThumb.BevelOuter = "bvRaised"
  pnlScrollThumb.Color = 0xA8A8A8
  pcall(function() pnlScrollThumb.Cursor = -21 end)
  bindWheelSafe(pnlScrollThumb)
  frmEmuMemory.pnlScrollThumb = pnlScrollThumb

  pnlScrollTrack.OnMouseDown = function(sender, button, shift, x, y)
    local visRows = emurpm.currentVisibleRows or emurpm.VISIBLE_ROWS
    if emurpm.MAX_REGIONS <= visRows then return end
    local clickY = tonumber(y) or 0
    local thumbTop = tonumber(pnlScrollThumb.Top) or 0
    local thumbH = tonumber(pnlScrollThumb.Height) or 0
    if clickY < thumbTop then
      emurpm.setScrollOffset(emurpm.scrollOffset - 4)
    elseif clickY > (thumbTop + thumbH) then
      emurpm.setScrollOffset(emurpm.scrollOffset + 4)
    end
  end

  pnlScrollThumb.OnMouseDown = function(sender, button, shift, x, y)
    local visRows = emurpm.currentVisibleRows or emurpm.VISIBLE_ROWS
    if emurpm.MAX_REGIONS <= visRows then return end
    local _, my = getMousePos()
    emurpm.dragStartMouseY   = tonumber(my) or 0
    emurpm.dragStartThumbTop = tonumber(pnlScrollThumb.Top) or 0
    emurpm.isDraggingScroll  = true
    if emurpm.scrollDragTimer then
      emurpm.scrollDragTimer.Enabled = true
    end
  end

  -- 扩展数值类型区（运行中即时注册，自动指针模式同步刷新）
  local function onExtendedTypeClick(typeName)
    if emurpm.isBuildingForm or emurpm.isPopulatingForm then return end
    if emurpm.formSource == "manual" then emurpm.markManualDirty() end
    if emurpm.isActive then
      emurpm.syncCustomTypes(true)
    end
    local affectsPtrMode = (typeName == "4 Byte Big Endian"
                         or typeName == "Float Big Endian"
                         or typeName == "Double Big Endian")
    if affectsPtrMode and emurpm.userPtrMode == "auto" then
      if emurpm.isActive then
        emurpm.applyLivePtrMode()
      elseif emurpm.refreshResolvedLabels then
        emurpm.refreshResolvedLabels()
      end
    end
  end

  local lblExtTypes = createLabel(frmEmuMemory)
  lblExtTypes.Caption = emurpm.T("lbl_ext_types")
  frmEmuMemory.lblExtTypes = lblExtTypes

  local cbType3B = createCheckBox(frmEmuMemory)
  cbType3B.Caption = "3 Bytes"
  cbType3B.Checked = false
  cbType3B.OnClick = function() onExtendedTypeClick("3 Bytes") end
  frmEmuMemory.cbType3B = cbType3B

  local cbTypeBE2 = createCheckBox(frmEmuMemory)
  cbTypeBE2.Caption = "2 Byte Big Endian"
  cbTypeBE2.Checked = false
  cbTypeBE2.OnClick = function() onExtendedTypeClick("2 Byte Big Endian") end
  frmEmuMemory.cbTypeBE2 = cbTypeBE2

  local cbTypeBE3 = createCheckBox(frmEmuMemory)
  cbTypeBE3.Caption = "3 Byte Big Endian"
  cbTypeBE3.Checked = false
  cbTypeBE3.OnClick = function() onExtendedTypeClick("3 Byte Big Endian") end
  frmEmuMemory.cbTypeBE3 = cbTypeBE3

  local cbTypeBE4 = createCheckBox(frmEmuMemory)
  cbTypeBE4.Caption = "4 Byte Big Endian"
  cbTypeBE4.Checked = false
  cbTypeBE4.OnClick = function() onExtendedTypeClick("4 Byte Big Endian") end
  frmEmuMemory.cbTypeBE4 = cbTypeBE4

  local cbTypeFBE = createCheckBox(frmEmuMemory)
  cbTypeFBE.Caption = "Float Big Endian"
  cbTypeFBE.Checked = false
  cbTypeFBE.OnClick = function() onExtendedTypeClick("Float Big Endian") end
  frmEmuMemory.cbTypeFBE = cbTypeFBE

  local cbTypeDBE = createCheckBox(frmEmuMemory)
  cbTypeDBE.Caption = "Double Big Endian"
  cbTypeDBE.Checked = false
  cbTypeDBE.OnClick = function() onExtendedTypeClick("Double Big Endian") end
  frmEmuMemory.cbTypeDBE = cbTypeDBE

  -- 扫描选项与显式 32 位指针模式下拉框
  local cbNoFastScan = createCheckBox(frmEmuMemory)
  cbNoFastScan.Caption = emurpm.T("cb_no_fastscan")
  cbNoFastScan.Checked = false
  cbNoFastScan.OnClick = function()
    if emurpm.isBuildingForm or emurpm.isPopulatingForm then return end
    if emurpm.formSource == "manual" then emurpm.markManualDirty() end
    if emurpm.isActive then
      local noFast = cbNoFastScan.Checked
      if emurpm.fastScanGuardTimer then emurpm.fastScanGuardTimer.Enabled = noFast end
      emurpm.setFastScanState(noFast)
      emurpm.updateStatusUI()
    end
  end
  frmEmuMemory.cbNoFastScan = cbNoFastScan

  local cbExtAllScan = createCheckBox(frmEmuMemory)
  cbExtAllScan.Caption = emurpm.T("cb_ext_all_scan")
  cbExtAllScan.Checked = false
  cbExtAllScan.OnClick = function()
    if emurpm.isBuildingForm then return end
    emurpm.settings.Value["ext_all_scan"] = cbExtAllScan.Checked and "1" or "0"
    if emurpm.isActive and emurpm.setAllScanExtState then
      local updated = emurpm.setAllScanExtState(cbExtAllScan.Checked)
      if not updated then
        emurpm.showTempStatusFeedback(emurpm.T("status_allscan_fail"), 0x0000CC)
      end
    end
  end
  frmEmuMemory.cbExtAllScan = cbExtAllScan

  local cbAuto = createCheckBox(frmEmuMemory)
  cbAuto.Caption = emurpm.T("cb_auto_activate")
  cbAuto.OnClick = function()
    if not emurpm.isBuildingForm then
      emurpm.settings.Value["autoactivate"] = cbAuto.Checked and "1" or "0"
    end
  end
  frmEmuMemory.cbAutoActivate = cbAuto

  local lblVMod = createLabel(frmEmuMemory)
  lblVMod.Caption = emurpm.T("lbl_vmod")
  frmEmuMemory.lblVMod = lblVMod

  local cbVModMain = createCheckBox(frmEmuMemory)
  cbVModMain.Caption = "Main"
  cbVModMain.Checked = true
  frmEmuMemory.cbVModMain = cbVModMain

  local cbVModHeap = createCheckBox(frmEmuMemory)
  cbVModHeap.Caption = "Heap"
  cbVModHeap.Checked = false
  frmEmuMemory.cbVModHeap = cbVModHeap

  local cbVModAlias = createCheckBox(frmEmuMemory)
  cbVModAlias.Caption = "Alias"
  cbVModAlias.Checked = false
  frmEmuMemory.cbVModAlias = cbVModAlias

  local cbVModSubSdk = createCheckBox(frmEmuMemory)
  cbVModSubSdk.Caption = "SubSdk"
  cbVModSubSdk.Checked = false
  frmEmuMemory.cbVModSubSdk = cbVModSubSdk

  local cbVModSdk = createCheckBox(frmEmuMemory)
  cbVModSdk.Caption = "Sdk"
  cbVModSdk.Checked = false
  frmEmuMemory.cbVModSdk = cbVModSdk

  local function bindVModToggle(cb, prefKey)
    cb.OnChange = function()
      if emurpm.isBuildingForm or emurpm.isPopulatingForm then return end
      emurpm.settings.Value[prefKey] = cb.Checked and "1" or "0"
      if emurpm.isActive and emurpm.syncVirtualModules then
        emurpm.syncVirtualModules()
        emurpm.refreshCEViews()
      end
    end
  end
  bindVModToggle(cbVModMain,   "vmod_main")
  bindVModToggle(cbVModHeap,   "vmod_heap")
  bindVModToggle(cbVModAlias,  "vmod_alias")
  bindVModToggle(cbVModSubSdk, "vmod_subsdk")
  bindVModToggle(cbVModSdk,    "vmod_sdk")

  local lblPtrMode = createLabel(frmEmuMemory)
  lblPtrMode.Caption = emurpm.T("lbl_ptr_mode")
  frmEmuMemory.lblPtrMode = lblPtrMode

  local cbPtrMode = createComboBox(frmEmuMemory)
  pcall(function() cbPtrMode.Style = "csDropDownList" end)
  cbPtrMode.OnChange = function()
    if emurpm.isBuildingForm or emurpm.isPopulatingForm then return end
    emurpm.userPtrMode = emurpm.indexToPtrMode(cbPtrMode.ItemIndex)
    if emurpm.formSource == "manual" then emurpm.markManualDirty() end
    if emurpm.isActive then
      emurpm.applyLivePtrMode()
    elseif emurpm.refreshResolvedLabels then
      emurpm.refreshResolvedLabels()
    end
  end
  frmEmuMemory.cbPtrMode = cbPtrMode
  emurpm.updatePtrModeComboDisplay()

  local btnSave = createButton(frmEmuMemory)
  btnSave.Caption = emurpm.T("btn_save")
  frmEmuMemory.btnSave = btnSave

  local btnApply = createButton(frmEmuMemory)
  btnApply.Caption = emurpm.T("btn_apply")
  btnApply.Default = true
  frmEmuMemory.btnApply = btnApply

  local btnRestore = createButton(frmEmuMemory)
  btnRestore.Caption = emurpm.T("btn_restore")
  frmEmuMemory.btnRestore = btnRestore

  local btnClose = createButton(frmEmuMemory)
  btnClose.Caption = emurpm.T("btn_close")
  btnClose.Cancel = true
  frmEmuMemory.btnClose = btnClose

  btnAutoAddr.OnClick = function()
    if emurpm.runAutoAddressPreview then
      emurpm.runAutoAddressPreview()
    end
  end

  btnPreset.OnClick = function()
    local highestGlobal = emurpm.detectHighestGlobalSlot()
    if highestGlobal > emurpm.MAX_REGIONS then
      emurpm.setRegionCapacity(highestGlobal, true)
    end
    local prevPop = emurpm.isPopulatingForm
    emurpm.isPopulatingForm = true
    for i = 1, emurpm.MAX_REGIONS do
      local grp = frmEmuMemory.groups[i]
      local wasChecked = grp.cbEnable.Checked

      if emurpm.isTextEmpty(grp.edtAddress.Text)  then grp.edtAddress.Text  = string.format("EmuBase%d", i) end
      if emurpm.isTextEmpty(grp.edtVirtual0.Text) then grp.edtVirtual0.Text = string.format("EmuAddr%d", i) end
      if emurpm.isTextEmpty(grp.edtMemsize.Text)  then grp.edtMemsize.Text  = string.format("EmuSize%d", i) end
      if emurpm.isTextEmpty(grp.edtNote.Text)     then grp.edtNote.Text     = string.format("EmuNote%d", i) end

      emurpm.syncGroupCheckboxState(i)
      grp.cbEnable.Checked = wasChecked
    end
    emurpm.isPopulatingForm = prevPop
    emurpm.markManualTextDirty()
    if frmEmuMemory.relayout then frmEmuMemory.relayout() end
    if emurpm.refreshResolvedLabels then emurpm.refreshResolvedLabels() end
  end

  btnClear.OnClick = function()
    emurpm.clearAll()
    emurpm.adapterEnableOverrides = {}
    emurpm.adapterSlotKeys = {}
    emurpm.adapterStatusTip = ""
    emurpm.previewBackup = nil
    emurpm.formSource = "manual"
    emurpm.markManualTextDirty()
  end

  btnSave.OnClick = function()
    if emurpm.handleManualSaveClick then
      emurpm.handleManualSaveClick()
    end
  end

  btnApply.OnClick = function(self)
    if emurpm.handleFormApplyClick then
      emurpm.handleFormApplyClick(self)
    end
  end

  btnRestore.OnClick = function()
    if emurpm.restoreNativeMode then
      emurpm.restoreNativeMode(false)
    end
  end

  btnClose.OnClick = function()
    emurpm.isDraggingScroll = false
    emurpm.saveWindowSize()
    emurpm.resumePreviewPausedAdapter()
    frmEmuMemory.hide()
  end

  local isRelayouting = false
  local function relayout()
    if isRelayouting or not frmEmuMemory then return end
    isRelayouting = true

    local W = frmEmuMemory.ClientWidth or frmEmuMemory.Width
    local H = frmEmuMemory.ClientHeight or frmEmuMemory.Height

    local pad = math.max(6, math.floor(8 * dpiScale))
    local sampleEdtH = frmEmuMemory.groups[1].edtAddress.Height
    if not sampleEdtH or sampleEdtH < 18 then sampleEdtH = math.floor(22 * dpiScale) end
    local sampleLblH = lblGroup.Height
    if not sampleLblH or sampleLblH < 12 then sampleLblH = math.floor(15 * dpiScale) end

    local maxGrpIdx = math.min(#frmEmuMemory.groups, emurpm.MAX_REGIONS)
    local sampleCbW = frmEmuMemory.groups[maxGrpIdx].cbEnable.Width
    if not sampleCbW or sampleCbW < 60 then sampleCbW = math.floor(86 * dpiScale) end
    local labelColW = math.max(sampleCbW + pad, math.floor(94 * dpiScale))

    local topBtnH      = math.max(sampleEdtH + 2, math.floor(24 * dpiScale))
    local topGap       = math.floor(8 * dpiScale)
    local btnClearW    = math.max(math.floor(86 * dpiScale),  sampleLblH * 5)
    local btnPresetW   = math.max(math.floor(110 * dpiScale), sampleLblH * 6)
    local btnAutoAddrW = math.max(math.floor(100 * dpiScale), sampleLblH * 6)

    btnClear.Width  = btnClearW;  btnClear.Height  = topBtnH
    btnClear.Left   = W - pad - btnClearW
    btnClear.Top    = pad

    btnPreset.Width = btnPresetW; btnPreset.Height = topBtnH
    btnPreset.Left  = btnClear.Left - topGap - btnPresetW
    btnPreset.Top   = pad

    btnAutoAddr.Width = btnAutoAddrW; btnAutoAddr.Height = topBtnH
    btnAutoAddr.Left  = btnPreset.Left - topGap - btnAutoAddrW
    btnAutoAddr.Top   = pad

    lblStatus.Left = pad
    lblStatus.Top  = pad + math.max(0, math.floor((topBtnH - sampleLblH) / 2))

    local headerTop  = pad + topBtnH + math.floor(6 * dpiScale)
    local col0X      = pad

    -- 底部操作按钮行
    local cbH = cbAuto.Height
    if not cbH or cbH < 16 then cbH = sampleEdtH end
    local comboH = cbPtrMode.Height
    if not comboH or comboH < sampleEdtH then comboH = sampleEdtH end
    local optRowH = math.max(cbH, comboH)
    local btnH = math.max(sampleEdtH + math.floor(4 * dpiScale), math.floor(28 * dpiScale))
    local btnGap = math.floor(8 * dpiScale)
    local btnSaveW    = math.max(math.floor(96 * dpiScale),  sampleLblH * 5)
    local btnApplyW   = math.max(math.floor(96 * dpiScale),  sampleLblH * 5)
    local btnRestoreW = math.max(math.floor(124 * dpiScale), sampleLblH * 7)
    local btnCloseW   = math.max(math.floor(88 * dpiScale),  sampleLblH * 5)

    local btnTop = H - pad - btnH
    btnClose.Width  = btnCloseW;   btnClose.Height  = btnH
    btnClose.Left   = W - pad - btnCloseW
    btnClose.Top    = btnTop

    btnRestore.Width  = btnRestoreW; btnRestore.Height = btnH
    btnRestore.Left   = btnClose.Left - btnGap - btnRestoreW
    btnRestore.Top    = btnTop

    btnApply.Width  = btnApplyW;   btnApply.Height  = btnH
    btnApply.Left   = btnRestore.Left - btnGap - btnApplyW
    btnApply.Top    = btnTop

    btnSave.Width   = btnSaveW;    btnSave.Height   = btnH
    btnSave.Left    = btnApply.Left - btnGap - btnSaveW
    btnSave.Top     = btnTop

    -- 底部第 2 区域：流式排布 [32位指针模式下拉框]、[禁用快速扫描]、[All扩展]、[附加自动应用]
    local rightEdge = W - pad
    local rowVGap   = math.floor(4 * dpiScale)
    local optGapX   = math.floor(20 * dpiScale)

    local wFast     = (cbNoFastScan.Width and cbNoFastScan.Width > 80) and cbNoFastScan.Width or math.floor(260 * dpiScale)
    local wAuto     = (cbAuto.Width and cbAuto.Width > 80) and cbAuto.Width or math.floor(230 * dpiScale)
    local wPtrLbl   = (lblPtrMode.Width and lblPtrMode.Width > 40) and lblPtrMode.Width or math.floor(130 * dpiScale)
    local wPtrCombo = math.max(math.floor(170 * dpiScale), sampleLblH * 11)
    cbPtrMode.Width = wPtrCombo
    local ptrGap    = math.floor(6 * dpiScale)
    local wPtrGroup = wPtrLbl + ptrGap + wPtrCombo
    local wExtAll   = (cbExtAllScan.Width and cbExtAllScan.Width > 80) and cbExtAllScan.Width or math.floor(210 * dpiScale)

    local optUnits = {
      { kind = "ptr", w = wPtrGroup },
      { kind = "cb",  ctrl = cbNoFastScan, w = wFast },
      { kind = "cb",  ctrl = cbExtAllScan, w = wExtAll },
      { kind = "cb",  ctrl = cbAuto,       w = wAuto }
    }
    local optLines = { {} }
    local curX = col0X
    for _, u in ipairs(optUnits) do
      if #optLines[#optLines] > 0 and (curX + u.w > rightEdge) then
        optLines[#optLines + 1] = {}
        curX = col0X
      end
      u.x = curX
      optLines[#optLines][#optLines[#optLines] + 1] = u
      curX = curX + u.w + optGapX
    end

    local optTotalH = (#optLines * optRowH) + ((#optLines - 1) * rowVGap)
    local showVMod  = emurpm.shouldShowVirtualModuleBar and emurpm.shouldShowVirtualModuleBar() or false
    local optStartTop
    if showVMod then
      local vmodTitleW = (lblVMod.Width and lblVMod.Width > 40) and lblVMod.Width or math.floor(170 * dpiScale)
      local vmodStartX = col0X + vmodTitleW + math.floor(6 * dpiScale)
      local vmodGap    = math.floor(14 * dpiScale)
      local vmodItems  = {
        { ctrl = cbVModMain,   fallbackW = math.floor(56 * dpiScale) },
        { ctrl = cbVModHeap,   fallbackW = math.floor(56 * dpiScale) },
        { ctrl = cbVModAlias,  fallbackW = math.floor(56 * dpiScale) },
        { ctrl = cbVModSubSdk, fallbackW = math.floor(68 * dpiScale) },
        { ctrl = cbVModSdk,    fallbackW = math.floor(48 * dpiScale) }
      }
      local vmodLines = { {} }
      local vxX = vmodStartX
      for _, it in ipairs(vmodItems) do
        local cw = (it.ctrl.Width and it.ctrl.Width > 30) and it.ctrl.Width or it.fallbackW
        if #vmodLines[#vmodLines] > 0 and (vxX + cw > rightEdge) then
          vmodLines[#vmodLines + 1] = {}
          vxX = vmodStartX
        end
        it.x = vxX
        vmodLines[#vmodLines][#vmodLines[#vmodLines] + 1] = it
        vxX = vxX + cw + vmodGap
      end
      local vmodTotalH = (#vmodLines * cbH) + ((#vmodLines - 1) * rowVGap)
      local vmodTop    = btnTop - math.floor(6 * dpiScale) - vmodTotalH
      lblVMod.Left    = col0X
      lblVMod.Top     = vmodTop + math.max(0, math.floor((cbH - sampleLblH) / 2))
      lblVMod.Visible = true
      for lineIdx, lineItems in ipairs(vmodLines) do
        local yTop = vmodTop + (lineIdx - 1) * (cbH + rowVGap)
        for _, it in ipairs(lineItems) do
          it.ctrl.Left    = it.x
          it.ctrl.Top     = yTop
          it.ctrl.Visible = true
        end
      end
      optStartTop = vmodTop - math.floor(5 * dpiScale) - optTotalH
    else
      lblVMod.Visible      = false
      cbVModMain.Visible   = false
      cbVModHeap.Visible   = false
      cbVModAlias.Visible  = false
      cbVModSubSdk.Visible = false
      cbVModSdk.Visible    = false
      optStartTop = btnTop - math.floor(6 * dpiScale) - optTotalH
    end
    frmEmuMemory._vmodBarShown = showVMod

    for lineIdx, lineItems in ipairs(optLines) do
      local yTop = optStartTop + (lineIdx - 1) * (optRowH + rowVGap)
      for _, u in ipairs(lineItems) do
        if u.kind == "cb" then
          u.ctrl.Left = u.x
          u.ctrl.Top  = yTop + math.max(0, math.floor((optRowH - cbH) / 2))
        else
          lblPtrMode.Left = u.x
          lblPtrMode.Top  = yTop + math.max(0, math.floor((optRowH - sampleLblH) / 2))
          cbPtrMode.Left  = u.x + wPtrLbl + ptrGap
          cbPtrMode.Top   = yTop + math.max(0, math.floor((optRowH - comboH) / 2))
        end
      end
    end

    -- 底部第 3 区域：6 个完整名称扩展数值类型（宽屏单行舒展，窄屏流式自动折行）
    local extTitleW = (lblExtTypes.Width and lblExtTypes.Width > 40) and lblExtTypes.Width or math.floor(125 * dpiScale)
    local extStartX = col0X + extTitleW + math.floor(6 * dpiScale)
    local itemGap   = math.floor(14 * dpiScale)

    local extItems = {
      { ctrl = cbType3B,  fallbackW = math.floor(72 * dpiScale)  },
      { ctrl = cbTypeBE2, fallbackW = math.floor(136 * dpiScale) },
      { ctrl = cbTypeBE3, fallbackW = math.floor(136 * dpiScale) },
      { ctrl = cbTypeBE4, fallbackW = math.floor(136 * dpiScale) },
      { ctrl = cbTypeFBE, fallbackW = math.floor(128 * dpiScale) },
      { ctrl = cbTypeDBE, fallbackW = math.floor(138 * dpiScale) }
    }
    local extLines = { {} }
    local exX = extStartX
    for _, it in ipairs(extItems) do
      local cw = (it.ctrl.Width and it.ctrl.Width > 30) and it.ctrl.Width or it.fallbackW
      if #extLines[#extLines] > 0 and (exX + cw > rightEdge) then
        extLines[#extLines + 1] = {}
        exX = extStartX
      end
      it.x = exX
      extLines[#extLines][#extLines[#extLines] + 1] = it
      exX = exX + cw + itemGap
    end

    local extTotalH = (#extLines * cbH) + ((#extLines - 1) * rowVGap)
    local extTop    = optStartTop - math.floor(5 * dpiScale) - extTotalH
    lblExtTypes.Left = col0X
    lblExtTypes.Top  = extTop + math.max(0, math.floor((cbH - sampleLblH) / 2))

    for lineIdx, lineItems in ipairs(extLines) do
      local yTop = extTop + (lineIdx - 1) * (cbH + rowVGap)
      for _, it in ipairs(lineItems) do
        it.ctrl.Left = it.x
        it.ctrl.Top  = yTop
      end
    end

    local rowsStartTop = headerTop + sampleLblH + math.floor(4 * dpiScale)
    local minRowStep   = sampleEdtH + sampleLblH + 3
    local availRowsH   = math.max(minRowStep, extTop - rowsStartTop - math.floor(4 * dpiScale))
    local visRows      = math.max(1, math.min(emurpm.VISIBLE_ROWS, math.floor(availRowsH / minRowStep)))
    emurpm.currentVisibleRows = visRows
    local title = (emurpm.MAX_REGIONS > visRows)
      and emurpm.T("form_title_n", emurpm.MAX_REGIONS)
      or emurpm.T("form_title_12")
    if frmEmuMemory.Caption ~= title then frmEmuMemory.Caption = title end

    local needScroll = (emurpm.MAX_REGIONS > visRows)
    local maxOffset  = math.max(0, emurpm.MAX_REGIONS - visRows)
    if emurpm.scrollOffset > maxOffset then emurpm.scrollOffset = maxOffset end
    if emurpm.scrollOffset < 0 then emurpm.scrollOffset = 0 end
    local rowStep = availRowsH / visRows

    local clearBtnW  = math.max(sampleEdtH, math.floor(24 * dpiScale))
    local smallGap   = math.floor(6 * dpiScale)
    local scrollBarW = needScroll and math.max(18, math.floor(20 * dpiScale)) or 0
    local scrollGap  = needScroll and smallGap or 0

    local availW = math.max(
      math.floor(400 * dpiScale),
      W - labelColW - clearBtnW - scrollBarW - scrollGap - pad * 5 - smallGap
    )
    local col1W = math.floor(availW * 0.27)
    local col2W = math.floor(availW * 0.24)
    local col3W = math.floor(availW * 0.24)
    local col4W = availW - col1W - col2W - col3W

    local col1X      = col0X + labelColW
    local col2X      = col1X + col1W + pad
    local col3X      = col2X + col2W + pad
    local col4X      = col3X + col3W + pad
    local colClearX  = col4X + col4W + smallGap
    local colScrollX = colClearX + clearBtnW + smallGap

    lblGroup.Left = col0X; lblGroup.Top = headerTop
    lblBase.Left  = col1X; lblBase.Top  = headerTop
    lblVirt.Left  = col2X; lblVirt.Top  = headerTop
    lblSize.Left  = col3X; lblSize.Top  = headerTop
    lblNote.Left  = col4X; lblNote.Top  = headerTop

    -- 中部映射区与自绘滚动条
    local valGap   = 1
    local firstVis = emurpm.scrollOffset + 1
    local lastVis  = emurpm.scrollOffset + visRows

    for i = 1, #frmEmuMemory.groups do
      local grp = frmEmuMemory.groups[i]
      if i <= emurpm.MAX_REGIONS and i >= firstVis and i <= lastVis then
        local visIdx = i - firstVis + 1
        local rTop   = rowsStartTop + math.floor((visIdx - 1) * rowStep)
        local valTop = rTop + sampleEdtH + valGap

        grp.cbEnable.Left = col0X
        grp.cbEnable.Top  = rTop + math.max(0, math.floor((sampleEdtH - sampleLblH) / 2))

        grp.edtAddress.Left  = col1X; grp.edtAddress.Top  = rTop; grp.edtAddress.Width  = col1W
        grp.edtVirtual0.Left = col2X; grp.edtVirtual0.Top = rTop; grp.edtVirtual0.Width = col2W
        grp.edtMemsize.Left  = col3X; grp.edtMemsize.Top  = rTop; grp.edtMemsize.Width  = col3W
        grp.edtNote.Left     = col4X; grp.edtNote.Top     = rTop; grp.edtNote.Width     = col4W

        grp.btnRowClear.Left   = colClearX
        grp.btnRowClear.Top    = rTop
        grp.btnRowClear.Width  = clearBtnW
        grp.btnRowClear.Height = sampleEdtH

        grp.lblBaseVal.Left = col1X + 2; grp.lblBaseVal.Top = valTop
        grp.lblVirtVal.Left = col2X + 2; grp.lblVirtVal.Top = valTop
        grp.lblSizeVal.Left = col3X + 2; grp.lblSizeVal.Top = valTop
        grp.lblNoteVal.Left = col4X + 2; grp.lblNoteVal.Top = valTop

        grp.cbEnable.Visible    = true
        grp.edtAddress.Visible  = true
        grp.edtVirtual0.Visible = true
        grp.edtMemsize.Visible  = true
        grp.edtNote.Visible     = true
        grp.btnRowClear.Visible = true
        grp.lblBaseVal.Visible  = true
        grp.lblVirtVal.Visible  = true
        grp.lblSizeVal.Visible  = true
        grp.lblNoteVal.Visible  = true
      else
        grp.cbEnable.Visible    = false
        grp.edtAddress.Visible  = false
        grp.edtVirtual0.Visible = false
        grp.edtMemsize.Visible  = false
        grp.edtNote.Visible     = false
        grp.btnRowClear.Visible = false
        grp.lblBaseVal.Visible  = false
        grp.lblVirtVal.Visible  = false
        grp.lblSizeVal.Visible  = false
        grp.lblNoteVal.Visible  = false
      end
    end

    if needScroll then
      local sbTop       = rowsStartTop
      local lastSlotTop = rowsStartTop + math.floor((visRows - 1) * rowStep)
      local sbBottom    = lastSlotTop + sampleEdtH + sampleLblH + 2
      local sbTotalH    = math.max(80, sbBottom - sbTop)
      local arrowH      = math.min(scrollBarW, math.floor(sbTotalH * 0.14))

      btnScrollUp.Left    = colScrollX
      btnScrollUp.Top     = sbTop
      btnScrollUp.Width   = scrollBarW
      btnScrollUp.Height  = arrowH
      btnScrollUp.Enabled = (emurpm.scrollOffset > 0)
      btnScrollUp.Visible = true

      btnScrollDown.Left    = colScrollX
      btnScrollDown.Top     = sbTop + sbTotalH - arrowH
      btnScrollDown.Width   = scrollBarW
      btnScrollDown.Height  = arrowH
      btnScrollDown.Enabled = (emurpm.scrollOffset < maxOffset)
      btnScrollDown.Visible = true

      local trackTop = sbTop + arrowH + 1
      local trackH   = math.max(24, sbTotalH - arrowH * 2 - 2)
      pnlScrollTrack.Left    = colScrollX
      pnlScrollTrack.Top     = trackTop
      pnlScrollTrack.Width   = scrollBarW
      pnlScrollTrack.Height  = trackH
      pnlScrollTrack.Visible = true

      local thumbH = math.max(math.floor(18 * dpiScale), math.floor(trackH * (visRows / emurpm.MAX_REGIONS)))
      if thumbH > trackH then thumbH = trackH end
      local maxThumbTravel = math.max(0, trackH - thumbH)
      local thumbTop = (maxOffset > 0) and math.floor((emurpm.scrollOffset / maxOffset) * maxThumbTravel + 0.5) or 0

      pnlScrollThumb.Left    = 1
      pnlScrollThumb.Top     = thumbTop
      pnlScrollThumb.Width   = math.max(8, scrollBarW - 2)
      pnlScrollThumb.Height  = thumbH
      pnlScrollThumb.Visible = true

      emurpm.maxThumbTravel = maxThumbTravel
    else
      btnScrollUp.Visible    = false
      btnScrollDown.Visible  = false
      pnlScrollTrack.Visible = false
      emurpm.maxThumbTravel = 0
    end

    isRelayouting = false
  end

  frmEmuMemory.relayout = relayout
  frmEmuMemory.OnResize = relayout
  frmEmuMemory.OnShow = function()
    emurpm.applySavedWindowSize()
    if emurpm.applyUITranslations then emurpm.applyUITranslations() end
    relayout()
    emurpm.syncAllCheckboxStates()
    if emurpm.refreshResolvedLabels then emurpm.refreshResolvedLabels() end
    if emurpm.updateStatusUI then emurpm.updateStatusUI() end
  end

  relayout()
  emurpm.isBuildingForm = false
end

emurpm.scrollDragTimer = createTimer(MainFormRef, false)
emurpm.scrollDragTimer.Interval = 25
emurpm.scrollDragTimer.OnTimer = function(timer)
  if (not emurpm.isDraggingScroll) or (not frmEmuMemory) or (not frmEmuMemory.Visible) then
    emurpm.isDraggingScroll = false
    timer.Enabled = false
    return
  end
  local lmbDown = isKeyPressed and isKeyPressed(1)
  if not lmbDown then
    emurpm.isDraggingScroll = false
    timer.Enabled = false
    return
  end
  local visRows   = tonumber(emurpm.currentVisibleRows) or emurpm.VISIBLE_ROWS
  local maxOffset = math.max(0, (tonumber(emurpm.MAX_REGIONS) or 12) - visRows)
  local maxTravel = tonumber(emurpm.maxThumbTravel) or 0
  if maxOffset <= 0 or maxTravel <= 0 then return end

  local _, curY = getMousePos()
  curY = tonumber(curY)
  if not curY then return end
  local newThumbTop = (tonumber(emurpm.dragStartThumbTop) or 0) + (curY - (tonumber(emurpm.dragStartMouseY) or 0))
  local ratio = math.max(0, math.min(1, newThumbTop / maxTravel))
  local targetOffset = math.floor(ratio * maxOffset + 0.5)
  emurpm.setScrollOffset(targetOffset)
end

-- ==================== 4. 三态状态栏、按进程注册表方案与适配器交互 ====================
function emurpm.getCurrentProcessKey()
  local pid = getOpenedProcessID()
  if not pid or pid == 0 then return "" end
  local name = ""
  if type(process) == "string" and process ~= "" then
    name = process
  else
    pcall(function()
      local mods = enumModules()
      if mods and mods[1] and mods[1].Name then
        name = mods[1].Name
      end
    end)
  end
  name = name:match("([^\\/]+)$") or name
  return (name:lower():gsub("[^%w%._%-]", "_"))
end

function emurpm.getManualProfileSettings(procKey)
  if not procKey or procKey == "" then return nil end
  return getSettings("emurpm\\manual\\" .. procKey)
end

function emurpm.hasSavedManualProfile(procKey)
  local st = emurpm.getManualProfileSettings(procKey)
  return st ~= nil and st.Value["has_profile"] == "1"
end

function emurpm.updateStatusUI()
  local pid   = getOpenedProcessID() or 0
  local count = (emurpm.isActive and emurpm.activeCount) or 0

  if frmEmuMemory then
    if frmEmuMemory.btnAutoAddr then
      frmEmuMemory.btnAutoAddr.Enabled = (pid ~= 0 and emurpm.matchedAdapter ~= nil)
    end
    if frmEmuMemory.lblStatus then
      local visRows = emurpm.currentVisibleRows or emurpm.VISIBLE_ROWS
      local capTip  = (emurpm.MAX_REGIONS > visRows) and emurpm.T("status_cap_tip", emurpm.MAX_REGIONS) or ""
      local adTip   = (type(emurpm.adapterStatusTip) == "string") and emurpm.adapterStatusTip or ""

      if emurpm.isActive and count > 0 then
        if emurpm.runMode == "adapter_active" and emurpm.activeAdapter then
          frmEmuMemory.lblStatus.Caption = emurpm.T("status_adapter_active", emurpm.activeAdapter.name, count, capTip, adTip)
          frmEmuMemory.lblStatus.Font.Color = 0x1B7F2A
        elseif emurpm.runMode == "adapter_manual" and emurpm.matchedAdapter then
          frmEmuMemory.lblStatus.Caption = emurpm.T("status_adapter_manual", emurpm.matchedAdapter.name, count, capTip, adTip)
          frmEmuMemory.lblStatus.Font.Color = 0x0066AA
        else
          frmEmuMemory.lblStatus.Caption = emurpm.T("status_manual_active", count, capTip, "")
          frmEmuMemory.lblStatus.Font.Color = 0x1B7F2A
        end
      elseif emurpm.runMode == "adapter_wait" and emurpm.activeAdapter then
        frmEmuMemory.lblStatus.Caption = emurpm.T("status_adapter_wait", emurpm.activeAdapter.name)
        frmEmuMemory.lblStatus.Font.Color = 0x804000
      else
        frmEmuMemory.lblStatus.Caption = emurpm.T("status_native")
        frmEmuMemory.lblStatus.Font.Color = 0x555555
      end
    end
    local showVMod = emurpm.shouldShowVirtualModuleBar and emurpm.shouldShowVirtualModuleBar() or false
    if frmEmuMemory._vmodBarShown ~= showVMod and frmEmuMemory.relayout then
      frmEmuMemory.relayout()
    end
  end

  if emurpm.menuItem then
    emurpm.menuItem.Caption = emurpm.T("menu_root")
  end

  if emurpm.miApply then
    if pid == 0 then
      emurpm.miApply.Caption = emurpm.T("menu_apply_no_proc")
    elseif emurpm.isActive and count > 0 then
      if emurpm.runMode == "adapter_active" and emurpm.activeAdapter then
        emurpm.miApply.Caption = emurpm.T("menu_apply_adapter_active", emurpm.activeAdapter.name, count)
      elseif emurpm.runMode == "adapter_manual" and emurpm.matchedAdapter then
        emurpm.miApply.Caption = emurpm.T("menu_apply_adapter_manual", emurpm.matchedAdapter.name, count)
      else
        emurpm.miApply.Caption = emurpm.T("menu_apply_manual_active", count)
      end
    elseif emurpm.runMode == "adapter_wait" and emurpm.activeAdapter then
      emurpm.miApply.Caption = emurpm.T("menu_apply_adapter_wait", emurpm.activeAdapter.name)
    elseif emurpm.matchedAdapter then
      emurpm.miApply.Caption = emurpm.T("menu_apply_adapter_ready", emurpm.matchedAdapter.name)
    else
      if emurpm.hasSavedManualProfile(emurpm.currentProcKey) or emurpm.formHasAnyRow() then
        emurpm.miApply.Caption = emurpm.T("menu_apply_manual_ready")
      else
        emurpm.miApply.Caption = emurpm.T("menu_apply_need_manual")
      end
    end
  end

  if emurpm.miAbout then
    emurpm.miAbout.Caption = emurpm.hasUpdateAvailable and emurpm.T("menu_about_new") or emurpm.T("menu_about")
  end
end

function emurpm.saveGlobalPrefs()
  if frmEmuMemory and frmEmuMemory.cbAutoActivate then
    emurpm.settings.Value["autoactivate"] = frmEmuMemory.cbAutoActivate.Checked and "1" or "0"
  end
  if frmEmuMemory and frmEmuMemory.cbExtAllScan then
    emurpm.settings.Value["ext_all_scan"] = frmEmuMemory.cbExtAllScan.Checked and "1" or "0"
  end
  if frmEmuMemory and frmEmuMemory.cbVModMain then
    emurpm.settings.Value["vmod_main"] = frmEmuMemory.cbVModMain.Checked and "1" or "0"
  end
  if frmEmuMemory and frmEmuMemory.cbVModHeap then
    emurpm.settings.Value["vmod_heap"] = frmEmuMemory.cbVModHeap.Checked and "1" or "0"
  end
  if frmEmuMemory and frmEmuMemory.cbVModAlias then
    emurpm.settings.Value["vmod_alias"] = frmEmuMemory.cbVModAlias.Checked and "1" or "0"
  end
  if frmEmuMemory and frmEmuMemory.cbVModSubSdk then
    emurpm.settings.Value["vmod_subsdk"] = frmEmuMemory.cbVModSubSdk.Checked and "1" or "0"
  end
  if frmEmuMemory and frmEmuMemory.cbVModSdk then
    emurpm.settings.Value["vmod_sdk"] = frmEmuMemory.cbVModSdk.Checked and "1" or "0"
  end
  emurpm.settings.Value["language"] = tostring(emurpm.langSetting or "auto")
  emurpm.saveWindowSize()
end

function emurpm.loadGlobalPrefs()
  emurpm.langSetting = emurpm.settings.Value["language"]
  if (not emurpm.langSetting) or emurpm.langSetting == "" then
    emurpm.langSetting = "auto"
  end
  emurpm.resolveActiveLang()

  if frmEmuMemory and frmEmuMemory.cbAutoActivate then
    local prevBuild = emurpm.isBuildingForm
    emurpm.isBuildingForm = true
    frmEmuMemory.cbAutoActivate.Checked = (emurpm.settings.Value["autoactivate"] == "1")
    if frmEmuMemory.cbExtAllScan then
      frmEmuMemory.cbExtAllScan.Checked = (emurpm.settings.Value["ext_all_scan"] == "1")
    end
    local function readDefaultOn(key, defaultOn)
      local v = emurpm.settings.Value[key]
      if v == nil or v == "" then return defaultOn end
      return v ~= "0"
    end
    if frmEmuMemory.cbVModMain   then frmEmuMemory.cbVModMain.Checked   = readDefaultOn("vmod_main", true)   end
    if frmEmuMemory.cbVModHeap   then frmEmuMemory.cbVModHeap.Checked   = readDefaultOn("vmod_heap", false)  end
    if frmEmuMemory.cbVModAlias  then frmEmuMemory.cbVModAlias.Checked  = readDefaultOn("vmod_alias", false) end
    if frmEmuMemory.cbVModSubSdk then frmEmuMemory.cbVModSubSdk.Checked = readDefaultOn("vmod_subsdk", false) end
    if frmEmuMemory.cbVModSdk    then frmEmuMemory.cbVModSdk.Checked    = readDefaultOn("vmod_sdk", false)    end
    emurpm.isBuildingForm = prevBuild
  end
  emurpm.applySavedWindowSize()
end

function emurpm.saveManualProfile(procKey)
  if (not frmEmuMemory) or (not procKey) or procKey == "" then return false end
  local st = emurpm.getManualProfileSettings(procKey)
  if not st then return false end

  emurpm.syncAllCheckboxStates()
  st.Value["has_profile"] = "1"
  st.Value["max_regions"] = tostring(emurpm.MAX_REGIONS)
  for i = 1, emurpm.MAX_REGIONS do
    local grp = frmEmuMemory.groups[i]
    local suffix = (i == 1) and "" or tostring(i)
    st.Value["enabled" .. suffix]     = grp.cbEnable.Checked and "1" or "0"
    st.Value["baseaddress" .. suffix] = grp.edtAddress.Text
    st.Value["virtual0" .. suffix]    = grp.edtVirtual0.Text
    st.Value["memorysize" .. suffix]  = grp.edtMemsize.Text
    st.Value["note" .. suffix]        = grp.edtNote.Text
  end
  st.Value["type_3b"]    = (frmEmuMemory.cbType3B  and frmEmuMemory.cbType3B.Checked)  and "1" or "0"
  st.Value["type_be2"]   = (frmEmuMemory.cbTypeBE2 and frmEmuMemory.cbTypeBE2.Checked) and "1" or "0"
  st.Value["type_be3"]   = (frmEmuMemory.cbTypeBE3 and frmEmuMemory.cbTypeBE3.Checked) and "1" or "0"
  st.Value["type_be4"]   = (frmEmuMemory.cbTypeBE4 and frmEmuMemory.cbTypeBE4.Checked) and "1" or "0"
  st.Value["type_fbe"]   = (frmEmuMemory.cbTypeFBE and frmEmuMemory.cbTypeFBE.Checked) and "1" or "0"
  st.Value["type_dbe"]   = (frmEmuMemory.cbTypeDBE and frmEmuMemory.cbTypeDBE.Checked) and "1" or "0"
  st.Value["nofastscan"] = (frmEmuMemory.cbNoFastScan and frmEmuMemory.cbNoFastScan.Checked) and "1" or "0"
  st.Value["ptrmode"]    = tostring(emurpm.userPtrMode or "auto")
  return true
end

function emurpm.clearManualProfile(procKey)
  if (not procKey) or procKey == "" then return end
  local st = emurpm.getManualProfileSettings(procKey)
  if not st then return end
  local oldMax = tonumber(st.Value["max_regions"]) or emurpm.DEFAULT_MAX_REGIONS
  if oldMax > emurpm.HARD_MAX_REGIONS then oldMax = emurpm.HARD_MAX_REGIONS end
  st.Value["has_profile"] = "0"
  st.Value["max_regions"] = tostring(emurpm.DEFAULT_MAX_REGIONS)
  st.Value["ptrmode"]     = "auto"
  for i = 1, oldMax do
    local suffix = (i == 1) and "" or tostring(i)
    st.Value["enabled" .. suffix]     = "0"
    st.Value["baseaddress" .. suffix] = ""
    st.Value["virtual0" .. suffix]    = ""
    st.Value["memorysize" .. suffix]  = ""
    st.Value["note" .. suffix]        = ""
  end
end

function emurpm.loadManualProfileToForm(procKey)
  if (not frmEmuMemory) or (not emurpm.hasSavedManualProfile(procKey)) then return false end
  local st = emurpm.getManualProfileSettings(procKey)
  if not st then return false end

  local prevPop = emurpm.isPopulatingForm
  emurpm.isPopulatingForm = true
  emurpm.clearAll()

  local savedMax = tonumber(st.Value["max_regions"]) or emurpm.DEFAULT_MAX_REGIONS
  if savedMax < emurpm.DEFAULT_MAX_REGIONS then savedMax = emurpm.DEFAULT_MAX_REGIONS end
  if savedMax > emurpm.HARD_MAX_REGIONS then savedMax = emurpm.HARD_MAX_REGIONS end

  local effectiveMax = emurpm.DEFAULT_MAX_REGIONS
  if savedMax > emurpm.DEFAULT_MAX_REGIONS then
    for i = emurpm.DEFAULT_MAX_REGIONS + 1, savedMax do
      local b = st.Value["baseaddress" .. i]
      local v = st.Value["virtual0" .. i]
      local s = st.Value["memorysize" .. i]
      local n = st.Value["note" .. i]
      if (b and b ~= "") or (v and v ~= "") or (s and s ~= "") or (n and n ~= "") then
        effectiveMax = i
      end
    end
  end
  emurpm.setRegionCapacity(effectiveMax, true)

  for i = 1, emurpm.MAX_REGIONS do
    local grp = frmEmuMemory.groups[i]
    local suffix = (i == 1) and "" or tostring(i)
    grp.edtAddress.Text  = st.Value["baseaddress" .. suffix] or ""
    grp.edtVirtual0.Text = st.Value["virtual0" .. suffix] or ""
    grp.edtMemsize.Text  = st.Value["memorysize" .. suffix] or ""
    grp.edtNote.Text     = st.Value["note" .. suffix] or ""
    emurpm.syncGroupCheckboxState(i)
    if grp.cbEnable.Enabled then
      grp.cbEnable.Checked = (st.Value["enabled" .. suffix] == "1")
    end
  end

  if frmEmuMemory.cbType3B     then frmEmuMemory.cbType3B.Checked     = (st.Value["type_3b"] == "1")    end
  if frmEmuMemory.cbTypeBE2    then frmEmuMemory.cbTypeBE2.Checked    = (st.Value["type_be2"] == "1")   end
  if frmEmuMemory.cbTypeBE3    then frmEmuMemory.cbTypeBE3.Checked    = (st.Value["type_be3"] == "1")   end
  if frmEmuMemory.cbTypeBE4    then frmEmuMemory.cbTypeBE4.Checked    = (st.Value["type_be4"] == "1")   end
  if frmEmuMemory.cbTypeFBE    then frmEmuMemory.cbTypeFBE.Checked    = (st.Value["type_fbe"] == "1")   end
  if frmEmuMemory.cbTypeDBE    then frmEmuMemory.cbTypeDBE.Checked    = (st.Value["type_dbe"] == "1")   end
  if frmEmuMemory.cbNoFastScan then frmEmuMemory.cbNoFastScan.Checked = (st.Value["nofastscan"] == "1") end

  emurpm.setPtrModeComboSelection(st.Value["ptrmode"] or "auto")

  emurpm.formSource       = "manual"
  emurpm.formDirtyManual  = false
  emurpm.formTextDirty    = false
  emurpm.isPopulatingForm = prevPop

  if frmEmuMemory.relayout then frmEmuMemory.relayout() end
  emurpm.refreshResolvedLabels()
  return true
end

function emurpm.handleManualSaveClick()
  emurpm.saveGlobalPrefs()
  local procKey = emurpm.getCurrentProcessKey()
  emurpm.currentProcKey = procKey
  emurpm.refreshResolvedLabels()
  emurpm.updateStatusUI()

  if emurpm.formUsesAdapterGlobals() then
    emurpm.showTempStatusFeedback(emurpm.T("status_save_dynamic_warn"), 0x0055CC)
  elseif procKey ~= "" then
    if emurpm.formHasAnyRow() then
      emurpm.saveManualProfile(procKey)
      emurpm.showTempStatusFeedback(emurpm.T("status_saved_manual", procKey), 0x1B7F2A)
    else
      emurpm.clearManualProfile(procKey)
      emurpm.showTempStatusFeedback(emurpm.T("status_cleared_manual", procKey), 0x555555)
    end
  end

  emurpm.log(emurpm.T("log_saved_settings"))
end

function emurpm.startAdapter(adapter)
  if not adapter then return end
  if getOpenedProcessID() == 0 then
    emurpm.log(emurpm.T("log_need_process"))
    return
  end

  if emurpm.activeAdapter and emurpm.activeAdapter ~= adapter then
    emurpm.stopActiveAdapter()
  end

  emurpm.activeAdapter   = adapter
  emurpm.formSource      = "adapter"
  emurpm.formDirtyManual = false
  emurpm.formTextDirty   = false
  emurpm.runMode         = "adapter_wait"

  local ok, err = pcall(adapter.start)
  if not ok then
    emurpm.log(emurpm.T("log_adapter_error", adapter.name, tostring(err)))
    emurpm.activeAdapter = nil
    emurpm.runMode       = "idle"
  elseif emurpm.runMode == "adapter_wait" and emurpm.isActive then
    emurpm.onAdapterGameClosed(adapter)
  elseif (not emurpm.isActive) then
    emurpm.runMode = "adapter_wait"
  end

  emurpm.updateStatusUI()
end

function emurpm.resumePreviewPausedAdapter()
  if emurpm.pausedForPreview and emurpm.activeAdapter
     and (emurpm.runMode == "adapter_active" or emurpm.runMode == "adapter_wait") then
    emurpm.pausedForPreview = false
    if emurpm.previewBackup ~= nil then
      local b = emurpm.previewBackup
      emurpm.adapterEnableOverrides = b.overrides
      emurpm.setPtrModeComboSelection(b.userPtr)
    end
    emurpm.previewBackup = nil
    emurpm.log(emurpm.TF("log_adapter_resumed", "[EmuRPM] Resumed background watcher: %s", emurpm.activeAdapter.name))
    emurpm.startAdapter(emurpm.activeAdapter)
  else
    emurpm.pausedForPreview = false
    emurpm.previewBackup = nil
  end
end

function emurpm.runAutoAddressPreview()
  if emurpm.activeAdapter ~= nil and emurpm.previewBackup == nil then
    local ovCopy = {}
    for k, v in pairs(emurpm.adapterEnableOverrides or {}) do
      ovCopy[k] = v
    end
    emurpm.previewBackup = {
      overrides = ovCopy,
      userPtr   = emurpm.userPtrMode
    }
  end
  emurpm.adapterEnableOverrides = {}
  emurpm.adapterSlotKeys = {}
  if getOpenedProcessID() == 0 then
    emurpm.showTempStatusFeedback(emurpm.T("log_need_process"), 0x0055CC)
    return
  end
  if not emurpm.matchedAdapter then
    emurpm.showTempStatusFeedback(emurpm.T("status_autoscan_unavail"), 0x555555)
    return
  end

  if emurpm.activeAdapter ~= nil
     and (emurpm.runMode == "adapter_active" or emurpm.runMode == "adapter_wait") then
    emurpm.pausedForPreview = true
  else
    emurpm.pausedForPreview = false
  end
  emurpm.pauseActiveAdapterTimer()
  local ad = emurpm.matchedAdapter
  local ok, slotCount = pcall(ad.scanOnce, true)
  if not ok then
    emurpm.resumePreviewPausedAdapter()
    emurpm.log(emurpm.T("log_adapter_error", ad.name, tostring(slotCount)))
    emurpm.showTempStatusFeedback(emurpm.T("log_adapter_error", ad.name, tostring(slotCount)), 0x0000CC)
    return
  end

  emurpm.formSource      = "adapter"
  emurpm.formDirtyManual = false
  emurpm.formTextDirty   = false
  if type(slotCount) == "number" and slotCount > 0 then
    emurpm.showTempStatusFeedback(emurpm.T("status_autoscan_ok", ad.name, slotCount), 0x1B7F2A)
  else
    emurpm.showTempStatusFeedback(emurpm.T("status_autoscan_wait", ad.name), 0x804000)
  end
end

function emurpm.handleFormApplyClick(sender)
  emurpm.previewBackup = nil
  local wasPausedForPreview = emurpm.pausedForPreview
  emurpm.pausedForPreview = false
  emurpm.saveGlobalPrefs()
  if getOpenedProcessID() == 0 then
    emurpm.log(emurpm.T("log_need_process"))
    emurpm.showTempStatusFeedback(emurpm.T("log_need_process"), 0x0055CC)
    return
  end

  -- 场景 B：适配器全自动模式，仅区域勾选可保存为稳定指纹覆盖
  if emurpm.matchedAdapter and emurpm.formSource == "adapter" and (not emurpm.formTextDirty) then
    if emurpm.formDirtyManual then
      for i = 1, emurpm.MAX_REGIONS do
        local grp = frmEmuMemory and frmEmuMemory.groups and frmEmuMemory.groups[i]
        local slotKey = emurpm.adapterSlotKeys and emurpm.adapterSlotKeys[i]
        if slotKey and grp and grp.cbEnable and grp.cbEnable.Enabled then
          emurpm.adapterEnableOverrides[slotKey] = grp.cbEnable.Checked
        end
      end
    end
    emurpm.formDirtyManual = false
    if (not wasPausedForPreview) and emurpm.isActive and emurpm.activeAdapter == emurpm.matchedAdapter
       and emurpm.runMode == "adapter_active" then
      emurpm.emuSetAddress(sender, { fromAdapter = emurpm.activeAdapter })
    else
      emurpm.startAdapter(emurpm.matchedAdapter)
    end
    return
  end

  -- 场景 A / 纯手动：暂停后台适配器防覆盖用户改动；按是否仍引用 EmuBase* 区分“[模拟器·手动]”与“[手动配置]”
  emurpm.pauseActiveAdapterTimer()
  local usesAdapter = (emurpm.matchedAdapter ~= nil) and emurpm.formUsesAdapterGlobals()
  if usesAdapter then
    emurpm.runMode = "adapter_manual"
  else
    emurpm.runMode = "manual_active"
    emurpm.forcedPtrMode = nil
  end

  emurpm.emuSetAddress(sender)
  if emurpm.runMode == "manual_active" and (not emurpm.matchedAdapter)
     and emurpm.isActive and emurpm.activeCount > 0 and emurpm.currentProcKey ~= "" then
    emurpm.saveManualProfile(emurpm.currentProcKey)
  end
end

function emurpm.handleApplyMenuClick()
  if getOpenedProcessID() == 0 then
    emurpm.log(emurpm.T("log_need_process"))
    return
  end

  if emurpm.matchedAdapter then
    if emurpm.runMode == "adapter_manual" then
      emurpm.emuSetAddress()
    else
      emurpm.startAdapter(emurpm.matchedAdapter)
    end
  else
    if emurpm.formHasAnyRow() then
      emurpm.runMode = "manual_active"
      emurpm.forcedPtrMode = nil
      emurpm.emuSetAddress()
    else
      emurpm.openConfigForm()
    end
  end
end

function emurpm.openConfigForm()
  if not frmEmuMemory then
    emurpm.buildEmuForm()
    emurpm.loadGlobalPrefs()
  else
    emurpm.applySavedWindowSize()
  end
  frmEmuMemory.show()
  frmEmuMemory.bringToFront()
end

-- ==================== 5. 进程切换双钩监听与防抖调度 ====================
function emurpm.detectMatchedAdapter(procKey)
  local pid = getOpenedProcessID()
  if not pid or pid == 0 then return nil end

  procKey = procKey or emurpm.getCurrentProcessKey()
  local is64 = targetIs64Bit()

  -- Pass 1: 仅凭进程名快速匹配，不阻塞等待 SymbolHandler 的 enumModules()
  for _, ad in ipairs(emurpm.adapters) do
    if type(ad.match) == "function" then
      local ok, matched = pcall(ad.match, procKey, is64, nil)
      if ok and matched then return ad end
    end
  end

  -- Pass 2: 未按进程名命中时再查模块表（兼容改名 exe 或 DLL 核心）
  local modSet = {}
  pcall(function()
    local mods = enumModules()
    if mods then
      for _, m in ipairs(mods) do
        if m.Name then modSet[m.Name:lower()] = true end
      end
    end
  end)

  for _, ad in ipairs(emurpm.adapters) do
    if type(ad.match) == "function" then
      local ok, matched = pcall(ad.match, procKey, is64, modSet)
      if ok and matched then return ad end
    end
  end
  return nil
end

function emurpm.scheduleProcessChange(pid)
  local newPid = tonumber(pid) or (getOpenedProcessID() or 0)
  if newPid ~= emurpm.lastOpenedPid then
    emurpm.lastOpenedPid = newPid
    emurpm.emergencyUnhook()
  end
  if emurpm.attachDeferTimer then
    emurpm.attachDeferTimer.Enabled = false
    emurpm.attachDeferTimer.Enabled = true
  end
end

function emurpm.onProcessChanged()
  emurpm.pausedForPreview = false
  emurpm.previewBackup = nil
  emurpm.adapterEnableOverrides = {}
  emurpm.adapterSlotKeys = {}
  emurpm.adapterModuleMeta = {}
  emurpm.activeValidRegions = {}
  if emurpm.clearVirtualModules then emurpm.clearVirtualModules() end
  emurpm.adapterStatusTip = ""
  emurpm.formTextDirty = false
  local needCleanup = emurpm.isActive or emurpm.pendingNativeCleanup
                   or (emurpm.savedFastScanState ~= nil)
                   or (emurpm.savedAllScanState ~= nil)
                   or (emurpm.settings and emurpm.settings.Value["all_backup_active"] == "1")
                   or (emurpm.fastScanGuardTimer and emurpm.fastScanGuardTimer.Enabled)
  emurpm.emergencyUnhook()
  emurpm.pendingNativeCleanup = false
  if needCleanup then
    emurpm.restoreNativeMode(true)
  end
  emurpm.stopActiveAdapter()
  emurpm.clearEmuGlobals()
  emurpm.clearAll()

  local pid = getOpenedProcessID() or 0
  emurpm.lastOpenedPid = pid
  if not pid or pid == 0 then
    emurpm.currentProcKey  = ""
    emurpm.matchedAdapter  = nil
    emurpm.runMode         = "idle"
    emurpm.formSource      = "manual"
    emurpm.formDirtyManual = false
    emurpm.formTextDirty   = false
    emurpm.updateStatusUI()
    return
  end

  emurpm.currentProcKey = emurpm.getCurrentProcessKey()
  emurpm.matchedAdapter = emurpm.detectMatchedAdapter(emurpm.currentProcKey)
  emurpm.runMode        = "idle"

  local autoApply = (frmEmuMemory and frmEmuMemory.cbAutoActivate and frmEmuMemory.cbAutoActivate.Checked)
                 or (emurpm.settings.Value["autoactivate"] == "1")

  if emurpm.matchedAdapter then
    emurpm.formSource      = "adapter"
    emurpm.formDirtyManual = false
    emurpm.formTextDirty   = false
    if autoApply then
      emurpm.startAdapter(emurpm.matchedAdapter)
    end
  else
    emurpm.formSource      = "manual"
    emurpm.formDirtyManual = false
    emurpm.formTextDirty   = false
    if emurpm.hasSavedManualProfile(emurpm.currentProcKey) then
      emurpm.loadManualProfileToForm(emurpm.currentProcKey)
      if autoApply then
        emurpm.runMode = "manual_active"
        emurpm.emuSetAddress()
      end
    end
  end

  emurpm.updateStatusUI()
end

-- 延迟 150ms 处理进程附加，避开 CE OnProcessOpened 早于模块/符号就绪的时序问题
emurpm.attachDeferTimer = createTimer(MainFormRef, false)
emurpm.attachDeferTimer.Interval = 150
emurpm.attachDeferTimer.OnTimer = function(timer)
  timer.Enabled = false
  emurpm.onProcessChanged()
end

if emurpm.hookedOnOpenProcess and onOpenProcess == emurpm.OnOpenProcessHook then
  onOpenProcess = emurpm.OldOnOpenProcess
end
emurpm.OldOnOpenProcess = nil
local prevOnOpenProcess = onOpenProcess
emurpm.OldOnOpenProcess = prevOnOpenProcess
function onOpenProcess(processid)
  emurpm.scheduleProcessChange(processid)
  if prevOnOpenProcess ~= nil then
    return prevOnOpenProcess(processid)
  end
end
emurpm.OnOpenProcessHook = onOpenProcess
emurpm.hookedOnOpenProcess = true

if emurpm.hookedOnProcessOpened and MainFormRef.OnProcessOpened == emurpm.OnProcessOpened then
  MainFormRef.OnProcessOpened = emurpm.OldOnProcessOpened
end
emurpm.OldOnProcessOpened = nil

local prevOnProcessOpened = MainFormRef.OnProcessOpened
function emurpm.OnProcessOpened(processid, processhandle, caption)
  emurpm.scheduleProcessChange(processid)
  if prevOnProcessOpened ~= nil then
    return prevOnProcessOpened(processid, processhandle, caption)
  end
end

emurpm.OldOnProcessOpened = prevOnProcessOpened
MainFormRef.OnProcessOpened = emurpm.OnProcessOpened
emurpm.hookedOnProcessOpened = true

-- ==================== 6. “关于与更新”弹窗、动态语言菜单与热重载 ====================
function emurpm.refreshAboutForm()
  if not frmEmuAbout then return end
  frmEmuAbout.Caption                = emurpm.T("about_title")
  frmEmuAbout.lblHeader.Caption      = emurpm.T("about_header")
  frmEmuAbout.lblVersion.Caption     = emurpm.T("about_version", emurpm.VERSION)
  frmEmuAbout.lblAuthor.Caption      = emurpm.T("about_author", emurpm.META.author)
  frmEmuAbout.lblGithub.Caption      = emurpm.T("about_github", emurpm.META.github)
  frmEmuAbout.lblBugHint.Caption     = emurpm.T("about_bug_hint")
  frmEmuAbout.lblAdapters.Caption    = emurpm.T("about_loaded_adapters", #emurpm.adapters)

  local langNames = {}
  for _, code in ipairs(emurpm.langOrder) do
    local p = emurpm.langPacks[code]
    if p then langNames[#langNames + 1] = string.format("%s (%s)", p.name, code) end
  end
  frmEmuAbout.lblLangs.Caption = emurpm.T("about_loaded_langs", #emurpm.langOrder, table.concat(langNames, ", "))

  local lines = {}
  if #emurpm.adapters == 0 then
    lines[1] = emurpm.T("about_no_adapters")
  else
    for idx, ad in ipairs(emurpm.adapters) do
      lines[#lines + 1] = string.format("%d. %s  (v%s | id=%s)", idx, ad.name, ad.version or "1.0.0", ad.id)
    end
  end
  frmEmuAbout.memoAdapters.Lines.Text = table.concat(lines, "\r\n")

  frmEmuAbout.cbAutoUpdate.Caption = emurpm.T("about_cb_auto_update")
  local autoUp = emurpm.settings.Value["auto_check_update"]
  frmEmuAbout.cbAutoUpdate.Checked = (autoUp == nil or autoUp == "" or autoUp == "1")

  frmEmuAbout.cbEnableLog.Caption = emurpm.T("about_cb_enable_log")
  frmEmuAbout.cbEnableLog.Checked = (emurpm.settings.Value["enable_log"] == "1")

  frmEmuAbout.btnOpenGit.Caption     = emurpm.T("about_btn_open_git")
  frmEmuAbout.btnCopyGit.Caption     = emurpm.T("about_btn_copy_git")
  frmEmuAbout.btnCheckUpdate.Caption = emurpm.T("about_btn_check_update")
  frmEmuAbout.btnReload.Caption      = emurpm.T("about_btn_reload")
  frmEmuAbout.btnClose.Caption       = emurpm.T("about_btn_close")

  if emurpm.hasUpdateAvailable then
    frmEmuAbout.lblUpdateStatus.Caption = emurpm.T("about_update_available")
    frmEmuAbout.lblUpdateStatus.Font.Color = 0x0055CC
  elseif not emurpm.updater then
    frmEmuAbout.lblUpdateStatus.Caption = emurpm.T("about_update_not_ready")
    frmEmuAbout.lblUpdateStatus.Font.Color = 0x666666
  elseif emurpm.updateCheckState == "latest" then
    frmEmuAbout.lblUpdateStatus.Caption = emurpm.T("about_update_latest")
    frmEmuAbout.lblUpdateStatus.Font.Color = 0x1B7F2A
  elseif emurpm.updateCheckState == "error" then
    frmEmuAbout.lblUpdateStatus.Caption = emurpm.T("upd_net_error")
    frmEmuAbout.lblUpdateStatus.Font.Color = 0x0000CC
  else
    frmEmuAbout.lblUpdateStatus.Caption = emurpm.T("about_update_unchecked")
    frmEmuAbout.lblUpdateStatus.Font.Color = 0x666666
  end
end

function emurpm.buildAboutForm()
  if frmEmuAbout then
    pcall(function() frmEmuAbout.OnClose = nil; frmEmuAbout.destroy() end)
    frmEmuAbout = nil
  end

  local dpiScale = emurpm.getDpiScale()
  local W = math.floor(560 * dpiScale)
  local H = math.floor(430 * dpiScale)
  local pad = math.floor(14 * dpiScale)

  frmEmuAbout = createForm(false)
  frmEmuAbout.BorderStyle = "bsDialog"
  frmEmuAbout.Position = "poScreenCenter"
  frmEmuAbout.Width = W
  frmEmuAbout.Height = H
  frmEmuAbout.OnClose = function() return CA_HIDE end

  local y = pad
  local lineH = math.floor(22 * dpiScale)

  local lblHeader = createLabel(frmEmuAbout)
  lblHeader.Left = pad; lblHeader.Top = y
  lblHeader.Font.Style = "[fsBold]"
  frmEmuAbout.lblHeader = lblHeader
  y = y + math.floor(26 * dpiScale)

  local lblVersion = createLabel(frmEmuAbout)
  lblVersion.Left = pad; lblVersion.Top = y
  frmEmuAbout.lblVersion = lblVersion
  y = y + lineH

  local lblAuthor = createLabel(frmEmuAbout)
  lblAuthor.Left = pad; lblAuthor.Top = y
  frmEmuAbout.lblAuthor = lblAuthor
  y = y + lineH

  local lblGithub = createLabel(frmEmuAbout)
  lblGithub.Left = pad; lblGithub.Top = y
  lblGithub.Font.Color = 0xCC5500
  pcall(function() lblGithub.Cursor = -21 end)
  lblGithub.OnClick = function()
    if shellExecute then shellExecute(emurpm.META.github) end
  end
  frmEmuAbout.lblGithub = lblGithub
  y = y + lineH

  local lblBugHint = createLabel(frmEmuAbout)
  lblBugHint.Left = pad; lblBugHint.Top = y
  lblBugHint.Font.Color = 0x555555
  frmEmuAbout.lblBugHint = lblBugHint
  y = y + math.floor(26 * dpiScale)

  local lblAdapters = createLabel(frmEmuAbout)
  lblAdapters.Left = pad; lblAdapters.Top = y
  frmEmuAbout.lblAdapters = lblAdapters
  y = y + lineH

  local memoH = math.floor(120 * dpiScale)
  local memoAdapters = createMemo(frmEmuAbout)
  memoAdapters.Left = pad; memoAdapters.Top = y
  memoAdapters.Width = W - pad * 2; memoAdapters.Height = memoH
  memoAdapters.ReadOnly = true
  memoAdapters.ScrollBars = "ssAutoVertical"
  frmEmuAbout.memoAdapters = memoAdapters
  y = y + memoH + math.floor(8 * dpiScale)

  local lblLangs = createLabel(frmEmuAbout)
  lblLangs.Left = pad; lblLangs.Top = y
  frmEmuAbout.lblLangs = lblLangs
  y = y + math.floor(24 * dpiScale)

  local cbAutoUpdate = createCheckBox(frmEmuAbout)
  cbAutoUpdate.Left = pad; cbAutoUpdate.Top = y
  cbAutoUpdate.OnClick = function()
    emurpm.settings.Value["auto_check_update"] = cbAutoUpdate.Checked and "1" or "0"
  end
  frmEmuAbout.cbAutoUpdate = cbAutoUpdate

  local cbEnableLog = createCheckBox(frmEmuAbout)
  cbEnableLog.Left = pad + math.floor(250 * dpiScale)
  cbEnableLog.Top  = cbAutoUpdate.Top
  cbEnableLog.OnClick = function()
    emurpm.settings.Value["enable_log"] = cbEnableLog.Checked and "1" or "0"
  end
  frmEmuAbout.cbEnableLog = cbEnableLog
  y = y + math.floor(26 * dpiScale)

  local lblUpdateStatus = createLabel(frmEmuAbout)
  lblUpdateStatus.Left = pad; lblUpdateStatus.Top = y
  frmEmuAbout.lblUpdateStatus = lblUpdateStatus

  local btnH   = math.floor(28 * dpiScale)
  local btnTop = H - pad - btnH
  local gap    = math.floor(8 * dpiScale)
  local bwOpen = math.floor(96 * dpiScale)
  local bwCopy = math.floor(84 * dpiScale)
  local bwChk  = math.floor(114 * dpiScale)
  local bwRel  = math.floor(104 * dpiScale)
  local bwCls  = math.floor(76 * dpiScale)

  local btnOpenGit = createButton(frmEmuAbout)
  btnOpenGit.Left = pad; btnOpenGit.Top = btnTop; btnOpenGit.Width = bwOpen; btnOpenGit.Height = btnH
  btnOpenGit.OnClick = function()
    if shellExecute then shellExecute(emurpm.META.github) end
  end
  frmEmuAbout.btnOpenGit = btnOpenGit

  local btnCopyGit = createButton(frmEmuAbout)
  btnCopyGit.Left = btnOpenGit.Left + bwOpen + gap; btnCopyGit.Top = btnTop; btnCopyGit.Width = bwCopy; btnCopyGit.Height = btnH
  btnCopyGit.OnClick = function()
    writeToClipboard(emurpm.META.github)
    frmEmuAbout.lblUpdateStatus.Caption = emurpm.T("about_git_copied")
    frmEmuAbout.lblUpdateStatus.Font.Color = 0x1B7F2A
  end
  frmEmuAbout.btnCopyGit = btnCopyGit

  local btnClose = createButton(frmEmuAbout)
  btnClose.Left = W - pad - bwCls; btnClose.Top = btnTop; btnClose.Width = bwCls; btnClose.Height = btnH
  btnClose.Cancel = true
  btnClose.OnClick = function() frmEmuAbout.hide() end
  frmEmuAbout.btnClose = btnClose

  local btnReload = createButton(frmEmuAbout)
  btnReload.Left = btnClose.Left - gap - bwRel; btnReload.Top = btnTop; btnReload.Width = bwRel; btnReload.Height = btnH
  btnReload.OnClick = function()
    if emurpm.updaterBusy then
      frmEmuAbout.lblUpdateStatus.Caption = emurpm.T("upd_busy")
      frmEmuAbout.lblUpdateStatus.Font.Color = 0x804000
      return
    end
    local reloaded = emurpm.reloadPlugins()
    if reloaded == false then return end
    emurpm.refreshAboutForm()
    frmEmuAbout.lblUpdateStatus.Caption = emurpm.T("about_reloaded", #emurpm.adapters, #emurpm.langOrder)
    frmEmuAbout.lblUpdateStatus.Font.Color = 0x1B7F2A
  end
  frmEmuAbout.btnReload = btnReload

  local btnCheckUpdate = createButton(frmEmuAbout)
  btnCheckUpdate.Left = btnReload.Left - gap - bwChk; btnCheckUpdate.Top = btnTop; btnCheckUpdate.Width = bwChk; btnCheckUpdate.Height = btnH
  btnCheckUpdate.OnClick = function()
    if emurpm.updater and emurpm.updater.checkManual then
      emurpm.updater.checkManual(frmEmuAbout)
    else
      frmEmuAbout.lblUpdateStatus.Caption = emurpm.T("about_update_not_ready")
      frmEmuAbout.lblUpdateStatus.Font.Color = 0x0055CC
    end
  end
  frmEmuAbout.btnCheckUpdate = btnCheckUpdate

  emurpm.refreshAboutForm()
end

function emurpm.openAboutForm()
  if not frmEmuAbout then
    emurpm.buildAboutForm()
  else
    emurpm.refreshAboutForm()
  end
  frmEmuAbout.show()
  frmEmuAbout.bringToFront()
end

-- 动态刷新全部界面语言（菜单、配置窗、关于窗即时切换无需重启 CE）
function emurpm.applyUITranslations()
  emurpm.refreshAdapterNotesForLang()
  if frmEmuMemory then
    local visRows = emurpm.currentVisibleRows or emurpm.VISIBLE_ROWS
    if emurpm.MAX_REGIONS > visRows then
      frmEmuMemory.Caption = emurpm.T("form_title_n", emurpm.MAX_REGIONS)
    else
      frmEmuMemory.Caption = emurpm.T("form_title_12")
    end
    frmEmuMemory.btnAutoAddr.Caption    = emurpm.T("btn_auto_addr")
    frmEmuMemory.btnPreset.Caption      = emurpm.T("btn_preset")
    frmEmuMemory.btnClear.Caption       = emurpm.T("btn_clear_all")
    frmEmuMemory.lblGroup.Caption       = emurpm.T("col_enable")
    frmEmuMemory.lblBase.Caption        = emurpm.T("col_base")
    frmEmuMemory.lblVirt.Caption        = emurpm.T("col_virt")
    frmEmuMemory.lblSize.Caption        = emurpm.T("col_size")
    frmEmuMemory.lblNote.Caption        = emurpm.T("col_note")
    frmEmuMemory.lblExtTypes.Caption    = emurpm.T("lbl_ext_types")
    frmEmuMemory.lblPtrMode.Caption     = emurpm.T("lbl_ptr_mode")
    frmEmuMemory.cbNoFastScan.Caption   = emurpm.T("cb_no_fastscan")
    if frmEmuMemory.cbExtAllScan then
      frmEmuMemory.cbExtAllScan.Caption = emurpm.T("cb_ext_all_scan")
    end
    frmEmuMemory.cbAutoActivate.Caption = emurpm.T("cb_auto_activate")
    if frmEmuMemory.lblVMod then
      frmEmuMemory.lblVMod.Caption = emurpm.T("lbl_vmod")
    end
    frmEmuMemory.btnSave.Caption        = emurpm.T("btn_save")
    frmEmuMemory.btnApply.Caption       = emurpm.T("btn_apply")
    frmEmuMemory.btnRestore.Caption     = emurpm.T("btn_restore")
    frmEmuMemory.btnClose.Caption       = emurpm.T("btn_close")

    for i = 1, #frmEmuMemory.groups do
      frmEmuMemory.groups[i].cbEnable.Caption = emurpm.T("row_region", i)
    end
    emurpm.updatePtrModeComboDisplay()
    if frmEmuMemory.relayout then frmEmuMemory.relayout() end
    emurpm.refreshResolvedLabels()
  end

  if emurpm.miOpen    then emurpm.miOpen.Caption    = emurpm.T("menu_config") end
  if emurpm.miRestore then emurpm.miRestore.Caption = emurpm.T("menu_restore") end
  if emurpm.miLang    then emurpm.miLang.Caption    = emurpm.T("menu_language") end
  if emurpm.rebuildLanguageSubmenu then emurpm.rebuildLanguageSubmenu() end
  if frmEmuAbout then emurpm.refreshAboutForm() end

  emurpm.updateStatusUI()
end

function emurpm.setLanguage(langCode)
  emurpm.langSetting = tostring(langCode or "auto"):lower()
  emurpm.settings.Value["language"] = emurpm.langSetting
  emurpm.resolveActiveLang()
  emurpm.applyUITranslations()
end

function emurpm.rebuildLanguageSubmenu()
  if not emurpm.miLang then return end
  if emurpm.miLang.clear then
    emurpm.miLang.clear()
  else
    while emurpm.miLang.Count > 0 do
      emurpm.miLang.delete(0)
    end
  end

  local miAuto = createMenuItem(MainFormRef.Menu)
  miAuto.Caption = emurpm.T("menu_lang_auto")
  miAuto.Checked = (emurpm.langSetting == "auto")
  miAuto.OnClick = function() emurpm.setLanguage("auto") end
  emurpm.miLang.add(miAuto)

  local sep = createMenuItem(MainFormRef.Menu)
  sep.Caption = "-"
  emurpm.miLang.add(sep)

  for _, code in ipairs(emurpm.langOrder) do
    local pack = emurpm.langPacks[code]
    if pack then
      local miItem = createMenuItem(MainFormRef.Menu)
      miItem.Caption = pack.name
      miItem.Checked = (emurpm.langSetting == code)
      miItem.OnClick = function() emurpm.setLanguage(code) end
      emurpm.miLang.add(miItem)
    end
  end
end

function emurpm.buildMainMenu()
  if emurpm.menuItem then
    pcall(function() emurpm.menuItem.destroy() end)
    emurpm.menuItem = nil
  end

  local mi = createMenuItem(MainFormRef.Menu)
  mi.Caption = emurpm.T("menu_root")
  MainFormRef.Menu.Items.insert(math.max(0, MainFormRef.Menu.Items.Count - 1), mi)
  emurpm.menuItem = mi

  -- 第 1 项：应用模拟映射 [智能状态]
  local miApply = createMenuItem(MainFormRef.Menu)
  miApply.Caption = emurpm.T("menu_apply_no_proc")
  miApply.OnClick = function() emurpm.handleApplyMenuClick() end
  mi.add(miApply)
  emurpm.miApply = miApply

  -- 第 2 项：配置模拟映射关系
  local miOpen = createMenuItem(MainFormRef.Menu)
  miOpen.Caption = emurpm.T("menu_config")
  miOpen.OnClick = function() emurpm.openConfigForm() end
  mi.add(miOpen)
  emurpm.miOpen = miOpen

  -- 第 3 项：恢复原生内存模式
  local miRestore = createMenuItem(MainFormRef.Menu)
  miRestore.Caption = emurpm.T("menu_restore")
  miRestore.OnClick = function() emurpm.restoreNativeMode(false) end
  mi.add(miRestore)
  emurpm.miRestore = miRestore

  local sep = createMenuItem(MainFormRef.Menu)
  sep.Caption = "-"
  mi.add(sep)

  -- 第 4 项：界面语言 (动态加载 emurpm/lang/*.lua)
  local miLang = createMenuItem(MainFormRef.Menu)
  miLang.Caption = emurpm.T("menu_language")
  mi.add(miLang)
  emurpm.miLang = miLang
  emurpm.rebuildLanguageSubmenu()

  -- 第 5 项：关于与更新 (检测到新版时自动显示 [新版本] / [New Version])
  local miAbout = createMenuItem(MainFormRef.Menu)
  miAbout.Caption = emurpm.T("menu_about")
  miAbout.OnClick = function() emurpm.openAboutForm() end
  mi.add(miAbout)
  emurpm.miAbout = miAbout
end

-- ==================== 7. 动态扫描加载适配器/语言包/可选更新器与热重载 ====================
function emurpm.loadAdapters()
  emurpm.stopActiveAdapter()
  emurpm.adapters   = {}
  emurpm.adapterMap = {}

  local files = listLuaFilesInDir and listLuaFilesInDir(emurpm.ADAPTER_DIR) or {}
  for _, filePath in ipairs(files) do
    local chunk, loadErr = loadfile(filePath)
    if chunk then
      local ok, res = pcall(chunk)
      if not ok then
        print("[EmuRPM] Adapter error (" .. tostring(filePath) .. "): " .. tostring(res))
      elseif type(res) == "table" and res.id then
        emurpm.registerAdapter(res)
      end
    else
      print("[EmuRPM] Adapter syntax error (" .. tostring(filePath) .. "): " .. tostring(loadErr))
    end
  end
end

function emurpm.loadOptionalUpdater()
  emurpm.updater = nil
  local chunk = loadfile(emurpm.UPDATER_FILE)
  if chunk then
    local ok, mod = pcall(chunk)
    if ok and type(mod) == "table" then
      emurpm.updater = mod
    end
  end
end

-- 仅重载语言包、适配器与更新器，绝不在运行期重载 core/hooks.lua 防止钩子内存释放竞态
function emurpm.reloadPlugins()
  if emurpm.updaterBusy then return false end
  local prevRunMode        = emurpm.runMode
  local prevActiveId       = emurpm.activeAdapter and emurpm.activeAdapter.id or nil
  local preserveManualForm = (emurpm.formSource == "manual" and emurpm.formDirtyManual)
                          or (prevRunMode == "manual_active")
                          or (prevRunMode == "adapter_manual")
  emurpm.loadLanguagePacks()
  emurpm.resolveActiveLang()
  emurpm.loadAdapters()
  emurpm.loadOptionalUpdater()
  emurpm.applyUITranslations()
  if preserveManualForm then
    emurpm.currentProcKey = emurpm.getCurrentProcessKey()
    emurpm.matchedAdapter = emurpm.detectMatchedAdapter(emurpm.currentProcKey)
    if emurpm.refreshResolvedLabels then emurpm.refreshResolvedLabels() end
    emurpm.updateStatusUI()
  else
    local savedOverrides = emurpm.adapterEnableOverrides
    local savedUserPtr = emurpm.userPtrMode
    emurpm.onProcessChanged()
    if getOpenedProcessID() ~= 0
       and (prevRunMode == "adapter_active" or prevRunMode == "adapter_wait") then
      local targetAd = (prevActiveId and emurpm.adapterMap[prevActiveId]) or emurpm.matchedAdapter
      if targetAd then
        local hasOverrides = type(savedOverrides) == "table" and next(savedOverrides) ~= nil
        if emurpm.runMode == "idle" then
          emurpm.adapterEnableOverrides = savedOverrides or {}
          emurpm.startAdapter(targetAd)
        elseif emurpm.activeAdapter == targetAd and hasOverrides then
          emurpm.adapterEnableOverrides = savedOverrides
          emurpm.startAdapter(targetAd)
        end
        if savedUserPtr and savedUserPtr ~= "auto" then
          emurpm.setPtrModeComboSelection(savedUserPtr)
          if emurpm.isActive and emurpm.applyLivePtrMode then
            emurpm.applyLivePtrMode()
          end
        end
      end
    end
  end
  return true
end

return { VERSION = VERSION }