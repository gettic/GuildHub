-- Guild Hub: Raid > Tonight. The next guild event with your answer, five counts (a click shows only those
-- people), one card per raider with what they still miss, and the picked raider's details with your own marks.
-- In a raid group the cards are its members; before that, the level 60 guildmates online who share raid info.
-- It is a view of the "boards" frame (UI\BoardsTab.lua) and only reads what Features\Raid.lua and
-- Features\RaidNight.lua know: nothing is whispered, summoned or sent, except your own calendar answer and marks.
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util
local W = ns.Widgets

local SIDE_W = 206
local AREA_W = GH.PAGE_W - 6 - SIDE_W - 12
local COLS, CARD_GAP, CARD_H, HEAD_H = 4, 7, 56, 20
local CARD_W = math.floor((AREA_W - (COLS - 1) * CARD_GAP) / COLS)
local TILES_Y, TILE_H, CARDS_Y = -54, 56, -120
local AREA_H = GH.PAGE_H + CARDS_Y - 4
local REPAIR_AT = 50  -- % durability
local REAGENTS_LOW = 5
local ORDER = { "t", "h", "d", "u" }
local C = W.COLOR

local function Btn(parent, text, w, onClick)
	local b = W.Button(parent, text, w, 22)
	if b.SetMotionScriptsWhileDisabled then b:SetMotionScriptsWhileDisabled(true) end
	b:SetScript("OnClick", onClick)
	return b
end

local function Enable(b, on)
	b:SetEnabled(on and true or false)
	if b.SetGreyed then b:SetGreyed(not on) end
	if b.plain then b:SetAlpha(on and 1 or 0.45) end
end

local function ReagentName(class)
	local id = GH.REAGENTS[class or ""]
	local get = C_Item and C_Item.GetItemNameByID or GetItemInfo
	if not id or type(get) ~= "function" then return nil end
	local ok, name = pcall(get, id)
	return ok and type(name) == "string" and not U.IsSecret(name) and name or nil
end

