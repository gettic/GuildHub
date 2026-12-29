-- Guild Hub: the Offers board (road map item 5; examples with pictures approved 2026-12-28).
-- An offer = "I can help with this": a kind, a short text and an end time. One offer per character, saved as
-- gdb.members[me].offer = { k, t, e = end (server time), id, ts, j = { [name] = { at, w } } }; others' offers are
-- kept the same way without names (n = how many signed up) and drop by themselves at their end.
--
-- Messages (hidden addon messages on our prefix, never chat lines):
--   OFFR (owner -> GUILD, or WHISPER as an answer): { k, t, e, id, n, ts }, by whisper also me = 1 | 0 (are you
--        in my list?). clear = { c = 1, ts }. Sent on post / change / clear / a new sign-up, with our HELLO and
--        heartbeat while the offer is open, and once per person per 5 min as an answer to a guildmate's HELLO.
--   OREQ (guildmate -> WHISPER to the owner): { id, i = 1 | 0, w } (Request or Sign up / sign off, w = which part
--        of "Darnassus, Stormwind"), only from the player's click.
-- Who asked is told only to the owner; everyone else sees no more than the number of sign-ups.
-- "busy" is read from what we already know (their status or their zone): nothing extra is sent for it.
-- Nothing here invites, summons, trades, whispers or writes in chat; no prices.
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util

local floor = math.floor

local END_MAX     = 8 * 3600  -- an offer ends at most 8 h from now
local END_MIN     = 15 * 60   -- the first end time in the list is at least this far away
local END_STEP    = 1800      -- end times on the clock's half hours
local RECV_AHEAD  = 9 * 3600  -- received offers: room for clock drift
local TEXT_MAX    = 120       -- bytes
local ASKS_MAX    = 20        -- names in one offer's list
local ASK_AGAIN   = 600       -- a request can be made again after 10 min (the portal is long gone)
local NOTE_GAP    = 300       -- the owner gets at most one note per person in this time
local ASK_WAIT    = 30        -- waiting for the owner's answer
local REQ_PER_MIN = 6
local HELLO_GAP   = 300
local TICK        = 5
GH.OFFER_RULES = { max = END_MAX, min = END_MIN, step = END_STEP, asks = ASKS_MAX, again = ASK_AGAIN, note = NOTE_GAP,
	wait = ASK_WAIT, rate = REQ_PER_MIN, hello = HELLO_GAP }
GH.OFFER_LETTERS = 45

-- The numbers are sent in messages: never reorder, only add at the end. signup = the owner keeps a list and
-- guildmates can sign off again; parts = "a, b" gives a choice when someone asks.
GH.OFFER_KINDS = {
	{ key = "portal", icon = "Spell_Arcane_PortalDarnassus", parts = true },
	{ key = "summon", icon = "Spell_Shadow_Twilight" },
	{ key = "carry", icon = "Ability_DualWield" },
	{ key = "mentor", icon = "INV_Misc_Book_09", signup = true },
	{ key = "buddy", icon = "Ability_Rogue_Sprint", signup = true },
	{ key = "craft", icon = "Trade_BlackSmithing" },
	{ key = "play", icon = "INV_Misc_GroupLooking", noText = true },
}

GH.offerPending = {}  -- [owner] = { on, id, w, t = GetTime() } (memory only)
GH.offerCleared = {}  -- [owner] = ts of the last clear heard
GH.offerReqLog = {}   -- [sender] = { GetTime(), ... } in the last minute
GH.offerHelloAns = {} -- [name] = GetTime() of our last whisper answer
GH.offerStats = { sent = 0, got = 0, dropped = 0, asked = 0, refused = 0, notes = 0 }

local function Now() return U.Now() end
local function Short(name) return U.CleanText(U.ShortName(name), 40) or "?" end

local function InInstance()
	local ok, i = pcall(IsInInstance)
	return ok and not U.IsSecret(i) and i and true or false
end

local function Changed(gh)
	if gh.offersChanged then gh.offersChanged() end -- set by the page that shows the offers
end

