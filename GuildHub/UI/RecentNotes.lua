-- Guild Hub: the Recent notes list (1.1.0, road map item 1; plans\v1.1.0-recent-notes\PLAN.md, tos.md).
-- Every pop-up note Guild Hub shows, queues or holds as a badge is also kept here, so a note missed in
-- combat or held in a dungeon can be read again. Local only: saved on this computer for this
-- character (char.recentNotes), newest first, at most 20, none older than 24 h. Nothing is sent and
-- nothing runs by itself: each row's button does one thing on its own click, with the same checks as
-- on the note, against the player's state NOW (not the saved one).
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util
local W = ns.Widgets

local KEEP_N = 20
local KEEP_SECONDS = 86400
local TEXT_MAX = 300
GH.RECENT_RULES = { n = KEEP_N, keep = KEEP_SECONDS }
GH.recentStats = { kept = 0, skipped = 0, cleared = 0 }

local function Plain(s)
	return type(s) == "string" and not U.IsSecret(s) and s ~= ""
end

-- The saved list, with too old / broken entries dropped (also cuts it to KEEP_N).
function GH:RecentNotes()
	local c = self.db and self.db.char
	if not c then return {} end
	local list = rawget(c, "recentNotes")
	if type(list) ~= "table" then
		list = {}
		c.recentNotes = list
	end
	local now = U.Now()
	for i = #list, 1, -1 do
		local n = list[i]
		-- saved by 1.1.0 / 1.1.1 (before codes were stripped): clean it once
		if type(n) == "table" and Plain(n.text) and n.text:find("[|%c]") then n.text = U.CleanText(n.text, TEXT_MAX) end
		if type(n) ~= "table" or type(n.at) ~= "number" or not Plain(n.text) or now - n.at > KEEP_SECONDS
			or i > KEEP_N then
			table.remove(list, i)
		end
	end
	return list
end

-- The text a join note shows (its own window builds it; the list needs it too).
local function JoinText(gh, name)
	local text = L.JOIN_TEXT:format(U.ShortName(name) or "?")
	local j = gh.recentJoins and gh.recentJoins[name]
	if j and Plain(j.by) then text = text .. " " .. L.JOIN_THANKS:format(j.by) end
	return text
end

-- UI\Toasts.lua QueueToast: a note that is shown, queued or held. Test notes are not kept.
function GH:RememberNote(e)
	if type(e) ~= "table" or e.kind == "test" or not (self.db and self.db.char) then return false end
	local sender = e.sender
	if sender ~= nil and not Plain(sender) then self.recentStats.skipped = self.recentStats.skipped + 1 return false end
	local text = e.text
	if e.kind == "join" and sender then text = JoinText(self, sender) end
	-- Notes can carry other players' words (mention, LFG, Don't invite reason): keep plain text only.
	-- CleanText strips colour / link / texture codes before the cut, so the cut can't split a code.
	text = Plain(text) and U.CleanText(text, TEXT_MAX) or nil
	if not text then self.recentStats.skipped = self.recentStats.skipped + 1 return false end
	local title = e.title
	if e.kind == "join" then title = L.JOIN_TITLE end
	if not Plain(title) then title = L.TOAST_TITLE end
	local list = self:RecentNotes()
	table.insert(list, 1, { at = U.Now(), kind = type(e.kind) == "string" and e.kind or "note", sender = sender,
		title = title, text = text,
		pa = type(e.planAt) == "number" and e.planAt or nil }) -- 1.1.3: which plan a later / laterStart note is about
	for i = #list, KEEP_N + 1, -1 do table.remove(list, i) end
	self.recentStats.kept = self.recentStats.kept + 1
	if self.recentFrame and self.recentFrame:IsShown() then self:FillRecentNotes() end
	self:UpdateRecentButton()
	return true
end

-- My status: "... Recent notes (N)".
function GH:UpdateRecentButton()
	if self.RefreshToday then self:RefreshToday() end
	local b = self.statusTab and self.statusTab.recent
	if not b then return end
	local n = #self:RecentNotes()
	b:SetLabel("... " .. (n > 0 and L.MY_RECENT_N:format(n) or L.MY_RECENT))
end

function GH:ClearRecentNotes()
	local c = self.db and self.db.char
	if c then c.recentNotes = {} end
	self.recentStats.cleared = self.recentStats.cleared + 1
	if self.recentFrame and self.recentFrame:IsShown() then self:FillRecentNotes() end
	self:UpdateRecentButton()
end

