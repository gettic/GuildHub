-- Guild Hub: LFG later (1.1.3, road map item 2 part B; plans\v1.1.3-lfg-later\PLAN.md, tos.md).
-- A plan = one dungeon or raid + a start time today + an optional note + who said "I'm in". One plan per
-- character. The poster's own plan is saved (gdb.members[me].later = { d, at, t, ts, j = { [name] = joinedAt } });
-- others' plans are saved the same way (j = { [name] = true }) and drop 30 min after their start.
--
-- Messages (hidden addon messages on our prefix, never chat lines; tos.md 1):
--   LATR (poster -> GUILD, or WHISPER as an answer): { d, at, t, j = { names }, n (new: may show the LFG note), ts }
--        clear = { c = 1, ts }. Sent on post / edit / join change / clear, with our HELLO, with the heartbeat
--        while a plan is open (the gate stops it the moment the plan ends), once per person per 5 min as an
--        answer to a guildmate's HELLO. Never from players without a plan; nothing in guild chat.
--   LIN  (joiner -> WHISPER to the poster): { at, i = 1 | 0 } (I'm in / I'm out), only from the player's click.
-- Timers here only show notes and clear the plan; they never invite, whisper or send chat (tos.md 2, 3).
-- Invites: one C_PartyInfo.InviteUnit per click on a row of the Invite list (UI\LaterPanel.lua), never a loop.
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util

local floor, abs = math.floor, math.abs

local AHEAD_MAX    = 12 * 3600 -- a plan is at most 12 h ahead (Q5)
local AHEAD_MIN    = 60        -- and at least 1 minute
local KEEP_AFTER   = 1800      -- it stays 30 min after its start, then clears itself (Q5)
local RECV_AHEAD   = 13 * 3600 -- received plans: at most 13 h ahead (room for clock drift)
local SAME_AT      = 30        -- typing the same clock time again keeps the plan (and its joiners)
local DUNGEON_SLOTS = 5        -- dungeons 5, raids their own size (Q3)
local NOTE_MAX     = 80
local JOIN_WAIT    = 30        -- "Pending..." at most 30 s
local LIN_PER_MIN  = 6         -- the poster takes at most 6 changes per sender per minute
local HELLO_GAP    = 300       -- one whisper answer per person per 5 min
local IN_MAX       = 20        -- plans this character said "I'm in" to
local GONE_SECONDS = 60        -- missing from the guild list this long = left the guild
local LEVEL_RANGE  = 5         -- the LFG note only for players within 5 levels (as the LFG status)
local ALERT_GAP    = 300       -- shares the 5-min per-sender limit of the LFG notes
local NEW_SECONDS  = 60        -- a post this recent carries n (may show the note; receivers show it once)
local TICK         = 5
local LOGIN_QUIET  = 60        -- start notes wait for the login quiet (UI\Toasts.lua) and for combat to end
local NAMES_TIP    = 8
GH.LATER_RULES = { ahead = AHEAD_MAX, min = AHEAD_MIN, keep = KEEP_AFTER, recv = RECV_AHEAD, slots = DUNGEON_SLOTS,
	wait = JOIN_WAIT, lin = LIN_PER_MIN, hello = HELLO_GAP, inMax = IN_MAX, gone = GONE_SECONDS, tick = TICK }

GH.laterPending = {}  -- [poster] = { on, at, t = GetTime() } (memory only)
GH.laterCleared = {}  -- [poster] = ts of the last clear heard (memory only)
GH.laterLinLog = {}   -- [sender] = { GetTime(), ... } in the last minute
GH.laterHelloAns = {} -- [name] = GetTime() of our last whisper answer
GH.laterAlerted = {}  -- [poster@at] = true: the LFG note for that plan was considered once
GH.laterMissing = {}  -- [name] = GetTime() first seen missing from the guild list
GH.laterStats = { sent = 0, got = 0, dropped = 0, lin = 0, refused = 0, notes = 0, starts = 0, invites = 0 }

------------------------------------------------------------------------
-- Small helpers
------------------------------------------------------------------------
local function Now() return U.Now() end

local function InInstance()
	local ok, i = pcall(IsInInstance)
	return ok and not U.IsSecret(i) and i and true or false
end

local function ValidDungeon(d)
	if type(d) ~= "number" or U.IsSecret(d) or d ~= d or d ~= floor(d) or d < 1 then return nil end
	local e = GH.DUNGEONS[d]
	if not e or e.hidden then return nil end
	return d
end
GH.LaterValidDungeon = ValidDungeon

function GH:LaterSlots(d)
	local e = self.DUNGEONS[d]
	return (e and e.size) or DUNGEON_SLOTS
end

local function Count(p) return 1 + U.Count(p.j or {}) end
GH.LaterCount = Count

function GH:LaterShort(d)
	local e = self.DUNGEONS[d]
	if not e then return "?" end
	local inst = self.INSTANCE_BY_NAME and self.INSTANCE_BY_NAME[e.name]
	local s = inst and inst.short
	if s == "BRS" then s = e.name:find("^Upper") and "UBRS" or "LBRS" end
	return s or e.name
end

