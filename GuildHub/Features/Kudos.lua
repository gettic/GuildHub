-- Guild Hub: recent groups and kudos (road map item 12; examples with pictures approved 2026-12-29).
-- Recent groups: the guildmates who were in your party for 5 minutes or more while you were in a dungeon.
-- Kept on this computer for this character: char.recentGroups = { { d = dungeon name, i = instanceID or nil,
-- s = start, t = last time together, m = { [name] = { c = class, l = level } } }, ... } newest first, at most 20.
-- Kudos: a click sends KUDO by WHISPER (hidden addon message) to that one guildmate: { i = instanceID or nil }.
-- Once a day per person (char.kudosGiven), and the other side counts too (char.kudosGot). They get one small note;
-- the dungeon's name in it comes from THEIR own list or our ID table, never from the message.
-- Nothing goes to guild chat, nobody else is told, and there are no scores.
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util

local TICK       = 30
local TOGETHER   = 300       -- in a dungeon together this long before it counts
local SAME_RUN   = 15 * 60   -- back in the same dungeon within this time (a wipe, a reload) = the same group
local MAX_GROUPS = 20
local MAX_NAMES  = 10
local DAY        = 86400
local GOT_GAP    = 20 * 3600 -- the receiver's own limit per sender (clocks and timing may differ a little)
GH.KUDOS_RULES = { tick = TICK, together = TOGETHER, same = SAME_RUN, groups = MAX_GROUPS, day = DAY, got = GOT_GAP }

GH.kudosStats = { runs = 0, sent = 0, got = 0, refused = 0 }
local run -- the dungeon we are in now (memory only): { d, i, s, m = { [name] = seconds together } }

local function Now() return U.Now() end
local function Changed(gh) if gh.groupsChanged then gh.groupsChanged() end end -- set by the page

------------------------------------------------------------------------
-- The saved list
------------------------------------------------------------------------
local checked
local function CleanGroup(g)
	if type(g) ~= "table" or type(g.m) ~= "table" then return false end
	g.d = U.CleanText(g.d, 40)
	if not g.d or not U.ValidTime(g.s) or not U.ValidTime(g.t) then return false end
	if not U.ValidNumber(g.i, 1, 1e5) then g.i = nil end
	for name, p in pairs(g.m) do
		if not U.ValidName(name) or type(p) ~= "table" then g.m[name] = nil
		else p.c, p.l = U.ValidClass(p.c), U.ValidNumber(p.l, 1, 100) end
	end
	return next(g.m) ~= nil
end