function GH:OfferKind(k)
	if type(k) ~= "number" or U.IsSecret(k) then return nil end
	return self.OFFER_KINDS[k]
end

-- "Darnassus, Stormwind" -> { "Darnassus", "Stormwind" } (only for kinds with parts; else one part).
function GH:OfferParts(p)
	local kind = self:OfferKind(p.k)
	if not (kind and kind.parts and p.t) then return { p.t } end
	local parts = {}
	for s in p.t:gmatch("[^,]+") do
		s = s:match("^%s*(.-)%s*$")
		if s ~= "" and #parts < 8 then parts[#parts + 1] = s end
	end
	return #parts > 0 and parts or { p.t }
end

------------------------------------------------------------------------
-- Offers: own and others'
------------------------------------------------------------------------
-- In place: a saved offer with the right shape, or nil.
local function CleanSaved(p, own)
	if type(p) ~= "table" or not GH:OfferKind(p.k) then return nil end
	if not U.ValidNumber(p.e, 0, 4e9) or not U.ValidNumber(p.id, 0, 4e9) then return nil end
	if not U.ValidNumber(p.ts, 0, 4e9) then p.ts = 0 end
	p.t = U.CleanText(p.t, TEXT_MAX)
	if own then
		if type(p.j) ~= "table" then p.j = {} end
		for name, v in pairs(p.j) do
			if not U.ValidName(name) or type(v) ~= "table" or type(v.at) ~= "number" then p.j[name] = nil end
		end
	else
		p.j = nil
		p.n = U.ValidNumber(p.n, 0, ASKS_MAX)
	end
	return p
end

local function OwnRecord(gh)
	local gdb = gh:GetGuildDB()
	local me = gh:MyName()
	if not gdb or not me then return nil end
	if type(gdb.members[me]) ~= "table" then gh:UpdateSelf() end
	local m = gdb.members[me]
	return type(m) == "table" and m or nil
end

-- Our own open offer, or nil. Broken or ended ones are dropped here.
function GH:OwnOffer()
	local m = OwnRecord(self)
	if not m or m.offer == nil then return nil end
	local p = CleanSaved(m.offer, true)
	if not p or Now() >= p.e then m.offer = nil return nil end
	return p
end

function GH:OfferOf(name)
	if type(name) ~= "string" then return nil end
	if name == self:MyName() then return self:OwnOffer() end
	local gdb = self:GetGuildDB()
	local m = gdb and gdb.members[name]
	if type(m) ~= "table" or m.offer == nil then return nil end
	local p = CleanSaved(m.offer, false)
	if not p or Now() >= p.e then m.offer = nil return nil end
	return p
end

-- "dungeon", "raid" or nil: is the owner busy right now?
function GH:OfferBusy(name)
	if name == self:MyName() then return InInstance() end
	return self:MemberInInstance(name)
end

-- The board's rows: own first, then by end time. Only owners who are online now; never ignored players.
-- opts = { kind = number or nil, search = text or nil }
function GH:OfferRows(opts)
	opts = opts or {}
	local rows = {}
	local me = self:MyName()
	local gdb = self:GetGuildDB()
	local search = type(opts.search) == "string" and opts.search:lower():match("^%s*(.-)%s*$") or ""
	for name, m in pairs(gdb and gdb.members or {}) do
		local own = name == me
		local p = type(m) == "table" and m.offer ~= nil and (own or self:IsOnline(name)) and not (not own and self:IsIgnored(name))
			and self:OfferOf(name) or nil
		if p and (not opts.kind or p.k == opts.kind) then
			local r = self.roster[name]
			local text = (Short(name) .. " " .. L.OFFER_KIND[self:OfferKind(p.k).key] .. " " .. (p.t or "")):lower()
			if search == "" or text:find(search, 1, true) then
				rows[#rows + 1] = { name = name, class = r and r.class or m.class, offer = p, isSelf = own,
					mine = not own and self:IsMyChar(name), busy = self:OfferBusy(name) }
			end
		end
	end
	table.sort(rows, function(a, b)
		if a.isSelf ~= b.isSelf then return a.isSelf end
		if a.offer.e ~= b.offer.e then return a.offer.e < b.offer.e end
		return a.name < b.name
	end)
	return rows
