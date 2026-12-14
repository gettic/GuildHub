-- Guild Hub: officer raid tools (1.0.3 X5, plans\next-batch-3-1.0.x PLAN.md, tos-check.md; part of the
-- `raid` feature, loaded after Features\RaidNight.lua). Pages: UI\RaidPlanPage.lua.
--   A1 Addon check (officers): the officers' list of addon folder names (gdb.audit, shared between officers
--      with AUDL on OFFICER, newest wins); "Check addons" = ONE AUDQ on GUILD (one per officer per 5 min;
--      members also take at most one check per officer per 5 min, so an officer's /reload doesn't reset it).
--      Each member reads ONLY the listed names (C_AddOns by name; never the full addon list) and answers ONE
--      AUDA whisper after a random 0-20 s: version / missing / off, or "opted out". No answer inside an
--      instance, in combat or lockdown. Results only on the officer's screen, for this session.
--   A4 + A14 Raid plan and group planner: kept per officer (gdb.raidPlans, never sent to the guild);
--      "Send to raid" = the plan once on RAID in at most 9 pieces paced at 200 B/s (click only, outside
--      instances and combat). Late joiners pull it through BLOB kind "plan" from a raid officer / leader.
--      Display only: nothing ever moves players (no SetRaidSubgroup / SwapRaidSubgroup / ConvertToRaid).
--   A5 Sign-up paste: text pasted from Discord is parsed and matched to the guild list here; nothing is
--      sent or saved (the last match lasts this session); one invite per click.
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util

------------------------------------------------------------------------
-- Caps (the self-test and the fake tests check them)
------------------------------------------------------------------------
local AUD_MAX, AUD_NAME, AUD_VER = 20, 64, 16
local AUD_GAP = 300              -- one check per officer per 5 min (no timer, no auto-repeat)
local AUD_DELAY = 20             -- members answer after a random 0-20 s
local AUD_LATE = 120             -- answers later than this after the ask are ignored
local AUD_SINCE = "1.0.3-beta.1" -- older Guild Hub versions don't know AUDQ
local AUD_SHARE_DELAY = 75       -- our list once on OFFICER this long after start (only the officer who set it)
local PLAN_BOSSES, PLAN_LINES, PLAN_TEXT, PLAN_WHO, PLAN_BOSS, PLAN_NAME = 12, 8, 60, 24, 40, 40
local PLAN_GROUPS, PLAN_GROUP_SIZE = 8, 5
local PLAN_MAX = 1350            -- bytes of one plan: at most 9 pieces of 150
local PLAN_CHUNK, PLAN_RATE, PLAN_PIECES = 150, 200, 9
local PLAN_KEEP = 4 * 3600       -- a sent plan is handed to late joiners for 4 h
local PLAN_PULL_WAIT, PLAN_PULL_MAX = 8, 3
local PLAN_PARTS_TIMEOUT = 60
local PASTE_CHARS, PASTE_NAMES = 8000, 80
GH.RAID_TOOL_CAPS = { AUD_MAX = AUD_MAX, AUD_NAME = AUD_NAME, AUD_GAP = AUD_GAP, AUD_DELAY = AUD_DELAY,
	PLAN_BOSSES = PLAN_BOSSES, PLAN_LINES = PLAN_LINES, PLAN_TEXT = PLAN_TEXT, PLAN_GROUPS = PLAN_GROUPS,
	PLAN_GROUP_SIZE = PLAN_GROUP_SIZE, PLAN_MAX = PLAN_MAX, PLAN_CHUNK = PLAN_CHUNK, PLAN_RATE = PLAN_RATE,
	PLAN_PIECES = PLAN_PIECES, PLAN_PULL_MAX = PLAN_PULL_MAX, PASTE_NAMES = PASTE_NAMES }
GH.AUDIT_SINCE = AUD_SINCE

GH.PLAN_RAID_ORDER = { "ony", "hyjal", "bd", "free" }
local RAID_KEY_OK = { ony = true, hyjal = true, bd = true, free = true }

-- session state (never saved)
GH.auditRun = nil         -- { id, at, ts, names, mins, answers = {[name] = {o, v}}, online }
GH.auditLastAt = nil      -- GetTime() of our last check
GH.auditAnswered = {}     -- ["sender:id"] = true: one answer per check
GH.auditFrom = {}         -- [officer] = GetTime() of the last check we took from them (5-min limit on our side too)
GH.auditStats = { asked = 0, answered = 0, optout = 0, skipped = 0, got = 0, dropped = 0, shared = 0, limited = 0 }
GH.planIn = nil           -- { from, at, plan } the plan we got (or sent ourselves)
GH.planSent = nil         -- { payload, h, at, key } what we sent: answered to late joiners (BLOB "plan")
GH.planOut = nil          -- { payload, h, c, i, next } pieces being sent
GH.planParts = {}         -- [sender] = { h, c, got, n, t }
GH.planTried = {}         -- [name] = true: asked for the plan in this raid
GH.planStats = { sent = 0, pieces = 0, got = 0, bad = 0, pulls = 0, answers = 0, stopped = 0 }
GH.pasteMatch = nil       -- { rows, at } the last sign-up match
GH.pasteStats = { parsed = 0, invites = 0 }

local function InCombat() return InCombatLockdown and InCombatLockdown() and true or false end
local function InInstance()
	local ok, i = pcall(IsInInstance)
	return ok and not U.IsSecret(i) and i and true or false
end
local function InRaid()
	if type(IsInRaid) ~= "function" then return false end
	local ok, r = pcall(IsInRaid)
	return ok and not U.IsSecret(r) and r and true or false
end
GH.RaidToolsInRaid = InRaid
local function IAmOfficer()
	return IsInGuild() and GH.rosterReady and GH:IsOfficer(GH:MyName()) or false
end
local function CanOfficerChat()
	if GH.RecruitCanOfficerChat then return GH.RecruitCanOfficerChat() end
	return true
end
local function Trim(s) return (s:gsub("^%s+", ""):gsub("%s+$", "")) end
local function On() return GH:FeatureOn("raid") end

