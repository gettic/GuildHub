-- Guild Hub: Help and crafting > Offers (logic in Features\Offers.lua).
--   the page               - filter buttons, search, "Post an offer", one card with one button per offer
--   GuildHubOfferPopup     - kind, what, until, Post / Update
--   GuildHubOfferAskers    - who asked or signed up for your offer, one Whisper button per person
-- Every button does one thing on its own click and checks its state again on that click.
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util
local W = ns.Widgets

local COLS, CARD_ROWS, GAP, CARD_H = 3, 3, 10, 142
local CARD_W = math.floor((GH.PAGE_W - 6 - (COLS - 1) * GAP) / COLS)
local CARDS_Y = -40
local POP_W, POP_H = 360, 192
local LIST_W, LIST_ROWS = 400, 10

-- The filter buttons: which kinds (numbers of GH.OFFER_KINDS) each one shows.
local FILTERS = {
	{ key = "all", w = 64 },
	{ key = "travel", w = 136, kinds = { [1] = true, [2] = true } },
	{ key = "groups", w = 74, kinds = { [3] = true, [5] = true, [7] = true } },
	{ key = "mentors", w = 74, kinds = { [4] = true } },
	{ key = "crafting", w = 74, kinds = { [6] = true } },
}

local function KindName(k)
	local kind = GH:OfferKind(k)
	return kind and L.OFFER_KIND[kind.key] or L.OFFER_ALL
end

local function Enable(b, on)
	b:SetEnabled(on and true or false)
	if b.SetGreyed then b:SetGreyed(not on) end
end