end

-- What a row of OfferRows says about its state: text, kind of news ("busy", "asked", "count" or nil).
function GH:OfferStateText(d)
	local p = d.offer
	local signup = self:OfferKind(p.k).signup
	if d.isSelf then
		local n = U.Count(p.j)
		if n > 0 then return (signup and L.OFFER_N_SIGNED or L.OFFER_N_ASKED):format(n), "asked" end
	end
	if d.busy then return L.OFFER_BUSY, "busy" end
	if d.isSelf then return "" end
	if self:OfferAsked(d.name) then return signup and L.OFFER_YOU_SIGNED or L.OFFER_YOU_ASKED, "asked" end
	if signup and (p.n or 0) > 0 then return L.OFFER_N_SIGNED:format(p.n), "count" end
	return ""
end

-- The end times to pick from: { server time, ... } on the player's half hours, up to 8 h ahead.
function GH:OfferEnds()
	local list = {}
	local t = date("*t", U.LocalNow())
	if type(t) ~= "table" then return list end
	local ahead = END_STEP - (t.min * 60 + (t.sec or 0)) % END_STEP
	while ahead <= END_MAX do
		if ahead >= END_MIN then list[#list + 1] = Now() + ahead end
		ahead = ahead + END_STEP
	end
	return list
end

------------------------------------------------------------------------
-- Posting and clearing (clicks only)
------------------------------------------------------------------------
local function Payload(p, target)
	local kind = GH:OfferKind(p.k)
	return { k = p.k, t = p.t, e = p.e, id = p.id, ts = p.ts, n = kind.signup and U.Count(p.j) or nil,
		me = target and (p.j[target] and 1 or 0) or nil }
end

function GH:SendOffer(target)
	local p = self:OwnOffer()
	if not p then return false end
	self.offerStats.sent = self.offerStats.sent + 1
	self:SendMsg("OFFR", Payload(p, target), target)
	return true
end

-- k = GH.OFFER_KINDS number, text, e = end (server time). Returns true, or false and why.
function GH:PostOffer(k, text, e)
	local kind = self:OfferKind(k)
	if not kind then return false, "kind" end
	text = U.CleanText(text, TEXT_MAX)
	if not text and not kind.noText then return false, "text" end
	local now = Now()
	if not U.ValidNumber(e, now + 60, now + END_MAX + 60) then return false, "time" end
	if self.cannotSend or self:IsTrial() then return false, "trial" end
	local m = OwnRecord(self)
	if not m then return false, "guild" end
	local old = self:OwnOffer()
	local p
	if old and old.k == k and old.t == text then
		p = old -- only the end time changed: who asked stays
	else
		-- never the same id twice, also for two posts in one second
		p = { j = {}, id = math.max(now, (m.offerId or 0) + 1), ts = m.offerTs or 0 }
		m.offerId = p.id
	end
	p.k, p.t, p.e = k, text, floor(e)
	self:StampTs(p)
	m.offerTs = p.ts
	m.offer = p
	self:SendOffer()
	Changed(self)
	return true
end

function GH:ClearOffer()
	local m = OwnRecord(self)
	local p = m and self:OwnOffer()
	if not p then return false end
	local stamp = { ts = math.max(p.ts, m.offerTs or 0) }
	self:StampTs(stamp)
	m.offerTs = stamp.ts
	m.offer = nil
	self:SendMsg("OFFR", { c = 1, ts = stamp.ts })
	Changed(self)
	return true
end

-- A waiting offer message leaves only while that offer is still ours; a clear always.
local function OfferGate(gh, data)
	if type(data) ~= "table" or data.c == 1 then return true end
	local p = gh:OwnOffer()
	return p ~= nil and p.id == data.id
end

------------------------------------------------------------------------
-- Asking (the guildmate's side)
------------------------------------------------------------------------
-- What this character asked for: char.offerAsks[owner] = { id, at }; cleaned on every read.
local function Asks(gh)
	local c = gh.db.char
	local t = rawget(c, "offerAsks")
	if type(t) ~= "table" then
		t = {}
		c.offerAsks = t
	end
	for name, v in pairs(t) do
		if type(name) ~= "string" or type(v) ~= "table" or type(v.id) ~= "number" or type(v.at) ~= "number"
			or Now() - v.at > END_MAX + 3600 then t[name] = nil end
	end
	return t
end
GH.OfferAsks = Asks

-- Did I ask for / sign up to this offer? (a request counts for 10 min, a sign-up until the offer ends)
function GH:OfferAsked(name)
	local p = self:OfferOf(name)
	local a = p and Asks(self)[name]
	if not a or a.id ~= p.id then return false end
	return self:OfferKind(p.k).signup == true or Now() - a.at < ASK_AGAIN
end

-- The row's button: text, ok, why (tooltip).
function GH:OfferButton(name)
	local p = self:OfferOf(name)
	if not p then return L.OFFER_REQUEST, false, L.OFFER_WHY.gone end
	local signup = self:OfferKind(p.k).signup
	local asked = self:OfferAsked(name)
	local text = signup and (asked and L.OFFER_SIGNOFF or L.OFFER_SIGNUP) or (asked and L.OFFER_ASKED or L.OFFER_REQUEST)
	if name == self:MyName() then return L.OFFER_CLEAR, true end
	if self:IsMyChar(name) then return text, false, L.OFFER_WHY.self end
	if self.cannotSend or self:IsTrial() then return text, false, L.OFFER_WHY.trial end
	if self.offerPending[name] then return L.OFFER_PENDING, false, L.OFFER_WHY.pending end
	if not self:IsOnline(name) then return text, false, L.OFFER_WHY.offline end
	if asked and not signup then return text, false, L.OFFER_WHY.asked end
	return text, true
end

-- The click. w = which part ("Darnassus" of "Darnassus, Stormwind"). One OREQ to the owner.
function GH:AskOffer(name, w)
	if name == self:MyName() then return false end
	local _, ok, why = self:OfferButton(name)
	if not ok then
		self:Msg(L.ACT_NOT, why or "?")
		return false
	end
	local p = self:OfferOf(name)
	local on = not self:OfferAsked(name)
	self.offerPending[name] = { on = on, id = p.id, t = GetTime() }
	self.offerStats.asked = self.offerStats.asked + 1
	self:SendMsg("OREQ", { id = p.id, i = on and 1 or 0, w = w }, name)
	if self:InLockdown() then self:Msg(L.LATER_WAIT_FIGHT) end
	Changed(self)
	return true
end

------------------------------------------------------------------------
-- Receiving an offer
------------------------------------------------------------------------
function GH:CleanOffer(data)
	if type(data) ~= "table" then return nil, "data" end
	local kind = self:OfferKind(data.k)
	if not kind then return nil, "kind" end
	local ts = U.ValidTime(data.ts)
	local id = U.ValidTime(data.id)
	if not ts or not id then return nil, "ts" end
	local now = Now()
	local e = U.ValidNumber(data.e, now, now + RECV_AHEAD)
	if not e then return nil, "time" end
	local t = U.CleanText(data.t, TEXT_MAX)
	if not t and not kind.noText then return nil, "text" end
	local n = kind.signup and U.ValidNumber(data.n, 0, ASKS_MAX) or nil
	return { k = data.k, t = t, e = floor(e), id = id, ts = ts, n = n and floor(n) }
end

function GH:OfferReceive(sender, data, distribution)
	local gdb = self:GetGuildDB()
	if not gdb or type(data) ~= "table" then return end
	local m = gdb.members[sender]
	local pend = self.offerPending[sender]
	if data.c == 1 then
		local ts = U.ValidTime(data.ts)
		if not ts then self.offerStats.dropped = self.offerStats.dropped + 1 return end
		self.offerCleared[sender] = math.max(self.offerCleared[sender] or 0, ts)
		if type(m) == "table" and type(m.offer) == "table" and (tonumber(m.offer.ts) or 0) <= ts then
			m.offer = nil
			if pend then
				self.offerPending[sender] = nil
				self:Msg(L.OFFER_GONE, Short(sender))
			end
			Changed(self)
		end
		return
	end
	local p, why = self:CleanOffer(data)
	if not p then
		self.offerStats.dropped = self.offerStats.dropped + 1
		self:Debug("offer from %s dropped (%s)", Short(sender), why)
		return
	end
	if (self.offerCleared[sender] or 0) >= p.ts then return end
	if type(m) ~= "table" then
		m = { ts = 0, lastSeen = Now() }
		gdb.members[sender] = m
	end
	local old = self:OfferOf(sender)
	if not old or old.ts <= p.ts then
		m.offer = p
		self.offerStats.got = self.offerStats.got + 1
	end
	-- the owner's answer to my click: their list is the truth
	if distribution == "WHISPER" and (data.me == 1 or data.me == 0) and p.id == (m.offer and m.offer.id) then
		local asks = Asks(self)
		local inList = data.me == 1
		if pend and pend.id == p.id then
			if inList == pend.on then
				self.offerPending[sender] = nil
				asks[sender] = inList and { id = p.id, at = Now() } or nil
			elseif pend.on then
				self.offerPending[sender] = nil
				self:Msg(L.OFFER_FULL, Short(sender))
			end
		elseif not inList then
			asks[sender] = nil
		elseif not asks[sender] or asks[sender].id ~= p.id then
			asks[sender] = { id = p.id, at = Now() }
		end
	end
	if pend and self.offerPending[sender] and pend.id ~= p.id then
		self.offerPending[sender] = nil
		self:Msg(L.OFFER_CHANGED, Short(sender))
	end
	Changed(self)
end

------------------------------------------------------------------------
-- Somebody asks (the owner's side)
------------------------------------------------------------------------
function GH:OfferAskText(name, p, w)
	local kind = self:OfferKind(p.k)
	local parts = self:OfferParts(p)
	return L.OFFER_NOTE[kind.key]:format(Short(name), w and parts[w] or p.t or L.OFFER_ANY)
end

function GH:OfferRequest(sender, data)
	local p = self:OwnOffer()
	local why
	local on = type(data) == "table" and (data.i == 1 or (data.i ~= 0 and nil)) -- nil = not a valid answer
	if on == nil or type(data) ~= "table" or not U.ValidNumber(data.id, 0, 4e9) then why = "data"
	elseif self:IsMyChar(sender) then why = "self"
	elseif self:IsIgnored(sender) then why = "ignored" end
	local now = GetTime()
	if not why then
		local log = self.offerReqLog[sender] or {}
		for i = #log, 1, -1 do if now - log[i] >= 60 then table.remove(log, i) end end
		if #log >= REQ_PER_MIN then why = "rate" else log[#log + 1] = now end
		self.offerReqLog[sender] = log
	end
	if not why and (not p or p.id ~= data.id) then why = "old" end
	if not why and on and not p.j[sender] and U.Count(p.j) >= ASKS_MAX then why = "full" end
	if why then
		self.offerStats.refused = self.offerStats.refused + 1
		self:Debug("offer request from %s refused (%s)", Short(sender), why)
		if (why == "old" and p) or why == "full" then
			self:SendOffer(sender)
		elseif why == "old" then
			local m = OwnRecord(self)
			self:SendMsg("OFFR", { c = 1, ts = m and m.offerTs or Now() }, sender)
		end
		return false, why
	end
	local signup = self:OfferKind(p.k).signup
	local before = p.j[sender]
	local w = U.ValidNumber(data.w, 1, #self:OfferParts(p))
	w = w and floor(w)
	if on then
		-- signing up twice changes nothing; asking again is a new request
		local note = not before or (not signup and Now() - before.at >= NOTE_GAP)
		p.j[sender] = (before and not note) and before or { at = Now(), w = w }
		if note then
			self.offerStats.notes = self.offerStats.notes + 1
			self:QueueToast({ kind = "offer", sender = sender, tab = "offers", tall = true, title = L.OFFERS_TITLE,
				text = self:OfferAskText(sender, p, w) })
		end
	else
		p.j[sender] = nil
	end
	self:SendOffer(sender) -- the answer
	if signup and (before ~= nil) ~= (p.j[sender] ~= nil) then
		self:StampTs(p)
		local m = OwnRecord(self)
		if m then m.offerTs = p.ts end
		self:SendOffer() -- the new number of sign-ups
	end
	Changed(self)
	return true
end

-- Who asked, newest first: { name, class, level, zone, online, w = text or nil }.
function GH:OfferAskers()
	local p = self:OwnOffer()
	local list = {}
	if not p then return list end
	local parts = self:OfferParts(p)
	for name, v in pairs(p.j) do
		local r = self.roster[name]
		list[#list + 1] = { name = name, at = v.at, class = r and r.class, level = r and r.level, zone = r and r.zone,
			online = self:IsOnline(name), w = #parts > 1 and parts[v.w or 0] or nil }
	end
	table.sort(list, function(a, b)
		if a.at ~= b.at then return a.at > b.at end
		return a.name < b.name
	end)
	return list
end

------------------------------------------------------------------------
-- The 5-s job, HELLO and heartbeat
------------------------------------------------------------------------
function GH:OfferTick()
	local gdb = self:GetGuildDB()
	if not gdb then return end
	local changed = false
	for name, m in pairs(gdb.members) do
		if type(m) == "table" and m.offer ~= nil and not self:OfferOf(name) then changed = true end -- ended: dropped
	end
	for name, pend in pairs(self.offerPending) do
		if self:InLockdown() then
			pend.t = GetTime() -- held until the fight ends; the wait starts then
		elseif GetTime() - pend.t > ASK_WAIT or not self:OfferOf(name) then
			self.offerPending[name] = nil
			self:Msg(L.OFFER_NO_ANSWER, Short(name))
			changed = true
		end
	end
	if changed then Changed(self) end
end

function GH:OffersOnHello()
	if not InInstance() then self:SendOffer() end
end
GH.OffersHeartbeat = GH.OffersOnHello

-- A guildmate logged in: our open offer once by WHISPER (max once per person per 5 min).
function GH:OffersAnswerHello(sender, data)
	if not self:OwnOffer() or InInstance() or self:IsMyChar(sender) then return end
	if type(data) == "table" and data.inst == true then return end
	local last = self.offerHelloAns[sender]
	if last and GetTime() - last < HELLO_GAP then return end
	self.offerHelloAns[sender] = GetTime()
	self:SendOffer(sender)
end

GH.handlers.OFFR = function(self, sender, data, distribution, isSelf)
	if isSelf or (distribution ~= "GUILD" and distribution ~= "WHISPER") then return end
	self:OfferReceive(sender, data, distribution)
end

GH.handlers.OREQ = function(self, sender, data, distribution, isSelf)
	if isSelf or distribution ~= "WHISPER" then return end
	self:OfferRequest(sender, data)
end

GH:RegisterFeature({
	key = "offers", core = true,
	enable = function() GH:Every("offers", "tick", TICK, function() GH:OfferTick() end) end,
	messages = {
		OFFR = { class = "normal", min = 5, keep = true, latest = true, gate = OfferGate },
		OREQ = { class = "normal", min = 3, keep = true, latest = true },
	},
	selftest = function(api)
		api.Count()
		if GH:JobCount("offers") < 1 then api.Problem("OFFERS", "tick", "the end-time job is not running") end
		api.Count()
		for _, k in ipairs(GH.OFFER_KINDS) do
			if not (L.OFFER_KIND[k.key] and L.OFFER_NOTE[k.key]) then api.Problem("OFFERS", k.key, "text missing") end
		end
		if #GH:OfferEnds() < 10 then api.Problem("OFFERS", "times", "too few end times") end
		local st = GH.offerStats
		api.Info(("offers own=%s shown=%d pending=%d sent=%d got=%d dropped=%d asked=%d refused=%d notes=%d"):format(
			GH:OwnOffer() and "y" or "n", #GH:OfferRows(), U.Count(GH.offerPending), st.sent, st.got, st.dropped, st.asked,
			st.refused, st.notes))
	end,
})