-- This character's saved lists, cleaned on every read (a broken saved file never stops anything).
local function Char(gh)
	local c = gh.db and gh.db.char
	if not c then return { laterIn = {}, laterFired = {} } end
	for _, k in ipairs({ "laterIn", "laterFired" }) do
		local t = rawget(c, k)
		if type(t) ~= "table" then
			t = {}
			c[k] = t
		end
		for name, v in pairs(t) do
			if type(name) ~= "string" or type(v) ~= "number" or v ~= v then t[name] = nil end
		end
	end
	return c
end
GH.LaterChar = Char

local function Short(name) return U.CleanText(U.ShortName(name), 40) or "?" end

------------------------------------------------------------------------
-- Plans: own and others'
------------------------------------------------------------------------
-- In place: a saved plan with the right shape (own = joiners map to a time), or nil.
local function CleanSaved(p, own)
	if type(p) ~= "table" then return nil end
	if not ValidDungeon(p.d) then return nil end
	if type(p.at) ~= "number" or p.at ~= p.at or abs(p.at) == math.huge then return nil end
	if type(p.ts) ~= "number" or p.ts ~= p.ts then p.ts = 0 end
	if p.t ~= nil then p.t = U.CleanText(p.t, NOTE_MAX) end
	if type(p.j) ~= "table" then p.j = {} end
	for name, v in pairs(p.j) do
		if not U.ValidName(name) or (own and type(v) ~= "number") or (not own and v ~= true and type(v) ~= "number") then
			p.j[name] = nil
		end
	end
	if p.posted ~= nil and type(p.posted) ~= "number" then p.posted = nil end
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

-- Our own plan (nil when none). Broken saved data is dropped here.
function GH:OwnLater()
	local m = OwnRecord(self)
	if not m or m.later == nil then return nil end
	local p = CleanSaved(m.later, true)
	if not p then m.later = nil end
	return p
end

-- The plan of any guildmate (own: OwnLater), nil when none or over (30 min after its start).
function GH:LaterPlan(name)
	if type(name) ~= "string" then return nil end
	if name == self:MyName() then
		local p = self:OwnLater()
		return p and Now() < p.at + KEEP_AFTER and p or nil
	end
	local gdb = self:GetGuildDB()
	local m = gdb and gdb.members[name]
	if type(m) ~= "table" or m.later == nil then return nil end
	local p = CleanSaved(m.later, false)
	if not p then m.later = nil return nil end
	if Now() >= p.at + KEEP_AFTER then return nil end
	return p
end