local function Btn(parent, text, w, h, onClick)
	local b = W.Button(parent, text, w, h or 22)
	if b.SetMotionScriptsWhileDisabled then b:SetMotionScriptsWhileDisabled(true) end
	b:SetScript("OnClick", onClick)
	b:SetScript("OnEnter", function(s)
		if not s.why then return end
		GameTooltip:SetOwner(s, "ANCHOR_TOP")
		GameTooltip:AddLine(s.why, 1, 0.5, 0.3, true)
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	return b
end

-- A menu of picks: Blizzard's dropdown, else a button that steps through them.
local function Picker(parent, width, picks, get, set)
	local dd = W.Dropdown(parent, width)
	if dd then
		dd:SetupMenu(function(_, root)
			if root.SetScrollMode then pcall(root.SetScrollMode, root, 400) end
			for _, p in ipairs(picks()) do
				root:CreateRadio(p.text, function() return get() == p.value end, function() set(p.value) end)
			end
		end)
		return dd
	end
	return Btn(parent, "", width, 22, function()
		local list, cur = picks(), 0
		for i, p in ipairs(list) do if p.value == get() then cur = i end end
		local p = list[cur % math.max(1, #list) + 1]
		if p then set(p.value) end
	end)
end

local function Popup(name, w, h, title)
	local f = W.Popup(name, UIParent)
	f:SetSize(w, h)
	f:SetPoint("CENTER")
	f:SetFrameStrata("DIALOG")
	f:SetToplevel(true)
	f:EnableMouse(true)
	f:SetMovable(true)
	f:RegisterForDrag("LeftButton")
	f:SetScript("OnDragStart", function(s) if not InCombatLockdown() then s:StartMoving() end end)
	f:SetScript("OnDragStop", function(s) s:StopMovingOrSizing() end)
	f:SetScript("OnHide", function() GameTooltip:Hide() end)
	f.title = W.Text(f, "GameFontNormal", title)
	f.title:SetPoint("TOPLEFT", 14, -12)
	f.title:SetWidth(w - 50)
	f.closeButton = W.SignButton(f, "close")
	f.closeButton:SetPoint("TOPRIGHT", -6, -7)
	f.closeButton:SetScript("OnClick", function() f:Hide() end)
	tinsert(UISpecialFrames, name) -- Esc closes it
	f:Hide()
	return f
end

------------------------------------------------------------------------
-- The cards
------------------------------------------------------------------------
-- One click on a card's button. A portal with several places asks which one first.
local function CardClick(button, d)
	if d.isSelf then
		GH:ClearOffer()
		return
	end
	local p = GH:OfferOf(d.name)
	local _, ok = GH:OfferButton(d.name)
	if not p or not ok then return end
	local parts = GH:OfferParts(p)
	if #parts > 1 then
		local entries = {}
		for i, text in ipairs(parts) do
			entries[i] = { key = "part" .. i, text = text, ok = true, run = function() GH:AskOffer(d.name, i) end }
		end
		GH:ShowEntryMenu(button, entries)
		return
	end
	GH:AskOffer(d.name)
end

local function CardTip(s)
	local d = s.data
	if not d or (InCombatLockdown and InCombatLockdown()) then return end
	GameTooltip:SetOwner(s, "ANCHOR_CURSOR")
	GameTooltip:AddLine(U.ClassColored(d.name, d.class))
	local where = GH.roster[d.name]
	if where and type(where.level) == "number" and not U.IsSecret(where.level) then
		GameTooltip:AddLine(L.OFFER_TIP_WHERE:format(where.level, U.CleanText(where.zone, 40) or "?"), 0.8, 0.8, 0.8)
	end
	GameTooltip:AddLine(KindName(d.offer.k) .. ": " .. (d.offer.t or L.OFFER_ANY), 1, 0.82, 0, true)
	if d.busy and not d.isSelf then GameTooltip:AddLine(L.OFFER_TIP_BUSY, 1, 0.6, 0.27, true) end
	GameTooltip:Show()
end

local function MakeCard(f, i)
	local b = CreateFrame("Button", nil, f)
	b:SetSize(CARD_W, CARD_H)
	b:SetPoint("TOPLEFT", 2 + ((i - 1) % COLS) * (CARD_W + GAP), CARDS_Y - math.floor((i - 1) / COLS) * (CARD_H + GAP))
	b.box = W.Box(b)
	b.icon = W.Icon(b, 42)
	b.icon:SetPoint("TOPLEFT", 12, -12)
	b.ends = W.Text(b, "GameFontHighlightSmall", nil, "RIGHT")
	b.ends:SetPoint("TOPRIGHT", -12, -14)
	b.ends:SetTextColor(W.COLOR.quiet[1], W.COLOR.quiet[2], W.COLOR.quiet[3])
	b.kind = W.Text(b, "GameFontHighlight")
	b.kind:SetPoint("TOPLEFT", 64, -14)
	b.kind:SetWidth(CARD_W - 64 - 82)
	b.name = W.Text(b, "GameFontHighlightSmall")
	b.name:SetPoint("TOPLEFT", 64, -33)
	b.name:SetWidth(CARD_W - 76)
	b.what = W.Text(b, "GameFontHighlightSmall")
	b.what:SetPoint("TOPLEFT", 13, -64)
	b.what:SetWidth(CARD_W - 26)
	b.what:SetWordWrap(true)
	b.what:SetMaxLines(2)
	b.what:SetTextColor(0.88, 0.83, 0.81)
	b.act = Btn(b, "", 92, 24, function(s) if b.data then CardClick(s, b.data) end end)
	b.act:SetPoint("BOTTOMRIGHT", -12, 11)
	b.state = W.Text(b, "GameFontHighlightSmall")
	b.state:SetPoint("BOTTOMLEFT", 13, 17)
	b.state:SetWidth(CARD_W - 126)
	-- your own "2 signed up" opens the list
	b.who = CreateFrame("Button", nil, b)
	b.who:SetSize(CARD_W - 122, 24)
	b.who:SetPoint("BOTTOMLEFT", 8, 11)
	W.RowHighlight(b.who)
	b.who:SetScript("OnClick", function() GH:ShowOfferAskers() end)
	b.who:Hide()
	b:SetScript("OnEnter", CardTip)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	GH:NameMenuOnRow(b, function(s) return s.data and s.data.name or nil end, "status")
	b:Hide()
	return b
end

local STATE_COLOR = { busy = W.COLOR.orange, asked = W.COLOR.good, count = W.COLOR.good }

local function FillCard(b, d)
	b.data = d
	b:SetShown(d ~= nil)
	if not d then return end
	local p = d.offer
	b.icon:SetIcon(GH:OfferKind(p.k).icon)
	b.kind:SetText(KindName(p.k))
	b.name:SetText(GH:ListName(d.name, d.class) .. (d.isSelf and " " .. L.OFFER_YOU or ""))
	b.ends:SetText(L.OFFER_UNTIL:format(U.LocalClock(p.e)))
	b.what:SetText(p.t or L.OFFER_ANY)
	b.box:SetLine(d.isSelf and W.SKIN.accent or W.SKIN.line)
	local text, kind = GH:OfferStateText(d)
	local c = STATE_COLOR[kind] or W.COLOR.quiet
	b.state:SetText(text)
	b.state:SetTextColor(c[1], c[2], c[3])
	b.who:SetShown(d.isSelf and kind == "asked")
	local label, ok, why = GH:OfferButton(d.name)
	b.act.why = why
	b.act:SetLabel(label)
	Enable(b.act, ok)
end

function GH:BuildOffersPage(page)
	local f = CreateFrame("Frame", nil, page)
	f:SetAllPoints()
	self.offersPage = f
	f.pick, f.offset = "all", 0
	f.chips = {}
	local x = 2
	for i, def in ipairs(FILTERS) do
		local b = W.Chip(f, L.OFFER_FILTER[def.key], def.w, 24)
		b:SetPoint("TOPLEFT", x, -4)
		b:SetScript("OnClick", function() f.pick = def.key; f.offset = 0; GH:DrawOffersPage() end)
		f.chips[i] = b
		x = x + def.w + 6
	end
	f.post = Btn(f, L.OFFER_POST, 136, 24, function() GH:ToggleOfferPopup() end)
	f.post:SetPoint("TOPRIGHT", -4, -4)
	f.search = W.EditBox(f, 180, 22, 40, L.OFFER_SEARCH, "search")
	f.search:SetPoint("RIGHT", f.post, "LEFT", -12, 0)
	f.search:HookScript("OnEnterPressed", function(s) s:ClearFocus() end)
	f.search:HookScript("OnEscapePressed", function(s) s:SetText(""); s:ClearFocus() end)
	f.search:HookScript("OnTextChanged", function() f.offset = 0; GH:DrawOffersPage() end)
	f.cards = {}
	for i = 1, COLS * CARD_ROWS do f.cards[i] = MakeCard(f, i) end
	-- the free place after the last offer
	f.free = CreateFrame("Button", nil, f)
	f.free:SetHeight(CARD_H)
	W.Box(f.free, { 0, 0, 0, 0.25 }, W.SKIN.rule)
	f.free.plus = W.Text(f.free, "GameFontNormalHuge", "+", "CENTER")
	f.free.plus:SetPoint("CENTER", 0, 12)
	f.free.text = W.Text(f.free, "GameFontHighlightSmall", L.OFFER_WHAT_HELP, "CENTER")
	f.free.text:SetPoint("CENTER", 0, -14)
	f.free.text:SetTextColor(W.COLOR.quiet[1], W.COLOR.quiet[2], W.COLOR.quiet[3])
	W.RowHighlight(f.free)
	f.free:SetScript("OnClick", function() GH:ToggleOfferPopup() end)
	f.foot = W.Text(f, "GameFontHighlightSmall")
	f.foot:SetPoint("BOTTOMLEFT", 4, 6)
	f.foot:SetWidth(GH.PAGE_W - 10)
	f.foot:SetTextColor(W.COLOR.quiet[1], W.COLOR.quiet[2], W.COLOR.quiet[3])
	f:EnableMouseWheel(true)
	f:SetScript("OnMouseWheel", function(_, delta)
		f.offset = f.offset - delta
		GH:DrawOffersPage()
	end)
end

function GH:DrawOffersPage()
	local f = self.offersPage
	if not f then return end
	local search = f.search:GetText()
	local all = self:OfferRows({ search = search })
	local kinds
	for i, def in ipairs(FILTERS) do
		f.chips[i]:SetActive(f.pick == def.key)
		if f.pick == def.key then kinds = def.kinds end
	end
	f.chips[1]:SetLabel(L.OFFER_ALL_N:format(#all))
	local rows = {}
	for _, d in ipairs(all) do if not kinds or kinds[d.offer.k] then rows[#rows + 1] = d end end
	local trial = self.cannotSend or self:IsTrial()
	local own = self:OwnOffer()
	f.post:SetLabel(own and L.OFFER_CHANGE or L.OFFER_POST)
	f.post.why = trial and L.OFFER_WHY.trial or nil
	Enable(f.post, not trial)
	local canPost = not own and not trial
	-- one more place for "What can you help with?"
	local lines = math.ceil((#rows + (canPost and 1 or 0)) / COLS)
	f.offset = math.max(0, math.min(f.offset, lines - CARD_ROWS))
	for i, b in ipairs(f.cards) do FillCard(b, rows[f.offset * COLS + i]) end
	local at = #rows - f.offset * COLS -- cards before the free place
	f.free:SetShown(canPost and at < COLS * CARD_ROWS)
	if at < COLS * CARD_ROWS then
		local col = at % COLS
		f.free:ClearAllPoints()
		f.free:SetPoint("TOPLEFT", 2 + col * (CARD_W + GAP), CARDS_Y - math.floor(at / COLS) * (CARD_H + GAP))
		f.free:SetWidth((COLS - col) * CARD_W + (COLS - col - 1) * GAP)
	end
	local filtered = kinds ~= nil or (type(search) == "string" and search ~= "")
	f.foot:SetText(#rows == 0 and (filtered and L.OFFER_NONE_FOUND or L.OFFER_EMPTY)
		or (#rows == 1 and L.OFFER_FOOT_ONE or L.OFFER_FOOT):format(#rows))
end

------------------------------------------------------------------------
-- "Post an offer"
------------------------------------------------------------------------
function GH:CreateOfferPopup()
	if self.offerPopup then return self.offerPopup end
	local f = Popup("GuildHubOfferPopup", POP_W, POP_H, L.OFFER_POST)
	local function Label(text, y)
		local fs = W.Text(f, "GameFontNormalSmall", text)
		fs:SetPoint("TOPLEFT", 14, y - 5)
	end
	Label(L.OFFER_POP_KIND, -38)
	f.kind = Picker(f, 180, function()
		local list = {}
		for k in ipairs(GH.OFFER_KINDS) do list[k] = { text = KindName(k), value = k } end
		return list
	end, function() return f.pickK end, function(v) f.pickK = v; f.failed = nil; GH:FillOfferPopup() end)
	f.kind:SetPoint("TOPLEFT", 74, -38)
	Label(L.OFFER_POP_WHAT, -72)
	f.what = W.EditBox(f, 254, 22, GH.OFFER_LETTERS, "")
	f.what:SetPoint("TOPLEFT", 80, -72)
	f.what:SetScript("OnEnterPressed", function() GH:OfferPopupPost() end)
	f.what:SetScript("OnEscapePressed", function(s) s:ClearFocus() end)
	Label(L.OFFER_POP_UNTIL, -106)
	f.ends = Picker(f, 100, function()
		local list = {}
		for i, e in ipairs(GH:OfferEnds()) do list[i] = { text = U.LocalClock(e), value = U.LocalClock(e), e = e } end
		return list
	end, function() return f.pickE end, function(v) f.pickE = v; GH:FillOfferPopup() end)
	f.ends:SetPoint("TOPLEFT", 74, -106)
	f.clock = W.Text(f, "GameFontDisableSmall", L.OFFER_POP_CLOCK)
	f.clock:SetPoint("LEFT", f.ends, "RIGHT", 10, 0)
	f.err = W.Text(f, "GameFontNormalSmall")
	f.err:SetPoint("TOPLEFT", 14, -138)
	f.err:SetWidth(POP_W - 28)
	f.err:SetTextColor(W.COLOR.orange[1], W.COLOR.orange[2], W.COLOR.orange[3])
	f.post = Btn(f, L.OFFER_POP_POST, 90, 22, function() GH:OfferPopupPost() end)
	f.post:SetPoint("BOTTOMLEFT", 14, 12)
	f.cancel = Btn(f, L.OFFER_POP_CANCEL, 90, 22, function() f:Hide() end)
	f.cancel:SetPoint("LEFT", f.post, "RIGHT", 8, 0)
	self.offerPopup = f
	return f
end

function GH:OfferPopupParts()
	local f = self:CreateOfferPopup()
	local a = self:CreateOfferAskers()
	return { { name = "offer.popup", obj = f }, { name = "offer.kind", obj = f.kind }, { name = "offer.what", obj = f.what },
		{ name = "offer.ends", obj = f.ends }, { name = "offer.post", obj = f.post }, { name = "offer.cancel", obj = f.cancel },
		{ name = "offer.askers", obj = a }, { name = "offer.askers.row1", obj = a.rows[1] } }
end

-- The picked clock time as server time (the list moves on while the window is open), or nil.
local function PickedEnd(f)
	for _, e in ipairs(GH:OfferEnds()) do if U.LocalClock(e) == f.pickE then return e end end
	local own = GH:OwnOffer()
	return own and U.LocalClock(own.e) == f.pickE and own.e or nil
end

function GH:FillOfferPopup(reset)
	local f = self.offerPopup
	if not f then return end
	local own = self:OwnOffer()
	if reset then
		local ends = self:OfferEnds()
		local e = own and own.e or ends[math.min(4, #ends)] -- about 2 hours
		f.pickK = own and own.k or f.pickK
		f.pickE = e and U.LocalClock(e) or nil
		f.what:SetText(own and own.t or "")
		f.err:SetText("")
		f.failed = nil
	end
	f.title:SetText(own and L.OFFER_CHANGE or L.OFFER_POST)
	f.kind:SetLabel(f.pickK and KindName(f.pickK) or L.OFFER_POP_PICK)
	f.ends:SetLabel(f.pickE or "?")
	f.post:SetLabel(own and L.OFFER_POP_UPDATE or L.OFFER_POP_POST)
	local kind = self:OfferKind(f.pickK)
	-- an example under the boxes, until something needs fixing
	if kind and not f.failed then
		f.err:SetText(L.OFFER_HINT[kind.key])
		f.err:SetTextColor(W.COLOR.quiet[1], W.COLOR.quiet[2], W.COLOR.quiet[3])
	end
end

function GH:OfferPopupPost()
	local f = self.offerPopup
	if not f then return false end
	local why
	local e = PickedEnd(f)
	if not self:OfferKind(f.pickK) then why = "kind" elseif not e then why = "time" end
	if not why then
		local ok, why2 = self:PostOffer(f.pickK, f.what:GetText(), e)
		if not ok then why = why2 end
	end
	if why then
		f.failed = true
		f.err:SetText(L.OFFER_WHY[why] or why)
		f.err:SetTextColor(W.COLOR.orange[1], W.COLOR.orange[2], W.COLOR.orange[3])
		return false
	end
	f.what:ClearFocus()
	f:Hide()
	return true
end

function GH:ToggleOfferPopup()
	local f = self:CreateOfferPopup()
	if f:IsShown() then f:Hide() return false end
	self:FillOfferPopup(true)
	f:Show()
	return true
end

------------------------------------------------------------------------
-- Who asked / signed up (the owner's list)
------------------------------------------------------------------------
function GH:CreateOfferAskers()
	if self.offerAskers then return self.offerAskers end
	local f = Popup("GuildHubOfferAskers", LIST_W, 60 + LIST_ROWS * 26, "")
	f.offset = 0
	f.rows = {}
	for i = 1, LIST_ROWS do
		local r = CreateFrame("Button", nil, f)
		r:SetSize(LIST_W - 28, 24)
		r:SetPoint("TOPLEFT", 14, -36 - (i - 1) * 26)
		r.name = W.Text(r, "GameFontHighlightSmall")
		r.name:SetPoint("LEFT", 0, 0)
		r.name:SetWidth(110)
		r.info = W.Text(r, "GameFontDisableSmall")
		r.info:SetPoint("LEFT", 114, 0)
		r.info:SetWidth(LIST_W - 28 - 114 - 90)
		r.whisper = Btn(r, L.BTN_WHISPER, 82, 20, function()
			if r.member and GH:IsOnline(r.member) then GH:WhisperMember(r.member) end
		end)
		r.whisper:SetPoint("RIGHT", 0, 0)
		self:NameMenuOnRow(r, function(s) return s.member end, "status")
		f.rows[i] = r
	end
	f:EnableMouseWheel(true)
	f:SetScript("OnMouseWheel", function(_, delta)
		f.offset = f.offset - delta
		GH:FillOfferAskers()
	end)
	self.offerAskers = f
	return f
end

function GH:FillOfferAskers()
	local f = self.offerAskers
	if not f then return end
	local own = self:OwnOffer()
	local list = self:OfferAskers()
	if not own or #list == 0 then f:Hide() return end
	local fmt = self:OfferKind(own.k).signup and L.OFFER_N_SIGNED or L.OFFER_N_ASKED
	f.title:SetText(KindName(own.k) .. (own.t and ": " .. own.t or "") .. " · " .. fmt:format(#list))
	f.offset = math.max(0, math.min(f.offset, #list - LIST_ROWS))
	for i, r in ipairs(f.rows) do
		local a = list[f.offset + i]
		r.member = a and a.name
		r:SetShown(a ~= nil)
		if a then
			r.name:SetText(U.ClassColored(a.name, a.class))
			local level = type(a.level) == "number" and not U.IsSecret(a.level) and a.level or "?"
			local info = a.online and L.OFFER_ASKER:format(tostring(level), U.CleanText(a.zone, 40) or "?") or L.ACT_WHY.offline
			r.info:SetText(a.w and (a.w .. " · " .. info) or info)
			r.whisper.why = not a.online and L.ACT_WHY.offline or nil
			Enable(r.whisper, a.online)
		end
	end
	f:SetHeight(50 + math.min(#list, LIST_ROWS) * 26)
end

function GH:ShowOfferAskers()
	local f = self:CreateOfferAskers()
	f.offset = 0
	f:Show()
	self:FillOfferAskers() -- hides it again when nobody asked
	return f
end

------------------------------------------------------------------------
-- Changes
------------------------------------------------------------------------
-- Something about the offers changed: the open windows and pages follow.
function GH:OffersUIChanged()
	if self.offerAskers and self.offerAskers:IsShown() then self:FillOfferAskers() end
	if self.offerPopup and self.offerPopup:IsShown() then self:FillOfferPopup() end
	local f = self.mainFrame
	if f and f:IsShown() and f.currentTab == "offers" then self:DrawOffersPage() end
	if self.RefreshToday then self:RefreshToday() end
end
GH.offersChanged = function() GH:OffersUIChanged() end

GH.pageTitles = GH.pageTitles or {}
GH.pageTitles.offers = function() return L.OFFERS_TITLE, L.OFFERS_SUB end

-- self-test / tester: the parts of the page
function GH:OffersParts()
	local f = self.offersPage or {}
	return { { name = "offers.page", obj = f.search and f }, { name = "offers.all", obj = f.chips and f.chips[1] },
		{ name = "offers.search", obj = f.search }, { name = "offers.post", obj = f.post } }
end

GH:RegisterTab({ key = "offers", order = 15, sub = "WIN_SUB",
	build = function(gh, page)
		gh:BuildOffersPage(page)
		page:SetScript("OnUpdate", function(_, elapsed) -- who is online, in a dungeon, or ran out
			page.tick = (page.tick or 0) + elapsed
			if page.tick >= 10 then page.tick = 0; gh:DrawOffersPage() end
		end)
	end,
	show = function(gh) gh:DrawOffersPage() end })