------------------------------------------------------------------------
-- Who, and what they still miss
------------------------------------------------------------------------
-- One raider's open points, worst first: { { key, text, color }, ... }. r = a row of GH:BuildRaidRows; a field
-- that you don't share yourself is not used (fair trade).
function GH:RaidIssues(r, raid)
	local out = {}
	local function add(key, text, color) out[#out + 1] = { key = key, text = text, color = color } end
	if r.away then add("away", L.TNP_AWAY, C.head) end
	local lock = r.lk and self:RaidFieldShared("lk") and r.lk[raid.d]
	if lock then add("saved", L.TNP_SAVED:format(lock.k, lock.n), C.orange) end
	if r.du and r.du <= REPAIR_AT and self:RaidFieldShared("du") then add("repair", L.TNP_REPAIR:format(r.du), C.orange) end
	if raid.key == "ony" and r.attune and r.attune ~= "done" and self:RaidFieldShared("at") then
		add("attune", r.attune == "none" and L.TNP_NOT_ATTUNED or L.TNP_ATTUNE:format(r.step, r.steps), C.amber)
	end
	if r.rg and r.rg >= 0 and r.rg < REAGENTS_LOW and self:RaidFieldShared("rg") then
		add("reagents", ("%d %s"):format(r.rg, ReagentName(r.class) or L.TNP_REAGENTS), C.yellow)
	end
	local tk = r.tk or 0
	if bit.band(tk, self.TK.summon) ~= 0 then add("summon", L.TNP_SUMMON, C.blue) end
	if bit.band(tk, self.TK.late) ~= 0 then add("late", L.TNP_LATE, C.yellow) end
	return out
end

-- The people on the page: rows of BuildRaidRows with .issues, .ready, .away, .click, .roleKey; inRaid.
function GH:TonightPeople()
	local raid = self:TonightRaid()
	local inRaid = IsInRaid and IsInRaid() and true or false
	local list, byName = {}, {}
	local shared = self:CanUse("raid")
	for _, r in ipairs(self:BuildRaidRows({ only60 = not inRaid, hideOffline = not inRaid })) do byName[r.name] = r end
	if inRaid then
		local queue = {}
		for _, q in ipairs(self:BuildSummonRows() or {}) do if not q.header then queue[q.name] = q end end
		for name in pairs(self:RaidRoster()) do
			local q = queue[name]
			local r = byName[name] or { name = name, class = q and q.class, state = "none" }
			r.zone = q and q.zone or r.zone
			r.away = q and not q.here or nil
			r.lock = q and q.class == "WARLOCK" or nil
			list[#list + 1] = r
		end
	else
		for name, r in pairs(byName) do
			if r.state == "addon" and (r.isSelf or not self:IsIgnored(name)) then list[#list + 1] = r end
		end
	end
	for _, r in ipairs(list) do
		if not shared and not r.isSelf then -- fair trade: only what the raid list itself shows
			r.at, r.attune, r.lk, r.res, r.du, r.rg, r.tk, r.role, r.hidden = nil, nil, nil, nil, nil, nil, nil, nil, true
		end
		r.issues = self:RaidIssues(r, raid)
		r.click = r.tk and bit.band(r.tk, self.TK.click) ~= 0 or nil
		r.known = not r.hidden and (r.at or r.du or r.rg or r.lk) and true or false -- something to judge by
		r.ready = r.known and #r.issues == 0
		r.roleKey = r.role and r.role:sub(1, 1) or "u"
	end
	table.sort(list, function(a, b) return a.name < b.name end)
	return list, inRaid
end

-- The counts over the cards: { key, n (or "6 / 12"), label, color, match = fn(row) }.
function GH:TonightTiles(list)
	local function has(key) return function(r) for _, i in ipairs(r.issues) do if i.key == key then return true end end return false end end
	local raid = self:TonightRaid()
	local tiles = {
		{ key = "ready", label = L.TNP_T_READY, color = C.good, match = function(r) return r.ready end },
		{ key = "repair", label = L.TNP_T_REPAIR, color = C.orange, match = has("repair") },
		raid.key == "ony" and { key = "attune", label = L.TNP_T_ATTUNE, color = C.amber, match = has("attune") }
			or { key = "saved", label = L.TNP_T_SAVED, color = C.amber, match = has("saved") },
		{ key = "reagents", label = L.TNP_T_REAGENTS, color = C.yellow, match = has("reagents") },
		-- who wants a summon, and who can help: warlocks, and those who click at the stone
		{ key = "summon", label = L.TNP_T_SUMMON, color = C.blue, match = has("summon"),
			show = function(r) return r.lock or r.click or r.away or has("summon")(r) end },
	}
	for _, t in ipairs(tiles) do
		t.n = 0
		for _, r in ipairs(list) do if t.match(r) then t.n = t.n + 1 end end
	end
	tiles[1].text = L.TNP_OF:format(tiles[1].n, #list)
	return tiles
end

------------------------------------------------------------------------
-- Building
------------------------------------------------------------------------
local function MakeTile(f, i)
	local w = (GH.PAGE_W - 6 - 4 * 8) / 5
	local b = CreateFrame("Button", nil, f)
	b:SetSize(w, TILE_H)
	b:SetPoint("TOPLEFT", 2 + (i - 1) * (w + 8), TILES_Y)
	b.box = W.Box(b, nil, W.SKIN.rule)
	b.bar = b:CreateTexture(nil, "BORDER")
	b.bar:SetPoint("TOPLEFT")
	b.bar:SetPoint("TOPRIGHT")
	b.bar:SetHeight(2)
	b.n = W.Text(b, "GameFontNormalHuge")
	b.n:SetPoint("TOPLEFT", 12, -10)
	b.text = W.Text(b, "GameFontHighlightSmall")
	b.text:SetPoint("TOPLEFT", 12, -36)
	b.text:SetWidth(w - 20)
	W.RowHighlight(b)
	b:SetScript("OnClick", function()
		f.filter = f.filter ~= b.key and b.key or nil
		f.offset = 0
		GH:DrawTonightPage()
	end)
	W.Tooltip(b, L.TNP_TILE_TIP)
	return b
end

local function MakeCard(f)
	local b = CreateFrame("Button", nil, f.area)
	b:SetSize(CARD_W, CARD_H)
	b.box = W.Box(b)
	b.bar = b:CreateTexture(nil, "BORDER")
	b.bar:SetPoint("TOPLEFT")
	b.bar:SetPoint("BOTTOMLEFT")
	b.bar:SetWidth(3)
	b.role = b:CreateTexture(nil, "ARTWORK")
	b.role:SetSize(16, 16)
	b.role:SetPoint("TOPRIGHT", -7, -7)
	b.mark = W.Text(b, "GameFontNormalSmall", nil, "RIGHT")
	b.mark:SetPoint("TOPRIGHT", -9, -8)
	b.name = W.Text(b, "GameFontHighlight")
	b.name:SetPoint("TOPLEFT", 12, -7)
	b.name:SetWidth(CARD_W - 38)
	b.lines = {}
	for i = 1, 2 do
		local t = W.Text(b, "GameFontHighlightSmall")
		t:SetPoint("TOPLEFT", 12, -24 - (i - 1) * 14)
		t:SetWidth(CARD_W - 18)
		b.lines[i] = t
	end
	W.RowHighlight(b)
	b:SetScript("OnClick", function(s, button)
		if button == "RightButton" or not s.member then return end
		f.picked = s.member
		GH:DrawTonightPage()
	end)
	b:SetScript("OnEnter", function(s)
		if not s.data or (InCombatLockdown and InCombatLockdown()) then return end
		GameTooltip:SetOwner(s, "ANCHOR_CURSOR")
		GameTooltip:AddLine(U.ClassColored(s.data.name, s.data.class))
		for _, i in ipairs(s.data.issues) do GameTooltip:AddLine(i.text, i.color[1], i.color[2], i.color[3]) end
		if #s.data.issues == 0 then GameTooltip:AddLine(s.data.known and L.TNP_READY or L.TNP_NO_INFO, 1, 1, 1) end
		if s.data.click then GameTooltip:AddLine(L.TICK_CLICK, 0.7, 0.7, 0.7) end
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	GH:NameMenuOnRow(b, function(s) return s.member end, "boards")
	return b
end

local function BuildSide(f)
	local s = W.Inset(f)
	s:SetPoint("TOPRIGHT", -4, CARDS_Y)
	s:SetPoint("BOTTOMRIGHT", -4, 4)
	s:SetWidth(SIDE_W)
	f.side = s
	s.icon = s:CreateTexture(nil, "ARTWORK")
	s.icon:SetSize(34, 34)
	s.icon:SetPoint("TOPLEFT", 13, -13)
	s.name = W.Text(s, "GameFontHighlight")
	s.name:SetPoint("TOPLEFT", 56, -15)
	s.name:SetWidth(SIDE_W - 66)
	s.sub = W.Text(s, "GameFontHighlightSmall")
	s.sub:SetPoint("TOPLEFT", 56, -32)
	s.sub:SetWidth(SIDE_W - 62)
	s.sub:SetTextColor(C.quiet[1], C.quiet[2], C.quiet[3])
	s.facts = {}
	for i = 1, 5 do
		local r = W.Line(s, SIDE_W - 26, 24)
		r:SetPoint("TOPLEFT", 13, -56 - (i - 1) * 24)
		r:EnableMouse(false)
		r.left:SetTextColor(C.head[1], C.head[2], C.head[3])
		s.facts[i] = r
	end
	s.whisper = Btn(s, L.BTN_WHISPER, 86, function() if f.picked then GH:WhisperMember(f.picked) end end)
	s.whisper:SetPoint("TOPLEFT", 13, -188)
	s.invite = Btn(s, L.BTN_INVITE, 86, function() if f.picked then GH:InviteMember(f.picked) end end)
	s.invite:SetPoint("LEFT", s.whisper, "RIGHT", 8, 0)
	-- your own marks for tonight
	local cap = W.Caption(s, L.TNP_ME)
	cap:SetPoint("TOPLEFT", 13, -232)
	local function Tick(text, bitv, i, tip)
		local b = W.Chip(s, text, SIDE_W - 26, 24)
		b:SetPoint("TOPLEFT", 13, -252 - (i - 1) * 28)
		b:SetScript("OnClick", function() GH:SetRaidTick(bitv, not GH:RaidTick(bitv)); GH:DrawTonightPage() end)
		W.Tooltip(b, tip)
		return b
	end
	f.tSummon = Tick(L.TICK_SUMMON, GH.TK.summon, 1, L.TICK_SUMMON_TIP)
	f.tClick = Tick(L.TNP_CLICK, GH.TK.click, 2, L.TICK_CLICK_TIP)
	f.tLate = Tick(L.TICK_LATE, GH.TK.late, 3, L.TICK_LATE_TIP)
	s.note = W.Text(s, "GameFontDisableSmall", L.TNP_ME_NOTE)
	s.note:SetPoint("BOTTOMLEFT", 13, 10)
	s.note:SetWidth(SIDE_W - 26)
	s.note:SetWordWrap(true)
end

function GH:BuildTonightPage(tab, page)
	local f = CreateFrame("Frame", nil, page)
	f:SetAllPoints()
	tab.tonight = f
	f.offset = 0
	-- your answer, at the right end of the toolbar strip
	f.no = Btn(f, L.TN_DECLINE, 84, function() GH:AnswerEvent("no") end)
	f.no:SetPoint("TOPRIGHT", -4, -5)
	f.maybe = Btn(f, L.TN_TENTATIVE, 84, function() GH:AnswerEvent("maybe") end)
	f.maybe:SetPoint("RIGHT", f.no, "LEFT", -4, 0)
	f.yes = Btn(f, L.TN_SIGNUP, 96, function() GH:AnswerEvent("yes") end)
	f.yes:SetPoint("RIGHT", f.maybe, "LEFT", -4, 0)
	-- one line of text: the sign-ups, and right of it your answer or why you can't
	f.countText = W.Text(f, "GameFontHighlightSmall")
	f.countText:SetPoint("TOPLEFT", 6, -36)
	f.countText:SetWidth(560)
	f.countText:SetTextColor(C.head[1], C.head[2], C.head[3])
	f.why = W.Text(f, "GameFontHighlightSmall", nil, "RIGHT")
	f.why:SetPoint("TOPRIGHT", -6, -36)
	f.why:SetWidth(280)
	f.why:SetTextColor(C.head[1], C.head[2], C.head[3])
	f.tiles = {}
	for i = 1, 5 do f.tiles[i] = MakeTile(f, i) end
	f.area = CreateFrame("Frame", nil, f)
	f.area:SetPoint("TOPLEFT", 2, CARDS_Y)
	f.area:SetSize(AREA_W, AREA_H)
	f.area:EnableMouseWheel(true)
	f.area:SetScript("OnMouseWheel", function(_, delta)
		f.offset = f.offset - delta
		GH:DrawTonightPage()
	end)
	f.cards, f.heads = {}, {}
	f.empty = W.Text(f.area, "GameFontDisable")
	f.empty:SetPoint("TOPLEFT", 8, -24)
	f.empty:SetWidth(AREA_W - 40)
	f.empty:SetWordWrap(true)
	f.more = W.Text(f.area, "GameFontDisableSmall")
	f.more:SetPoint("BOTTOMRIGHT", -4, 0)
	BuildSide(f)
	f:Hide()
end

------------------------------------------------------------------------
-- Drawing
------------------------------------------------------------------------
local function DrawAnswer(gh, tab, f)
	local t = gh.tonight
	local ev = t.event
	local kind, why = gh:EventAnswerKind(ev)
	local cur = ev and gh.CAL_STATUS[ev.inviteStatus or -1]
	if t.answered then cur = t.answered end
	for _, k in ipairs({ "yes", "maybe", "no" }) do
		local can = kind ~= nil and (k == "yes" or kind == "signup" or kind == "invite")
		Enable(f[k], can)
		f[k]:SetActive(cur == k)
	end
	f.why:SetText(kind and L.TN_YOUR_ANSWER:format(cur and L["TN_ANS_" .. cur:upper()] or L.TN_ANS_NONE)
		or (L.TN_WHY[why or "noevent"] or ""))
	local c = t.counts
	local text
	if not ev then text = t.why == "nocal" and L.TN_NOCAL or L.TN_NONE_SUB
	elseif not c then text = L.TN_COUNTS_WAIT
	elseif c.unavailable then text = L.TN_COUNTS_UNAVAILABLE
	else text = L.TN_COUNTS:format(c.yes, c.maybe, c.no, c.standby, gh:LateCount()) end
	f.countText:SetText(text)
	if c and not c.unavailable and ev then
		f.countTip = L.TN_BYROLE:format(c.byRole.t, c.byRole.h, c.byRole.d, c.byRole.u)
	else f.countTip = nil end
	tab.refresh.extraTip = f.countTip
end

-- Lines of the card area: { head = text } or { cards = { row, ... } }.
local function Layout(list)
	local by = { t = {}, h = {}, d = {}, u = {} }
	for _, r in ipairs(list) do local g = by[r.roleKey] or by.u; g[#g + 1] = r end
	local lines = {}
	for _, k in ipairs(ORDER) do
		for i = 1, #by[k], COLS do
			if i == 1 then lines[#lines + 1] = { head = L.TNP_ROLE[k] } end
			local cards = {}
			for j = i, math.min(i + COLS - 1, #by[k]) do cards[#cards + 1] = by[k][j] end
			lines[#lines + 1] = { cards = cards }
		end
	end
	return lines
end

local function FillCard(f, b, r)
	b.member, b.data = r.name, r
	b.name:SetText(U.ClassColored(r.name, r.class))
	if r.roleKey == "u" then b.role:Hide(); b.mark:Hide() else W.SetRoleIcon(b.role, b.mark, r.roleKey) end
	local first = r.issues[1]
	local color = first and first.color or (r.known and C.good) or C.gray
	b.bar:SetColorTexture(color[1], color[2], color[3], 1)
	for i, t in ipairs(b.lines) do
		local e = r.issues[i]
		if i == 1 and not e then e = { text = r.known and L.TNP_READY or L.TNP_NO_INFO, color = color } end
		if i == 2 and not e and r.click then e = { text = L.TNP_CLICK, color = C.quiet } end
		if i == 2 and #r.issues > 2 then e = { text = L.TNP_MORE:format(e.text, #r.issues - 2), color = e.color } end
		t:SetText(e and e.text or "")
		if e then t:SetTextColor(e.color[1], e.color[2], e.color[3]) end
	end
	b.box:SetLine(f.picked == r.name and W.SKIN.accent or W.SKIN.line)
end

local function DrawCards(f, list, emptyText)
	local lines = Layout(list)
	-- how far it can scroll: the last lines that still fill the area
	local h, last = 0, #lines
	while last > 0 do
		h = h + (lines[last].head and HEAD_H or CARD_H + CARD_GAP)
		if h > AREA_H + CARD_GAP then break end
		last = last - 1
	end
	f.maxOffset = last
	f.offset = math.max(0, math.min(f.offset, last))
	local y, nCard, nHead, left, full = 0, 0, 0, 0, false
	for i = f.offset + 1, #lines do
		local ln = lines[i]
		local need = ln.head and HEAD_H + CARD_H or CARD_H
		if full or -y + need > AREA_H then
			full = true
			left = left + (ln.cards and #ln.cards or 0)
		elseif ln.head then
			nHead = nHead + 1
			local fs = f.heads[nHead] or W.Caption(f.area)
			f.heads[nHead] = fs
			fs:SetText(ln.head)
			fs:ClearAllPoints()
			fs:SetPoint("TOPLEFT", 0, y - 2)
			fs:Show()
			y = y - HEAD_H
		else
			for j, r in ipairs(ln.cards) do
				nCard = nCard + 1
				local b = f.cards[nCard] or MakeCard(f)
				f.cards[nCard] = b
				b:ClearAllPoints()
				b:SetPoint("TOPLEFT", (j - 1) * (CARD_W + CARD_GAP), y)
				FillCard(f, b, r)
				b:Show()
			end
			y = y - CARD_H - CARD_GAP
		end
	end
	for i = nHead + 1, #f.heads do f.heads[i]:Hide() end
	for i = nCard + 1, #f.cards do f.cards[i]:Hide(); f.cards[i].member = nil end
	f.shownCards = nCard
	f.more:SetText(left > 0 and L.MINI_MORE:format(left) or "")
	f.empty:SetShown(#lines == 0)
	f.empty:SetText(emptyText or "")
end

local function DrawSide(gh, f, list, raid)
	local s = f.side
	local r
	for _, x in ipairs(list) do if x.name == f.picked then r = x end end
	if not r then for _, x in ipairs(list) do if x.isSelf then r = x end end end
	f.picked = r and r.name or nil
	for _, k in ipairs({ "icon", "name", "sub" }) do s[k]:SetShown(r ~= nil) end
	local facts = {}
	local function add(left, right, color) facts[#facts + 1] = { left, right, color or C.highlight } end
	if r then
		if r.class then W.SetRoundClassIcon(s.icon, r.class) else s.icon:Hide() end
		s.name:SetText(U.ClassColored(r.name, r.class))
		local cls = type(LOCALIZED_CLASS_NAMES_MALE) == "table" and LOCALIZED_CLASS_NAMES_MALE[r.class or ""] or ""
		s.sub:SetText(L.TNP_WHO:format(cls, r.level and tostring(r.level) or "?", r.zone or "?"))
		if gh:RaidFieldShared("du") then
			add(L.TNP_F_DURA, r.du and r.du .. " %" or "-", r.du and (r.du <= REPAIR_AT and C.orange or C.highlight) or C.gray)
		end
		if raid.key == "ony" and gh:RaidFieldShared("at") then
			add(L.TNP_F_ATTUNE, (r.attune == "done" and L.RAID_ATT_DONE) or (r.attune == "none" and L.RAID_ATT_NONE)
				or (r.attune and L.TNP_STEP:format(r.step, r.steps)) or "-", (r.attune == "done" and C.good) or (r.attune and C.amber) or C.gray)
		end
		if gh:RaidFieldShared("rg") and not (r.rg and r.rg < 0) then
			add(ReagentName(r.class) or L.TNP_F_REAGENTS, r.rg and tostring(r.rg) or "-", r.rg and (r.rg < REAGENTS_LOW and C.yellow or C.highlight) or C.gray)
		end
		if gh:RaidFieldShared("rs") then add(L.TNP_F_RESIST, r.res and tostring(r.res.total) or "-", r.res and C.highlight or C.gray) end
		if gh:RaidFieldShared("lk") then
			local e = r.lk and r.lk[raid.d]
			add(L.TNP_F_LOCK, e and L.RAID_LOCK_SAVED:format(e.k, e.n) or (r.lk or r.known) and L.TNP_FREE or "-", e and C.orange or C.highlight)
		end
	end
	for i, line in ipairs(s.facts) do
		local d = facts[i]
		line:SetShown(d ~= nil)
		if d then line:Set(d[1], d[2], d[3]) end
	end
	local other = r and not r.isSelf and not gh:IsMyChar(r.name) or false
	Enable(s.whisper, other)
	Enable(s.invite, other and not gh.myGroup[r and r.name or ""])
	f.tSummon:SetActive(gh:RaidTick(gh.TK.summon))
	f.tClick:SetActive(gh:RaidTick(gh.TK.click))
	f.tLate:SetActive(gh:RaidTick(gh.TK.late))
end

function GH:DrawTonightPage()
	local tab = self.boardsTab
	local f = tab and tab.tonight
	if not f then return end
	DrawAnswer(self, tab, f)
	local raid = self:TonightRaid()
	local list, inRaid = self:TonightPeople()
	local tiles = self:TonightTiles(list)
	local show = list
	for i, b in ipairs(f.tiles) do
		local t = tiles[i]
		b.key = t.key
		b.n:SetText(t.text or tostring(t.n))
		b.n:SetTextColor(t.color[1], t.color[2], t.color[3])
		b.bar:SetColorTexture(t.color[1], t.color[2], t.color[3], 1)
		b.text:SetText(t.label)
		b.box:SetLine(f.filter == t.key and W.SKIN.accent or W.SKIN.rule)
		b.box:SetFill(f.filter == t.key and W.SKIN.chipOn or W.SKIN.card)
		if f.filter == t.key then
			show = {}
			for _, r in ipairs(list) do if (t.show or t.match)(r) then show[#show + 1] = r end end
		end
	end
	DrawSide(self, f, list, raid)
	local empty = f.filter and L.TNP_NONE_HERE or (inRaid and L.TNP_WAIT_RAID) or L.TNP_EMPTY
	if not self:CanUse("raid") and not inRaid then -- fair trade: nothing to show here
		show, empty = {}, self:LockedText("raid", L.TNP_LOCKED)
	end
	DrawCards(f, show, empty)
end

GH.pageTitles = GH.pageTitles or {}
GH.pageTitles.tonight = function(gh)
	local ev = gh.tonight.event
	if not ev then return gh.tonight.why == "nocal" and L.MENU_TONIGHT or L.TN_NONE end
	local left = gh:EventUntil(ev)
	return ev.title, L.TN_WHEN:format(date("%a %d %b · %H:%M", ev.start),
		left >= 0 and L.TN_STARTS_IN:format(U.Duration(left)) or L.TN_STARTED:format(U.Duration(-left)))
end
