-- Guild Hub: Quest buddies (1.1.4, road map item 3 part A; plans\v1.1.4-quest-buddies\PLAN.md, tos.md).
-- Reads the player's own quest log (never accepts, abandons, shares, expands or collapses anything),
-- shares the quest numbers with guildmates who use Guild Hub, and shows "Also on: <quests>" on a
-- guildmate's hover card for the quests you both have.
--
-- Message (hidden addon message on our prefix, never a chat line; tos.md 2):
--   QST (-> GUILD, or WHISPER to a guildmate in our group who just logged in): { q = { [questID] = dungeon
--       number (GH.DUNGEONS, the quest's header) or 0 }, ts } or a clear { c = 1, ts }. Never a zone,
--       coordinates or objective progress (tos.md 4). Sent when the list changed, after our HELLO and with
--       the heartbeat. A list only while "Share my quests" is on and we are not in an instance; a clear
--       always passes the setting and waits until we are out of an instance (the gate runs again at the
--       real send). A clear also goes when the player switches the feature off, and skips the 30 s gap.
-- Received lists stay in memory only and go on a clear, when the sender is offline or leaves the guild,
-- when they stop refreshing it (11 min), and when we switch sharing or the feature off.
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util

local floor = math.floor

local READ_DELAY  = 3      -- QUEST_LOG_UPDATE comes in bursts: one read per few seconds
local ENTRIES_MAX = 200    -- log lines read at most (headers + quests)
local SEND_MAX    = 35     -- quests in one QST at most (the log holds fewer)
local RECV_MAX    = 40     -- a received list with more is dropped
local QID_MAX     = 10000000
local HELLO_GAP   = 300    -- one whisper answer per person per 5 min (tos.md 2)
local CLEAR_GAP   = 10     -- a clear skips QST's 30 s, but keeps this gap from the last clear (fast toggling)
local STALE       = 660    -- a list not refreshed for 11 min is gone (the heartbeat sends it every 5)
local TITLE_MAX   = 60
local SHOW_MAX    = 3      -- titles on the hover line, then "(+N more)"
GH.QUEST_RULES = { delay = READ_DELAY, send = SEND_MAX, recv = RECV_MAX, hello = HELLO_GAP, stale = STALE }

GH.questsOf = {}       -- [name] = { q = { [id] = d }, ts, got = GetTime() } (memory only)
GH.questsCleared = {}  -- [name] = ts of the last clear heard (memory only)
GH.questHelloAns = {}  -- [name] = GetTime() of our last whisper answer
GH.ownQuests = nil     -- { [id] = d } from the last read (nil = not read yet)
GH.ownQuestTitles = {} -- [id] = title, from our own log
GH.questStats = { reads = 0, sent = 0, clears = 0, got = 0, dropped = 0, secret = 0, kept = 0, hello = 0, asked = 0, done = 0 }

------------------------------------------------------------------------
-- Small helpers
------------------------------------------------------------------------
local function InInstance()
	local ok, i = pcall(IsInInstance)
	return ok and not U.IsSecret(i) and i and true or false
end

local function Plain(v) return v ~= nil and not U.IsSecret(v) end

local function ValidId(id)
	return type(id) == "number" and not U.IsSecret(id) and id == id and id == floor(id) and id >= 1 and id <= QID_MAX
end

-- The header above a quest names its place: a dungeon we know = its GH.DUNGEONS number (the first entry of
-- that instance: "Blackrock Spire" = one shared entry for Lower and Upper, PLAN.md), else 0.
local placeOf
local function Places()
	if not placeOf then
		placeOf = {}
		for i, e in ipairs(GH.DUNGEONS) do
			local en = GH.INSTANCE_BY_NAME and GH.INSTANCE_BY_NAME[e.name]
			if en and not placeOf[en] then placeOf[en] = i end
		end
	end
	return placeOf
end
local function DungeonOfHeader(title)
	if type(title) ~= "string" or U.IsSecret(title) then return 0 end
	local inst = GH.INSTANCE_BY_NAME and GH.INSTANCE_BY_NAME[title]
	if not inst then return 0 end
	return Places()[inst] or 0
end
-- Any GH.DUNGEONS number -> its place (Upper BRS 17 -> 16, the shared Blackrock Spire entry); 0 / unknown -> 0.
local function PlaceOfNumber(d)
	local e = type(d) == "number" and GH.DUNGEONS[d]
	if not e then return 0 end
	local inst = GH.INSTANCE_BY_NAME and GH.INSTANCE_BY_NAME[e.name]
	return inst and Places()[inst] or d
end

local function ValidPlace(d)
	if d == 0 then return 0 end
	if type(d) ~= "number" or U.IsSecret(d) or d ~= d or d ~= floor(d) or d < 1 or not GH.DUNGEONS[d] then return nil end
	return d
end

local function ListKey(q)
	local ids = {}
	for id, d in pairs(q) do ids[#ids + 1] = id * 100 + d end
	table.sort(ids)
	return table.concat(ids, ",")
end

function GH:SharesQuests()
	return self.db.profile.shareQuests ~= false
end

------------------------------------------------------------------------
-- Reading the own log
------------------------------------------------------------------------
-- Q3, when a quest is "finished" (the user, 2026-12-22: "Yes, when done"): once all its objectives are done it
-- no longer counts. It is left out of the list we read and send, so it leaves our own Dungeon quests line and
-- "Also on" and everyone else's, and no progress is ever sent (tos.md 4, 7). A quest without objectives
-- ("go and talk to ...") counts until it is handed in; objectives undone again (an item thrown away) = it
-- counts again at the next read. A failed call, a missing API or a secret value = not done (it counts).
local function QuestCounts(gh, id) -- luacheck: ignore gh
	local QL = C_QuestLog
	if type(QL) ~= "table" or type(QL.GetQuestObjectives) ~= "function" then return true end
	local ok, objs = pcall(QL.GetQuestObjectives, id)
	if not ok or type(objs) ~= "table" or U.IsSecret(objs) then return true end
	local n = 0
	for _, o in ipairs(objs) do
		if type(o) ~= "table" then return true end
		local fin = o.finished
		if U.IsSecret(fin) or fin ~= true then return true end
		n = n + 1
	end
	return n == 0 -- no objectives at all: counts until handed in
end
GH.QuestCounts = QuestCounts
-- { [id] = d }, { [id] = title } or nil when the game gives no log. Skips headers, hidden and task
-- (bonus objective) entries and every secret value; never expands a header (tos.md 1).
function GH:ReadQuestLog()
	local QL = C_QuestLog
	if type(QL) ~= "table" or type(QL.GetNumQuestLogEntries) ~= "function" or type(QL.GetInfo) ~= "function" then
		return nil
	end
	local ok, numEntries, numQuests = pcall(QL.GetNumQuestLogEntries)
	if not ok or type(numEntries) ~= "number" or U.IsSecret(numEntries) or numEntries ~= numEntries then return nil end
	if type(numQuests) ~= "number" or U.IsSecret(numQuests) or numQuests ~= numQuests then numQuests = nil end
	local list, titles, found, seen = {}, {}, 0, 0 -- seen = quests in the log incl. done ones (for numQuests)
	local place = 0
	for i = 1, math.min(floor(numEntries), ENTRIES_MAX) do
		local okI, info = pcall(QL.GetInfo, i)
		if okI and type(info) == "table" then
			local id = info.questID
			if U.IsSecret(info.isHeader) then
				place = 0 -- the quests under it can't be placed
				self.questStats.secret = self.questStats.secret + 1
			elseif info.isHeader then
				place = DungeonOfHeader(info.title)
			elseif U.IsSecret(id) or U.IsSecret(info.isHidden) or U.IsSecret(info.isTask) then
				self.questStats.secret = self.questStats.secret + 1
			elseif not (info.isHidden or info.isTask) then -- hidden / task entries aren't quests the player sees
				if ValidId(id) then seen = seen + 1 end
				if ValidId(id) and found < SEND_MAX and not QuestCounts(self, id) then
					self.questStats.done = self.questStats.done + 1
				elseif ValidId(id) and found < SEND_MAX then
					found = found + 1
					list[id] = place
					local t = info.title
					titles[id] = Plain(t) and U.CleanText(t, TITLE_MAX) or nil
				end
			end
		end
	end
	-- Under a collapsed header GetInfo may not list the quests (PLAN.md "Not settled"): found fewer than the
	-- log says = keep the last known ones that the game still confirms, instead of dropping them.
	if numQuests and seen < numQuests and self.ownQuests and type(QL.IsOnQuest) == "function" then
		for id, d in pairs(self.ownQuests) do
			if list[id] == nil and found < SEND_MAX then
				local okQ, on = pcall(QL.IsOnQuest, id)
				if okQ and Plain(on) and on and QuestCounts(self, id) then
					found = found + 1
					list[id] = d
					titles[id] = self.ownQuestTitles[id]
					self.questStats.kept = self.questStats.kept + 1
				end
			end
		end
	end
	return list, titles
end

-- Read now; send when the list changed. Returns true when it changed.
function GH:QuestsRead()
	self.questReadTimer = nil
	if not self:FeatureOn("quests") then return false end
	local list, titles = self:ReadQuestLog()
	if not list then return false end
	self.questStats.reads = self.questStats.reads + 1
	self.ownQuestTitles = titles
	local key = ListKey(list)
	local changed = key ~= self.ownQuestKey
	self.ownQuests = list
	self.ownQuestKey = key
	if changed then
		self.questDirty = true
		self:SendQuests()
		self:RefreshBoard() -- the Dungeon quests line
	end
	return changed
end

-- QUEST_LOG_UPDATE: joined into one read per few seconds.
function GH:QuestsLogChanged()
	if self.questReadTimer then return end
	self.questReadTimer = self:ScheduleTimer(function() GH:QuestsRead() end, READ_DELAY)
end

------------------------------------------------------------------------
-- Sending
------------------------------------------------------------------------
local function Stamp(gh)
	local ts = math.max(U.Now(), (gh.questTs or 0) + 1)
	gh.questTs = ts
	return ts
end

-- The type's gate (Features.lua; checked when asked and again at the real send).
local function QstGate(gh, data)
	if InInstance() then return false end
	if type(data) == "table" and data.c == 1 then return true end
	return gh:SharesQuests()
end

local function QstSent(gh, item)
	local d = item.data
	if type(d) ~= "table" then return end
	if d.c == 1 then
		gh.questClearDue = nil
		gh:Off("questclear")
		gh.questStats.clears = gh.questStats.clears + 1
	else
		if not item.target then gh.questDirty = nil end
		gh.questStats.sent = gh.questStats.sent + 1
	end
end

-- Our list (to the guild, or by whisper to target). False when nothing may go.
function GH:SendQuests(target)
	if not self:FeatureOn("quests") or not self:SharesQuests() or not self.ownQuests then return false end
	if InInstance() then return false end -- questDirty stays: it goes once we are out
	local q = {}
	for id, d in pairs(self.ownQuests) do q[id] = d end
	self:SendMsg("QST", { q = q, ts = Stamp(self) }, target)
	return true
end

-- "Drop my list": once, when sharing or the feature goes off; from inside an instance it waits until we are out.
function GH:SendQuestClear()
	self.questClearDue = true
	if InInstance() then return false end
	self:SendMsg("QST", { c = 1, ts = Stamp(self) })
	return true
end

-- Out of an instance (loading screen), heartbeat: what is still owed goes now.
function GH:QuestsFlush()
	if InInstance() or not self:FeatureOn("quests") then return end
	if self.questClearDue then
		self:SendQuestClear()
	elseif self.questDirty and self:SharesQuests() then
		self:SendQuests()
	end
end

-- Our HELLO went out (Sync.lua): our list goes with it.
function GH:QuestsOnHello()
	if InInstance() then return end
	if self.questClearDue then return self:SendQuestClear() end
	self:SendQuests()
end

-- Every heartbeat (Comm.lua, 5 min): our list again, for guildmates who came online since.
function GH:QuestsHeartbeat()
	if self.questClearDue then return self:QuestsFlush() end
	self:SendQuests()
end

-- A guildmate in our group logged in (their HELLO): our list once by whisper, max once per person per 5 min.
function GH:QuestsAnswerHello(sender)
	if type(sender) ~= "string" or sender == self:MyName() then return end
	if not (self.myGroup and self.myGroup[sender]) then return end
	if not self:FeatureOn("quests") or not self:SharesQuests() or not self.ownQuests or InInstance() then return end
	local last = self.questHelloAns[sender]
	if last and GetTime() - last < HELLO_GAP then return end
	self.questHelloAns[sender] = GetTime()
	self.questStats.hello = self.questStats.hello + 1
	self:SendQuests(sender)
end

------------------------------------------------------------------------
-- Receiving
------------------------------------------------------------------------
local function Drop(gh, name)
	if gh.questsOf[name] then
		gh.questsOf[name] = nil
		return true
	end
	return false
end

-- A received list, checked: { [id] = d } or nil, why. Numbers only, capped length (tos.md 6).
function GH:CleanQuests(q)
	if type(q) ~= "table" then return nil, "data" end
	local out, n = {}, 0
	for id, d in pairs(q) do
		n = n + 1
		if n > RECV_MAX then return nil, "size" end
		if not ValidId(id) then return nil, "id" end
		local p = ValidPlace(d)
		if not p then return nil, "place" end
		out[id] = p
	end
	return out
end

function GH:QuestsReceive(sender, data)
	if type(data) ~= "table" then return end
	-- fair trade: no quests shared = nothing of theirs kept either
	if not self:CanUse("quests") then return end
	local ts = U.ValidTime(data.ts)
	if not ts then
		self.questStats.dropped = self.questStats.dropped + 1
		return
	end
	local old = self.questsOf[sender]
	if data.c == 1 then
		if (self.questsCleared[sender] or 0) < ts then self.questsCleared[sender] = ts end
		if old and old.ts <= ts and Drop(self, sender) and self.myGroup and self.myGroup[sender] then self:RefreshBoard() end
		return
	end
	if (self.questsCleared[sender] or 0) >= ts or (old and old.ts >= ts) then
		self.questStats.dropped = self.questStats.dropped + 1
		self:Debug("quests from %s dropped (old)", U.ShortName(sender))
		return
	end
	local q, why = self:CleanQuests(data.q)
	if not q then
		self.questStats.dropped = self.questStats.dropped + 1
		self:Debug("quests from %s dropped (%s)", U.ShortName(sender), why or "?")
		return
	end
	self.questsOf[sender] = { q = q, ts = ts, got = GetTime() }
	self.questStats.got = self.questStats.got + 1
	if self.myGroup and self.myGroup[sender] then self:RefreshBoard() end -- the Dungeon quests line
end

-- Their list, or nil (gone offline, left the guild, not refreshed for 11 min: dropped here too).
function GH:QuestsOf(name)
	local e = self.questsOf[name]
	if not e then return nil end
	if not self:IsOnline(name) or GetTime() - e.got > STALE then
		Drop(self, name)
		return nil
	end
	return e.q
end

-- RebuildRoster (Roster.lua): lists of players who went offline or left the guild go.
function GH:QuestsRosterCheck(roster)
	if type(roster) ~= "table" then return end
	for name in pairs(self.questsOf) do
		local r = roster[name]
		if not r or not r.online then Drop(self, name) end
	end
end

------------------------------------------------------------------------
-- Showing: "Also on: A, B" (hover card on map dots and board rows)
------------------------------------------------------------------------
-- The quests we both have, sorted by title: { { id, title }, ... }.
function GH:SharedQuests(name)
	local theirs = self:QuestsOf(name)
	local mine = self.ownQuests
	local r = {}
	if not theirs or not mine then return r end
	for id in pairs(theirs) do
		if mine[id] ~= nil then
			r[#r + 1] = { id = id, title = self.ownQuestTitles[id] or L.QUEST_NO_NAME:format(id) }
		end
	end
	table.sort(r, function(a, b)
		if a.title ~= b.title then return a.title < b.title end
		return a.id < b.id
	end)
	return r
end

-- The hover line: text, r, g, b or nil. Locked note for a Guild Hub user while we don't share (fair trade).
function GH:QuestsHoverLine(name)
	if type(name) ~= "string" or name == self:MyName() or not self:FeatureOn("quests") then return nil end
	if not self:CanUse("quests") then
		if self.addonUsers[name] then return self:LockedText("quests", L.QUEST_LOCKED), 0.6, 0.6, 0.6 end
		return nil
	end
	local both = self:SharedQuests(name)
	if #both == 0 then return nil end
	local names = {}
	for i = 1, math.min(#both, SHOW_MAX) do names[i] = both[i].title end
	local text = L.QUEST_ALSO:format(table.concat(names, ", "))
	if #both > SHOW_MAX then text = text .. L.QUEST_MORE:format(#both - SHOW_MAX) end
	return text, 1, 0.82, 0
end

------------------------------------------------------------------------
-- Part B: the "Dungeon quests" line in My status (the user's answer 1, 2026-12-22: "Yes, status panel").
-- Only while grouped with a guildmate who uses Guild Hub. Display only: the player presses Blizzard's own
-- Share button (tos.md 5). The dungeon you stand in is read for this line only and never sent (tos.md 4).
------------------------------------------------------------------------
local NAME_ASKS   = 3   -- quest names asked from the game per hover, at most (tos.md 6)
local LINE_MAX    = 3   -- dungeons on the line, then "+N more"
local TIP_MAX     = 15  -- quest rows in the tooltip, then "+N more"
GH.questNameAsked = {}  -- [id] = true: RequestLoadQuestByID was called once this session
GH.questNames = {}      -- [id] = title the game loaded for us (memory only)

-- Q2, which dungeon (the user, 2026-12-22: "Yes, like that"): the dungeon you are in; else the ones you are
-- signed up for (your LFG status, your LFG later plan, plans you said "I'm in" to); else nil = every dungeon
-- the group has quests for. Returns { [place] = true } or nil. Read here only, never sent (tos.md 4).
local function HereDungeon(gh)
	if not InInstance() then return nil end
	local id = gh.CurrentInstance and gh:CurrentInstance()
	local inst = id and GH.INSTANCE_BY_ID and GH.INSTANCE_BY_ID[id]
	if not inst and GetInstanceInfo then -- WoW Forever's new dungeons: no ID known yet, the name then
		local ok, name = pcall(GetInstanceInfo)
		if ok and type(name) == "string" and not U.IsSecret(name) then inst = GH.INSTANCE_BY_NAME[name] end
	end
	return inst and Places()[inst] or nil
end

local function WantedDungeons(gh)
	local here = HereDungeon(gh)
	if here then return { [here] = true }, "here" end
	local set, any = {}, false
	local function Add(d)
		local p = PlaceOfNumber(d)
		if p > 0 then set[p] = true any = true end
	end
	local own = gh:GetOwnStatus()
	if own and own.p == "lfg" and gh:IsStatusFresh(own) and type(own.d) == "number" and own.d > 0 then Add(own.d) end
	local mine = gh.LaterPlan and gh:LaterPlan(gh:MyName())
	if mine then Add(mine.d) end
	if gh.LaterChar and gh.LaterPlan then
		for poster in pairs(gh.LaterChar(gh).laterIn) do
			local pl = gh:LaterPlan(poster)
			if pl then Add(pl.d) end
		end
	end
	if any then return set, "signed" end
	return nil
end
GH.QuestWantedDungeons = WantedDungeons


-- The instance of a dungeon number (one shared entry for Lower and Upper Blackrock Spire).
local function PlaceInfo(d)
	local e = GH.DUNGEONS[d]
	local inst = e and GH.INSTANCE_BY_NAME and GH.INSTANCE_BY_NAME[e.name]
	if inst then return inst.short or e.name, inst.name or e.name end
	return e and e.name or "?", e and e.name or "?"
end

-- Guildmates in our group who use Guild Hub (online, heard from lately), sorted.
function GH:QuestGroupMates()
	local r = {}
	local me = self:MyName()
	for name in pairs(self.myGroup or {}) do
		if name ~= me and self:IsGuildMember(name) and self:IsAddonUserOnline(name) then r[#r + 1] = name end
	end
	table.sort(r)
	return r
end

-- A quest's name: our own log, the game's cache, else asked once (a few per hover) and "Quest <id>" until then.
function GH:QuestName(id, mayAsk)
	local t = self.ownQuestTitles[id] or self.questNames[id]
	if t then return t end
	local QL = C_QuestLog
	if type(QL) == "table" and type(QL.GetTitleForQuestID) == "function" then
		local ok, title = pcall(QL.GetTitleForQuestID, id)
		if ok and type(title) == "string" and not U.IsSecret(title) and title ~= "" then
			t = U.CleanText(title, TITLE_MAX)
			if t then
				self.questNames[id] = t
				return t
			end
		end
	end
	if mayAsk and mayAsk.left > 0 and not self.questNameAsked[id] and type(QL) == "table"
		and type(QL.RequestLoadQuestByID) == "function" then
		self.questNameAsked[id] = true
		mayAsk.left = mayAsk.left - 1
		self.questStats.asked = self.questStats.asked + 1
		pcall(QL.RequestLoadQuestByID, id)
	end
	return L.QUEST_NO_NAME:format(id)
end

-- QUEST_DATA_LOAD_RESULT: a name we asked for came in; the open tooltip is drawn again.
function GH:QuestNameLoaded(id)
	if not ValidId(id) or not self.questNameAsked[id] then return end
	local owner = self.dqTipOwner
	if owner and GameTooltip:IsShown() and GameTooltip:GetOwner() == owner then self:DungeonQuestsTooltip(owner) end
end

-- { { d, short, name, quests = { { id, who = { names } } } } } for the group, sorted by dungeon name.
-- With Q2's dungeons: wanted ones nobody has a quest for are in the list too, with no quests.
function GH:DungeonQuests()
	local byD, list = {}, {}
	local wanted, why = WantedDungeons(self)
	local function Entry(d)
		local e = byD[d]
		if not e then
			local short, name = PlaceInfo(d)
			e = { d = d, short = short, name = name, quests = {}, byId = {} }
			byD[d] = e
			list[#list + 1] = e
		end
		return e
	end
	local function Add(id, d, who)
		d = PlaceOfNumber(d)
		-- Q3: done quests never reach these lists (left out at reading, QuestCounts above)
		if d <= 0 or (wanted and not wanted[d]) then return end
		local e = Entry(d)
		local q = e.byId[id]
		if not q then
			q = { id = id, who = {} }
			e.byId[id] = q
			e.quests[#e.quests + 1] = q
		end
		q.who[#q.who + 1] = who
	end
	local me = self:MyName()
	for id, d in pairs(self.ownQuests or {}) do Add(id, d, me) end
	for _, name in ipairs(self:QuestGroupMates()) do
		for id, d in pairs(self:QuestsOf(name) or {}) do
			-- the same quest is filed under the same dungeon for everyone: a mate's own header wins only when ours has none
			local own = self.ownQuests and self.ownQuests[id]
			Add(id, (own and own > 0) and own or d, name)
		end
	end
	for d in pairs(wanted or {}) do Entry(d) end
	table.sort(list, function(a, b) return a.name < b.name end)
	for _, e in ipairs(list) do
		e.byId = nil
		table.sort(e.quests, function(a, b) return a.id < b.id end)
	end
	return list, why
end

-- The line's text, or nil when it doesn't apply (not grouped with a Guild Hub guildmate, feature off).
function GH:DungeonQuestsLine()
	if not self:FeatureOn("quests") then return nil end
	if #self:QuestGroupMates() == 0 then return nil end
	if not self:CanUse("quests") then return L.DQ_LOCKED end
	local list = self:DungeonQuests()
	if #list == 0 then return L.DQ_NONE end
	local parts, filled = {}, 0
	for _, e in ipairs(list) do if #e.quests > 0 then filled = filled + 1 end end
	if filled == 0 then -- only wanted dungeons, nobody has a quest for them: say so, no fall-back to the others
		for i, e in ipairs(list) do parts[i] = e.short end
		return L.DQ_NONE_FOR:format(table.concat(parts, ", "))
	end
	for i = 1, math.min(#list, LINE_MAX) do parts[i] = list[i].short .. " " .. #list[i].quests end
	local text = table.concat(parts, " · ")
	if #list > LINE_MAX then text = text .. " · " .. L.DQ_MORE:format(#list - LINE_MAX) end
	return L.DQ_LINE:format(text)
end

local function WhoText(gh, who)
	local me = gh:MyName()
	local names, you = {}, false
	for _, n in ipairs(who) do
		if n == me then you = true else names[#names + 1] = U.CleanText(U.ShortName(n), 40) or "?" end
	end
	table.sort(names)
	if you then table.insert(names, 1, L.DQ_YOU) end
	return table.concat(names, ", ")
end

-- Hover on the line: which quest who has, per dungeon. Hover only; nothing is sent.
function GH:DungeonQuestsTooltip(owner)
	self.dqTipOwner = owner
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	GameTooltip:AddLine(L.DQ_TIP_TITLE, 1, 0.82, 0)
	if not self:CanUse("quests") then
		GameTooltip:AddLine(self:LockedText("quests", L.QUEST_LOCKED), 1, 1, 1, true)
		GameTooltip:Show()
		return
	end
	local list = self:DungeonQuests()
	if #list == 0 then GameTooltip:AddLine(L.DQ_TIP_NONE, 0.8, 0.8, 0.8, true) end
	local ask = { left = NAME_ASKS }
	local shown, total = 0, 0
	for _, e in ipairs(list) do
		total = total + #e.quests
		if shown < TIP_MAX then
			GameTooltip:AddLine(e.name, 0.75, 0.55, 1)
			if #e.quests == 0 then GameTooltip:AddLine(L.DQ_TIP_EMPTY, 0.6, 0.6, 0.6) end
			for _, q in ipairs(e.quests) do
				if shown < TIP_MAX then
					shown = shown + 1
					GameTooltip:AddDoubleLine(self:QuestName(q.id, ask), WhoText(self, q.who), 1, 1, 1, 0.8, 0.8, 0.8)
				end
			end
		end
	end
	if total > shown then GameTooltip:AddLine(L.DQ_MORE:format(total - shown), 0.6, 0.6, 0.6) end
	GameTooltip:AddLine(L.DQ_TIP_HINT, 0.5, 0.5, 0.5, true)
	GameTooltip:Show()
end

------------------------------------------------------------------------
-- Settings: share on / off
------------------------------------------------------------------------
function GH:SetShareQuests(on)
	local was = self:SharesQuests()
	self.db.profile.shareQuests = on and true or false
	if not self:FeatureOn("quests") then return end -- our list is already gone everywhere (Disable)
	if was and not on then
		wipe(self.questsOf)
		self.questDirty = nil
		self:SendQuestClear()
	elseif on and not was then
		self.questClearDue = nil
		self.questDirty = true
		if self.ownQuests then self:SendQuests() else self:QuestsRead() end
	end
end

------------------------------------------------------------------------
-- The feature
------------------------------------------------------------------------
local function Enable()
	GH:Off("questclear")
	if GH:SharesQuests() then GH.questClearDue = nil end -- a clear still owed: the list we send now replaces it
	GH:On("quests", "QUEST_LOG_UPDATE", function() GH:QuestsLogChanged() end)
	GH:On("quests", "PLAYER_ENTERING_WORLD", function() GH:QuestsFlush(); GH:RefreshBoard() end) -- in / out of a dungeon
	GH:On("quests", "QUEST_DATA_LOAD_RESULT", function(_, id) GH:QuestNameLoaded(id) end)
	GH:QuestsLogChanged()
end

local function Disable()
	if GH.questReadTimer then GH:CancelTimer(GH.questReadTimer) GH.questReadTimer = nil end
	wipe(GH.questsOf)
	local had = GH.ownQuests ~= nil and GH:SharesQuests()
	GH.ownQuests, GH.ownQuestKey = nil, nil
	GH.questDirty = nil
	-- an officer switched it off for the guild: everyone's lists go by themselves
	local off = GH:GuildOff()
	if off and off.quests then
		GH.questClearDue = nil
		return
	end
	-- the player switched it off: guildmates drop our list now. In a dungeon it waits until we are out; the
	-- feature's own events are off by then, so the owed clear has its own.
	if not (had or GH.questClearDue) then return end
	GH:SendQuestClear()
	if GH.questClearDue then
		GH:On("questclear", "PLAYER_ENTERING_WORLD", function()
			if GH.questClearDue and not InInstance() then GH:SendQuestClear() end
		end)
	end
end

local function IsClear(data) return type(data) == "table" and data.c == 1 end

GH.handlers.QST = function(self, sender, data, distribution, isSelf)
	if isSelf or (distribution ~= "GUILD" and distribution ~= "WHISPER") then return end
	self:QuestsReceive(sender, data)
end

GH:RegisterFeature({
	key = "quests", name = "OPT_FEAT_QUESTS",
	defaults = { profile = { shareQuests = true } },
	enable = Enable,
	disable = Disable,
	messages = {
		QST = { class = "normal", min = 30, keep = true, latest = true, gate = QstGate, onSend = QstSent,
			urgent = function(data) return IsClear(data) and CLEAR_GAP or nil end,
			whenOff = function(_, data) return IsClear(data) end },
	},
	hoverLines = { { fn = function(gh, name) return gh:QuestsHoverLine(name) end } },
	selftest = function(api)
		api.Count()
		local mt = GH.msgTypes.QST
		if not (mt and mt.gate and mt.min >= 30) then api.Problem("QUESTS", "pacing", "QST pacing or gate missing") end
		api.Count()
		local q0 = #GH.sendQueue
		for name in pairs(GH.questsOf) do GH:QuestsHoverLine(name) end
		local dq = GH:DungeonQuestsLine()
		if #GH.sendQueue ~= q0 then api.Problem("QUESTS", "hover", "the hover line sent something") end
		local own, others = 0, 0
		for _ in pairs(GH.ownQuests or {}) do own = own + 1 end
		for _ in pairs(GH.questsOf) do others = others + 1 end
		local st = GH.questStats
		api.Info(("quests share=%s own=%d others=%d reads=%d sent=%d clears=%d got=%d dropped=%d secret=%d kept=%d hello=%d asked=%d done=%d dq=%s due=%s"):format(
			GH:SharesQuests() and "y" or "n", own, others, st.reads, st.sent, st.clears, st.got, st.dropped, st.secret,
			st.kept, st.hello, st.asked, st.done, dq and #GH:DungeonQuests() or "-", GH.questClearDue and "clear" or (GH.questDirty and "list" or "-")))
	end,
})

-- Fair trade: no quests shared = no one's quests shown to you.
GH:RegisterShare({
	key = "quests", order = 7, optKey = "shareQuests", feature = "quests",
	name = "OPT_SHAREQUESTS", desc = "OPT_SHAREQUESTS_DESC",
	get = function(gh) return gh:SharesQuests() end,
	set = function(gh, on) gh:SetShareQuests(on) end,
})
