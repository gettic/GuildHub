-- Guild Hub: LFG later windows (1.1.3; logic in Features\Later.lua, plans\v1.1.3-lfg-later\PLAN.md, tos.md).
--   GuildHubLaterPopup  - "Plan later...": dungeon, time (your clock, today), note, Post / Update, Clear, Invite...
--   GuildHubLaterInvite - the poster's Invite list: one Invite button per joiner = one InviteUnit per click
--                         (no "Invite all", nothing on open, nothing from a timer; tos.md 3)
--   GuildHubLaterPlans  - "Plans (N)" in My status: today's plans in the guild, each with I'm in / I'm out
-- Every button acts only on its own click and re-checks its state on that click.
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util
local W = ns.Widgets

local POP_W, POP_H = 310, 222
local INV_W, INV_ROWS = 320, 10
local PLANS_W, PLANS_ROWS = 380, 8

local function DungeonLabel(i)
	local e = GH.DUNGEONS[i]
	if not e then return L.LATER_POP_PICK end
	if e.min == e.max then return ("%s (%d)"):format(e.name, e.min) end
	return ("%s (%d-%d)"):format(e.name, e.min, e.max)
end

local function Picks()
	local list = {}
	for _, i in ipairs(GH.DUNGEON_ORDER or {}) do if i > 0 then list[#list + 1] = i end end
	return list
end

local function Draggable(f)
	f:SetFrameStrata("DIALOG")
	f:SetToplevel(true)
	f:EnableMouse(true)
	f:SetMovable(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", function(s) if not InCombatLockdown() then s:StartMoving() end end)
	f:SetScript("OnDragStop", function(s) s:StopMovingOrSizing() end)
end

local function Place(f)
	f:ClearAllPoints()
	local panel = GH.statusTab and GH.statusTab.panel
	if panel and panel.IsVisible and panel:IsVisible() then
		f:SetPoint("TOPRIGHT", panel, "TOPLEFT", -6, 0)
	else
		f:SetPoint("CENTER")
	end
end

local function TipWhy(button, title, why)
	button:SetScript("OnEnter", function(s)
		local text = s.why or why
		if not text then return end
		GameTooltip:SetOwner(s, "ANCHOR_RIGHT")
		GameTooltip:AddLine(s.tipTitle or title, 1, 0.82, 0)
		GameTooltip:AddLine(text, 1, 0.5, 0.3, true)
		GameTooltip:Show()
	end)
	button:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

------------------------------------------------------------------------
-- The "Plan later..." popup
------------------------------------------------------------------------
function GH:CreateLaterPopup()
	if self.laterPopup then return self.laterPopup end
	local f = W.Popup("GuildHubLaterPopup", UIParent)
	f:SetSize(POP_W, POP_H)
	f:SetPoint("CENTER")
	Draggable(f)
	f.title = W.Text(f, "GameFontNormal", L.LATER_TITLE)
	f.title:SetPoint("TOPLEFT", 14, -12)
	f.title:SetWidth(POP_W - 50)
	local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", -2, -2)
	f.closeButton = close

	f.lblDungeon = W.Text(f, "GameFontNormalSmall", L.LATER_POP_DUNGEON)
	f.lblDungeon:SetPoint("TOPLEFT", 14, -44)
	local dd = W.Dropdown(f, 206)
	if dd then
		dd:SetupMenu(function(_, root)
			local grid = root.SetGridMode and MenuConstants and MenuConstants.VerticalGridDirection
			if not (grid and pcall(root.SetGridMode, root, MenuConstants.VerticalGridDirection, 2)) then
				if root.SetScrollMode then pcall(root.SetScrollMode, root, 400) end
			end
			for _, i in ipairs(Picks()) do
				root:CreateRadio(DungeonLabel(i), function() return f.pickD == i end, function()
					f.pickD = i
					GH:FillLaterPopup()
				end)
			end
		end)
	else
		dd = W.Button(f, "", 206, 22, "GameFontNormalSmall")
		dd:RegisterForClicks("LeftButtonUp", "RightButtonUp")
		dd:SetScript("OnClick", function(_, button) -- left: next, right: back (the list has no "any")
			local list, cur = Picks(), 0
			for k, i in ipairs(list) do if i == f.pickD then cur = k end end
			local step = button == "RightButton" and -1 or 1
			if cur == 0 then cur = step == 1 and 0 or 1 end
			f.pickD = list[(cur - 1 + step) % #list + 1]
			GH:FillLaterPopup()
		end)
	end
	dd:SetPoint("TOPLEFT", 82, -38)
	f.dungeon = dd

	f.lblTime = W.Text(f, "GameFontNormalSmall", L.LATER_POP_TIME)
	f.lblTime:SetPoint("TOPLEFT", 14, -78)
	f.time = W.EditBox(f, 64, 22, 7, L.LATER_POP_TIME_HINT)
	f.time:SetPoint("TOPLEFT", 88, -74)
	f.time:SetScript("OnEnterPressed", function() GH:LaterPopupPost() end)
	f.time:SetScript("OnEscapePressed", function(s) s:ClearFocus() end)
	f.clock = W.Text(f, "GameFontDisableSmall", L.LATER_POP_CLOCK)
	f.clock:SetPoint("LEFT", f.time, "RIGHT", 10, 0)

	f.lblNote = W.Text(f, "GameFontNormalSmall", L.LATER_POP_NOTE)
	f.lblNote:SetPoint("TOPLEFT", 14, -110)
	f.note = W.EditBox(f, 200, 22, GH.NOTE_LETTERS or 60, L.NOTE_HINT)
	f.note:SetPoint("TOPLEFT", 88, -106)
	f.note:SetScript("OnEnterPressed", function() GH:LaterPopupPost() end)
	f.note:SetScript("OnEscapePressed", function(s) s:ClearFocus() end)

	f.err = W.Text(f, "GameFontNormalSmall")
	f.err:SetPoint("TOPLEFT", 14, -138)
	f.err:SetWidth(POP_W - 28)
	f.err:SetTextColor(1, 0.35, 0.3)
	f.who = W.Text(f, "GameFontHighlightSmall")
	f.who:SetPoint("TOPLEFT", 14, -158)
	f.who:SetWidth(POP_W - 28)
	f.who:SetWordWrap(true)
	if f.who.SetMaxLines then f.who:SetMaxLines(2) end

	f.post = W.Button(f, L.LATER_POP_POST, 86, 22)
	f.post:SetPoint("BOTTOMLEFT", 14, 12)
	f.post:SetScript("OnClick", function() GH:LaterPopupPost() end)
	f.invite = W.Button(f, L.LATER_INVITE_BTN, 86, 22)
	f.invite:SetPoint("BOTTOM", 0, 12)
	f.invite:SetScript("OnClick", function() GH:ShowLaterInvite() end)
	f.clear = W.Button(f, L.LATER_POP_CLEAR, 86, 22)
	f.clear:SetPoint("BOTTOMRIGHT", -14, 12)
	f.clear:SetScript("OnClick", function()
		if GH:ClearLater() then GH:Msg(L.LATER_CLEARED) end
		GH:FillLaterPopup(true)
	end)
	f:SetScript("OnHide", function() GameTooltip:Hide() end)
	tinsert(UISpecialFrames, "GuildHubLaterPopup") -- Esc closes it
	f:Hide()
	self.laterPopup = f
	return f
end

-- Self-test / offline tester: the popup's parts.
function GH:LaterPopupParts()
	local f = self:CreateLaterPopup()
	return {
		{ name = "later.popup", obj = f }, { name = "later.dungeon", obj = f.dungeon }, { name = "later.time", obj = f.time },
		{ name = "later.note", obj = f.note }, { name = "later.post", obj = f.post }, { name = "later.clear", obj = f.clear },
		{ name = "later.close", obj = f.closeButton },
	}
end

function GH:FillLaterPopup(reset)
	local f = self.laterPopup
	if not f then return end
	local own = self:OwnLater()
	if reset then
		if own then
			f.pickD = own.d
			f.time:SetText(U.LocalClock(own.at))
			f.note:SetText(own.t or "")
		else
			-- start from the LFG dungeon you have set, if any
			local st = self:GetOwnStatus() or {}
			local d = self:IsStatusFresh(st) and st.p == "lfg" and GH.LaterValidDungeon(st.d) or nil
			f.pickD = d or f.pickD
			f.time:SetText("")
			f.note:SetText("")
		end
		f.err:SetText("")
	end
	f.title:SetText(own and (L.LATER_TITLE .. ": " .. self:LaterText(own)) or L.LATER_TITLE)
	f.dungeon:SetLabel(f.pickD and DungeonLabel(f.pickD) or L.LATER_POP_PICK)
	f.post:SetLabel(own and L.LATER_POP_UPDATE or L.LATER_POP_POST)
	f.clear:SetShown(own ~= nil)
	local joiners = own and self:LaterJoiners() or {}
	f.invite:SetShown(#joiners > 0)
	if own then
		if #joiners == 0 then
			f.who:SetText(L.LATER_POP_NOBODY)
		else
			local names = {}
			for _, j in ipairs(joiners) do names[#names + 1] = U.ClassColored(j.name, j.class) end
			f.who:SetText(L.LATER_TIP_IN:format(table.concat(names, ", ")))
		end
	else
		f.who:SetText("")
	end
end

-- Post / Update (the button, or Enter in a box): the typed time read on the player's clock.
function GH:LaterPopupPost()
	local f = self.laterPopup
	if not f then return false end
	local why
	local at
	if not GH.LaterValidDungeon(f.pickD) then
		why = "dungeon"
	else
		at, why = self:ParseLaterTime(f.time:GetText() or "")
	end
	if not why then
		local ok, why2 = self:PostLater(f.pickD, at, f.note:GetText())
		if not ok then why = why2 end
	end
	if why then
		f.err:SetText(L.LATER_WHY_TIME[why] or L.LATER_WHY[why] or tostring(why))
		return false
	end
	f.time:ClearFocus()
	f.note:ClearFocus()
	self:FillLaterPopup(true)
	return true
end

function GH:ShowLaterPopup()
	local f = self:CreateLaterPopup()
	Place(f)
	self:FillLaterPopup(true)
	f:Show()
	return f
end

function GH:ToggleLaterPopup()
	local f = self:CreateLaterPopup()
	if f:IsShown() then f:Hide() return false end
	self:ShowLaterPopup()
	return true
end

------------------------------------------------------------------------
-- The Invite list (poster): one row per joiner, one Invite per click
------------------------------------------------------------------------
function GH:CreateLaterInvite()
	if self.laterInvite then return self.laterInvite end
	local f = W.Popup("GuildHubLaterInvite", UIParent)
	f:SetSize(INV_W, 60 + INV_ROWS * 22)
	f:SetPoint("CENTER")
	Draggable(f)
	f.title = W.Text(f, "GameFontNormal")
	f.title:SetPoint("TOPLEFT", 14, -12)
	f.title:SetWidth(INV_W - 50)
	local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", -2, -2)
	f.closeButton = close
	f.hint = W.Text(f, "GameFontDisableSmall", L.LATER_INVITE_HINT)
	f.hint:SetPoint("BOTTOMLEFT", 14, 10)
	f.empty = W.Text(f, "GameFontDisable", L.LATER_INVITE_EMPTY)
	f.empty:SetPoint("TOP", 0, -50)
	f.rows = {}
	for i = 1, INV_ROWS do
		local r = CreateFrame("Button", nil, f)
		r:SetSize(INV_W - 24, 20)
		r:SetPoint("TOPLEFT", 12, -34 - (i - 1) * 22)
		r:RegisterForClicks("RightButtonUp")
		local hl = r:CreateTexture(nil, "HIGHLIGHT")
		hl:SetAllPoints()
		hl:SetColorTexture(1, 1, 1, 0.06)
		r.name = W.Text(r, "GameFontHighlightSmall")
		r.name:SetPoint("LEFT", 2, 0)
		r.name:SetWidth(130)
		r.lvl = W.Text(r, "GameFontHighlightSmall", nil, "RIGHT")
		r.lvl:SetPoint("LEFT", 134, 0)
		r.lvl:SetWidth(22)
		r.state = W.Text(r, "GameFontDisableSmall")
		r.state:SetPoint("LEFT", 164, 0)
		r.state:SetWidth(INV_W - 24 - 164 - 64)
		r.invite = W.Button(r, L.BTN_INVITE, 56, 18, "GameFontNormalSmall")
		r.invite:SetPoint("RIGHT", 0, 0)
		if r.invite.SetMotionScriptsWhileDisabled then r.invite:SetMotionScriptsWhileDisabled(true) end
		-- one click = one InviteUnit for this one name (state checked again inside LaterInvite)
		r.invite:SetScript("OnClick", function()
			if r.member and not f.testRows and GH:LaterInvite(r.member) then GH:FillLaterInvite() end
		end)
		r.invite:SetScript("OnEnter", function(s)
			if not r.member then return end
			local ok, why = GH:LaterInviteState(r.member)
			if ok then return end
			GameTooltip:SetOwner(s, "ANCHOR_RIGHT")
			GameTooltip:AddLine(L.BTN_INVITE, 1, 0.82, 0)
			local text = why == "ingroupthem" and L.INVITE_IN_GROUP or L.ACT_WHY[why] or why
			GameTooltip:AddLine((tostring(text):gsub("%%d", "0")), 1, 0.3, 0.3, true)
			GameTooltip:Show()
		end)
		r.invite:SetScript("OnLeave", function() GameTooltip:Hide() end)
		r:SetScript("OnClick", function(s, button)
			if button == "RightButton" and s.member and GH.ShowNameMenu then GH:ShowNameMenu(s, s.member, "later") end
		end)
		f.rows[i] = r
	end
	f:SetScript("OnHide", function() GameTooltip:Hide() end)
	tinsert(UISpecialFrames, "GuildHubLaterInvite")
	f:Hide()
	self.laterInvite = f
	return f
end

-- testRows (self-test / offline tester only): { { name, class, level, online } }; their buttons never invite.
function GH:ShowLaterInvite(testRows)
	local f = self:CreateLaterInvite()
	f.testRows = type(testRows) == "table" and testRows or nil
	Place(f)
	self:FillLaterInvite()
	f:Show()
	return f
end

function GH:FillLaterInvite()
	local f = self.laterInvite
	if not f then return end
	local list = f.testRows or self:LaterJoiners()
	local own = self:OwnLater()
	f.title:SetText(L.LATER_INVITE_TITLE:format(own and self:LaterShort(own.d) or L.LATER_TITLE, #list))
	for i, r in ipairs(f.rows) do
		local m = list[i]
		r.member = m and m.name
		r:SetShown(m ~= nil)
		if m then
			r.name:SetText(U.ClassColored(m.name, m.class))
			r.lvl:SetText(tostring(m.level or "?"))
			local ok, why = self:LaterInviteState(m.name)
			if f.testRows then ok, why = m.online ~= false, (m.online == false) and "offline" or nil end
			r.state:SetText(why == "offline" and L.ACT_WHY.offline or "")
			r.invite:SetEnabled(ok and true or false)
			r.invite:SetGreyed(not ok)
		end
	end
	f.empty:SetShown(#list == 0)
	f:SetHeight(60 + math.max(1, math.min(#list, INV_ROWS)) * 22)
end

------------------------------------------------------------------------
-- "Plans (N)": today's plans with I'm in / I'm out (Q6)
------------------------------------------------------------------------
function GH:CreateLaterPlans()
	if self.laterPlans then return self.laterPlans end
	local f = W.Popup("GuildHubLaterPlans", UIParent)
	f:SetSize(PLANS_W, 60 + PLANS_ROWS * 24)
	f:SetPoint("CENTER")
	Draggable(f)
	f.title = W.Text(f, "GameFontNormal", L.PLANS_TITLE)
	f.title:SetPoint("TOPLEFT", 14, -12)
	local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", -2, -2)
	f.closeButton = close
	f.empty = W.Text(f, "GameFontDisable", L.PLANS_EMPTY)
	f.empty:SetPoint("TOP", 0, -50)
	f.hint = W.Text(f, "GameFontDisableSmall", L.MATCH_HINT)
	f.hint:SetPoint("BOTTOMLEFT", 14, 10)
	f.rows = {}
	for i = 1, PLANS_ROWS do
		local r = CreateFrame("Button", nil, f)
		r:SetSize(PLANS_W - 24, 22)
		r:SetPoint("TOPLEFT", 12, -34 - (i - 1) * 24)
		r:RegisterForClicks("RightButtonUp")
		local hl = r:CreateTexture(nil, "HIGHLIGHT")
		hl:SetAllPoints()
		hl:SetColorTexture(1, 1, 1, 0.06)
		r.name = W.Text(r, "GameFontHighlightSmall")
		r.name:SetPoint("LEFT", 2, 0)
		r.name:SetWidth(100)
		r.text = W.Text(r, "GameFontHighlightSmall")
		r.text:SetPoint("LEFT", 106, 0)
		r.text:SetWidth(PLANS_W - 24 - 106 - 86)
		r.button = W.Button(r, L.LATER_IN, 80, 20, "GameFontNormalSmall")
		r.button:SetPoint("RIGHT", 0, 0)
		if r.button.SetMotionScriptsWhileDisabled then r.button:SetMotionScriptsWhileDisabled(true) end
		r.button:SetScript("OnClick", function()
			local e = r.entry
			if not e then return end
			if e.own then GH:ShowLaterPopup() return end
			if e.mine then return end
			GH:JoinLater(e.name)
			GH:FillLaterPlans()
		end)
		TipWhy(r.button, L.LATER_TITLE)
		r:SetScript("OnEnter", function(s)
			local e = s.entry
			if not e then return end
			GameTooltip:SetOwner(s, "ANCHOR_RIGHT")
			GameTooltip:AddLine(U.ClassColored(e.name, GH.roster[e.name] and GH.roster[e.name].class))
			for _, ln in ipairs(GH:LaterTooltipLines(e.name, e.plan)) do
				GameTooltip:AddLine(ln[1], ln[2], ln[3], ln[4], true)
			end
			GameTooltip:Show()
		end)
		r:SetScript("OnLeave", function() GameTooltip:Hide() end)
		r:SetScript("OnClick", function(s, button)
			if button == "RightButton" and s.entry and GH.ShowNameMenu then GH:ShowNameMenu(s, s.entry.name, "later") end
		end)
		f.rows[i] = r
	end
	f:SetScript("OnHide", function() GameTooltip:Hide() end)
	tinsert(UISpecialFrames, "GuildHubLaterPlans")
	f:Hide()
	self.laterPlans = f
	return f
end

function GH:FillLaterPlans()
	local f = self.laterPlans
	if not f then return end
	local list = self:LaterPlans()
	f.title:SetText(#list > 0 and L.PLANS_TITLE_N:format(#list) or L.PLANS_TITLE)
	for i, r in ipairs(f.rows) do
		local e = list[i]
		r.entry = e
		r:SetShown(e ~= nil)
		if e then
			r.name:SetText(U.ClassColored(e.name, self.roster[e.name] and self.roster[e.name].class))
			local text = self:LaterText(e.plan)
			if not e.own and not self:IsOnline(e.name) then text = L.LATER_OFFLINE:format(text) end
			r.text:SetText(text)
			local label, ok, why
			if e.own then
				label, ok = L.PLANS_YOURS, true
			elseif e.mine then
				label, ok, why = L.PLANS_ALT, false, L.LATER_WHY.self
			else
				label, ok, why = self:LaterButton(e.name)
				local hint = self:LaterLevelHint(e.plan.d)
				if ok and hint then why = hint end
			end
			r.button:SetLabel(label)
			r.button.why = why
			r.button.tipTitle = label
			r.button:SetEnabled(ok and true or false)
			r.button:SetGreyed(not ok)
		end
	end
	f.empty:SetShown(#list == 0)
	f:SetHeight(60 + math.max(1, math.min(#list, PLANS_ROWS)) * 24)
end

function GH:ToggleLaterPlans()
	local f = self:CreateLaterPlans()
	if f:IsShown() then f:Hide() return false end
	Place(f)
	self:FillLaterPlans()
	f:Show()
	return true
end

------------------------------------------------------------------------
-- My status: the "Plan later..." button (own plan's text when there is one) and "Plans (N)"
------------------------------------------------------------------------
function GH:UpdateLaterButtons()
	local tab = self.statusTab
	if not (tab and tab.later) then return end
	local own = self:OwnLater()
	local open = own and self:LaterPlan(self:MyName())
	tab.later:SetLabel(open and self:LaterText(open) or L.MY_LATER)
	tab.later:SetActive(open ~= nil)
	local n = #self:LaterPlans()
	tab.plans:SetLabel(n > 0 and L.MY_PLANS_N:format(n) or L.MY_PLANS)
end

-- Something about plans changed: the open windows follow.
function GH:LaterUIChanged()
	self:UpdateLaterButtons()
	if self.laterPopup and self.laterPopup:IsShown() then self:FillLaterPopup() end
	if self.laterInvite and self.laterInvite:IsShown() then self:FillLaterInvite() end
	if self.laterPlans and self.laterPlans:IsShown() then self:FillLaterPlans() end
	if self.recentFrame and self.recentFrame:IsShown() and self.FillRecentNotes then self:FillRecentNotes() end
end