-- Every open plan, sorted by start time: { name, plan, own = bool (this character), mine = bool (an alt) }.
function GH:LaterPlans()
	local list = {}
	local gdb = self:GetGuildDB()
	local me = self:MyName()
	for name, m in pairs(gdb and gdb.members or {}) do
		if type(m) == "table" and m.later ~= nil then
			local p = self:LaterPlan(name)
			if p then
				list[#list + 1] = { name = name, plan = p, own = name == me, mine = name ~= me and self:IsMyChar(name) }
			end
		end
	end
	table.sort(list, function(a, b)
		if a.own ~= b.own then return a.own end
		if a.plan.at ~= b.plan.at then return a.plan.at < b.plan.at end
		return a.name < b.name
	end)
	return list
end

------------------------------------------------------------------------
-- Time: typed on the player's own clock, kept as server time (drift cancels out)
------------------------------------------------------------------------
-- "20:30", "20.30", "2030", "830", "8:30pm", "8pm" -> at (server time), nil | nil, why
-- (format / soon / passed / far). "Today" = the next time that clock time comes, at most 12 h ahead.
function GH:ParseLaterTime(text)
	if type(text) ~= "string" or U.IsSecret(text) then return nil, "format" end
	local s = text:lower():gsub("%s+", "")
	local h, m, ap = s:match("^(%d%d?)[:%.](%d%d)(%a*)$")
	if not h then h, m, ap = s:match("^(%d%d?)(%d%d)(%a*)$") end
	if not h then
		h, ap = s:match("^(%d%d?)(%a+)$")
		m = h and "0"
	end
	if not h or (ap ~= "" and ap ~= "am" and ap ~= "pm") then return nil, "format" end
	h, m = tonumber(h), tonumber(m)
	if m > 59 then return nil, "format" end
	if ap ~= "" then
		if h < 1 or h > 12 then return nil, "format" end
		h = (h % 12) + (ap == "pm" and 12 or 0)
	elseif h > 23 then
		return nil, "format"
	end
	local localNow = U.LocalNow()
	local t = date("*t", localNow)
	if type(t) ~= "table" then return nil, "format" end
	local target = time({ year = t.year, month = t.month, day = t.day, hour = h, min = m, sec = 0 })
	if type(target) ~= "number" then return nil, "format" end
	local passed = false
	if target - localNow < 0 then
		passed = true
		target = time({ year = t.year, month = t.month, day = t.day + 1, hour = h, min = m, sec = 0 })
	end
	local ahead = target - localNow
	if ahead < AHEAD_MIN then return nil, "soon" end
	if ahead > AHEAD_MAX then return nil, passed and "passed" or "far" end
	return Now() + ahead
end

------------------------------------------------------------------------
-- Posting and clearing (clicks / typed commands only)
------------------------------------------------------------------------
local function Changed(gh)
	gh:RefreshBoard()
	if gh.UpdateOwnPanel then gh:UpdateOwnPanel() end
	if gh.LaterUIChanged then gh:LaterUIChanged() end
end
GH.LaterChanged = function(gh) Changed(gh) end

-- The LATR payload of our plan. Whisper answers never carry n (no note on login).
function GH:LaterPayload(p, whisper)
	local list = {}
	for name in pairs(p.j) do list[#list + 1] = name end
	table.sort(list)
	local n = not whisper and type(p.posted) == "number" and Now() - p.posted < NEW_SECONDS or nil
	return { d = p.d, at = p.at, t = p.t, j = list, n = n or nil, ts = p.ts }
end

function GH:SendLater(target)
	local p = self:OwnLater()
	if not p or Now() >= p.at + KEEP_AFTER then return false end
	self.laterStats.sent = self.laterStats.sent + 1
	self:SendMsg("LATR", self:LaterPayload(p, target ~= nil), target)
	return true
end

-- d = GH.DUNGEONS number, at = server time (ParseLaterTime), note = text. Returns true or false, why.
function GH:PostLater(d, at, note)
	if not ValidDungeon(d) then return false, "dungeon" end
	local now = Now()
	if type(at) ~= "number" or at ~= at then return false, "format" end
	if at - now < AHEAD_MIN then return false, "soon" end
	if at - now > AHEAD_MAX then return false, "far" end
	if self.cannotSend or self:IsTrial() then return false, "trial" end
	local m = OwnRecord(self)
	if not m then return false, "guild" end
	local old = self:OwnLater()
	local p
	if old and abs(old.at - at) <= SAME_AT then
		p = old            -- an edit keeps the time and the joiners
		at = old.at
	else
		p = { j = {}, posted = now, ts = m.laterTs or (old and old.ts) or 0 }
	end
	p.d, p.at, p.t = d, at, U.CleanText(note, NOTE_MAX)
	-- a smaller raid / dungeon: the first joiners keep their place
	local slots = self:LaterSlots(d)
	if Count(p) > slots then
		local names = {}
		for name, when in pairs(p.j) do names[#names + 1] = { name, when } end
		table.sort(names, function(a, b) if a[2] ~= b[2] then return a[2] < b[2] end return a[1] < b[1] end)
		for i = slots, #names do p.j[names[i][1]] = nil end
	end
	self:StampTs(p)
	m.laterTs = p.ts
	m.later = p
	self:SendLater()
	self:Msg(p == old and L.LATER_EDITED or L.LATER_POSTED, self:DungeonName(d), U.LocalClock(at))
	Changed(self)
	return true
end

-- Clear our plan: gone for everyone online at once (one LATR clear). False when there was none.
function GH:ClearLater()
	local m = OwnRecord(self)
	local p = m and self:OwnLater()
	if not p then return false end
	local stamp = { ts = math.max(p.ts or 0, m.laterTs or 0) }
	self:StampTs(stamp)
	m.laterTs = stamp.ts
	m.later = nil
	self:SendMsg("LATR", { c = 1, ts = stamp.ts })
	Changed(self)
	return true
end

-- The type's gate (Features.lua): a plan message only while that plan is still ours and open; a clear always.
local function LatrGate(gh, data)
	if type(data) ~= "table" or data.c == 1 then return true end
	local p = gh:OwnLater()
	return p ~= nil and p.at == data.at and Now() < p.at + KEEP_AFTER
end

------------------------------------------------------------------------
-- Receiving
------------------------------------------------------------------------
-- A received plan, checked: { d, at, t, ts, j = { [name] = true } } or nil, why.
function GH:CleanLater(data, sender)
	if type(data) ~= "table" then return nil, "data" end
	local d = ValidDungeon(data.d)
	if not d then return nil, "dungeon" end
	local ts = U.ValidTime(data.ts)
	if not ts then return nil, "ts" end
	local now = Now()
	local at = U.ValidNumber(data.at, now - KEEP_AFTER, now + RECV_AHEAD)
	if not at then return nil, "time" end
	local j = {}
	if data.j ~= nil then
		if type(data.j) ~= "table" then return nil, "names" end
		local n = 0
		for _ in pairs(data.j) do n = n + 1 end
		if n > self:LaterSlots(d) - 1 then return nil, "names" end
		for _, v in pairs(data.j) do
			local name = U.ValidName(v)
			if not name then return nil, "names" end
			-- a name not (yet) in our guild list is left out; the sender never counts twice
			if name ~= sender and self:IsGuildMember(name) then j[name] = true end
		end
	end
	return { d = d, at = floor(at), t = U.CleanText(data.t, NOTE_MAX), ts = ts, j = j }
end

local function DropMine(gh, poster, line, ...)
	local c = Char(gh)
	if c.laterIn[poster] then
		c.laterIn[poster] = nil
		if line then gh:Msg(line, ...) end
	end
	gh.laterPending[poster] = nil
end

function GH:LaterReceive(sender, data, distribution)
	local gdb = self:GetGuildDB()
	if not gdb or type(data) ~= "table" then return end
	local m = gdb.members[sender]
	if data.c == 1 then
		local ts = U.ValidTime(data.ts)
		if not ts then self.laterStats.dropped = self.laterStats.dropped + 1 return end
		if (self.laterCleared[sender] or 0) < ts then self.laterCleared[sender] = ts end
		local old = type(m) == "table" and m.later
		if type(old) == "table" and (type(old.ts) ~= "number" or old.ts <= ts) then
			local dn = ValidDungeon(old.d) and self:DungeonName(old.d) or "?"
			m.later = nil
			DropMine(self, sender, L.LATER_GONE, Short(sender), dn)
			Changed(self)
		end
		return
	end
	local p, why = self:CleanLater(data, sender)
	if not p then
		self.laterStats.dropped = self.laterStats.dropped + 1
		self:Debug("plan from %s dropped (%s)", Short(sender), why or "?")
		return
	end
	if (self.laterCleared[sender] or 0) >= p.ts then return end
	if type(m) ~= "table" then
		m = { ts = 0, lastSeen = Now() }
		gdb.members[sender] = m
	end
	local old = type(m.later) == "table" and m.later or nil
	if old and type(old.ts) == "number" and old.ts >= p.ts then return end
	m.later = p
	self.laterStats.got = self.laterStats.got + 1
	-- my place in it: the poster's list is the truth
	local me = self:MyName()
	local inNow = p.j[me] == true
	local c = Char(self)
	local pend = self.laterPending[sender]
	if pend and pend.at ~= p.at then
		self.laterPending[sender] = nil
		pend = nil
		c.laterIn[sender] = nil
		self:Msg(L.LATER_CHANGED, Short(sender))
	elseif pend and pend.on == inNow then
		self.laterPending[sender] = nil
		pend = nil
		if inNow then
			self:Msg(L.LATER_YOU_IN, Short(sender), self:DungeonName(p.d), U.LocalClock(p.at))
		else
			self:Msg(L.LATER_YOU_OUT, Short(sender), self:DungeonName(p.d))
		end
	elseif pend and pend.on and not inNow and Count(p) >= self:LaterSlots(p.d) then
		self.laterPending[sender] = nil
		pend = nil
		self:Msg(L.LATER_FULL_MSG, Short(sender), self:DungeonName(p.d))
	end
	if inNow then
		c.laterIn[sender] = p.at
	elseif not pend and c.laterIn[sender] then
		if c.laterIn[sender] ~= p.at then self:Msg(L.LATER_CHANGED, Short(sender)) end
		c.laterIn[sender] = nil
	end
	if data.n == true and distribution == "GUILD" then self:MaybeLaterAlert(sender, p) end
	Changed(self)
end

-- The calm LFG note at posting: the same rules as an LFG status note (alerts.lfg, mute, ignore, +-5 levels,
-- 5 min per sender, quiet rules through the note queue). Once per plan.
function GH:MaybeLaterAlert(sender, p)
	local key = sender .. "@" .. p.at
	if self.laterAlerted[key] then return end
	self.laterAlerted[key] = true
	if self:IsMyChar(sender) then return end
	local al = self.db.profile.alerts
	if not al.lfg or self:IsMuted(sender) or not self:IsOnline(sender) then return end
	local now = GetTime()
	if self.lastAlert[sender] and now - self.lastAlert[sender] < ALERT_GAP then return end
	local r = self.roster[sender]
	local gdb = self:GetGuildDB()
	local their = r and r.level
	if type(their) ~= "number" or U.IsSecret(their) then
		local mm = gdb and gdb.members[sender]
		their = type(mm) == "table" and mm.level or nil
	end
	local mine = UnitLevel("player")
	if type(their) ~= "number" or U.IsSecret(their) or type(mine) ~= "number" or U.IsSecret(mine)
		or abs(their - mine) > LEVEL_RANGE then return end
	self.lastAlert[sender] = now
	local text = L.LATER_ALERT:format(Short(sender), tostring(their), self:DungeonName(p.d), U.LocalClock(p.at),
		Count(p), self:LaterSlots(p.d))
	if p.t then text = text .. " - " .. p.t end
	self:Msg("%s", text) -- our own chat frame only
	self.laterStats.notes = self.laterStats.notes + 1
	if self.QueueToast then
		self:QueueToast({ kind = "later", sender = sender, text = text, tab = "status", title = L.LATER_TITLE,
			planAt = p.at, withWhisper = true,
			action = { text = L.LATER_IN, fn = function() GH:JoinLater(sender, true) end } })
	end
end

------------------------------------------------------------------------
-- "I'm in" / "I'm out" (the joiner's click) and the poster's side
------------------------------------------------------------------------
local function TargetGone(gh, name)
	local g = gh.goneTargets and gh.goneTargets[name]
	return g and GetTime() - g < GONE_SECONDS or false
end

-- May I click I'm in / I'm out on this plan now? ok, why, inNow (am I in its list?).
function GH:LaterJoinState(poster)
	local p = self:LaterPlan(poster)
	if not p then return false, "noplan" end
	if poster == self:MyName() or self:IsMyChar(poster) then return false, "self" end
	if self.cannotSend or self:IsTrial() then return false, "trial" end
	local inNow = p.j[self:MyName()] == true
	if self.laterPending[poster] then return false, "pending", inNow end
	if not self:IsOnline(poster) or TargetGone(self, poster) then return false, "offline", inNow end
	if Now() >= p.at + KEEP_AFTER then return false, "over", inNow end
	if not inNow and Count(p) >= self:LaterSlots(p.d) then return false, "full", inNow end
	return true, nil, inNow
end

-- The button for one plan: text, ok, why (tooltip line; also the level-range hint, Q4).
function GH:LaterButton(poster)
	local ok, why, inNow = self:LaterJoinState(poster)
	local text = inNow and L.LATER_OUT or L.LATER_IN
	if why == "pending" then text = L.LATER_PENDING end
	return text, ok, why and (L.LATER_WHY[why] or why) or nil, inNow
end

-- Level range hint (Q4: anyone may join; the hover says when you are out of range), or nil.
function GH:LaterLevelHint(d)
	local e = self.DUNGEONS[d]
	local mine = UnitLevel("player")
	if not e or type(mine) ~= "number" or U.IsSecret(mine) then return nil end
	if mine >= e.min and mine <= e.max then return nil end
	local range = e.min == e.max and tostring(e.min) or (e.min .. "-" .. e.max)
	return L.LATER_LEVEL_HINT:format(self:LaterShort(d), range, mine)
end

-- The click. on = true (I'm in) / false (I'm out) / nil (the other one). Sends one LIN to the poster.
function GH:JoinLater(poster, on)
	local ok, why, inNow = self:LaterJoinState(poster)
	if not ok then
		if why and why ~= "pending" then self:Msg(L.ACT_NOT, L.LATER_WHY[why] or why) end
		return false, why
	end
	if on == nil then on = not inNow end
	if on == inNow then return true end -- already so: nothing to send
	local p = self:LaterPlan(poster)
	self.laterStats.lin = self.laterStats.lin + 1
	self:SendMsg("LIN", { at = p.at, i = on and 1 or 0 }, poster)
	self.laterPending[poster] = { on = on, at = p.at, t = GetTime() }
	local c = Char(self)
	if on then
		c.laterIn[poster] = p.at
		-- at most IN_MAX plans: the oldest start time goes first
		local n, oldest, oldestAt = 0, nil, nil
		for name, at in pairs(c.laterIn) do
			n = n + 1
			if not oldestAt or at < oldestAt then oldest, oldestAt = name, at end
		end
		if n > IN_MAX and oldest then c.laterIn[oldest] = nil end
	else
		c.laterIn[poster] = nil
	end
	if self:InLockdown() then self:Msg(L.LATER_WAIT_FIGHT) end
	Changed(self)
	return true
end

-- The poster takes a LIN (WHISPER): only for its current plan, not full, not its own alts, 6 a minute.
function GH:LaterLin(sender, data)
	local p = self:OwnLater()
	local at = type(data) == "table" and U.ValidNumber(data.at, 0, 4e9) or nil
	local on -- nil = not a valid answer
	if type(data) == "table" then
		if data.i == 1 then on = true elseif data.i == 0 then on = false end
	end
	local why
	if on == nil or not at then why = "data"
	elseif not p or Now() >= p.at + KEEP_AFTER then why = "noplan"
	elseif p.at ~= at then why = "old"
	elseif self:IsMyChar(sender) then why = "self"
	end
	if not why then
		local log = self.laterLinLog[sender] or {}
		local now = GetTime()
		for i = #log, 1, -1 do if now - log[i] >= 60 then table.remove(log, i) end end
		if #log >= LIN_PER_MIN then why = "rate" else log[#log + 1] = now end
		self.laterLinLog[sender] = log
	end
	if not why and on and not p.j[sender] and Count(p) >= self:LaterSlots(p.d) then why = "full" end
	if why then
		self.laterStats.refused = self.laterStats.refused + 1
		self:Debug("I'm in/out from %s refused (%s)", Short(sender), why)
		-- tell them how it stands (paced per target by the message type): the plan, or that there is none
		if why == "old" or why == "full" then
			self:SendLater(sender)
		elseif why == "noplan" then
			local m = OwnRecord(self)
			self:SendMsg("LATR", { c = 1, ts = (m and m.laterTs) or Now() }, sender)
		end
		return false, why
	end
	local slots = self:LaterSlots(p.d)
	if on and not p.j[sender] then
		p.j[sender] = Now()
		self:Msg(L.LATER_JOINED, Short(sender), self:LaterShort(p.d), Count(p), slots)
	elseif not on and p.j[sender] then
		p.j[sender] = nil
		self:Msg(L.LATER_LEFT, Short(sender), self:LaterShort(p.d), Count(p), slots)
	end
	self:SendLater() -- also answers a repeated click (latest only, 10 s pacing)
	Changed(self)
	return true
end

------------------------------------------------------------------------
-- Board text, tooltip, name menu
------------------------------------------------------------------------
-- "Strat at 20:30 · 2/5", "Strat now · 2/5", "Strat at 20:30 · full"
function GH:LaterText(p)
	local slots, n = self:LaterSlots(p.d), Count(p)
	local count = n >= slots and L.LATER_FULL or ("%d/%d"):format(n, slots)
	local short = self:LaterShort(p.d)
	if Now() >= p.at then return L.LATER_ROW_NOW:format(short, count) end
	return L.LATER_ROW:format(short, U.LocalClock(p.at), count)
end

-- Row tooltip lines: { text, r, g, b }.
function GH:LaterTooltipLines(name, p)
	local lines = {}
	local now = Now()
	local dn = self:DungeonName(p.d)
	if now < p.at then
		lines[#lines + 1] = { L.LATER_TIP_WHEN:format(dn, U.LocalClock(p.at), U.Duration(p.at - now)), 0.45, 0.85, 0.45 }
	else
		lines[#lines + 1] = { L.LATER_TIP_STARTED:format(dn, U.Duration(now - p.at)), 0.45, 0.85, 0.45 }
	end
	if p.t then lines[#lines + 1] = { p.t, 1, 0.9, 0.6 } end
	local names = {}
	for n in pairs(p.j) do names[#names + 1] = n end
	table.sort(names)
	if #names == 0 then
		lines[#lines + 1] = { L.LATER_TIP_NOBODY, 0.7, 0.7, 0.7 }
	else
		local shown = {}
		for i = 1, math.min(#names, NAMES_TIP) do
			local r = self.roster[names[i]]
			shown[#shown + 1] = U.ClassColored(names[i], r and r.class)
		end
		local text = L.LATER_TIP_IN:format(table.concat(shown, ", "))
		if #names > NAMES_TIP then text = text .. " " .. L.LATER_TIP_MORE:format(#names - NAMES_TIP) end
		lines[#lines + 1] = { text, 1, 1, 1 }
	end
	if name ~= self:MyName() and not self:IsMyChar(name) then
		local hint = self:LaterLevelHint(p.d)
		if hint then lines[#lines + 1] = { hint, 1, 0.6, 0.3 } end
		lines[#lines + 1] = { L.LATER_TIP_CLICK, 0.5, 0.5, 0.5 }
	end
	return lines
end

-- Name menu "top" entry (Q6): "I'm in: Strat 20:30" / "I'm out: ..." / "Pending: ...".
function GH:LaterMenuEntries(name)
	if type(name) ~= "string" or name == self:MyName() or self:IsMyChar(name) then return {} end
	local p = self:LaterPlan(name)
	if not p then return {} end
	local text, ok, why, inNow = self:LaterButton(name)
	local fmt = (text == L.LATER_PENDING and L.MENU_LATER_PENDING) or (inNow and L.MENU_LATER_OUT) or L.MENU_LATER_IN
	local label = fmt:format(self:LaterShort(p.d), U.LocalClock(p.at))
	local hint = self:LaterLevelHint(p.d)
	if ok and hint then why = hint end
	return { { key = "later", text = label, ok = ok, why = why, run = function() GH:JoinLater(name) end } }
end

-- Recent notes rows (UI\RecentNotes.lua): the plan buttons, rebuilt from kind + sender + plan time.
function GH:LaterNoteButtons(n)
	local out = {}
	local poster = n.sender
	if type(poster) ~= "string" then return out end
	if n.kind == "laterStart" and poster == self:MyName() then
		local p = self:OwnLater()
		local live = p and p.at == n.pa and Now() < p.at + KEEP_AFTER
		local any = live and next(p.j) ~= nil
		out[1] = { text = L.LATER_INVITE_BTN, ok = any and true or false,
			why = not live and L.LATER_WHY.noplan or (not any and L.LATER_INVITE_EMPTY or nil),
			run = function() if GH.ShowLaterInvite then GH:ShowLaterInvite() return true end end }
	elseif n.kind == "later" then
		local p = self:LaterPlan(poster)
		if not p or p.at ~= n.pa then
			out[1] = { text = L.LATER_IN, ok = false, why = L.LATER_WHY.changed, run = function() end }
		else
			local text, ok, why = self:LaterButton(poster)
			out[1] = { text = text, ok = ok and true or false, why = why,
				run = function() return GH:JoinLater(poster) end }
		end
	end
	return out
end

------------------------------------------------------------------------
-- Invites (the poster's Invite list): one InviteUnit per click, never a loop (tos.md 3)
------------------------------------------------------------------------
function GH:LaterInviteState(name)
	local ok, why = self:LfgMatchState(name)
	if not ok then return false, why end
	local n, raid = self:GroupInfo()
	if n and ((not raid and n >= 5) or n >= 40) then return false, "ownfull" end
	return true
end

function GH:LaterInvite(name)
	if not self:LaterInviteState(name) then return false end
	self.laterStats.invites = self.laterStats.invites + 1
	self:InviteMember(name)
	return true
end

-- The joiners of our plan as rows { name, class, level, online }.
function GH:LaterJoiners()
	local p = self:OwnLater()
	local list = {}
	if not p then return list end
	for name in pairs(p.j) do
		local r = self.roster[name]
		list[#list + 1] = { name = name, class = r and r.class, level = r and r.level, online = self:IsOnline(name) }
	end
	table.sort(list, function(a, b)
		if a.online ~= b.online then return a.online end
		return a.name < b.name
	end)
	return list
end

------------------------------------------------------------------------
-- The 5-s job: start notes (each once per plan), expiry, "Pending..." timeouts
------------------------------------------------------------------------
local function MayShowStart(gh)
	if InCombatLockdown() then return false end
	if GetTime() - (gh.loginAt or 0) < LOGIN_QUIET then return false end
	return true
end

local function StartNote(gh, poster, p, late)
	local me = gh:MyName()
	local dn = gh:LaterShort(p.d)
	local mins = floor(late / 60)
	local text
	gh.laterStats.starts = gh.laterStats.starts + 1
	if poster == me then
		local n = U.Count(p.j)
		text = mins >= 1 and L.LATER_START_MINE_LATE:format(dn, mins, n) or L.LATER_START_MINE:format(dn, n)
		gh:Msg("%s", text)
		gh:QueueToast({ kind = "laterStart", sender = me, title = L.LATER_START_TITLE, text = text, tab = "status",
			planAt = p.at, plain = n == 0 or nil,
			action = n > 0 and { text = L.LATER_INVITE_BTN, fn = function() GH:ShowLaterInvite() end } or nil })
		return
	end
	local short = Short(poster)
	if gh:IsOnline(poster) then
		text = mins >= 1 and L.LATER_START_JOIN_LATE:format(dn, mins, short) or L.LATER_START_JOIN:format(dn, short)
		gh:Msg("%s", text)
		gh:QueueToast({ kind = "laterStart", sender = poster, title = L.LATER_START_TITLE, text = text, tab = "status", planAt = p.at })
	else
		text = L.LATER_START_OFF:format(dn, short)
		gh:Msg("%s", text)
		gh:QueueToast({ kind = "laterStart", sender = poster, title = L.LATER_START_TITLE, text = text, tab = "status",
			planAt = p.at, plain = true })
	end
end

function GH:LaterTick()
	local gdb = self:GetGuildDB()
	if not gdb then return end
	local now = Now()
	local me = self:MyName()
	local c = Char(self)
	local changed = false
	-- our own plan ends 30 min after its start: one clear for everyone (the heartbeat stops with it)
	local own = self:OwnLater()
	if own and now >= own.at + KEEP_AFTER then
		local dn = self:DungeonName(own.d)
		self:ClearLater()
		self:Msg(L.LATER_ENDED, dn)
		own = nil
	end
	-- others' plans end the same way (nothing is sent)
	for name, m in pairs(gdb.members) do
		if name ~= me and type(m) == "table" and m.later ~= nil then
			local p = CleanSaved(m.later, false)
			if not p or now >= p.at + KEEP_AFTER then
				m.later = nil
				changed = true
			end
		end
	end
	-- "Pending..." with no answer
	for poster, pend in pairs(self.laterPending) do
		if self:InLockdown() then
			pend.t = GetTime() -- held until the fight ends; the wait starts then
		elseif GetTime() - pend.t > JOIN_WAIT then
			self.laterPending[poster] = nil
			local p = self:LaterPlan(poster)
			c.laterIn[poster] = (p and p.j[me] == true) and p.at or nil
			self:Msg(L.LATER_NO_ANSWER, Short(poster))
			changed = true
		end
	end
	-- start notes: own plan, and plans I'm in (the poster's list, or my click if its message came late)
	local show = MayShowStart(self)
	local function Consider(poster, p)
		local key = poster .. "@" .. p.at
		if now < p.at or c.laterFired[key] then return end
		if now - p.at > KEEP_AFTER then c.laterFired[key] = p.at return end
		if not show then return end -- combat / login quiet: shown when it ends ("started N min ago")
		c.laterFired[key] = p.at
		StartNote(self, poster, p, now - p.at)
	end
	if own then Consider(me, own) end
	for name, m in pairs(gdb.members) do
		if name ~= me and type(m) == "table" and m.later ~= nil then
			local p = self:LaterPlan(name)
			if p and (p.j[me] == true or c.laterIn[name] == p.at) then Consider(name, p) end
		end
	end
	-- tidy: old marks and "I'm in" entries
	for key, at in pairs(c.laterFired) do if now - at > 2 * 3600 then c.laterFired[key] = nil end end
	for poster, at in pairs(c.laterIn) do
		if now - at > KEEP_AFTER and not self.laterPending[poster] then c.laterIn[poster] = nil end
	end
	if changed then Changed(self) end
end

------------------------------------------------------------------------
-- Guild list check, HELLO / heartbeat re-sends
------------------------------------------------------------------------
-- RebuildRoster: a poster or joiner missing from the guild list for 60 s has left the guild.
function GH:LaterRosterCheck(roster)
	local gdb = self:GetGuildDB()
	if not gdb or type(roster) ~= "table" then return end
	local now = GetTime()
	local me = self:MyName()
	local function Gone(name)
		if roster[name] then self.laterMissing[name] = nil return false end
		local since = self.laterMissing[name]
		if not since then self.laterMissing[name] = now return false end
		return now - since >= GONE_SECONDS
	end
	local changed = false
	for name, m in pairs(gdb.members) do
		if name ~= me and type(m) == "table" and m.later ~= nil and Gone(name) then
			m.later = nil
			DropMine(self, name)
			changed = true
		end
	end
	local c = Char(self)
	for poster in pairs(c.laterIn) do
		if Gone(poster) then c.laterIn[poster] = nil changed = true end
	end
	local own = self:OwnLater()
	if own then
		local dropped = false
		for name in pairs(own.j) do
			if Gone(name) then own.j[name] = nil dropped = true end
		end
		if dropped then self:SendLater() changed = true end
	end
	if changed then Changed(self) end
end

-- Our HELLO went out: our plan goes with it (not from inside an instance).
function GH:LaterOnHello()
	if InInstance() then return end
	self:SendLater()
end

-- Every heartbeat (5 min) while our plan is open (not from inside an instance).
function GH:LaterHeartbeat()
	if InInstance() then return end
	self:SendLater()
end

-- A guildmate logged in: our open plan once by WHISPER (max once per person per 5 min).
function GH:LaterAnswerHello(sender, data)
	if not self:OwnLater() or InInstance() or self:IsMyChar(sender) then return end
	if type(data) == "table" and data.inst == true then return end
	local last = self.laterHelloAns[sender]
	if last and GetTime() - last < HELLO_GAP then return end
	self.laterHelloAns[sender] = GetTime()
	self:SendLater(sender)
end

------------------------------------------------------------------------
-- /ghub later <dungeon> <time> [note] | clear | (nothing: the popup)
------------------------------------------------------------------------
function GH:SlashLater(text)
	text = type(text) == "string" and text or ""
	local first, rest = text:match("^%s*(%S*)%s*(.-)%s*$")
	if first == "" then
		if self.ToggleLaterPopup then self:ToggleLaterPopup() end
		return
	end
	if first:lower() == "clear" then
		self:Msg(self:ClearLater() and L.LATER_CLEARED or L.LATER_NONE)
		return
	end
	local d = self:DungeonByShort(first)
	if not d or not ValidDungeon(d) then
		self:Msg(L.LATER_SLASH_DUNGEON, U.CleanText(first, 20) or "?")
		return
	end
	local timeWord, note = rest:match("^(%S*)%s*(.-)$")
	local at, why = self:ParseLaterTime(timeWord or "")
	if not at then
		self:Msg(L.ACT_NOT, L.LATER_WHY_TIME[why] or why)
		return
	end
	local ok, why2 = self:PostLater(d, at, note ~= "" and note or nil)
	if not ok then self:Msg(L.ACT_NOT, L.LATER_WHY_TIME[why2] or L.LATER_WHY[why2] or why2) end
end

------------------------------------------------------------------------
-- The feature (core: part of the status board)
------------------------------------------------------------------------
function GH:LaterStart()
	if self.laterStarted then return end
	self.laterStarted = true
	self:Every("later", "tick", TICK, function() GH:LaterTick() end)
end

GH.handlers.LATR = function(self, sender, data, distribution, isSelf)
	if isSelf or (distribution ~= "GUILD" and distribution ~= "WHISPER") then return end
	self:LaterReceive(sender, data, distribution)
end

GH.handlers.LIN = function(self, sender, data, distribution, isSelf)
	if isSelf or distribution ~= "WHISPER" then return end
	self:LaterLin(sender, data)
end

GH:RegisterFeature({
	key = "later", core = true,
	enable = function() GH:LaterStart() end,
	messages = {
		LATR = { class = "normal", min = 10, keep = true, latest = true, gate = LatrGate },
		LIN  = { class = "normal", min = 3, keep = true, latest = true },
	},
	-- Q6: "I'm in" in the right-click name menu, right after Show on map / View gear
	nameMenu = { { kind = "top", order = 20, fn = function(gh, name) return gh:LaterMenuEntries(name) end } },
	selftest = function(api)
		api.Count()
		if GH:JobCount("later") < 1 then api.Problem("LATER", "tick", "the start-note job is not running") end
		api.Count()
		for _, bad in ipairs({ "25:00", "abc", "12:60", "13pm" }) do
			if GH:ParseLaterTime(bad) then api.Problem("LATER", "time", "accepted '" .. bad .. "'") end
		end
		local mt = GH.msgTypes
		if not (mt.LATR and mt.LATR.gate and mt.LATR.min >= 10 and mt.LIN and mt.LIN.min >= 3) then
			api.Problem("LATER", "pacing", "LATR / LIN pacing missing")
		end
		api.Count()
		if GH.LaterPopupParts then
			local q0 = #GH.sendQueue
			for _, part in ipairs(GH:LaterPopupParts()) do
				if not part.obj then api.Problem("LATER", part.name, "missing") end
			end
			if #GH.sendQueue ~= q0 then api.Problem("LATER", "popup", "building the popup sent something") end
		end
		local c = Char(GH)
		local nIn, nFired, others = 0, 0, 0
		for _ in pairs(c.laterIn) do nIn = nIn + 1 end
		for _ in pairs(c.laterFired) do nFired = nFired + 1 end
		for _, e in ipairs(GH:LaterPlans()) do if not e.own then others = others + 1 end end
		local st = GH.laterStats
		api.Info(("later own=%s others=%d in=%d fired=%d pending=%d sent=%d got=%d dropped=%d lin=%d refused=%d notes=%d starts=%d invites=%d"):format(
			GH:OwnLater() and "y" or "n", others, nIn, nFired, U.Count(GH.laterPending), st.sent, st.got, st.dropped,
			st.lin, st.refused, st.notes, st.starts, st.invites))
	end,
})
