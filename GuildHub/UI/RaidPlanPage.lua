-- Guild Hub: the Boards tab's "Raid plan" and "Addon check" pages (1.0.3 X5; previews in
-- plans\next-batch-3-1.0.x\previews 1-3). Logic: Features\RaidTools.lua. Plain display frames; the only
-- things a click sends are "Check addons" (one AUDQ), "Send to raid" (one plan) and Invite (one invite).
--   Raid plan (everyone): officers edit bosses, assignment lines and the 8-group planner (shown only, never
--     applied) and paste a sign-up list; members see the plan they got and "Your assignments".
--   Addon check (officers only): the addon list, "Check addons" and the results (this screen only).
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util
local W = ns.Widgets

local X0 = 0
local W_ALL = GH.PAGE_W
local BOSS_ROWS, LINE_ROWS, NAME_ROWS = 12, 8, 18
local SLOT_H, GROUP_W = 13, 160
local PASTE_ROWS = 16
local AUD_ROWS, AUD_LIST_ROWS, AUD_COLS = 20, 20, 4
local GREEN, ORANGE, RED, GREY = { 0.3, 0.95, 0.3 }, { 1, 0.55, 0.15 }, { 1, 0.3, 0.25 }, { 0.55, 0.55, 0.55 }

local function SetColor(fs, c) fs:SetTextColor(c[1], c[2], c[3]) end
local function Btn(parent, text, w, onClick, h)
	local b = W.Button(parent, text, w, h or 22)
	if b.SetMotionScriptsWhileDisabled then b:SetMotionScriptsWhileDisabled(true) end
	if onClick then b:SetScript("OnClick", onClick) end
	return b
end
local function Enable(b, on)
	b:SetEnabled(on and true or false)
	if b.SetGreyed then b:SetGreyed(not on) end
	if b.plain then b:SetAlpha(on and 1 or 0.45) end
end
local function ClassColor(class)
	local c = class and C_ClassColor and C_ClassColor.GetClassColor and C_ClassColor.GetClassColor(class)
	if c and c.r then return { c.r, c.g, c.b } end
	return W.COLOR.highlight
end
local function ClassOf(name)
	local r = GH.roster and GH.roster[name]
	return r and r.class
end
local function IsOfficerMe() return GH.rosterReady and GH:IsOfficer(GH:MyName()) or false end
local function Title(parent, text, x, y)
	local fs = W.Text(parent, "GameFontNormalSmall", text)
	fs:SetPoint("TOPLEFT", x, y)
	return fs
end
-- Commit an edit box on Enter / focus lost (only when the text changed)
local function OnCommit(e, fn)
	e:HookScript("OnEnterPressed", function(s) s:ClearFocus() end)
	e:HookScript("OnEditFocusLost", function(s)
		if s.ghShown ~= s:GetText() then fn(s:GetText()) end
	end)
end
local function SetBox(e, text)
	if e:HasFocus() then return end
	e.ghShown = text or ""
	e:SetText(text or "")
end

------------------------------------------------------------------------
-- Raid plan page
------------------------------------------------------------------------
-- A line box that is being edited is saved to ITS boss before another boss, raid or line takes its place
-- (ClearFocus runs OnEditFocusLost at once). Without this the text went to the newly picked boss.
local function CommitLines()
	local f = GH.boardsTab and GH.boardsTab.plan
	for _, r in ipairs(f and f.b and f.b.lineRows or {}) do
		if r.who:HasFocus() then r.who:ClearFocus() end
		if r.text:HasFocus() then r.text:ClearFocus() end
	end
end