-- Version compare that also reads "v5.17", "1.15.2", "r123": -1 / 0 / 1, nil when a has no number.
local function VerParts(s)
	local t = {}
	for n in tostring(s):gmatch("%d+") do t[#t + 1] = tonumber(n) end
	return t
end
function GH.AuditVerCompare(a, b)
	local x, y = VerParts(a), VerParts(b)
	if #x == 0 or #y == 0 then return nil end
	for i = 1, math.max(#x, #y) do
		local p, q = x[i] or 0, y[i] or 0
		if p < q then return -1 elseif p > q then return 1 end
	end
	return 0
end

------------------------------------------------------------------------
-- A1 the officers' addon list (gdb.audit = { ts, by, n = { { name, min }, ... } })
------------------------------------------------------------------------
-- An addon FOLDER name as it is in the AddOns folder; anything else is ignored (tos 2).
function GH.AuditFolder(s)
	if type(s) ~= "string" or U.IsSecret(s) then return nil end
	s = Trim(s)
	if #s < 1 or #s > AUD_NAME then return nil end
	if not s:find("^[%w_%-%.!%+%(%)]+$") and not s:find("^[%w_%-%.!%+%(%)][%w_%-%.!%+%(%) ]*[%w_%-%.!%+%(%)]$") then return nil end
	if s:find("  ", 1, true) then return nil end
	return s
end

local function CleanVer(s)
	if type(s) ~= "string" or U.IsSecret(s) then return nil end
	s = Trim(s)
	if #s < 1 or #s > AUD_VER or not s:find("^[%w%.%-_%+]+$") then return nil end
	return s
end
GH.AuditVersion = CleanVer

function GH:CleanAudit(a)
	if type(a) ~= "table" then return nil end
	local out = { ts = U.ValidNumber(a.ts, 0, U.Now() + 3600) or 0, by = U.ValidName(a.by), n = {} }
	local seen = {}
	for _, e in ipairs(type(a.n) == "table" and a.n or {}) do
		local name = type(e) == "table" and GH.AuditFolder(e[1])
		if name and not seen[name:lower()] and #out.n < AUD_MAX then
			seen[name:lower()] = true
			out.n[#out.n + 1] = { name, CleanVer(e[2]) }
		end
	end
	return out
end

-- The list (officers only; a non-officer's copy is removed). create: make an empty one.
function GH:AuditList(create)
	local gdb = self:GetGuildDB()
	if not gdb then return nil end
	if self.rosterReady and not IAmOfficer() then
		if gdb.audit ~= nil then gdb.audit = nil end
		return nil
	end
	if not IAmOfficer() then return nil end
	if type(gdb.audit) ~= "table" then
		if gdb.audit ~= nil or create then gdb.audit = { ts = 0, n = {} } else return nil end
	end
	self.auditChecked = self.auditChecked or {}
	if not self.auditChecked[gdb.audit] then
		gdb.audit = self:CleanAudit(gdb.audit)
		self.auditChecked[gdb.audit] = true
	end
	return gdb.audit
end

local function Changed()
	if GH.RefreshBoardsTab then GH:RefreshBoardsTab() end
end
GH.RaidToolsChanged = Changed

local function ShareList(a)
	if not CanOfficerChat() then return end
	local n = {}
	for i, e in ipairs(a.n) do n[i] = { e[1], e[2] } end
	GH:SendMsg("AUDL", { ts = a.ts, by = a.by, n = n })
	GH.auditStats.shared = GH.auditStats.shared + 1
end

local function EditList(fn)
	if not On() or not IAmOfficer() then return false, "officer" end
	local a = GH:AuditList(true)
	if not a then return false, "officer" end
	local ok, why = fn(a)
	if not ok then return false, why end
	local now = U.Now()
	a.ts = (a.ts or 0) >= now and a.ts + 1 or now
	a.by = GH:MyName()
	ShareList(a)
	Changed()
	return true
end

function GH:AuditAdd(name, min)
	local n = GH.AuditFolder(name)
	if not n then return false, "name" end
	local v = min ~= nil and min ~= "" and CleanVer(min) or nil
	if min ~= nil and min ~= "" and not v then return false, "version" end
	return EditList(function(a)
		for _, e in ipairs(a.n) do
			if e[1]:lower() == n:lower() then
				if e[2] == v then return false, "same" end
				e[2] = v
				return true
			end
		end
		if #a.n >= AUD_MAX then return false, "full" end
		a.n[#a.n + 1] = { n, v }
		return true
	end)
end

function GH:AuditRemove(name)
	return EditList(function(a)
		for i, e in ipairs(a.n) do
			if e[1] == name then table.remove(a.n, i) return true end
		end
		return false, "none"
	end)
end

-- AUDL (OFFICER): another officer's list; newest wins; only the officer's own (by == sender).
GH.handlers.AUDL = function(self, sender, data, distribution, isSelf)
	if isSelf then return end
	if distribution ~= "OFFICER" or not IAmOfficer() or not self:IsOfficer(sender) or type(data) ~= "table" or data.by ~= sender then
		self.auditStats.dropped = self.auditStats.dropped + 1
		return
	end
	local new = self:CleanAudit(data)
	if not new or not new.by then return end
	local cur = self:AuditList(true)
	if not cur or new.ts <= (cur.ts or 0) then return end
	local gdb = self:GetGuildDB()
	gdb.audit = new
	self.auditChecked = self.auditChecked or {}
	self.auditChecked[new] = true
	Changed()
end

-- Once per session: the officer who set the list last shares it once (an officer who was offline then).
function GH:AuditShareOnce()
	if self.auditShared or not On() or not IAmOfficer() then return end
	self.auditShared = true
	local a = self:AuditList()
	if a and #a.n > 0 and a.by == self:MyName() then ShareList(a) end
end

------------------------------------------------------------------------
-- A1 the check (officer side)
------------------------------------------------------------------------
-- ok, why, seconds: feature / officer / trial / list / combat / instance / lockdown / cooldown
function GH:AuditState()
	if not On() then return false, "feature" end
	if not IAmOfficer() then return false, "officer" end
	if self.cannotSend then return false, "trial" end
	local a = self:AuditList()
	if not a or #a.n == 0 then return false, "list" end
	if InCombat() then return false, "combat" end
	if InInstance() then return false, "instance" end
	if self:InLockdown() then return false, "lockdown" end
	local left = (self.auditLastAt or -1e9) + AUD_GAP - GetTime()
	if self.auditLastAt and left > 0 then return false, "cooldown", math.ceil(left) end
	return true
end

-- The ONE click: one AUDQ on GUILD. Returns true when asked.
function GH:AuditStart()
	if not self:AuditState() then return false end
	local a = self:AuditList()
	local names, mins = {}, {}
	for i, e in ipairs(a.n) do names[i], mins[i] = e[1], e[2] end
	local id = U.Now()
	local online = {}
	for name, r in pairs(self.roster or {}) do
		if r.online and name ~= self:MyName() then online[#online + 1] = name end
	end
	self.auditRun = { id = id, at = GetTime(), ts = U.Now(), names = names, mins = mins, answers = {}, online = #online }
	self.auditLastAt = GetTime()
	self.auditStats.asked = self.auditStats.asked + 1
	self:SendMsg("AUDQ", { id = id, n = names })
	Changed()
	return true
end

-- How one listed addon is on THIS computer: version / "+" (on, no version) / "0" (installed, off) /
-- "-" (missing) / "?" (not a folder name, not checked). Reads only this one name.
function GH:AuditReadAddon(name)
	if not name then return "?" end
	local A = C_AddOns
	if type(A) ~= "table" then return "?" end
	local exists
	if type(A.DoesAddOnExist) == "function" then
		local ok, e = pcall(A.DoesAddOnExist, name)
		if ok and not U.IsSecret(e) then exists = e and true or false end
	end
	if exists == nil and type(A.GetAddOnInfo) == "function" then
		local ok, nm, _, _, _, reason = pcall(A.GetAddOnInfo, name)
		if not ok or U.IsSecret(nm) or U.IsSecret(reason) then return "?" end
		exists = nm ~= nil and reason ~= "MISSING"
	end
	if exists == nil then return "?" end
	if not exists then return "-" end
	local loaded
	if type(A.IsAddOnLoaded) == "function" then
		local ok, l1, l2 = pcall(A.IsAddOnLoaded, name)
		if ok and not U.IsSecret(l1) and not U.IsSecret(l2) then loaded = (l2 ~= nil and l2) or l1 end
	end
	if not loaded then return "0" end
	local v
	if type(A.GetAddOnMetadata) == "function" then
		local ok, s = pcall(A.GetAddOnMetadata, name, "Version")
		if ok then v = CleanVer(s) end
	end
	return v or "+"
end

GH.AuditDelay = function() return math.random(0, AUD_DELAY) end

-- AUDQ (GUILD, from an officer by OUR guild list): answer once, later, by whisper.
GH.handlers.AUDQ = function(self, sender, data, distribution, isSelf)
	if isSelf or distribution ~= "GUILD" or type(data) ~= "table" then return end
	if not (self.rosterReady and self:IsOfficer(sender)) then self.auditStats.dropped = self.auditStats.dropped + 1 return end
	local id = U.ValidNumber(data.id, 1, 4294967295)
	if not id or type(data.n) ~= "table" then return end
	local key = sender .. ":" .. id
	if self.auditAnswered[key] then return end
	self.auditAnswered[key] = true
	-- at most one check per officer per 5 min, counted here too: the officer's own limit resets on a /reload
	local last = self.auditFrom[sender]
	if last and GetTime() - last < AUD_GAP then
		self.auditStats.limited = self.auditStats.limited + 1
		return
	end
	self.auditFrom[sender] = GetTime()
	if InInstance() or InCombat() or self:InLockdown() then
		self.auditStats.skipped = self.auditStats.skipped + 1
		return
	end
	local names = {}
	for i = 1, math.min(#data.n, AUD_MAX) do names[i] = GH.AuditFolder(data.n[i]) or false end
	local delay = GH.AuditDelay()
	delay = type(delay) == "number" and math.max(0, math.min(AUD_DELAY, delay)) or 0
	self:ScheduleTimer(function() GH:AuditAnswer(sender, id, names) end, delay)
end

function GH:AuditAnswer(sender, id, names)
	if not On() or InInstance() or InCombat() or self:InLockdown() or not self:IsOnline(sender) then
		self.auditStats.skipped = self.auditStats.skipped + 1
		return
	end
	if self.db.profile.answerAudit == false then
		self.auditStats.optout = self.auditStats.optout + 1
		self:SendMsg("AUDA", { id = id, o = 1 }, sender)
		return
	end
	local r = {}
	for i, n in ipairs(names) do r[i] = self:AuditReadAddon(n or nil) end
	self.auditStats.answered = self.auditStats.answered + 1
	self:SendMsg("AUDA", { id = id, r = table.concat(r, ";") }, sender)
end

local function ParseVal(s)
	if s == "-" or s == "0" or s == "+" or s == "?" then return s end
	return CleanVer(s) or "?"
end

-- AUDA (WHISPER): an answer to OUR open check, once per member.
GH.handlers.AUDA = function(self, sender, data, distribution, isSelf)
	if isSelf or distribution ~= "WHISPER" or type(data) ~= "table" then return end
	local run = self.auditRun
	if not run or data.id ~= run.id or GetTime() - run.at > AUD_LATE then return end
	if run.answers[sender] or not self:IsGuildMember(sender) then return end
	if data.o == 1 then
		run.answers[sender] = { o = true }
	elseif type(data.r) == "string" and #data.r <= AUD_MAX * (AUD_VER + 1) then
		local v, i = {}, 0
		for part in (data.r .. ";"):gmatch("([^;]*);") do
			i = i + 1
			if i > #run.names then break end
			v[i] = ParseVal(part)
		end
		run.answers[sender] = { v = v }
	else
		return
	end
	self.auditStats.got = self.auditStats.got + 1
	Changed()
end

-- One cell: state ok / old / missing / off / unknown, and its text.
function GH:AuditCell(val, min)
	if val == "-" then return "missing", L.AUD_MISSING end
	if val == "0" then return "off", L.AUD_OFF end
	if val == nil or val == "?" then return "unknown", "?" end
	if val == "+" then return "ok", L.AUD_ON end
	if min and (GH.AuditVerCompare(val, min) or 0) < 0 then return "old", L.AUD_OLD:format(val) end
	return "ok", val
end

local KIND_ORDER = { self = 1, answer = 2, optout = 3, noanswer = 4, older = 5, nohub = 6 }
-- Rows for the results: every online guild member (and you) once a check ran; plain tables.
function GH:AuditRows()
	local run = self.auditRun
	if not run then return {}, nil end
	local rows = {}
	local me = self:MyName()
	for name, r in pairs(self.roster or {}) do
		if r.online or name == me then
			local row = { name = name, class = r.class, cells = {} }
			local ans = run.answers[name]
			if name == me then
				row.kind = "self"
				for i, n in ipairs(run.names) do
					local st, text = self:AuditCell(self:AuditReadAddon(n), run.mins[i])
					row.cells[i] = { st = st, text = text }
				end
			elseif ans and ans.o then
				row.kind = "optout"
			elseif ans then
				row.kind = "answer"
				for i in ipairs(run.names) do
					local st, text = self:AuditCell(ans.v[i], run.mins[i])
					row.cells[i] = { st = st, text = text }
				end
			else
				local u = self.addonUsers[name]
				if not self:IsAddonUserOnline(name) then row.kind = "nohub"
				elseif u and u.version and U.CompareVersions(u.version, AUD_SINCE) < 0 then row.kind = "older"
				else row.kind = "noanswer" end
			end
			for _, c in ipairs(row.cells) do
				if c.st ~= "ok" then row.problems = (row.problems or 0) + 1 end
			end
			rows[#rows + 1] = row
		end
	end
	table.sort(rows, function(a, b)
		local ka, kb = KIND_ORDER[a.kind] or 9, KIND_ORDER[b.kind] or 9
		if ka ~= kb then return ka < kb end
		return U.ShortName(a.name):lower() < U.ShortName(b.name):lower()
	end)
	return rows, run
end

-- answered, asked (online at the start), with a problem
function GH:AuditSummary()
	local run = self.auditRun
	if not run then return 0, 0, 0 end
	local answered, problems = 0, 0
	for _, a in pairs(run.answers) do
		answered = answered + 1
		if not a.o then
			for i in ipairs(run.names) do
				local st = self:AuditCell(a.v[i], run.mins[i])
				if st ~= "ok" then problems = problems + 1 break end
			end
		end
	end
	return answered, run.online or 0, problems
end

------------------------------------------------------------------------
-- A4 + A14 the raid plan (gdb.raidPlans[key] = { ts, by, name, bosses = { { n, l = { { w, t } } } },
-- groups = { [1..8] = { names } } }; officers only, on this computer)
------------------------------------------------------------------------
local CLASS_WORDS = {
	WARRIOR = { "warrior", "warriors", "war" }, PALADIN = { "paladin", "paladins", "pala", "pally" },
	HUNTER = { "hunter", "hunters", "hunt" }, ROGUE = { "rogue", "rogues" }, PRIEST = { "priest", "priests" },
	SHAMAN = { "shaman", "shamans", "shammy" }, MAGE = { "mage", "mages" }, WARLOCK = { "warlock", "warlocks", "lock", "locks" },
	DRUID = { "druid", "druids" },
}
local CLASS_BY_WORD = {}
for token, words in pairs(CLASS_WORDS) do for _, w in ipairs(words) do CLASS_BY_WORD[w] = token end end
GH.PLAN_CLASS_BY_WORD = CLASS_BY_WORD
local ROLE_BY_WORD = { tank = "t", tanks = "t", healer = "h", healers = "h", heal = "h", heals = "h",
	dps = "d", damage = "d", melee = "d", ranged = "d" }

-- Who a line is for: "*" everyone, "r:t|h|d" a role, "c:CLASS", "g:1-8" a group, "n:Name" a player.
function GH.PlanCleanWho(w)
	if w == "*" then return w end
	if type(w) ~= "string" or U.IsSecret(w) then return nil end
	local k, v = w:match("^(%a):(.+)$")
	if k == "r" and (v == "t" or v == "h" or v == "d") then return w end
	if k == "c" and CLASS_WORDS[v] then return w end
	if k == "g" and tonumber(v) and tonumber(v) >= 1 and tonumber(v) <= PLAN_GROUPS and v == tostring(tonumber(v)) then return w end
	if k == "n" then
		local n = U.CleanText(v, PLAN_WHO)
		if n and not n:find("[:=,;]") then return "n:" .. n end
	end
	return nil
end

-- Typed text -> who token ("Healers", "group 3", "Hunters", "everyone", or a name).
function GH:PlanWhoFromText(s)
	if type(s) ~= "string" then return nil end
	local t = Trim(s):lower()
	if t == "" then return nil end
	if t == "everyone" or t == "all" or t == "*" or t == "raid" then return "*" end
	if t == "tank" or t == "tanks" then return "r:t" end
	if t == "healer" or t == "healers" or t == "heal" or t == "heals" then return "r:h" end
	if t == "dps" or t == "damage" then return "r:d" end
	local g = t:match("^group%s*(%d)$") or t:match("^g%s*(%d)$")
	if g and tonumber(g) >= 1 and tonumber(g) <= PLAN_GROUPS then return "g:" .. g end
	if CLASS_BY_WORD[t] then return "c:" .. CLASS_BY_WORD[t] end
	return GH.PlanCleanWho("n:" .. Trim(s))
end

function GH:PlanWhoLabel(w)
	if w == "*" then return L.PLAN_WHO_ALL end
	local k, v = tostring(w):match("^(%a):(.+)$")
	if k == "r" then return L.PLAN_WHO_ROLE[v] or v end
	if k == "g" then return L.PLAN_WHO_GROUP:format(tonumber(v) or 0) end
	if k == "c" then return L.PLAN_CLASS_PLURAL[v] or v end
	if k == "n" then return v end
	return "?"
end

local function CleanPlan(p, key)
	if type(p) ~= "table" then return nil end
	local out = { ts = U.ValidNumber(p.ts, 0, U.Now() + 3600) or 0, by = U.ValidName(p.by), bosses = {}, groups = {} }
	if key == "free" then out.name = U.CleanText(p.name, PLAN_NAME) end
	for _, b in ipairs(type(p.bosses) == "table" and p.bosses or {}) do
		local n = type(b) == "table" and U.CleanText(b.n, PLAN_BOSS)
		if n and #out.bosses < PLAN_BOSSES then
			local nb = { n = n, l = {} }
			for _, line in ipairs(type(b.l) == "table" and b.l or {}) do
				local w = type(line) == "table" and GH.PlanCleanWho(line.w)
				local t = type(line) == "table" and U.CleanText(line.t, PLAN_TEXT)
				if w and t and #nb.l < PLAN_LINES then nb.l[#nb.l + 1] = { w = w, t = t } end
			end
			out.bosses[#out.bosses + 1] = nb
		end
	end
	local seen = {}
	for g = 1, PLAN_GROUPS do
		local list = {}
		local src = type(p.groups) == "table" and p.groups[g]
		for _, name in ipairs(type(src) == "table" and src or {}) do
			local n = U.ValidName(name)
			if n and not seen[n] and #list < PLAN_GROUP_SIZE then seen[n] = true; list[#list + 1] = n end
		end
		out.groups[g] = list
	end
	return out
end
GH.CleanRaidPlan = CleanPlan

-- All saved plans (officers; cleaned once per session). Members get nil (and a leftover copy is removed).
function GH:RaidPlans(create)
	local gdb = self:GetGuildDB()
	if not gdb then return nil end
	if self.rosterReady and not IAmOfficer() then
		if gdb.raidPlans ~= nil then gdb.raidPlans = nil end
		return nil
	end
	if not IAmOfficer() then return nil end
	if type(gdb.raidPlans) ~= "table" then
		if gdb.raidPlans ~= nil or create then gdb.raidPlans = {} else return nil end
	end
	self.planChecked = self.planChecked or {}
	if not self.planChecked[gdb.raidPlans] then
		local clean = {}
		for k, p in pairs(gdb.raidPlans) do
			if RAID_KEY_OK[k] then clean[k] = CleanPlan(p, k) end
		end
		gdb.raidPlans = clean
		self.planChecked[clean] = true
	end
	return gdb.raidPlans
end

function GH:PlanRaidKey()
	local k = self.planRaid
	if not RAID_KEY_OK[k] then k = "ony"; self.planRaid = k end
	return k
end

function GH:SetPlanRaid(key)
	if not RAID_KEY_OK[key] then return end
	self.planRaid = key
	self.planBoss = 1
	Changed()
end

function GH:PlanRaidName(key, plan)
	key = key or self:PlanRaidKey()
	if key == "free" then return (plan and plan.name) or L.PLAN_FREE end
	for _, r in ipairs(self.RAIDS or {}) do if r.key == key then return r.name, r.size end end
	return key
end

-- The plan being edited (officers): create = make it.
function GH:CurrentPlan(create)
	local all = self:RaidPlans(create)
	if not all then return nil end
	local key = self:PlanRaidKey()
	if not all[key] and create then all[key] = CleanPlan({}, key) end
	return all[key], key
end

local function EditPlan(fn)
	if not On() or not IAmOfficer() then return false, "officer" end
	local p = GH:CurrentPlan(true)
	if not p then return false, "officer" end
	local ok, why = fn(p)
	if not ok then return false, why end
	p.ts, p.by = U.Now(), GH:MyName()
	Changed()
	return true
end

function GH:PlanSetName(name)
	if self:PlanRaidKey() ~= "free" then return false, "raid" end
	local n = U.CleanText(name, PLAN_NAME)
	return EditPlan(function(p) p.name = n return true end)
end

function GH:PlanAddBoss(name)
	local n = U.CleanText(name, PLAN_BOSS)
	if not n then return false, "name" end
	return EditPlan(function(p)
		if #p.bosses >= PLAN_BOSSES then return false, "full" end
		p.bosses[#p.bosses + 1] = { n = n, l = {} }
		GH.planBoss = #p.bosses
		return true
	end)
end

function GH:PlanRemoveBoss(i)
	return EditPlan(function(p)
		if not p.bosses[i] then return false, "none" end
		table.remove(p.bosses, i)
		GH.planBoss = math.max(1, math.min(GH.planBoss or 1, #p.bosses))
		return true
	end)
end

-- Sets line li of boss bi (li nil = a new line). whoText is typed text or a token.
function GH:PlanSetLine(bi, li, whoText, text)
	local w = GH.PlanCleanWho(whoText) or self:PlanWhoFromText(whoText)
	local t = U.CleanText(text, PLAN_TEXT)
	if not w then return false, "who" end
	if not t then return false, "text" end
	return EditPlan(function(p)
		local b = p.bosses[bi]
		if not b then return false, "boss" end
		if li then
			if not b.l[li] then return false, "none" end
			b.l[li] = { w = w, t = t }
		else
			if #b.l >= PLAN_LINES then return false, "full" end
			b.l[#b.l + 1] = { w = w, t = t }
		end
		return true
	end)
end

function GH:PlanRemoveLine(bi, li)
	return EditPlan(function(p)
		local b = p.bosses[bi]
		if not (b and b.l[li]) then return false, "none" end
		table.remove(b.l, li)
		return true
	end)
end

local function FindInGroups(p, name)
	for g = 1, PLAN_GROUPS do
		for i, n in ipairs(p.groups[g]) do if n == name then return g, i end end
	end
end

-- Puts a name into group g (nil = out of the plan). Display only: the real raid groups never change.
function GH:PlanPlace(name, g)
	local n = U.ValidName(U.FullName(name))
	if not n then return false, "name" end
	if g ~= nil and not (type(g) == "number" and g >= 1 and g <= PLAN_GROUPS) then return false, "group" end
	return EditPlan(function(p)
		local og, oi = FindInGroups(p, n)
		if g and og == g then return false, "same" end
		if g and #p.groups[g] >= PLAN_GROUP_SIZE then return false, "full" end
		if og then table.remove(p.groups[og], oi) end
		if g then p.groups[g][#p.groups[g] + 1] = n end
		return og ~= nil or g ~= nil, "none"
	end)
end

function GH:PlanClearGroups()
	return EditPlan(function(p)
		for g = 1, PLAN_GROUPS do p.groups[g] = {} end
		return true
	end)
end

-- Role of a guildmate from their shared raid info (own: own setting); "t", "h", "d" or nil.
function GH:MemberRole(name)
	if name == self:MyName() then local r = self:OwnRole() return r and r:sub(1, 1) end
	local gdb = self:GetGuildDB()
	local m = gdb and gdb.members[name]
	local ro = type(m) == "table" and type(m.b) == "table" and m.b.ro
	ro = ro and self.RaidClean and self.RaidClean.ro(ro)
	return ro and ro:sub(1, 1) or nil
end

-- Fill by role: tanks and healers spread over groups 1-4, everyone else after. Plan only.
function GH:PlanFillByRole(names)
	local list = {}
	local seen = {}
	for _, n in ipairs(names or {}) do
		local k = U.ValidName(U.FullName(n))
		if k and not seen[k] then seen[k] = true; list[#list + 1] = k end
	end
	table.sort(list, function(a, b) return U.ShortName(a):lower() < U.ShortName(b):lower() end)
	return EditPlan(function(p)
		for g = 1, PLAN_GROUPS do p.groups[g] = {} end
		local by = { t = {}, h = {}, rest = {} }
		for _, n in ipairs(list) do
			local r = GH:MemberRole(n)
			local bucket = (r == "t" or r == "h") and by[r] or by.rest
			bucket[#bucket + 1] = n
		end
		-- tanks: groups 1, 2, 3, 4, 1 ...; healers the same from group 1 again
		for _, kind in ipairs({ "t", "h" }) do
			local g = 0
			for _, n in ipairs(by[kind]) do
				local placed = false
				for _ = 1, 4 do
					g = g % 4 + 1
					if #p.groups[g] < PLAN_GROUP_SIZE then p.groups[g][#p.groups[g] + 1] = n; placed = true break end
				end
				if not placed then by.rest[#by.rest + 1] = n end
			end
		end
		for _, n in ipairs(by.rest) do
			for g = 1, PLAN_GROUPS do
				if #p.groups[g] < PLAN_GROUP_SIZE then p.groups[g][#p.groups[g] + 1] = n break end
			end
		end
		return true
	end)
end

------------------------------------------------------------------------
-- The plan as text (what is sent): "GHP1\nkey\nname\nts\nG1=a,b\nB=Boss\nL=who=text ..."
------------------------------------------------------------------------
local function Short(n) return U.WhisperName(n) end

function GH:EncodePlan(p, key)
	local out = { "GHP1", key or "free", (key == "free" and p.name) or "", tostring(math.floor(p.ts or 0)) }
	for g = 1, PLAN_GROUPS do
		local list = p.groups and p.groups[g]
		if type(list) == "table" and #list > 0 then
			local s = {}
			for i, n in ipairs(list) do s[i] = Short(n) end
			out[#out + 1] = "G" .. g .. "=" .. table.concat(s, ",")
		end
	end
	for _, b in ipairs(p.bosses or {}) do
		out[#out + 1] = "B=" .. b.n
		for _, line in ipairs(b.l) do out[#out + 1] = "L=" .. line.w .. "=" .. line.t end
	end
	return table.concat(out, "\n")
end

function GH:DecodePlan(s)
	if type(s) ~= "string" or #s > PLAN_MAX then return nil end
	local lines = {}
	for line in (s .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
	if lines[1] ~= "GHP1" or not RAID_KEY_OK[lines[2]] then return nil end
	local raw = { name = lines[3], ts = tonumber(lines[4]) or 0, bosses = {}, groups = {} }
	local boss
	for i = 5, #lines do
		local line = lines[i]
		local g, names = line:match("^G(%d)=(.*)$")
		if g then
			local list = {}
			for n in (names .. ","):gmatch("([^,]*),") do
				local k = U.ValidName(U.FullName(Trim(n)))
				if k then list[#list + 1] = k end
			end
			raw.groups[tonumber(g)] = list
		elseif line:sub(1, 2) == "B=" then
			boss = { n = line:sub(3), l = {} }
			raw.bosses[#raw.bosses + 1] = boss
		elseif line:sub(1, 2) == "L=" and boss then
			local rest = line:sub(3)
			local w, t
			if rest:sub(1, 2) == "*=" then w, t = "*", rest:sub(3) else w, t = rest:match("^(%a:[^=]+)=(.*)$") end
			if w then boss.l[#boss.l + 1] = { w = w, t = t } end
		end
	end
	local p = CleanPlan(raw, lines[2])
	if not p then return nil end
	p.key = lines[2]
	return p
end

------------------------------------------------------------------------
-- "Send to raid" (officers; one click = one send; tos: RAID only, 200 B/s, at most 9 pieces)
------------------------------------------------------------------------
function GH:PlanPayload()
	local p, key = self:CurrentPlan()
	if not p then return nil end
	return self:EncodePlan(p, key), p, key
end

local function PlanEmpty(p)
	if not p then return true end
	if #p.bosses > 0 then return false end
	for g = 1, PLAN_GROUPS do if #p.groups[g] > 0 then return false end end
	return true
end

-- ok, why, bytes: feature / officer / trial / raid / combat / instance / lockdown / sending / empty / big
function GH:PlanSendState()
	if not On() then return false, "feature" end
	if not IAmOfficer() then return false, "officer" end
	if self.cannotSend then return false, "trial" end
	local payload, p = self:PlanPayload()
	local bytes = payload and #payload or 0
	if self.planOut then return false, "sending", bytes end
	if PlanEmpty(p) then return false, "empty", bytes end
	if bytes > PLAN_MAX then return false, "big", bytes end
	if not InRaid() then return false, "raid", bytes end
	if InCombat() then return false, "combat", bytes end
	if InInstance() then return false, "instance", bytes end
	if self:InLockdown() then return false, "lockdown", bytes end
	return true, nil, bytes
end

function GH:PlanSend()
	if not self:PlanSendState() then return false end
	local payload, p, key = self:PlanPayload()
	local h = U.Checksum(payload)
	local c = math.max(1, math.ceil(#payload / PLAN_CHUNK))
	if c > PLAN_PIECES then return false end
	self.planOut = { payload = payload, h = h, c = c, i = 0, next = 0 }
	self.planSent = { payload = payload, h = h, at = GetTime(), key = key }
	self.planIn = { from = self:MyName(), at = GetTime(), plan = self:DecodePlan(payload) or p }
	self.planStats.sent = self.planStats.sent + 1
	Changed()
	return true
end

-- 0.5 s job: the next piece when its time has come; stops in an instance / combat / lockdown / out of the raid.
function GH:PlanOutTick()
	local o = self.planOut
	if not o then return end
	if InCombat() or InInstance() or self:InLockdown() or not InRaid() or not On() then
		self.planOut = nil
		self.planStats.stopped = self.planStats.stopped + 1
		Changed()
		return
	end
	local now = GetTime()
	if now < o.next then return end
	o.i = o.i + 1
	local d = { h = o.h, i = o.i, c = o.c, d = o.payload:sub((o.i - 1) * PLAN_CHUNK + 1, o.i * PLAN_CHUNK) }
	o.next = now + (#self:Serialize(d) + 12) / PLAN_RATE
	self.planStats.pieces = self.planStats.pieces + 1
	self:SendMsg("RPLN", d, nil, "BULK")
	if o.i >= o.c then self.planOut = nil end
	Changed()
end

-- "Sending 4 / 9", or nil
function GH:PlanSendProgress()
	local o = self.planOut
	if not o then return nil end
	return o.i, o.c
end

-- Raid roster by name: { [key] = { rank (2 leader, 1 assistant, 0), sub } }; secret names skipped.
function GH:RaidRoster()
	local out = {}
	if not InRaid() or type(GetRaidRosterInfo) ~= "function" then return out end
	for i = 1, 40 do
		local ok, name, rank, sub = pcall(GetRaidRosterInfo, i)
		if ok and type(name) == "string" and not U.IsSecret(name) and name ~= "" then
			local k = U.FullName(name)
			if k then
				out[k] = { rank = (not U.IsSecret(rank) and type(rank) == "number") and rank or 0,
					sub = (not U.IsSecret(sub) and type(sub) == "number") and sub or nil }
			end
		end
	end
	return out
end

-- May this raid member hand us a plan? (tos: raid leader / assistant, or a guild officer)
local function PlanSenderOk(gh, sender)
	if not (gh.myGroup and gh.myGroup[sender]) then return false end
	if gh:IsOfficer(sender) then return true end
	local r = gh:RaidRoster()[sender]
	return r ~= nil and r.rank >= 1
end
GH.PlanSenderOk = PlanSenderOk

local function TakePlan(gh, from, payload)
	local p = gh:DecodePlan(payload)
	if not p then gh.planStats.bad = gh.planStats.bad + 1 return false end
	local again = gh.planIn and gh.planIn.from == from and gh.planIn.h == U.Checksum(payload)
	gh.planIn = { from = from, at = GetTime(), plan = p, h = U.Checksum(payload) }
	gh.planStats.got = gh.planStats.got + 1
	if not again then
		local mine = gh:MyPlan()
		gh:Msg(L.PLAN_GOT, U.ShortName(from), (mine and mine.group) and L.PLAN_GOT_GROUP:format(mine.group) or L.PLAN_GOT_NOGROUP)
	end
	Changed()
	return true
end

-- RPLN (RAID): one piece of a plan.
GH.handlers.RPLN = function(self, sender, data, distribution, isSelf)
	if isSelf or distribution ~= "RAID" or type(data) ~= "table" then return end
	if not PlanSenderOk(self, sender) then self.planStats.bad = self.planStats.bad + 1 return end
	local h = U.ValidNumber(data.h, 0, 4294967295)
	local c = U.ValidNumber(data.c, 1, PLAN_PIECES)
	local i = c and U.ValidNumber(data.i, 1, c)
	if not (h and c and i and type(data.d) == "string" and #data.d <= PLAN_CHUNK) then
		self.planStats.bad = self.planStats.bad + 1
		return
	end
	local now = GetTime()
	for k, b in pairs(self.planParts) do if now - b.t > PLAN_PARTS_TIMEOUT then self.planParts[k] = nil end end
	local b = self.planParts[sender]
	if not b or b.h ~= h or b.c ~= c then
		b = { h = h, c = c, got = {}, n = 0, t = now } -- a new plan (a half one from before is dropped)
		self.planParts[sender] = b
	end
	if not b.got[i] then b.got[i], b.n = data.d, b.n + 1 end
	b.t = now
	if b.n < b.c then return end
	self.planParts[sender] = nil
	local whole = table.concat(b.got, "", 1, b.c)
	if #whole > PLAN_MAX or U.Checksum(whole) ~= h then self.planStats.bad = self.planStats.bad + 1 return end
	TakePlan(self, sender, whole)
end

-- BLOB kind "plan": a late joiner asks the officer / leader who sent it.
GH:BlobKind("plan", {
	feature = "raid", maxBytes = PLAN_MAX,
	build = function(gh, asker)
		local s = gh.planSent
		if not s or GetTime() - s.at > PLAN_KEEP then return nil end
		if not (asker and gh.myGroup and gh.myGroup[asker]) or not InRaid() then return nil end -- raid members only
		gh.planStats.answers = gh.planStats.answers + 1
		return s.payload
	end,
	accept = function(gh, owner, data, _, same)
		gh.planPulling = nil
		if same then return end
		if not data or not PlanSenderOk(gh, owner) then -- this one has no plan: ask the next one
			gh:ScheduleTimer(function() GH:PlanPullNext() end, 1)
			return
		end
		TakePlan(gh, owner, data)
	end,
	fail = function(gh)
		gh.planPulling = nil
		gh:ScheduleTimer(function() GH:PlanPullNext() end, 1)
	end,
})

-- Late joiners (and a reload inside a raid): ask the raid's officers / leaders with Guild Hub, one at a
-- time, at most 3 per raid; only those who sent a plan answer with it.
function GH:PlanPullNext()
	if not On() or not InRaid() or self.planPulling then return end
	if self.planIn and self.myGroup and self.myGroup[self.planIn.from] then return end
	local tried = 0
	for _ in pairs(self.planTried) do tried = tried + 1 end
	local roster = self:RaidRoster()
	local cands = {}
	local me = self:MyName()
	for name in pairs(self.myGroup or {}) do
		if name ~= me and not self.planTried[name] and self:IsAddonUserOnline(name)
			and (self:IsOfficer(name) or (roster[name] and roster[name].rank >= 1)) then
			cands[#cands + 1] = name
		end
	end
	table.sort(cands, function(a, b)
		local ra, rb = roster[a] and roster[a].rank or 0, roster[b] and roster[b].rank or 0
		if ra ~= rb then return ra > rb end
		return a < b
	end)
	for _, name in ipairs(cands) do
		if tried >= PLAN_PULL_MAX then return end
		self.planTried[name] = true
		tried = tried + 1
		if self:BlobRequest("plan", name) then
			self.planPulling = name
			self.planStats.pulls = self.planStats.pulls + 1
			return
		end
	end
end

-- Status.lua OnGroupChanged (after its scan).
function GH:RaidToolsGroupChanged()
	if not On() then return end
	if not InRaid() then
		if self.planIn or next(self.planTried) then
			self.planIn, self.planTried, self.planPulling = nil, {}, nil
			Changed()
		end
		return
	end
	if self.planIn and self.myGroup and self.myGroup[self.planIn.from] then return end
	if self.planPullTimer then return end
	self.planPullTimer = self:ScheduleTimer(function()
		GH.planPullTimer = nil
		GH:PlanPullNext()
	end, PLAN_PULL_WAIT)
end

-- What the plan says about me: { group, lines = { { boss, who, text } }, from, at, raid } or nil.
function GH:MyPlan()
	local pin = self.planIn
	local p = pin and pin.plan
	if not p then return nil end
	local me = self:MyName()
	local group
	for g = 1, PLAN_GROUPS do
		for _, n in ipairs(p.groups[g] or {}) do if n == me then group = g end end
	end
	local role = self:OwnRole() or ""
	local _, class = UnitClass("player")
	local short = U.ShortName(me):lower()
	local lines = {}
	for _, b in ipairs(p.bosses) do
		for _, line in ipairs(b.l) do
			local w = line.w
			local k, v = w:match("^(%a):(.+)$")
			local mine = w == "*" or (k == "r" and role:find(v, 1, true) ~= nil) or (k == "c" and v == class)
				or (k == "g" and group ~= nil and tonumber(v) == group) or (k == "n" and v:lower() == short)
			if mine then lines[#lines + 1] = { boss = b.n, who = self:PlanWhoLabel(w), text = line.t } end
		end
	end
	return { group = group, lines = lines, from = pin.from, at = pin.at, raid = self:PlanRaidName(p.key, p) }
end

------------------------------------------------------------------------
-- Encounter Journal (a click only; tos: Journal closed, the previous tier put back, names / counts only)
------------------------------------------------------------------------
local function EJOk()
	return type(EJ_GetNumTiers) == "function" and type(EJ_SelectTier) == "function" and type(EJ_GetInstanceByIndex) == "function"
		and type(EJ_GetEncounterInfoByIndex) == "function"
end

-- Bosses of a raid by its name: list, or nil, why (api / open / combat / none).
function GH:JournalBosses(raidName)
	if not EJOk() then return nil, "api" end
	if InCombat() then return nil, "combat" end
	local ej = _G.EncounterJournal
	if type(ej) == "table" and ej.IsShown and ej:IsShown() then return nil, "open" end
	local okC, cur = pcall(EJ_GetCurrentTier)
	local okN, tiers = pcall(EJ_GetNumTiers)
	if not okN or type(tiers) ~= "number" or U.IsSecret(tiers) then return nil, "api" end
	local id
	for t = 1, math.min(tiers, 20) do
		if pcall(EJ_SelectTier, t) then
			for i = 1, 40 do
				local ok, iid, name = pcall(EJ_GetInstanceByIndex, i, true)
				if not ok or not iid then break end
				if not U.IsSecret(name) and name == raidName then id = iid break end
			end
		end
		if id then break end
	end
	if okC and type(cur) == "number" and not U.IsSecret(cur) then pcall(EJ_SelectTier, cur) end
	if not id then return nil, "none" end
	local out = {}
	for j = 1, PLAN_BOSSES do
		local ok, name = pcall(EJ_GetEncounterInfoByIndex, j, id)
		if not ok or type(name) ~= "string" or U.IsSecret(name) then break end
		local n = U.CleanText(name, PLAN_BOSS)
		if n then out[#out + 1] = n end
	end
	if #out == 0 then return nil, "none" end
	return out
end

-- "Fill from the Journal" (an empty boss list only).
function GH:PlanFillFromJournal()
	local p, key = self:CurrentPlan(true)
	if not p then return false, "officer" end
	if #p.bosses > 0 then return false, "notempty" end
	local list, why = self:JournalBosses(self:PlanRaidName(key, p))
	if not list then return false, why end
	return EditPlan(function(pl)
		for _, n in ipairs(list) do
			if #pl.bosses < PLAN_BOSSES then pl.bosses[#pl.bosses + 1] = { n = n, l = {} } end
		end
		GH.planBoss = 1
		return true
	end)
end

------------------------------------------------------------------------
-- A5 Sign-up paste (local only: parsed, matched, never saved or sent)
------------------------------------------------------------------------
local SECTION_ROLE = { tank = "t", tanks = "t", healer = "h", healers = "h", heal = "h", heals = "h",
	melee = "d", ranged = "d", dps = "d", caster = "d", casters = "d" }
local SECTION_SKIP = { bench = true, tentative = true, absence = true, absent = true, late = true, declined = true }
local SECTION_LABEL = { t = "PASTE_ROLE_T", h = "PASTE_ROLE_H" }

local function NameChars(s)
	-- letters (also UTF-8), spaces, apostrophes; 2-40 bytes; at most 3 words
	if #s < 2 or #s > 40 then return false end
	if s:find("[%d%p]") and not s:find("^[^%d%p]*'[^%d%p]*$") then return false end
	local words = 0
	for _ in s:gmatch("%S+") do words = words + 1 end
	return words >= 1 and words <= 3
end

-- Text -> { { typed, role, label } }, at most PASTE_NAMES, each name once.
function GH:ParseSignups(text)
	local out = {}
	if type(text) ~= "string" or U.IsSecret(text) then return out end
	text = text:sub(1, PASTE_CHARS)
	local seen = {}
	local section, sectionLabel, skip = nil, nil, false
	for raw in (text .. "\n"):gmatch("([^\r\n]*)\r?\n") do
		local line = raw
		local tag
		line = line:gsub("<a?:([%w_]+):%d+>", function(w) tag = tag or w return " " end)
		line = line:gsub(":([%w_%-]+):", function(w) tag = tag or w return " " end)
		line = line:gsub("[%*_`~>|]", " ")
		-- symbols / emoji (3-4 byte UTF-8) go; letters with accents (2 bytes) stay
		line = line:gsub("[\226-\244][\128-\191]+", " ")
		line = Trim(line:gsub("%s+", " "))
		local head, count = line:match("^([%a ]-)%s*%((%d+)%)$")
		local headWord = (head or line:match("^([%a]+):?$") or ""):lower():gsub("%s+$", "")
		if headWord ~= "" and (SECTION_ROLE[headWord] or SECTION_SKIP[headWord]) and (count or line:match("^[%a]+:?$")) then
			section = SECTION_ROLE[headWord]
			sectionLabel = L.PASTE_SECTION[headWord] or (headWord:sub(1, 1):upper() .. headWord:sub(2))
			skip = SECTION_SKIP[headWord] or false
		elseif line ~= "" then
			line = line:gsub("^[%-%+#•]+%s*", ""):gsub("^%d+[%.%):]?%s+", "")
			local lower = line:lower()
			local isInfo = line:find(":", 1, true) or lower:find("sign", 1, true) or lower:find("leader", 1, true)
				or line:find("%d%d?[:%.]%d%d")
			if not isInfo then
				for part in (line .. ","):gmatch("([^,;/]*)[,;/]") do
					local n = Trim(part):gsub("%-[^%s%-]+$", "") -- "Name-Realm" -> "Name"
					n = Trim(n)
					if n ~= "" and NameChars(n) and not seen[n:lower()] and #out < PASTE_NAMES then
						seen[n:lower()] = true
						local tl = tag and tag:lower()
						local role = section or (tl and (SECTION_ROLE[tl] or ROLE_BY_WORD[tl])) or nil
						local label = sectionLabel or (tl and CLASS_BY_WORD[tl] and (L.PLAN_CLASS_ONE[CLASS_BY_WORD[tl]] or tl)) or nil
						if role and SECTION_LABEL[role] and not sectionLabel then label = L[SECTION_LABEL[role]] end
						out[#out + 1] = { typed = n, role = role, label = label, bench = skip or nil }
					end
				end
			end
		end
	end
	self.pasteStats.parsed = self.pasteStats.parsed + #out
	return out
end

-- Matches parsed names to the guild list: rows { typed, name, state = inraid / online / offline /
-- notguild / unsure, choices, label, role }. Kept for the session only (GH.pasteMatch).
function GH:MatchSignups(list)
	local full, first = {}, {}
	for name in pairs(self.roster or {}) do
		local s = U.ShortName(name):lower()
		full[s] = full[s] or {}
		full[s][#full[s] + 1] = name
		local f = s:match("^(%S+)")
		if f and f ~= s then
			first[f] = first[f] or {}
			first[f][#first[f] + 1] = name
		end
	end
	local rows = {}
	for _, e in ipairs(list or {}) do
		local q = e.typed:lower()
		local hits = full[q] or first[q]
		if not hits and #q >= 3 then
			hits = {}
			for s, names in pairs(full) do
				if s:sub(1, #q) == q then for _, n in ipairs(names) do hits[#hits + 1] = n end end
			end
			if #hits == 0 then hits = nil end
		end
		local row = { typed = e.typed, role = e.role, label = e.label, bench = e.bench }
		if hits and #hits == 1 then
			row.name = hits[1]
		elseif hits then
			table.sort(hits)
			row.choices = {}
			for i = 1, math.min(4, #hits) do row.choices[i] = hits[i] end
		end
		rows[#rows + 1] = row
	end
	self.pasteMatch = { rows = rows, at = GetTime() }
	self:PasteRefreshStates()
	return rows
end

-- Picks one of the names that fit ("Fenna or Fenwick?").
function GH:PasteChoose(i, name)
	local m = self.pasteMatch
	local row = m and m.rows[i]
	if not row or not row.choices then return false end
	for _, n in ipairs(row.choices) do
		if n == name then row.name, row.choices = name, nil; self:PasteRefreshStates(); Changed() return true end
	end
	return false
end

function GH:PasteRefreshStates()
	local m = self.pasteMatch
	if not m then return end
	for _, row in ipairs(m.rows) do
		if row.choices then row.state = "unsure"
		elseif not row.name then row.state = "notguild"
		elseif self.myGroup and self.myGroup[row.name] then row.state = "inraid"
		elseif self:IsOnline(row.name) then row.state = "online"
		else row.state = "offline" end
	end
end

function GH:PasteClear()
	self.pasteMatch = nil
	Changed()
end

-- Counts for the header: total, inraid, online, offline, notguild, unsure
function GH:PasteCounts()
	local c = { total = 0, inraid = 0, online = 0, offline = 0, notguild = 0, unsure = 0 }
	local m = self.pasteMatch
	for _, row in ipairs(m and m.rows or {}) do
		c.total = c.total + 1
		c[row.state] = (c[row.state] or 0) + 1
	end
	return c
end

-- One Invite per click (tos: no invite-all, no queue): ok, why
function GH:PasteInviteState(row)
	if not row then return false, "none" end
	if InCombat() then return false, "combat" end
	if row.state == "unsure" then return false, "unsure" end
	if row.state == "inraid" then return false, "inraid" end
	if row.state == "offline" then return false, "offline" end
	local target = row.name or row.typed
	if self:IsMyChar(U.FullName(target) or target) then return false, "self" end
	local n, raid = self:GroupInfo()
	if raid and (n or 0) >= 40 then return false, "full" end
	return true
end

function GH:PasteInvite(i)
	local m = self.pasteMatch
	local row = m and m.rows[i]
	if not self:PasteInviteState(row) then return false end
	self:InviteMember(row.name or U.FullName(row.typed) or row.typed)
	self.pasteStats.invites = self.pasteStats.invites + 1
	row.invited = GetTime()
	Changed()
	return true
end

-- "In raid: 9/17. Missing: Holt, Lysa (online), Selwyn (offline), Odric (not in guild), Fen (?)" -
-- for the copy box only (never posted).
function GH:PasteCopyText()
	local m = self.pasteMatch
	if not m then return "" end
	local c = self:PasteCounts()
	local miss = {}
	for _, row in ipairs(m.rows) do
		if row.state ~= "inraid" and not row.bench then
			local n = row.name and U.ShortName(row.name) or row.typed
			miss[#miss + 1] = n .. " (" .. (L.PASTE_STATE_SHORT[row.state] or row.state) .. ")"
		end
	end
	local s = L.PASTE_COPY:format(c.inraid, c.total)
	if #miss > 0 then s = s .. " " .. L.PASTE_COPY_MISSING:format(table.concat(miss, ", ")) end
	return s
end

------------------------------------------------------------------------
-- Start / stop (Features\Raid.lua InitRaid / StopRaid), saved-data repair, self-test
------------------------------------------------------------------------
function GH:InitRaidTools()
	self:BlobStart("raid")
	self:Every("raid", "planout", 0.5, function() GH:PlanOutTick() end)
	self:ScheduleTimer(function() GH:AuditShareOnce() end, AUD_SHARE_DELAY)
	self:RaidToolsGroupChanged()
end

function GH:StopRaidTools()
	self:BlobStop("raid", "plan")
	self.planOut, self.planPulling = nil, nil
	if self.planPullTimer then self:CancelTimer(self.planPullTimer); self.planPullTimer = nil end
end

-- Store RepairSaved: the two switches (answerAudit, mentionNote) go back to on when broken.
function GH:RepairRaidToolsSaved(db)
	local fixed = {}
	local p = db and db.profile
	if type(p) == "table" then
		for _, k in ipairs({ "answerAudit", "mentionNote" }) do
			local v = rawget(p, k)
			if v ~= nil and type(v) ~= "boolean" then p[k] = true; fixed[#fixed + 1] = k end
		end
	end
	return fixed
end

local EXPECT = { AUD_MAX = 20, AUD_NAME = 64, AUD_GAP = 300, AUD_DELAY = 20, PLAN_BOSSES = 12, PLAN_LINES = 8, PLAN_TEXT = 60,
	PLAN_GROUPS = 8, PLAN_GROUP_SIZE = 5, PLAN_MAX = 1350, PLAN_CHUNK = 150, PLAN_RATE = 200, PLAN_PIECES = 9 }

function GH:RaidToolsSelfTest(api)
	api.Count()
	for k, v in pairs(EXPECT) do
		if self.RAID_TOOL_CAPS[k] ~= v then api.Problem("RAIDTOOLS", "cap." .. k, ("is %s, should be %s"):format(tostring(self.RAID_TOOL_CAPS[k]), v)) end
	end
	api.Count()
	if math.ceil(PLAN_MAX / PLAN_CHUNK) > PLAN_PIECES then api.Problem("RAIDTOOLS", "pieces", "a full plan needs more than 9 pieces") end
	-- every message type on its own channel
	local mt = self.msgTypes
	if not (mt.AUDL and mt.AUDL.officer) then api.Problem("RAIDTOOLS", "AUDL", "not an officer-channel type") end
	if not (mt.RPLN and mt.RPLN.raid) then api.Problem("RAIDTOOLS", "RPLN", "not a raid-channel type") end
	-- saved plans: clean and small enough to send
	api.Count()
	local all = self:RaidPlans()
	local raids, bytes = 0, 0
	for k, p in pairs(all or {}) do
		raids = raids + 1
		local s = self:EncodePlan(p, k)
		bytes = math.max(bytes, #s)
		local back = self:DecodePlan(s)
		if #s <= PLAN_MAX and not back then api.Problem("RAIDTOOLS", "plan." .. k, "does not read back") end
	end
	local a = self:AuditList()
	local st = self.auditStats
	api.Info(("audit list=%d answered=%d optout=%d skipped=%d got=%d state=%s | plan raids=%d bytes=%d sent=%d pieces=%d got=%d pulls=%d bad=%d mine=%s | paste rows=%d invites=%d"):format(
		a and #a.n or 0, st.answered, st.optout, st.skipped, st.got, select(2, self:AuditState()) or "ok",
		raids, bytes, self.planStats.sent, self.planStats.pieces, self.planStats.got, self.planStats.pulls, self.planStats.bad,
		(self:MyPlan() and (self:MyPlan().group or "-")) or "none",
		self.pasteMatch and #self.pasteMatch.rows or 0, self.pasteStats.invites))
end

------------------------------------------------------------------------
-- Registration: message types of the raid feature
------------------------------------------------------------------------
GH:AddFeatureMessages("raid", {
	AUDQ = { class = "normal", min = 10, gate = function() return IAmOfficer() end },
	AUDA = { class = "normal", min = 0 },
	AUDL = { class = "normal", min = 10, latest = true, officer = true,
		gate = function() return IAmOfficer() and CanOfficerChat() end },
	RPLN = { class = "bulk", min = 0, raid = true, gate = function() return InRaid() and not InInstance() end },
})