function GH:RecentGroups()
	local c = self.db and self.db.char
	if not c then return {} end
	local list = rawget(c, "recentGroups")
	if type(list) ~= "table" then
		list = {}
		c.recentGroups = list
	end
	if checked ~= list then -- saved data, once per session
		checked = list
		local good = {}
		for i = 1, MAX_GROUPS do if CleanGroup(list[i]) then good[#good + 1] = list[i] end end
		wipe(list)
		for i, g in ipairs(good) do list[i] = g end
	end
	return list
end

-- [name] = server time, entries older than a day dropped. key = "kudosGiven" or "kudosGot"
local function Times(gh, key)
	local c = gh.db.char
	local t = rawget(c, key)
	if type(t) ~= "table" then
		t = {}
		c[key] = t
	end
	for name, at in pairs(t) do
		if type(name) ~= "string" or not U.ValidTime(at) or Now() - at >= DAY then t[name] = nil end
	end
	return t
end

------------------------------------------------------------------------
-- Who we are in a dungeon with
------------------------------------------------------------------------
local function Dungeon(gh)
	local ok, inInst, kind = pcall(IsInInstance)
	if not ok or U.IsSecret(inInst) or U.IsSecret(kind) or not inInst or kind ~= "party" then return nil end
	local id = gh:CurrentInstance()
	local okN, name = pcall(GetInstanceInfo)
	name = okN and not U.IsSecret(name) and U.CleanText(name, 40) or nil
	local known = id and gh.INSTANCE_BY_ID[id]
	name = name or (known and known.name)
	return name, id
end

local function Save(gh, r, name)
	local list = gh:RecentGroups()
	local g = r.saved
	if not g then
		g = list[1]
		if not (g and g.d == r.d and r.s - g.t <= SAME_RUN) then
			g = { d = r.d, i = r.i, s = r.s, t = Now(), m = {} }
			table.insert(list, 1, g)
			for i = #list, MAX_GROUPS + 1, -1 do list[i] = nil end
			gh.kudosStats.runs = gh.kudosStats.runs + 1
		end
		r.saved = g
	end
	g.t = Now()
	if g.m[name] or U.Count(g.m) < MAX_NAMES then
		local m = gh.roster[name]
		g.m[name] = { c = m and m.class, l = m and m.level }
	end
end

function GH:KudosTick()
	local d, id = Dungeon(self)
	if not d then run = nil return end
	if not run or run.d ~= d then run = { d = d, i = id, s = Now(), last = GetTime(), m = {} } end
	local passed = math.min(GetTime() - run.last, TICK * 2)
	run.last = GetTime()
	local new = false
	for name in pairs(self.myGroup) do
		if self:IsGuildMember(name) and not self:IsMyChar(name) then
			run.m[name] = (run.m[name] or 0) + passed
			if run.m[name] >= TOGETHER then
				Save(self, run, name)
				new = true
			end
		end
	end
	if new then Changed(self) end
end

------------------------------------------------------------------------
-- Giving kudos (the player's click)
------------------------------------------------------------------------
function GH:KudosGiven(name)
	return Times(self, "kudosGiven")[name] ~= nil
end

-- May I give it now? ok, why (tooltip)
function GH:KudosState(name)
	if self:KudosGiven(name) then return false, L.KUDOS_WHY.given end
	if self.cannotSend or self:IsTrial() then return false, L.KUDOS_WHY.trial end
	if not self:IsGuildMember(name) then return false, L.KUDOS_WHY.left end
	if not self:IsOnline(name) then return false, L.KUDOS_WHY.offline end
	if not self:IsAddonUserOnline(name) then return false, L.KUDOS_WHY.noaddon end
	return true
end

function GH:GiveKudos(name, group)
	if type(name) ~= "string" or name == self:MyName() then return false end
	local ok, why = self:KudosState(name)
	if not ok then
		self:Msg(L.ACT_NOT, why)
		return false
	end
	Times(self, "kudosGiven")[name] = Now()
	self.kudosStats.sent = self.kudosStats.sent + 1
	self:SendMsg("KUDO", { i = type(group) == "table" and group.i or nil }, name)
	Changed(self)
	return true
end

-- It never left (they logged off just then): the button comes back.
function GH:KudosFailed(name)
	if type(name) ~= "string" then return end
	Times(self, "kudosGiven")[name] = nil
	Changed(self)
end

------------------------------------------------------------------------
-- Getting kudos
------------------------------------------------------------------------
-- The dungeon's name for the note: from our own list with that person in it, else from our ID table.
function GH:KudosDungeon(sender, id)
	id = U.ValidNumber(id, 1, 1e5)
	if not id then return nil end
	for _, g in ipairs(self:RecentGroups()) do
		if g.i == id and g.m[sender] then return g.d end
	end
	local e = self.INSTANCE_BY_ID[id]
	return e and e.name or nil
end

function GH:KudosReceive(sender, data)
	local got = Times(self, "kudosGot")
	if self:IsMyChar(sender) or self:IsIgnored(sender) or self:IsMuted(sender)
		or (got[sender] and Now() - got[sender] < GOT_GAP) then
		self.kudosStats.refused = self.kudosStats.refused + 1
		return false
	end
	got[sender] = Now()
	self.kudosStats.got = self.kudosStats.got + 1
	local who = U.CleanText(U.ShortName(sender), 40) or "?"
	local d = self:KudosDungeon(sender, data.i)
	self:QueueToast({ kind = "kudos", sender = sender, tab = "groups", title = L.KUDOS,
		text = d and L.KUDOS_NOTE_FOR:format(who, d) or L.KUDOS_NOTE:format(who) })
	return true
end

GH.handlers.KUDO = function(self, sender, data, distribution, isSelf)
	if isSelf or distribution ~= "WHISPER" then return end
	self:KudosReceive(sender, data)
end

GH:RegisterFeature({
	key = "kudos", core = true,
	enable = function() GH:Every("kudos", "tick", TICK, function() GH:KudosTick() end) end,
	messages = { KUDO = { class = "normal", min = 3, keep = true, latest = true } },
	selftest = function(api)
		api.Count()
		if GH:JobCount("kudos") < 1 then api.Problem("KUDOS", "tick", "the dungeon job is not running") end
		local st = GH.kudosStats
		api.Info(("kudos groups=%d runs=%d sent=%d got=%d refused=%d"):format(#GH:RecentGroups(), st.runs, st.sent, st.got, st.refused))
	end,
})