local function BuildBar(tab, f)
	local bar = CreateFrame("Frame", nil, f)
	bar:SetPoint("TOPLEFT", 0, 0)
	bar:SetSize(W_ALL, GH.TOOLBAR_H)
	f.bar = bar
	local dd = W.Dropdown(bar, 200)
	if dd then
		dd:SetupMenu(function(_, root)
			for _, key in ipairs(GH.PLAN_RAID_ORDER) do
				local name, size = GH:PlanRaidName(key, nil)
				root:CreateRadio(size and ("%s (%d)"):format(name, size) or name, function() return GH:PlanRaidKey() == key end,
					function() CommitLines(); GH:SetPlanRaid(key) end)
			end
		end)
	else
		dd = Btn(bar, "", 200, function()
			local order, cur = GH.PLAN_RAID_ORDER, GH:PlanRaidKey()
			local idx = 1
			for i, k in ipairs(order) do if k == cur then idx = i end end
			CommitLines()
			GH:SetPlanRaid(order[idx % #order + 1])
		end)
	end
	dd:SetPoint("LEFT", 4, 0)
	f.raidDD = dd
	f.modeGroups = Btn(bar, L.PLAN_MODE_GROUPS, 130, function() tab.planMode = "groups"; GH:DrawBoardsTab() end)
	f.modeGroups:SetPoint("LEFT", dd, "RIGHT", 10, 0)
	f.modePaste = Btn(bar, L.PLAN_MODE_PASTE, 110, function() tab.planMode = "paste"; GH:DrawBoardsTab() end)
	f.modePaste:SetPoint("LEFT", f.modeGroups, "RIGHT", 4, 0)
	f.src = W.Text(bar, "GameFontDisableSmall", "")
	f.src:SetPoint("LEFT", f.modePaste, "RIGHT", 12, 0)
	f.src:SetWidth(200)
	f.send = Btn(bar, L.PLAN_SEND, 120, function()
		CommitLines()
		GH:PlanSend()
		GH:DrawBoardsTab()
	end)
	f.send:SetPoint("RIGHT", -4, 0)
	f.send:SetScript("OnEnter", function(s)
		GameTooltip:SetOwner(s, "ANCHOR_BOTTOM")
		GameTooltip:AddLine(L.PLAN_SEND_TIP, 1, 1, 1, true)
		local ok, why, bytes = GH:PlanSendState()
		if not ok and why then GameTooltip:AddLine((L.PLAN_SEND_WHY[why] or why):format(bytes or 0, GH.RAID_TOOL_CAPS.PLAN_MAX), 1, 0.4, 0.3, true) end
		GameTooltip:Show()
	end)
	f.send:SetScript("OnLeave", function() GameTooltip:Hide() end)
	f.sendState = W.Text(bar, "GameFontHighlightSmall", "", "RIGHT")
	f.sendState:SetPoint("RIGHT", f.send, "LEFT", -8, 0)
	f.sendState:SetWidth(170)
end

local function BuildBosses(f)
	local box = W.Inset(f)
	box:SetPoint("TOPLEFT", 0, -GH.TOOLBAR_H)
	box:SetSize(168, 226)
	f.bossBox = box
	f.bossTitle = Title(box, L.PLAN_BOSSES, 8, -6)
	f.journal = Btn(box, L.PLAN_JOURNAL, 64, function()
		local ok, why = GH:PlanFillFromJournal()
		if not ok then GH:Msg(L.PLAN_JOURNAL_WHY[why] or L.PLAN_JOURNAL_WHY.none) end
	end, 16)
	f.journal:SetPoint("TOPRIGHT", -4, -3)
	W.Tooltip(f.journal, L.PLAN_JOURNAL_TIP)
	f.bossRows = {}
	for i = 1, BOSS_ROWS do
		local b = CreateFrame("Button", nil, box)
		b:SetSize(152, 14)
		b:SetPoint("TOPLEFT", 6, -20 - (i - 1) * 14)
		b.hl = W.RowHighlight(b)
		b.sel = b:CreateTexture(nil, "BACKGROUND")
		b.sel:SetAllPoints()
		b.sel:SetColorTexture(1, 0.82, 0.2, 0.18)
		b.text = W.Text(b, "GameFontNormalSmall", "")
		b.text:SetPoint("LEFT", 2, 0)
		b.text:SetWidth(120)
		b.count = W.Text(b, "GameFontDisableSmall", "", "RIGHT")
		b.count:SetPoint("RIGHT", -18, 0)
		b.count:SetWidth(30)
		b.remove = W.TitleButton(b, "close", 14)
		b.remove:SetPoint("RIGHT", 0, 0)
		b.remove:SetScript("OnClick", function() CommitLines(); GH:PlanRemoveBoss(b.index) end)
		b:SetScript("OnClick", function() CommitLines(); GH.planBoss = b.index; GH:DrawBoardsTab() end)
		f.bossRows[i] = b
	end
	f.bossAdd = W.EditBox(box, 104, 20, 40, L.PLAN_BOSS_HINT)
	f.bossAdd:SetPoint("BOTTOMLEFT", 8, 6)
	f.bossAddBtn = Btn(box, L.PLAN_ADD, 44, function()
		if GH:PlanAddBoss(f.bossAdd:GetText()) then f.bossAdd:SetText(""); f.bossAdd:ClearFocus() end
	end, 20)
	f.bossAddBtn:SetPoint("LEFT", f.bossAdd, "RIGHT", 4, 0)
	f.bossAdd:HookScript("OnEnterPressed", function() f.bossAddBtn:Click() end)
end

local function BuildLines(f)
	local box = W.Inset(f)
	box:SetPoint("TOPLEFT", 172, -GH.TOOLBAR_H)
	box:SetSize(480, 226)
	f.lineBox = box
	f.lineTitle = Title(box, "", 8, -6)
	f.whoHead = W.Text(box, "GameFontDisableSmall", L.PLAN_WHO)
	f.whoHead:SetPoint("TOPLEFT", 10, -20)
	f.whatHead = W.Text(box, "GameFontDisableSmall", L.PLAN_WHAT)
	f.whatHead:SetPoint("TOPLEFT", 128, -20)
	f.lineRows = {}
	for i = 1, LINE_ROWS do
		local y = -34 - (i - 1) * 22
		local r = { index = i }
		r.who = W.EditBox(box, 112, 20, 24, L.PLAN_WHO_HINT)
		r.who:SetPoint("TOPLEFT", 8, y)
		r.text = W.EditBox(box, 326, 20, GH.RAID_TOOL_CAPS.PLAN_TEXT, "")
		r.text:SetPoint("TOPLEFT", 126, y)
		r.label = W.Text(box, "GameFontHighlightSmall", "")
		r.label:SetPoint("TOPLEFT", 10, y - 4)
		r.label:SetWidth(110)
		r.line = W.Text(box, "GameFontHighlightSmall", "")
		r.line:SetPoint("TOPLEFT", 128, y - 4)
		r.line:SetWidth(340)
		r.remove = W.TitleButton(box, "close", 18)
		r.remove:SetPoint("TOPLEFT", 456, y - 1)
		r.remove:SetScript("OnClick", function() CommitLines(); GH:PlanRemoveLine(GH.planBoss or 1, i) end)
		local function Save()
			GH:PlanSetLine(GH.planBoss or 1, i, r.who:GetText(), r.text:GetText())
		end
		OnCommit(r.who, Save)
		OnCommit(r.text, Save)
		f.lineRows[i] = r
	end
	local y = -34 - LINE_ROWS * 22
	f.addWho = W.EditBox(box, 112, 20, 24, L.PLAN_WHO_HINT)
	f.addWho:SetPoint("TOPLEFT", 8, y)
	f.addText = W.EditBox(box, 288, 20, GH.RAID_TOOL_CAPS.PLAN_TEXT, L.PLAN_TEXT_HINT)
	f.addText:SetPoint("TOPLEFT", 126, y)
	f.addLine = Btn(box, L.PLAN_ADD_LINE, 54, function()
		local ok, why = GH:PlanSetLine(GH.planBoss or 1, nil, f.addWho:GetText(), f.addText:GetText())
		if ok then f.addWho:SetText(""); f.addText:SetText(""); f.addText:ClearFocus(); f.addWho:ClearFocus()
		else GH:Msg(L.PLAN_LINE_WHY[why] or L.PLAN_LINE_WHY.text) end
	end, 20)
	f.addLine:SetPoint("TOPLEFT", 418, y)
	f.addText:HookScript("OnEnterPressed", function() f.addLine:Click() end)
	f.counter = W.Text(box, "GameFontDisableSmall", "", "RIGHT")
	f.counter:SetPoint("TOPRIGHT", -8, -6)
	f.counter:SetWidth(120)
end

local function SlotClick(slot, button)
	local name = slot.name
	if button == "RightButton" then
		if name then GH:PlanPlace(name, nil) end
		return
	end
	local picked = GH.planPicked
	if picked then
		GH.planPicked = nil
		if picked ~= name then GH:PlanPlace(picked, slot.group) end
		GH:DrawBoardsTab()
	elseif name then
		GH.planPicked = name
		GH:DrawBoardsTab()
	end
end

local function BuildGroups(f)
	f.grpTitle = Title(f, L.PLAN_GROUPS_TITLE, 4, -258)
	f.groups = {}
	for g = 1, GH.RAID_TOOL_CAPS.PLAN_GROUPS do
		local x = ((g - 1) % 4) * (GROUP_W + 4)
		local y = -272 - math.floor((g - 1) / 4) * (16 + 5 * SLOT_H + 10)
		local box = W.Inset(f)
		box:SetPoint("TOPLEFT", x, y)
		box:SetSize(GROUP_W, 16 + 5 * SLOT_H + 6)
		box.head = W.Text(box, "GameFontNormalSmall", L.PLAN_WHO_GROUP:format(g))
		box.head:SetPoint("TOPLEFT", 6, -3)
		box.slots = {}
		for s = 1, GH.RAID_TOOL_CAPS.PLAN_GROUP_SIZE do
			local b = CreateFrame("Button", nil, box)
			b:SetSize(GROUP_W - 10, SLOT_H)
			b:SetPoint("TOPLEFT", 5, -16 - (s - 1) * SLOT_H)
			if b.RegisterForClicks then b:RegisterForClicks("LeftButtonUp", "RightButtonUp") end
			b.hl = W.RowHighlight(b)
			b.bg = b:CreateTexture(nil, "BACKGROUND")
			b.bg:SetAllPoints()
			b.bg:SetColorTexture(1, 1, 1, 0.04)
			b.icon = b:CreateTexture(nil, "ARTWORK")
			b.icon:SetSize(11, 11)
			b.icon:SetPoint("LEFT", 2, 0)
			b.mark = W.Text(b, "GameFontNormalSmall", "")
			b.mark:SetPoint("LEFT", 2, 0)
			b.text = W.Text(b, "GameFontHighlightSmall", "")
			b.text:SetPoint("LEFT", 16, 0)
			b.text:SetWidth(GROUP_W - 30)
			b.group = g
			b:SetScript("OnClick", SlotClick)
			b:SetScript("OnEnter", function(slot)
				GameTooltip:SetOwner(slot, "ANCHOR_RIGHT")
				GameTooltip:AddLine(slot.name and U.ShortName(slot.name) or L.PLAN_SLOT_EMPTY, 1, 1, 1)
				GameTooltip:AddLine(L.PLAN_SLOT_TIP, 0.8, 0.8, 0.8, true)
				GameTooltip:Show()
			end)
			b:SetScript("OnLeave", function() GameTooltip:Hide() end)
			box.slots[s] = b
		end
		f.groups[g] = box
	end
end

local function BuildNames(f)
	local box = W.Inset(f)
	box:SetPoint("TOPLEFT", 656, -GH.TOOLBAR_H)
	box:SetSize(W_ALL - 656, 428)
	f.nameBox = box
	f.nameTitle = Title(box, "", 8, -6)
	f.nameRows = {}
	f.nameOffset = 0
	for i = 1, NAME_ROWS do
		local b = CreateFrame("Button", nil, box)
		b:SetSize(W_ALL - 656 - 14, 17)
		b:SetPoint("TOPLEFT", 6, -20 - (i - 1) * 17)
		b.hl = W.RowHighlight(b)
		b.sel = b:CreateTexture(nil, "BACKGROUND")
		b.sel:SetAllPoints()
		b.sel:SetColorTexture(1, 0.82, 0.2, 0.25)
		b.icon = b:CreateTexture(nil, "ARTWORK")
		b.icon:SetSize(12, 12)
		b.icon:SetPoint("LEFT", 2, 0)
		b.mark = W.Text(b, "GameFontNormalSmall", "")
		b.mark:SetPoint("LEFT", 2, 0)
		b.text = W.Text(b, "GameFontHighlightSmall", "")
		b.text:SetPoint("LEFT", 18, 0)
		b.text:SetWidth(120)
		b.tag = W.Text(b, "GameFontDisableSmall", "", "RIGHT")
		b.tag:SetPoint("RIGHT", -2, 0)
		b.tag:SetWidth(54)
		b:SetScript("OnClick", function(s)
			GH.planPicked = (GH.planPicked ~= s.name) and s.name or nil
			GH:DrawBoardsTab()
		end)
		f.nameRows[i] = b
	end
	box:EnableMouseWheel(true)
	box:SetScript("OnMouseWheel", function(_, delta)
		f.nameOffset = math.max(0, f.nameOffset - delta * 3)
		GH:DrawBoardsTab()
	end)
	f.nameHint = W.Text(box, "GameFontDisableSmall", L.PLAN_PICK_HINT)
	f.nameHint:SetPoint("BOTTOMLEFT", 8, 58)
	f.nameHint:SetWidth(W_ALL - 656 - 16)
	f.nameHint:SetWordWrap(true)
	local names = function() return f.nameList or {} end
	f.fillRole = Btn(box, L.PLAN_FILL_ROLE, W_ALL - 656 - 16, function()
		local list = {}
		for _, e in ipairs(names()) do list[#list + 1] = e.name end
		GH:PlanFillByRole(list)
	end)
	f.fillRole:SetPoint("BOTTOMLEFT", 8, 30)
	W.Tooltip(f.fillRole, L.PLAN_FILL_ROLE_TIP)
	f.clearGroups = Btn(box, L.PLAN_CLEAR_GROUPS, W_ALL - 656 - 16, function() GH:PlanClearGroups() end)
	f.clearGroups:SetPoint("BOTTOMLEFT", 8, 6)
	-- members: "Your assignments" in the same place
	f.mine = W.Text(box, "GameFontHighlightSmall", "")
	f.mine:SetPoint("TOPLEFT", 8, -24)
	f.mine:SetWidth(W_ALL - 656 - 16)
	f.mine:SetWordWrap(true)
	f.mine:SetJustifyV("TOP")
	f.mine:SetHeight(380)
end

local function BuildPaste(f)
	local p = CreateFrame("Frame", nil, f)
	p:SetPoint("TOPLEFT", 0, -GH.TOOLBAR_H)
	p:SetPoint("BOTTOMRIGHT", 0, 0)
	f.paste = p
	local box = W.Inset(p)
	box:SetPoint("TOPLEFT", 0, 0)
	box:SetSize(330, 380)
	p.box = box
	p.title = Title(box, L.PASTE_STEP1, 8, -6)
	local sf = CreateFrame("ScrollFrame", nil, box)
	sf:SetPoint("TOPLEFT", 8, -22)
	sf:SetPoint("BOTTOMRIGHT", -8, 6)
	sf:EnableMouseWheel(true)
	sf:SetScript("OnMouseWheel", function(s, delta)
		local range = s:GetVerticalScrollRange() or 0
		s:SetVerticalScroll(math.max(0, math.min(range, (s:GetVerticalScroll() or 0) - delta * 28)))
	end)
	local e = CreateFrame("EditBox", nil, sf)
	e:SetMultiLine(true)
	e:SetAutoFocus(false)
	e:SetFontObject("ChatFontNormal")
	e:SetWidth(310)
	e:SetHeight(350)
	e:SetMaxLetters(8000)
	e:SetScript("OnEscapePressed", function(s) s:ClearFocus() end)
	sf:SetScrollChild(e)
	p.text = e
	p.match = Btn(p, L.PASTE_MATCH, 90, function()
		GH:MatchSignups(GH:ParseSignups(p.text:GetText()))
		GH:DrawBoardsTab()
	end)
	p.match:SetPoint("TOPLEFT", 0, -384)
	p.clear = Btn(p, L.PASTE_CLEAR, 80, function()
		p.text:SetText("")
		GH:PasteClear()
		GH:DrawBoardsTab()
	end)
	p.clear:SetPoint("LEFT", p.match, "RIGHT", 6, 0)
	p.notSaved = W.Text(p, "GameFontDisableSmall", L.PASTE_NOT_SAVED)
	p.notSaved:SetPoint("LEFT", p.clear, "RIGHT", 10, 0)
	-- results
	local res = W.Inset(p)
	res:SetPoint("TOPLEFT", 338, 0)
	res:SetSize(W_ALL - 338, 380)
	p.res = res
	p.resTitle = Title(res, L.PASTE_STEP2, 8, -6)
	p.counts = W.Text(res, "GameFontHighlightSmall", "", "RIGHT")
	p.counts:SetPoint("TOPRIGHT", -8, -6)
	p.counts:SetWidth(330)
	for _, h in ipairs({ { L.PASTE_COL_NAME, 10 }, { L.PASTE_COL_SIGNED, 170 }, { L.PASTE_COL_WHERE, 262 } }) do
		local fs = W.Text(res, "GameFontDisableSmall", h[1])
		fs:SetPoint("TOPLEFT", h[2], -22)
	end
	p.rows = {}
	p.offset = 0
	for i = 1, PASTE_ROWS do
		local r = CreateFrame("Frame", nil, res)
		r:SetSize(W_ALL - 352, 20)
		r:SetPoint("TOPLEFT", 6, -36 - (i - 1) * 20)
		r.icon = r:CreateTexture(nil, "ARTWORK")
		r.icon:SetSize(12, 12)
		r.icon:SetPoint("LEFT", 2, 0)
		r.mark = W.Text(r, "GameFontNormalSmall", "")
		r.mark:SetPoint("LEFT", 2, 0)
		r.name = W.Text(r, "GameFontHighlightSmall", "")
		r.name:SetPoint("LEFT", 18, 0)
		r.name:SetWidth(140)
		r.signed = W.Text(r, "GameFontHighlightSmall", "")
		r.signed:SetPoint("LEFT", 164, 0)
		r.signed:SetWidth(90)
		r.where = W.Text(r, "GameFontHighlightSmall", "")
		r.where:SetPoint("LEFT", 256, 0)
		r.where:SetWidth(160)
		r.choose = Btn(r, "", 150, nil, 18)
		r.choose:SetPoint("LEFT", 256, 0)
		if r.choose.RegisterForClicks then r.choose:RegisterForClicks("LeftButtonUp", "RightButtonUp") end
		r.choose:SetScript("OnClick", function(_, button)
			local row = GH.pasteMatch and GH.pasteMatch.rows[r.index]
			if not row or not row.choices then return end
			if button == "RightButton" then
				r.pick = (r.pick or 1) % #row.choices + 1
				GH:DrawBoardsTab()
			else
				GH:PasteChoose(r.index, row.choices[r.pick or 1])
				r.pick = nil
			end
		end)
		W.Tooltip(r.choose, L.PASTE_CHOOSE_TIP)
		r.invite = Btn(r, L.PASTE_INVITE, 64, function() GH:PasteInvite(r.index) end, 18)
		r.invite:SetPoint("RIGHT", -4, 0)
		r.invite:SetScript("OnEnter", function(s)
			GameTooltip:SetOwner(s, "ANCHOR_RIGHT")
			GameTooltip:AddLine(L.PASTE_INVITE_TIP, 1, 1, 1, true)
			if s.whyOff then GameTooltip:AddLine(s.whyOff, 1, 0.5, 0.25, true) end
			GameTooltip:Show()
		end)
		r.invite:SetScript("OnLeave", function() GameTooltip:Hide() end)
		p.rows[i] = r
	end
	res:EnableMouseWheel(true)
	res:SetScript("OnMouseWheel", function(_, delta)
		p.offset = math.max(0, p.offset - delta * 3)
		GH:DrawBoardsTab()
	end)
	p.empty = W.Text(res, "GameFontDisable", L.PASTE_EMPTY, "CENTER")
	p.empty:SetPoint("TOP", 0, -80)
	p.empty:SetWidth(W_ALL - 380)
	p.empty:SetWordWrap(true)
	-- copy-back (never posted)
	p.copyTitle = W.Text(p, "GameFontNormalSmall", L.PASTE_STEP3)
	p.copyTitle:SetPoint("TOPLEFT", 338, -388)
	p.copy = W.EditBox(p, W_ALL - 338 - 90, 20, 500, "")
	p.copy:SetPoint("TOPLEFT", 338, -404)
	p.copy:SetScript("OnTextChanged", function(s, user) if user then s:SetText(GH:PasteCopyText()) end end)
	p.selectAll = Btn(p, L.PASTE_SELECT_ALL, 72, function() p.copy:SetFocus(); p.copy:HighlightText() end, 20)
	p.selectAll:SetPoint("LEFT", p.copy, "RIGHT", 6, 0)
	p:Hide()
end

------------------------------------------------------------------------
-- Addon check page
------------------------------------------------------------------------
local function BuildAudit(tab, page)
	local f = CreateFrame("Frame", nil, page)
	f:SetPoint("TOPLEFT", X0, 0)
	f:SetPoint("BOTTOMRIGHT", -2, 2)
	f:Hide()
	tab.audit = f
	-- the list (left)
	local box = W.Inset(f)
	box:SetPoint("TOPLEFT", 0, -GH.TOOLBAR_H)
	box:SetSize(300, 428)
	f.listBox = box
	f.listTitle = W.Text(box, "GameFontNormal", L.AUD_LIST_TITLE)
	f.listTitle:SetPoint("TOPLEFT", 8, -6)
	f.listBy = W.Text(box, "GameFontDisableSmall", "")
	f.listBy:SetPoint("TOPLEFT", 8, -22)
	f.listBy:SetWidth(284)
	local h1 = W.Text(box, "GameFontDisableSmall", L.AUD_COL_FOLDER)
	h1:SetPoint("TOPLEFT", 10, -40)
	local h2 = W.Text(box, "GameFontDisableSmall", L.AUD_COL_MIN)
	h2:SetPoint("TOPLEFT", 196, -40)
	f.listRows = {}
	for i = 1, AUD_LIST_ROWS do
		local r = CreateFrame("Frame", nil, box)
		r:SetSize(284, 16)
		r:SetPoint("TOPLEFT", 8, -54 - (i - 1) * 16)
		r.name = W.Text(r, "GameFontHighlightSmall", "")
		r.name:SetPoint("LEFT", 2, 0)
		r.name:SetWidth(180)
		r.min = W.Text(r, "GameFontHighlightSmall", "")
		r.min:SetPoint("LEFT", 188, 0)
		r.min:SetWidth(70)
		r.remove = W.TitleButton(r, "close", 16)
		r.remove:SetPoint("RIGHT", 0, 0)
		r.remove:SetScript("OnClick", function() GH:AuditRemove(r.key) end)
		f.listRows[i] = r
	end
	f.addName = W.EditBox(box, 150, 20, 64, L.AUD_ADD_HINT)
	f.addName:SetPoint("TOPLEFT", 8, -380)
	f.addMin = W.EditBox(box, 64, 20, 16, L.AUD_MIN_HINT)
	f.addMin:SetPoint("LEFT", f.addName, "RIGHT", 6, 0)
	f.add = Btn(box, L.PLAN_ADD, 52, function()
		local ok, why = GH:AuditAdd(f.addName:GetText(), f.addMin:GetText())
		if ok then f.addName:SetText(""); f.addMin:SetText(""); f.addName:ClearFocus(); f.addMin:ClearFocus()
		else GH:Msg(L.AUD_ADD_WHY[why] or L.AUD_ADD_WHY.name) end
	end, 20)
	f.add:SetPoint("LEFT", f.addMin, "RIGHT", 6, 0)
	f.addName:HookScript("OnEnterPressed", function() f.add:Click() end)
	f.addMin:HookScript("OnEnterPressed", function() f.add:Click() end)
	f.listCount = W.Text(box, "GameFontDisableSmall", "")
	f.listCount:SetPoint("TOPLEFT", 8, -404)
	f.listCount:SetWidth(284)
	f.listCount:SetWordWrap(true)
	-- the check (right)
	f.check = Btn(f, L.AUD_CHECK, 130, function() GH:AuditStart(); GH:DrawBoardsTab() end)
	f.check:SetPoint("TOPLEFT", 308, -2)
	f.check:SetScript("OnEnter", function(s)
		GameTooltip:SetOwner(s, "ANCHOR_BOTTOM")
		GameTooltip:AddLine(L.AUD_CHECK_TIP, 1, 1, 1, true)
		local ok, why, secs = GH:AuditState()
		if not ok and why then GameTooltip:AddLine((L.AUD_WHY[why] or why):format(secs and U.Duration(secs) or ""), 1, 0.4, 0.3, true) end
		GameTooltip:Show()
	end)
	f.check:SetScript("OnLeave", function() GameTooltip:Hide() end)
	f.status = W.Text(f, "GameFontHighlightSmall", "")
	f.status:SetPoint("LEFT", f.check, "RIGHT", 10, 0)
	f.status:SetWidth(270)
	f.onlyYou = W.Text(f, "GameFontNormalSmall", L.AUD_ONLY_YOU, "RIGHT")
	f.onlyYou:SetPoint("TOPRIGHT", -6, -8)
	f.onlyYou:SetWidth(140)
	local res = W.Inset(f)
	res:SetPoint("TOPLEFT", 308, -GH.TOOLBAR_H)
	res:SetPoint("BOTTOMRIGHT", 0, 0)
	f.res = res
	f.heads = {}
	local nameHead = W.Text(res, "GameFontDisableSmall", L.AUD_COL_NAME)
	nameHead:SetPoint("TOPLEFT", 10, -6)
	for c = 1, AUD_COLS do
		local fs = W.Text(res, "GameFontDisableSmall", "")
		fs:SetPoint("TOPLEFT", 130 + (c - 1) * 100, -6)
		fs:SetWidth(96)
		f.heads[c] = fs
	end
	f.moreCols = W.Text(res, "GameFontDisableSmall", "", "RIGHT")
	f.moreCols:SetPoint("TOPRIGHT", -8, -6)
	f.moreCols:SetWidth(60)
	f.rows = {}
	f.offset = 0
	for i = 1, AUD_ROWS do
		local r = CreateFrame("Frame", nil, res)
		r:SetSize(536, 18)
		r:SetPoint("TOPLEFT", 6, -22 - (i - 1) * 18)
		r:EnableMouse(true)
		r.name = W.Text(r, "GameFontHighlightSmall", "")
		r.name:SetPoint("LEFT", 4, 0)
		r.name:SetWidth(118)
		r.cells = {}
		for c = 1, AUD_COLS do
			local fs = W.Text(r, "GameFontHighlightSmall", "")
			fs:SetPoint("LEFT", 124 + (c - 1) * 100, 0)
			fs:SetWidth(96)
			r.cells[c] = fs
		end
		r.note = W.Text(r, "GameFontDisableSmall", "")
		r.note:SetPoint("LEFT", 124, 0)
		r.note:SetWidth(400)
		r:SetScript("OnEnter", function(s)
			local row, run = s.row, GH.auditRun
			if not (row and run) then return end
			GameTooltip:SetOwner(s, "ANCHOR_RIGHT")
			GameTooltip:AddLine(U.ShortName(row.name), 1, 1, 1)
			for c, name in ipairs(run.names) do
				local cell = row.cells[c]
				if cell then GameTooltip:AddDoubleLine(name, cell.text, 0.8, 0.8, 0.8, 1, 1, 1) end
			end
			if #row.cells == 0 then GameTooltip:AddLine(L.AUD_KIND[row.kind] or "", 0.7, 0.7, 0.7, true) end
			GameTooltip:AddLine(L.AUD_ONLY_YOU_TIP, 0.6, 0.9, 0.6, true)
			GameTooltip:Show()
		end)
		r:SetScript("OnLeave", function() GameTooltip:Hide() end)
		f.rows[i] = r
	end
	res:EnableMouseWheel(true)
	res:SetScript("OnMouseWheel", function(_, delta)
		f.offset = math.max(0, f.offset - delta * 3)
		GH:DrawBoardsTab()
	end)
	f.empty = W.Text(res, "GameFontDisable", L.AUD_EMPTY, "CENTER")
	f.empty:SetPoint("TOP", 0, -80)
	f.empty:SetWidth(480)
	f.empty:SetWordWrap(true)
	f.footer = W.Text(res, "GameFontDisableSmall", L.AUD_FOOTER)
	f.footer:SetPoint("BOTTOMLEFT", 8, 6)
end

------------------------------------------------------------------------
-- "Your assignments" note (members; the Tonight view's "Your group" button opens it)
------------------------------------------------------------------------
function GH:ShowAssignments()
	local f = self.assignNote
	if not f then
		f = W.Popup("GuildHubAssignments", UIParent, 0.95)
		f:SetSize(400, 250)
		f:SetPoint("CENTER", 0, 80)
		f:SetFrameStrata("DIALOG")
		f:EnableMouse(true)
		f.title = W.Text(f, "GameFontNormalLarge", "")
		f.title:SetPoint("TOPLEFT", 14, -12)
		f.title:SetWidth(340)
		f.group = W.Text(f, "GameFontHighlight", "")
		f.group:SetPoint("TOPLEFT", 14, -36)
		f.lines = W.Text(f, "GameFontHighlightSmall", "")
		f.lines:SetPoint("TOPLEFT", 14, -60)
		f.lines:SetWidth(370)
		f.lines:SetWordWrap(true)
		f.lines:SetJustifyV("TOP")
		f.lines:SetHeight(140)
		f.note = W.Text(f, "GameFontDisableSmall", L.PLAN_MINE_NOTE)
		f.note:SetPoint("BOTTOMLEFT", 14, 12)
		f.note:SetWidth(370)
		f.note:SetWordWrap(true)
		f.close = W.TitleButton(f, "close")
		f.close:SetPoint("TOPRIGHT", 2, 2)
		f.close:SetScript("OnClick", function() f:Hide() end)
		if UISpecialFrames then tinsert(UISpecialFrames, "GuildHubAssignments") end
		self.assignNote = f
	end
	local mine = self:MyPlan()
	f.title:SetText(L.PLAN_MINE_TITLE:format(mine and mine.raid or "?"))
	f.group:SetText(mine and mine.group and L.PLAN_MINE_GROUP:format(U.ShortName(self:MyName()), mine.group) or L.PLAN_MINE_NOGROUP)
	f.lines:SetText(self:AssignmentsText(mine))
	f:Show()
	return f
end

function GH:AssignmentsText(mine)
	if not mine then return L.PLAN_NONE_MEMBER end
	if #mine.lines == 0 then return L.PLAN_MINE_NOLINES end
	local out = {}
	for i, l in ipairs(mine.lines) do
		if i > 12 then break end
		out[#out + 1] = ("|cffffd100%s · %s|r  %s"):format(l.boss, l.who, l.text)
	end
	return table.concat(out, "\n")
end

------------------------------------------------------------------------
-- Building (UI\BoardsTab.lua BuildBoardsTab) and drawing (DrawBoardsTab)
------------------------------------------------------------------------
function GH:BuildRaidPlanPages(tab, page)
	local f = CreateFrame("Frame", nil, page)
	f:SetPoint("TOPLEFT", X0, 0)
	f:SetPoint("BOTTOMRIGHT", -2, 2)
	f:Hide()
	tab.plan = f
	tab.planMode = "groups"
	BuildBar(tab, f)
	local g = CreateFrame("Frame", nil, f)
	g:SetAllPoints()
	f.groupsBody = g
	BuildBosses(g)
	BuildLines(g)
	BuildGroups(g)
	BuildNames(g)
	f.b = g
	BuildPaste(f)
	BuildAudit(tab, page)
	-- the Tonight view's "Your group: 3" (opens "Your assignments")
	if tab.toolbar then
		tab.myPlan = Btn(tab.toolbar, "", 130, function() GH:ShowAssignments() end)
		tab.myPlan:SetPoint("LEFT", tab.refresh or tab.view, "RIGHT", 12, 0)
		W.Tooltip(tab.myPlan, L.PLAN_MINE_TIP)
		tab.myPlan:Hide()
	end
end

-- The names on the right: raid members, matched sign-ups, names already in a group.
local function NameList(gh, plan)
	local out, seen = {}, {}
	local roster = gh:RaidRoster()
	local function Add(name, signup)
		if not name or seen[name] then return end
		seen[name] = true
		out[#out + 1] = { name = name, inRaid = gh.myGroup and gh.myGroup[name] or false, signup = signup }
	end
	for name in pairs(gh.myGroup or {}) do Add(name) end
	local m = gh.pasteMatch
	for _, row in ipairs(m and m.rows or {}) do if row.name then Add(row.name, true) end end
	for g = 1, GH.RAID_TOOL_CAPS.PLAN_GROUPS do
		for _, n in ipairs(plan and plan.groups[g] or {}) do Add(n) end
	end
	local groupOf = {}
	for g = 1, GH.RAID_TOOL_CAPS.PLAN_GROUPS do
		for _, n in ipairs(plan and plan.groups[g] or {}) do groupOf[n] = g end
	end
	for _, e in ipairs(out) do e.group = groupOf[e.name]; e.sub = roster[e.name] and roster[e.name].sub end
	table.sort(out, function(a, b)
		if a.inRaid ~= b.inRaid then return a.inRaid end
		return U.ShortName(a.name):lower() < U.ShortName(b.name):lower()
	end)
	return out
end

local function RoleIcon(gh, tex, mark, name)
	local r = gh:MemberRole(name)
	tex:Hide(); mark:Hide()
	if r and W.SetRoleIcon then W.SetRoleIcon(tex, mark, r) end
end

local function DrawGroups(gh, f, plan, officer)
	local me = gh:MyName()
	for g, box in ipairs(f.groups) do
		local list = plan and plan.groups[g] or {}
		for s, b in ipairs(box.slots) do
			local n = list[s]
			b.name = n
			if n then
				b.text:SetText(U.ShortName(n))
				SetColor(b.text, ClassColor(ClassOf(n)))
				RoleIcon(gh, b.icon, b.mark, n)
				b.bg:SetColorTexture(1, 1, 1, n == me and 0.16 or 0.04)
			else
				b.text:SetText(gh.planPicked and officer and L.PLAN_DROP_HERE or "")
				SetColor(b.text, GREY)
				b.icon:Hide(); b.mark:Hide()
				b.bg:SetColorTexture(1, 1, 1, 0.04)
			end
			b:EnableMouse(officer)
		end
	end
end

local function DrawPlanGroups(gh, tab, f, officer)
	local g = f.b
	local plan, viewKey
	if officer then
		plan, viewKey = gh:CurrentPlan(true)
	else
		plan = gh.planIn and gh.planIn.plan
		viewKey = plan and plan.key
	end
	-- bosses
	local bosses = plan and plan.bosses or {}
	local bi = math.max(1, math.min(gh.planBoss or 1, math.max(1, #bosses)))
	gh.planBoss = bi
	for i, b in ipairs(g.bossRows) do
		local e = bosses[i]
		b:SetShown(e ~= nil)
		if e then
			b.index = i
			b.text:SetText(e.n)
			b.count:SetText(#e.l > 0 and tostring(#e.l) or "")
			b.sel:SetShown(i == bi)
			b.remove:SetShown(officer)
		end
	end
	g.bossAdd:SetShown(officer)
	g.bossAddBtn:SetShown(officer)
	g.journal:SetShown(officer and #bosses == 0)
	g.bossTitle:SetText(#bosses == 0 and (officer and L.PLAN_BOSSES_NONE or L.PLAN_BOSSES) or L.PLAN_BOSSES)
	-- lines
	local boss = bosses[bi]
	g.lineTitle:SetText(boss and L.PLAN_LINES_TITLE:format(boss.n, #boss.l, GH.RAID_TOOL_CAPS.PLAN_LINES) or L.PLAN_LINES_NONE)
	for i, r in ipairs(g.lineRows) do
		local line = boss and boss.l[i]
		local editRow = officer and line ~= nil
		r.who:SetShown(editRow); r.text:SetShown(editRow); r.remove:SetShown(editRow)
		r.label:SetShown(not officer and line ~= nil); r.line:SetShown(not officer and line ~= nil)
		if line then
			if officer then
				SetBox(r.who, gh:PlanWhoLabel(line.w))
				SetBox(r.text, line.t)
			else
				r.label:SetText(gh:PlanWhoLabel(line.w))
				r.line:SetText(line.t)
			end
		end
	end
	local canAdd = officer and boss ~= nil and #boss.l < GH.RAID_TOOL_CAPS.PLAN_LINES
	g.addWho:SetShown(canAdd); g.addText:SetShown(canAdd); g.addLine:SetShown(canAdd)
	local len = #(g.addText:GetText() or "")
	g.counter:SetText(officer and boss and len > 0 and ("%d / %d"):format(len, GH.RAID_TOOL_CAPS.PLAN_TEXT) or "")
	-- groups
	DrawGroups(gh, g, plan, officer)
	-- names / your assignments
	local nb = g.nameBox
	for _, b in ipairs(g.nameRows) do b:SetShown(false) end
	g.fillRole:SetShown(officer); g.clearGroups:SetShown(officer); g.nameHint:SetShown(officer)
	g.mine:SetShown(not officer)
	if officer then
		local list = NameList(gh, plan)
		g.nameList = list
		local inRaid, signups = 0, 0
		for _, e in ipairs(list) do if e.inRaid then inRaid = inRaid + 1 elseif e.signup then signups = signups + 1 end end
		g.nameTitle:SetText(L.PLAN_NAMES_TITLE:format(inRaid, signups))
		g.nameOffset = math.max(0, math.min(g.nameOffset, #list - NAME_ROWS))
		for i, b in ipairs(g.nameRows) do
			local e = list[i + g.nameOffset]
			b:SetShown(e ~= nil)
			if e then
				b.name = e.name
				b.text:SetText(U.ShortName(e.name))
				SetColor(b.text, e.inRaid and ClassColor(ClassOf(e.name)) or GREY)
				RoleIcon(gh, b.icon, b.mark, e.name)
				b.tag:SetText(e.group and L.PLAN_GROUP_SHORT:format(e.group) or (e.signup and not e.inRaid and L.PLAN_SIGNUP_TAG or ""))
				b.sel:SetShown(gh.planPicked == e.name)
			end
		end
		Enable(g.fillRole, #list > 0)
	else
		g.nameTitle:SetText(L.PLAN_MINE_HEAD)
		local mine = gh:MyPlan()
		local head = mine and (mine.group and L.PLAN_MINE_GROUP:format(U.ShortName(gh:MyName()), mine.group) or L.PLAN_MINE_NOGROUP) or ""
		g.mine:SetText(mine and (head .. "\n\n" .. gh:AssignmentsText(mine)) or L.PLAN_NONE_MEMBER)
	end
	nb:Show()
	return plan, viewKey
end

local function DrawPaste(gh, f)
	local p = f.paste
	local m = gh.pasteMatch
	local rows = m and m.rows or {}
	local c = gh:PasteCounts()
	p.counts:SetText(m and L.PASTE_COUNTS:format(c.total, c.inraid, c.online, c.offline, c.notguild, c.unsure) or "")
	p.offset = math.max(0, math.min(p.offset, #rows - PASTE_ROWS))
	for i, r in ipairs(p.rows) do
		local idx = i + p.offset
		local row = rows[idx]
		r:SetShown(row ~= nil)
		if row then
			r.index = idx
			local name = row.name and U.ShortName(row.name) or row.typed
			r.name:SetText(row.state == "unsure" and (row.typed .. " ?") or name)
			SetColor(r.name, row.state == "notguild" and ORANGE or (row.name and ClassColor(ClassOf(row.name)) or W.COLOR.highlight))
			r.signed:SetText(row.label or "")
			r.icon:Hide(); r.mark:Hide()
			if row.role and W.SetRoleIcon then W.SetRoleIcon(r.icon, r.mark, row.role) end
			local unsure = row.state == "unsure"
			r.choose:SetShown(unsure)
			r.where:SetShown(not unsure)
			if unsure then
				local pick = row.choices[r.pick or 1] or row.choices[1]
				r.choose:SetLabel(L.PASTE_CHOOSE:format(U.ShortName(pick)))
			else
				local where = L.PASTE_STATE[row.state] or row.state
				if row.state == "online" then
					local z = GH.roster[row.name] and GH.roster[row.name].zone
					if type(z) == "string" and not U.IsSecret(z) and z ~= "" then where = where .. " · " .. z end
				end
				r.where:SetText(where)
				SetColor(r.where, row.state == "inraid" and GREEN or (row.state == "online" and W.COLOR.highlight)
					or (row.state == "notguild" and ORANGE) or GREY)
			end
			local ok, why = gh:PasteInviteState(row)
			Enable(r.invite, ok)
			r.invite.whyOff = not ok and (L.PASTE_WHY[why] or why) or nil
		end
	end
	p.empty:SetShown(#rows == 0)
	local copy = gh:PasteCopyText()
	if not p.copy:HasFocus() then p.copy:SetText(copy) end
	Enable(p.selectAll, copy ~= "")
end

function GH:DrawRaidPlanPage(tab)
	local f = tab.plan
	local officer = IsOfficerMe() and self:FeatureOn("raid")
	local mode = officer and tab.planMode or "groups"
	-- bar
	local key = officer and self:PlanRaidKey() or (self.planIn and self.planIn.plan and self.planIn.plan.key) or self:PlanRaidKey()
	local plan = officer and self:CurrentPlan() or (self.planIn and self.planIn.plan)
	local name, size = self:PlanRaidName(key, plan)
	f.raidDD:SetLabel(L.PLAN_RAID_FMT:format(size and ("%s (%d)"):format(name, size) or name))
	f.raidDD:SetShown(officer)
	f.modeGroups:SetShown(officer); f.modePaste:SetShown(officer)
	f.modeGroups:SetActive(mode == "groups"); f.modePaste:SetActive(mode == "paste")
	f.send:SetShown(officer)
	if officer then
		local ok, why, bytes = self:PlanSendState()
		local i, c = self:PlanSendProgress()
		Enable(f.send, ok)
		if i then
			f.sendState:SetText(L.PLAN_SENDING:format(i, c))
			SetColor(f.sendState, W.COLOR.normal)
		elseif self.planSent and self.planSent.key == key then
			f.sendState:SetText(L.PLAN_SENT:format(date("%H:%M", U.Now() - math.floor(GetTime() - self.planSent.at))))
			SetColor(f.sendState, GREEN)
		elseif not ok and why ~= "empty" then
			f.sendState:SetText((L.PLAN_SEND_SHORT[why] or ""):format(bytes or 0, self.RAID_TOOL_CAPS.PLAN_MAX))
			SetColor(f.sendState, RED)
		else
			f.sendState:SetText(L.PLAN_BYTES:format(bytes or 0, self.RAID_TOOL_CAPS.PLAN_MAX))
			SetColor(f.sendState, GREY)
		end
		f.src:SetText(mode == "groups" and L.PLAN_SRC_OFFICER or L.PASTE_SRC)
	else
		local pin = self.planIn
		f.sendState:SetText("")
		f.src:SetText(pin and L.PLAN_FROM:format(U.ShortName(pin.from), name) or L.PLAN_NONE_SHORT)
		f.src:ClearAllPoints()
		f.src:SetPoint("LEFT", 6, 0)
		f.src:SetWidth(600)
	end
	if officer then
		f.src:ClearAllPoints()
		f.src:SetPoint("LEFT", f.modePaste, "RIGHT", 12, 0)
		f.src:SetWidth(200)
	end
	f.b:SetShown(mode == "groups")
	f.paste:SetShown(mode == "paste")
	if mode == "paste" then DrawPaste(self, f) else DrawPlanGroups(self, tab, f, officer) end
end

local function DrawAudit(gh, tab)
	local f = tab.audit
	local a = gh:AuditList()
	local list = a and a.n or {}
	f.listBy:SetText(a and a.by and L.AUD_LIST_BY:format(U.ShortName(a.by), U.Ago(U.Now() - (a.ts or 0))) or L.AUD_LIST_NEW)
	for i, r in ipairs(f.listRows) do
		local e = list[i]
		r:SetShown(e ~= nil)
		if e then
			r.key = e[1]
			r.name:SetText(e[1])
			r.min:SetText(e[2] or L.AUD_ANY)
			SetColor(r.min, e[2] and W.COLOR.highlight or GREY)
		end
	end
	f.listCount:SetText(L.AUD_LIST_COUNT:format(#list, GH.RAID_TOOL_CAPS.AUD_MAX))
	local ok, why, secs = gh:AuditState()
	Enable(f.check, ok)
	local rows, run = gh:AuditRows()
	if run then
		local answered, asked, problems = gh:AuditSummary()
		local cd = (not ok and why == "cooldown") and (" · " .. L.AUD_AGAIN:format(U.Duration(secs or 0))) or ""
		f.status:SetText(L.AUD_STATUS:format(date("%H:%M", run.ts), answered, asked, problems) .. cd)
	else
		f.status:SetText(not ok and why and why ~= "cooldown" and (L.AUD_WHY[why] or why):format("") or L.AUD_IDLE)
	end
	-- columns
	local names = run and run.names or {}
	for c, fs in ipairs(f.heads) do
		local n = names[c]
		fs:SetText(n and (run.mins[c] and ("%s  |cff808080%s|r"):format(n:upper(), run.mins[c]) or n:upper()) or "")
	end
	f.moreCols:SetText(#names > AUD_COLS and L.AUD_MORE_COLS:format(#names - AUD_COLS) or "")
	f.offset = math.max(0, math.min(f.offset, #rows - AUD_ROWS))
	for i, r in ipairs(f.rows) do
		local row = rows[i + f.offset]
		r:SetShown(row ~= nil)
		r.row = row
		if row then
			r.name:SetText(row.kind == "self" and L.AUD_YOU:format(U.ShortName(row.name)) or U.ShortName(row.name))
			SetColor(r.name, row.kind == "nohub" and GREY or ClassColor(row.class))
			local has = #row.cells > 0
			r.note:SetShown(not has)
			if not has then r.note:SetText(L.AUD_KIND[row.kind] or "") end
			for c, fs in ipairs(r.cells) do
				local cell = has and row.cells[c]
				fs:SetShown(cell and true or false)
				if cell then
					fs:SetText(cell.text)
					SetColor(fs, (cell.st == "ok" and GREEN) or (cell.st == "old" and ORANGE) or (cell.st == "missing" and RED) or GREY)
				end
			end
		end
	end
	f.empty:SetShown(#rows == 0)
	f.empty:SetText(run and L.AUD_EMPTY_RUN or L.AUD_EMPTY)
end

-- Called first by DrawBoardsTab: true when the Raid plan or Addon check page is the one shown.
function GH:DrawRaidPlanPages(tab, sel)
	if not tab.plan then return false end
	local officer = IsOfficerMe() and self:FeatureOn("raid")
	if sel == "audit" and not officer then sel = "raid"; tab.side:Select("raid") end
	tab.plan:SetShown(sel == "plan")
	tab.audit:SetShown(sel == "audit")
	if sel == "plan" then self:DrawRaidPlanPage(tab) return true end
	if sel == "audit" then DrawAudit(self, tab) return true end
	return false
end

-- The Tonight view's "Your group: 3" button (BoardsTab DrawToolbar).
function GH:DrawMyPlanButton(tab, view)
	local b = tab.myPlan
	if not b then return end
	local mine = view == "tonight" and self:MyPlan()
	b:SetShown(mine and true or false)
	if mine then b:SetLabel(mine.group and L.PLAN_YOUR_GROUP:format(mine.group) or L.PLAN_YOUR_LINES) end
end

-- self-test / tester: the parts of the page that is shown
function GH:RaidPlanParts()
	local tab = self.boardsTab
	if not (tab and tab.plan) then return {} end
	local f, g, p = tab.plan, tab.plan.b, tab.plan.paste
	local parts = {
		{ name = "plan.bar", obj = f.bar },
		{ name = "plan.send", obj = f.send, opt = true, shownOnly = true },
		{ name = "plan.raid", obj = f.raidDD, opt = true, shownOnly = true },
	}
	if g:IsShown() then
		for _, k in ipairs({ "bossBox", "lineBox", "nameBox", "grpTitle" }) do parts[#parts + 1] = { name = "plan." .. k, obj = g[k] } end
		parts[#parts + 1] = { name = "plan.group1", obj = g.groups[1] }
		parts[#parts + 1] = { name = "plan.group8", obj = g.groups[8] }
		parts[#parts + 1] = { name = "plan.slot1", obj = g.groups[1].slots[1] }
		parts[#parts + 1] = { name = "plan.fillRole", obj = g.fillRole, opt = true, shownOnly = true }
		parts[#parts + 1] = { name = "plan.addLine", obj = g.addLine, opt = true, shownOnly = true }
	end
	if p:IsShown() then
		for _, k in ipairs({ "box", "match", "clear", "res", "copy", "selectAll" }) do parts[#parts + 1] = { name = "paste." .. k, obj = p[k] } end
	end
	return parts
end

function GH:AuditParts()
	local tab = self.boardsTab
	local f = tab and tab.audit
	if not f then return {} end
	return {
		{ name = "aud.listBox", obj = f.listBox }, { name = "aud.check", obj = f.check }, { name = "aud.res", obj = f.res },
		{ name = "aud.addName", obj = f.addName }, { name = "aud.add", obj = f.add }, { name = "aud.onlyYou", obj = f.onlyYou },
		{ name = "aud.footer", obj = f.footer },
	}
end