------------------------------------------------------------------------
-- The buttons a row gets, rebuilt from the saved kind + sender (a function can't be saved).
-- Each entry: { text, ok = bool, why = tooltip line or nil, run = fn }. Checked live on every draw.
------------------------------------------------------------------------
local PERSON = { lfg = true, help = true, rez = true, mention = true, zone = true, offer = true, fav = true, kudos = true }

local function WhisperState(gh, name)
	if gh:IsMyChar(name) then return false, L.ACT_WHY.self end
	if gh.IsIgnored and gh:IsIgnored(name) then return false, L.ACT_WHY.ignored end
	if gh:IsMuted(name) then return false, L.ACT_WHY.muted end
	if not gh:IsOnline(name) then return false, L.ACT_WHY.offline end
	return true
end

function GH:RecentNoteButtons(n)
	local out = {}
	if type(n) ~= "table" then return out end
	if n.kind == "dni" and self.OpenRecruitPage then
		out[1] = { text = L.DNI_OPEN, ok = true, run = function() GH:OpenRecruitPage("officer") return true end }
		return out
	end
	local name = n.sender
	if type(name) ~= "string" then return out end
	-- 1.1.3 LFG later: "I'm in" (or the poster's "Invite..."), then Whisper to the poster
	if n.kind == "later" or n.kind == "laterStart" then
		if self.LaterNoteButtons then
			for _, b in ipairs(self:LaterNoteButtons(n)) do out[#out + 1] = b end
		end
		if name ~= self:MyName() then
			local ok, why = WhisperState(self, name)
			out[#out + 1] = { text = L.BTN_WHISPER, ok = ok, why = why,
				run = function() if WhisperState(GH, name) then GH:WhisperMember(name) return true end end }
		end
		return out
	end
	if n.kind == "help" and self.CanHelpState then
		local ok = self:CanHelpState(name)
		out[#out + 1] = { text = L.BTN_CANHELP, ok = ok and true or false, help = true,
			run = function() return GH:CanHelp(name) end }
	end
	if PERSON[n.kind] then
		local ok, why = WhisperState(self, name)
		out[#out + 1] = { text = L.BTN_WHISPER, ok = ok, why = why,
			run = function() if WhisperState(GH, name) then GH:WhisperMember(name) return true end end }
	elseif n.kind == "join" and self.CanSayWelcome then
		local ok = self:CanSayWelcome(name) and true or false
		out[#out + 1] = { text = L.JOIN_SAY, ok = ok, why = not ok and L.RECENT_WHY_WELCOMED or nil,
			run = function() return GH:SayWelcome(name) end }
	end
	return out
end

------------------------------------------------------------------------
-- The window
------------------------------------------------------------------------
local WIN_W = 470
local ROW_H = 54
local ROWS = 6
local BTN_W = 84

local function MakeRow(f, i)
	local r = CreateFrame("Button", nil, f)
	r:SetSize(WIN_W - 28, ROW_H - 2)
	r:SetPoint("TOPLEFT", 14, -36 - (i - 1) * ROW_H)
	r:RegisterForClicks("RightButtonUp")
	local hl = r:CreateTexture(nil, "HIGHLIGHT")
	hl:SetAllPoints()
	hl:SetColorTexture(1, 1, 1, 0.05)
	r.head = W.Text(r, "GameFontNormalSmall")
	r.head:SetPoint("TOPLEFT", 2, -3)
	r.head:SetWidth(WIN_W - 28 - 2 * (BTN_W + 4) - 8)
	r.head:SetWordWrap(false)
	r.text = W.Text(r, "GameFontHighlightSmall")
	r.text:SetPoint("TOPLEFT", 2, -22)
	r.text:SetWidth(WIN_W - 32)
	r.text:SetWordWrap(true)
	if r.text.SetMaxLines then r.text:SetMaxLines(2) end
	r.buttons = {}
	for b = 1, 2 do
		local btn = W.Button(r, "", BTN_W, 18, "GameFontNormalSmall")
		if b == 1 then btn:SetPoint("TOPRIGHT", 0, -1) else btn:SetPoint("RIGHT", r.buttons[1], "LEFT", -4, 0) end
		if btn.SetMotionScriptsWhileDisabled then btn:SetMotionScriptsWhileDisabled(true) end
		btn:SetScript("OnClick", function(s)
			local d = s.entry
			if d and d.ok and type(d.run) == "function" then pcall(d.run) end
			GH:FillRecentNotes()
		end)
		btn:SetScript("OnEnter", function(s)
			local d, note = s.entry, r.note
			if not d then return end
			if d.help and note and GH.CanHelpTooltip then GH:CanHelpTooltip(s, note.sender) return end
			if d.ok or not d.why then return end
			GameTooltip:SetOwner(s, "ANCHOR_TOP")
			GameTooltip:AddLine(d.text, 1, 0.82, 0)
			GameTooltip:AddLine(d.why, 1, 0.3, 0.3, true)
			GameTooltip:Show()
		end)
		btn:SetScript("OnLeave", function() GameTooltip:Hide() end)
		btn:Hide()
		r.buttons[b] = btn
	end
	r:SetScript("OnClick", function(s, button)
		local name = s.note and s.note.sender
		if button == "RightButton" and type(name) == "string" and GH.ShowNameMenu then GH:ShowNameMenu(s, name, "recent") end
	end)
	r:SetScript("OnEnter", function(s)
		if not (s.note and s.text.IsTruncated and s.text:IsTruncated()) then return end
		GameTooltip:SetOwner(s, "ANCHOR_RIGHT")
		GameTooltip:AddLine(s.note.title, 1, 0.82, 0)
		GameTooltip:AddLine(s.note.text, 1, 1, 1, true)
		GameTooltip:Show()
	end)
	r:SetScript("OnLeave", function() GameTooltip:Hide() end)
	return r
end

function GH:CreateRecentNotes()
	if self.recentFrame then return self.recentFrame end
	local f = W.Popup("GuildHubRecentNotes", UIParent)
	f:SetSize(WIN_W, 36 + ROWS * ROW_H + 40)
	f:SetPoint("CENTER")
	f:SetFrameStrata("DIALOG")
	f:SetToplevel(true)
	f:EnableMouse(true)
	f:SetMovable(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", function(s) if not InCombatLockdown() then s:StartMoving() end end)
	f:SetScript("OnDragStop", function(s) s:StopMovingOrSizing() end)
	f.title = W.Text(f, "GameFontNormal", L.RECENT_TITLE)
	f.title:SetPoint("TOPLEFT", 14, -12)
	local close = CreateFrame("Button", nil, f, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", -2, -2)
	f.closeButton = close
	f.empty = W.Text(f, "GameFontDisable", L.RECENT_EMPTY)
	f.empty:SetPoint("TOP", 0, -70)
	f.rows = {}
	for i = 1, ROWS do f.rows[i] = MakeRow(f, i) end
	f.offset = 0
	f:EnableMouseWheel(true)
	f:SetScript("OnMouseWheel", function(s, delta)
		local n = #GH:RecentNotes()
		s.offset = math.max(0, math.min(math.max(0, n - ROWS), (s.offset or 0) - delta))
		GH:FillRecentNotes()
	end)
	f.more = W.Text(f, "GameFontDisableSmall")
	f.more:SetPoint("BOTTOMLEFT", 16, 14)
	f.clear = W.Button(f, L.RECENT_CLEAR, 80, 22, "GameFontNormalSmall")
	f.clear:SetPoint("BOTTOMRIGHT", -12, 10)
	f.clear:SetScript("OnClick", function() GH:ClearRecentNotes() end)
	W.Tooltip(f.clear, L.RECENT_CLEAR_TIP)
	f:SetScript("OnHide", function() GameTooltip:Hide() end)
	tinsert(UISpecialFrames, "GuildHubRecentNotes") -- Esc closes it
	f:Hide()
	self.recentFrame = f
	return f
end

function GH:FillRecentNotes()
	local f = self.recentFrame
	if not f then return end
	local list = self:RecentNotes()
	local n = #list
	f.offset = math.max(0, math.min(f.offset or 0, math.max(0, n - ROWS)))
	local now = U.Now()
	for i, r in ipairs(f.rows) do
		local note = list[f.offset + i]
		r.note = note
		r:SetShown(note ~= nil)
		if note then
			r.head:SetText(note.title .. "  |cff999999" .. L.AGO:format(U.Ago(math.max(0, now - note.at))) .. "|r")
			r.text:SetText(note.text)
			local btns = self:RecentNoteButtons(note)
			for b, btn in ipairs(r.buttons) do
				local d = btns[b]
				btn.entry = d
				btn:SetShown(d ~= nil)
				if d then
					btn:SetLabel(d.text)
					btn:SetEnabled(d.ok)
					if btn.SetGreyed then btn:SetGreyed(not d.ok) end
				end
			end
		end
	end
	f.empty:SetShown(n == 0)
	f.clear:SetEnabled(n > 0)
	if f.clear.SetGreyed then f.clear:SetGreyed(n == 0) end
	local below = n - f.offset - ROWS
	f.more:SetText(below > 0 and L.MINI_MORE:format(below) or "")
	f.title:SetText(n > 0 and L.RECENT_TITLE_N:format(n) or L.RECENT_TITLE)
end

-- Minimap quick menu and My status: open (or close) the list. Its own window; no main window needed.
function GH:ToggleRecentNotes()
	local f = self:CreateRecentNotes()
	if f:IsShown() then f:Hide() return false end
	f.offset = 0
	self:FillRecentNotes()
	f:Show()
	self.recentStats.opened = (self.recentStats.opened or 0) + 1
	return true
end
