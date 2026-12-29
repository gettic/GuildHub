-- Guild Hub: the Today page, the first page of the window: tonight's raid, who wants to play, new offers,
-- your status with one click, and your last notes. Everything here is read from what the other pages use;
-- a line opens its page, and a gold word does one thing on its own click.
-- The calendar: only the next guild event is looked up here. The sign-up list is read on Raid > Tonight only.
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util
local W = ns.Widgets

local GAP = 12
local RIGHT_W = 296
local LEFT_W = GH.PAGE_W - 4 - GAP - RIGHT_W
local PLAY_N, OFFER_N, NOTE_N = 6, 4, 6
local LINE_H = 27
local CAL_ASK = 60 -- seconds between two asks for the calendar (the same clock as Raid > Tonight)

local function Card(page, x, w, title)
	local c = W.Inset(page)
	c:SetWidth(w)
	c.x, c.w = x, w
	if title then
		c.title = W.Caption(c, title)
		c.title:SetPoint("TOPLEFT", 14, -11)
	end
	return c
end

local function Lines(card, n)
	card.lines = {}
	for i = 1, n do
		local r = W.Line(card, card.w - 26, LINE_H)
		r:SetPoint("TOPLEFT", 13, -30 - (i - 1) * LINE_H)
		card.lines[i] = r
	end
	card.empty = W.Text(card, "GameFontDisableSmall")
	card.empty:SetPoint("TOPLEFT", 15, -36)
	card.empty:SetWidth(card.w - 30)
	card.empty:SetWordWrap(true)
end

-- Fills a card's lines; items = { { left, right, color, run, why, open = fn } }.
local function FillLines(card, items, emptyText)
	for i, r in ipairs(card.lines) do
		local d = items[i]
		r:SetShown(d ~= nil)
		if d then
			r:Set(d.left, d.right, d.color, d.run, d.why)
			r.member = d.name
			r:SetScript("OnClick", function(_, button) if button ~= "RightButton" and d.open then d.open() end end)
		end
	end
	card.empty:SetShown(#items == 0)
	card.empty:SetText(emptyText or "")
	local h = 30 + math.max(1, math.min(#items, #card.lines)) * LINE_H + 9
	card.h = h
	card:SetHeight(h)
end

------------------------------------------------------------------------
-- What the cards show
------------------------------------------------------------------------
-- Guildmates who want company: open plans, then LFG, Need help and Open to chat.
function GH:TodayPlayRows()
	local out = {}
	for _, e in ipairs(self.LaterPlans and self:LaterPlans() or {}) do
		if e.own or (self:IsOnline(e.name) and not self:IsIgnored(e.name)) then
			local text, ok, why = self:LaterButton(e.name)
			local own = e.own or e.mine
			out[#out + 1] = { name = e.name, left = self:ListName(e.name, (self.roster[e.name] or {}).class) .. "  " .. self:LaterText(e.plan),
				right = own and L.TODAY_YOUR_PLAN or text, why = not own and not ok and why or nil,
				run = not own and function() GH:JoinLater(e.name) end or nil,
				open = function() GH:ToggleLaterPlans() end }
		end
	end
	local rows = self:BuildStatusRows({ skipSelf = true, sort = "activity" })
	for _, want in ipairs({ "help", "lfg", "pvp", "chat" }) do
		for _, d in ipairs(rows) do
			if not d.header and d.preset == want and not d.later and not d.muted and not self:IsIgnored(d.name) then
				local help = want == "help" and self:CanHelpState(d.name)
				out[#out + 1] = { name = d.name, left = self:ListName(d.name, d.class) .. "  " .. d.status,
					right = help and L.BTN_CANHELP or L.TODAY_LVL_AGO:format(tostring(d.level or "?"), U.Duration(d.since or 0)),
					run = help and function() GH:CanHelp(d.name) end or nil,
					open = function() GH:ShowPage("online"); GH:PickMember(d.name) end }
			end
		end
	end
	return out
end

function GH:TodayOfferRows()
	local out = {}
	for _, d in ipairs(self:OfferRows()) do
		local kind = L.OFFER_KIND[self:OfferKind(d.offer.k).key]
		out[#out + 1] = { name = d.name, left = self:ListName(d.name, d.class) .. "  " .. kind .. (d.offer.t and ": " .. d.offer.t or ""),
			right = L.OFFER_UNTIL:format(U.LocalClock(d.offer.e)), open = function() GH:ShowPage("offers") end }
	end
	return out
end

function GH:TodayNoteRows()
	local out = {}
	for _, n in ipairs(self:RecentNotes()) do
		out[#out + 1] = { left = n.text, right = U.Duration(math.max(0, U.Now() - n.at)), open = function() GH:ToggleRecentNotes() end }
	end
	return out
end

-- Your own raid state for the banner: text, ready (true / false).
function GH:TodayReady()
	local raid = self:TonightRaid()
	for _, r in ipairs(self:BuildRaidRows({})) do
		if r.isSelf then
			local issues = self:RaidIssues(r, raid)
			if #issues == 0 and (r.at or r.du or r.rg) then return L.TODAY_READY, true end
			return issues[1] and issues[1].text or L.TODAY_CHECK, false
		end
	end
	return L.TODAY_CHECK, false
end

-- Looks up the next guild event; asks the server for the calendar at most once a minute.
local function LookAtCalendar()
	local t = GH.tonight
	local cal = C_Calendar
	if cal and type(cal.OpenCalendar) == "function" and not (InCombatLockdown and InCombatLockdown())
		and (not t.calAskedAt or GetTime() - t.calAskedAt >= CAL_ASK) then
		t.calAskedAt = GetTime()
		pcall(cal.OpenCalendar)
	end
	GH:RefreshTonight("today") -- finds the event only; never opens it
end

------------------------------------------------------------------------
-- Building
------------------------------------------------------------------------
local function BuildBanner(tab, page)
	local b = Card(page, 2, LEFT_W)
	b.h = 128
	b:SetHeight(b.h)
	b.picture = W.RaidPicture(b, 330)
	b.when = W.Caption(b)
	b.when:SetPoint("TOPLEFT", 16, -14)
	b.raid = W.Text(b, "GameFontNormalHuge")
	b.raid:SetTextColor(1, 1, 1)
	b.raid:SetPoint("TOPLEFT", 16, -31)
	b.raid:SetWidth(LEFT_W - 180)
	b.info = W.Text(b, "GameFontHighlightSmall")
	b.info:SetPoint("TOPLEFT", 16, -59)
	b.info:SetTextColor(0.84, 0.79, 0.78)
	b.sign = W.Button(b, L.TN_SIGNUP, 112, 24, "GameFontNormal")
	b.sign:SetPoint("BOTTOMLEFT", 15, 14)
	b.sign:SetScript("OnClick", function() GH:AnswerEvent("yes"); GH:DrawToday() end)
	b.signed = W.Chip(b, L.TODAY_SIGNED, 112, 24)
	b.signed:SetPoint("BOTTOMLEFT", 16, 14)
	b.signed.box:SetFill({ 0.08, 0.133, 0.08 })
	b.signed.box:SetLine({ 0.18, 0.42, 0.2 })
	b.signed.label:SetTextColor(0.5, 0.88, 0.48)
	b.signed:SetScript("OnClick", function() GH:ShowPage("tonight") end)
	W.Tooltip(b.signed, L.TODAY_SIGNED_TIP)
	b.ready = W.Button(b, L.TODAY_READY, 130, 24, "GameFontNormal")
	b.ready:SetScript("OnClick", function() GH:ShowPage("tonight") end)
	W.Tooltip(b.ready, L.TODAY_READY_TIP)
	b.calendar = W.Button(b, L.TN_OPEN_CAL, 130, 24, "GameFontNormal")
	b.calendar:SetPoint("BOTTOMLEFT", 15, 14)
	b.calendar:SetScript("OnClick", function() GH:OpenGameCalendar() end)
	tab.banner = b
end

local function BuildStatus(tab, page)
	local c = Card(page, 2 + LEFT_W + GAP, RIGHT_W, L.TODAY_STATUS)
	c.state = W.Text(c, "GameFontHighlightSmall", nil, "RIGHT")
	c.state:SetPoint("TOPRIGHT", -14, -12)
	c.chips = {}
	local w = (RIGHT_W - 26 - 6) / 2
	for i, p in ipairs(GH.PRESETS) do
		local b = W.Chip(c, L.TODAY_PRESET[p] or L.PRESET[p], w, 31, W.ART.preset[p])
		b:SetPoint("TOPLEFT", 13 + ((i - 1) % 2) * (w + 6), -31 - math.floor((i - 1) / 2) * 36)
		b:SetScript("OnClick", function()
			local own = GH:GetOwnStatus() or {}
			local on = GH:IsStatusFresh(own) and own.p == p
			GH:PickPreset(not on and p or nil)
			GH:DrawToday()
		end)
		c.chips[p] = b
	end
	local y = -31 - math.ceil(#GH.PRESETS / 2) * 36 - 2
	c.more = W.Line(c, RIGHT_W - 26, LINE_H)
	c.more:SetPoint("TOPLEFT", 13, y)
	c.more:SetScript("OnClick", function() GH:ShowPage("online") end)
	c.h = -y + LINE_H + 9
	c:SetHeight(c.h)
	tab.status = c
end

function GH:BuildTodayPage(page)
	local tab = { page = page }
	self.todayTab = tab
	BuildBanner(tab, page)
	tab.play = Card(page, 2, LEFT_W, L.TODAY_PLAY)
	Lines(tab.play, PLAY_N)
	tab.offers = Card(page, 2, LEFT_W, L.TODAY_OFFERS)
	Lines(tab.offers, OFFER_N)
	BuildStatus(tab, page)
	tab.notes = Card(page, 2 + LEFT_W + GAP, RIGHT_W, L.TODAY_NOTES)
	Lines(tab.notes, NOTE_N)
	for _, r in ipairs(tab.play.lines) do self:NameMenuOnRow(r, function(s) return s.member end, "status") end
	for _, r in ipairs(tab.offers.lines) do self:NameMenuOnRow(r, function(s) return s.member end, "status") end
	page:SetScript("OnUpdate", function(_, elapsed)
		tab.tick = (tab.tick or 0) + elapsed
		tab.rosterTick = (tab.rosterTick or 0) + elapsed
		if tab.rosterTick >= 15 then tab.rosterTick = 0; GH:RequestRoster() end
		if tab.tick >= 10 then tab.tick = 0; GH:DrawToday() end
	end)
	self:On("today", "CALENDAR_UPDATE_EVENT_LIST", function()
		if GH:TodayShown() then GH:RefreshTonight("today"); GH:DrawToday() end
	end)
end

------------------------------------------------------------------------
-- Drawing
------------------------------------------------------------------------
function GH:TodayShown()
	local f = self.mainFrame
	return f and f:IsShown() and f.currentTab == "today" and self.todayTab ~= nil or false
end

local function DrawBanner(gh, b)
	local ev = gh.tonight.event
	local raid = ev and gh:TonightRaid()
	b.picture:SetRaid(raid and raid.key or "ony")
	b.picture:SetAlpha(ev and 1 or 0.35)
	local signed = false
	if ev then
		local left = gh:EventUntil(ev)
		local today = date("%Y%m%d", ev.start) == date("%Y%m%d", U.Now())
		b.when:SetText(today and L.TODAY_TONIGHT:format(date("%H:%M", ev.start)) or date("%a %d %b %H:%M", ev.start))
		b.raid:SetText(ev.title)
		local info = left >= 0 and L.TODAY_IN:format(U.Duration(left)) or L.TODAY_STARTED:format(U.Duration(-left))
		local c = gh.tonight.counts
		if c and not c.unavailable then info = info .. " · " .. L.OFFER_N_SIGNED:format(c.yes) end
		b.info:SetText(info)
		signed = (gh.tonight.answered or gh.CAL_STATUS[ev.inviteStatus or -1]) == "yes"
	else
		b.when:SetText(L.TODAY_RAID)
		b.raid:SetText(L.TODAY_NO_RAID)
		b.info:SetText(L.TN_NONE_SUB)
	end
	local canSign = ev and not signed and gh:EventAnswerKind(ev) ~= nil
	b.signed:SetShown(signed)
	b.sign:SetShown(canSign and true or false)
	b.calendar:SetShown(not ev)
	b.ready:SetShown(ev ~= nil)
	if ev then
		b.ready:ClearAllPoints()
		if signed or canSign then b.ready:SetPoint("LEFT", signed and b.signed or b.sign, "RIGHT", 7, 0)
		else b.ready:SetPoint("BOTTOMLEFT", 15, 14) end
		b.ready:SetLabel((gh:TodayReady()))
	end
end

local function DrawStatus(gh, c)
	local own = gh:GetOwnStatus() or {}
	local fresh = gh:IsStatusFresh(own)
	local p = fresh and own.p or nil
	for k, b in pairs(c.chips) do b:SetActive(k == p) end
	local text = p and (own.t or (p == "lfg" and gh:DungeonName(own.d)) or L.TODAY_ADD_NOTE) or L.TODAY_NO_STATUS
	c.more:Set(text, fresh and own.st and U.Duration(math.max(0, gh:StatusDuration(own) - (U.Now() - own.st))) or L.TODAY_MORE)
end

function GH:DrawToday()
	local tab = self.todayTab
	if not tab then return end
	local raidOn = self:FeatureOn("raid")
	tab.banner:SetShown(raidOn)
	local y = 0
	local function Put(card)
		card:ClearAllPoints()
		card:SetPoint("TOPLEFT", card.x, y)
		y = y - card.h - GAP
	end
	if raidOn then DrawBanner(self, tab.banner); Put(tab.banner) end
	local offers = self:TodayOfferRows()
	FillLines(tab.play, self:TodayPlayRows(), L.TODAY_PLAY_EMPTY)
	Put(tab.play)
	FillLines(tab.offers, offers, L.TODAY_OFFERS_EMPTY)
	Put(tab.offers)
	y = 0
	DrawStatus(self, tab.status)
	Put(tab.status)
	FillLines(tab.notes, self:TodayNoteRows(), L.TODAY_NOTES_EMPTY)
	Put(tab.notes)
end

-- Something changed (a status, a plan, an offer, a note): redraw soon while the page is open.
function GH:RefreshToday()
	if not self:TodayShown() or self.todayTimer then return end
	self.todayTimer = self:ScheduleTimer(function()
		GH.todayTimer = nil
		if GH:TodayShown() then GH:DrawToday() end
	end, 0.3)
end

GH.pageTitles = GH.pageTitles or {}
GH.pageTitles.today = function(gh)
	local h = tonumber(date("%H", U.LocalNow())) or 12
	local hello = (h < 5 and L.TODAY_HELLO_NIGHT) or (h < 12 and L.TODAY_HELLO_MORNING) or (h < 18 and L.TODAY_HELLO_DAY) or L.TODAY_HELLO_EVENING
	return L.MENU_TODAY, hello:format((U.ShortName(gh:MyName() or "?"):match("^%S+")))
end

-- self-test / tester: the parts of the page
function GH:TodayParts()
	local t = self.todayTab or {}
	local off = not self:FeatureOn("raid")
	return { { name = "today.banner", obj = t.banner, opt = off, shownOnly = off }, { name = "today.play", obj = t.play },
		{ name = "today.offers", obj = t.offers }, { name = "today.status", obj = t.status },
		{ name = "today.status.lfg", obj = t.status and t.status.chips.lfg }, { name = "today.notes", obj = t.notes } }
end

GH:RegisterTab({ key = "today", order = 1, sub = "WIN_SUB",
	build = function(gh, page) gh:BuildTodayPage(page) end,
	show = function(gh)
		if not (gh.mainFrame and gh.mainFrame:IsShown()) then return end
		if gh:FeatureOn("raid") then LookAtCalendar() end
		gh:DrawToday()
	end })
