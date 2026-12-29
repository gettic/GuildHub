-- Guild Hub: profession cooldowns (road map item 6; examples with pictures approved 2026-12-28).
-- Which of your recipes can't be made again yet, and until when. Only what the game says: it tells the cooldown
-- of a recipe while your profession window is open (C_TradeSkillUI.GetRecipeCooldown), so the times are read
-- together with your recipes (GH:ScanOpenWindow, Professions.lua). No cooldown length is ever guessed.
--
-- Saved in a profession's entry: e.c = { [recipe ID] = server time it is ready again }. e.c == nil = never read
-- (shown as "not known yet"); a recipe that is missing in e.c had no cooldown running = ready.
-- Sent inside that entry of PROF and SYNC (no message of its own, so "Share my professions" covers it), as text:
-- "ready:recipes;ready:recipes" (base 36, recipes as in GH:EncodeRecipes; ready 0 = ready). Older versions ignore it.
-- gdb.cdRecipes = { [recipe ID] = true }: recipes that were once seen with a cooldown, by anyone in the guild.
-- Nothing is sent when a cooldown runs out: everyone's own clock knows. Nothing here crafts or reminds others.
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util

local floor = math.floor

local MIN_CD    = 600          -- shorter ones (the pause between two crafts) are not cooldowns to plan with
local MAX_CD    = 31 * 86400   -- longer than any cooldown: a broken value
local SAME      = 90           -- a second read of the same cooldown differs by a few seconds: no news
local MAX_IDS   = 40           -- recipes with a cooldown per profession
local MAX_CHARS = 400
local MAX_KNOWN = 200
GH.COOLDOWN_RULES = { min = MIN_CD, max = MAX_CD, same = SAME, ids = MAX_IDS, chars = MAX_CHARS, known = MAX_KNOWN }
GH.cdStats = { read = 0, got = 0, dropped = 0, notes = 0 }

local knownRev = 0 -- counts up when a recipe is added to cdRecipes
local idCache = {} -- [recipe list] = its recipes with a cooldown (rebuilt when knownRev changes)

------------------------------------------------------------------------
-- Which recipes have one
------------------------------------------------------------------------
local function Known(gh)
	local gdb = gh:GetGuildDB()
	if not gdb then return {} end
	if type(gdb.cdRecipes) ~= "table" then gdb.cdRecipes = {} end
	return gdb.cdRecipes
end

local function Learn(gh, c)
	local known = Known(gh)
	local n = U.Count(known)
	for id in pairs(c or {}) do
		if not known[id] and n < MAX_KNOWN then
			known[id] = true
			n = n + 1
			knownRev = knownRev + 1
		end
	end
end

function GH:IsCooldownRecipe(id) return Known(self)[id] == true end

-- The recipes with a cooldown in one saved profession entry.
local function EntryIDs(gh, e)
	local key = e.l or ""
	local hit = idCache[key]
	if hit and hit.rev == knownRev then return hit.ids end
	local known, ids = Known(gh), {}
	for _, id in ipairs(gh:DecodeRecipes(key) or {}) do if known[id] then ids[#ids + 1] = id end end
	idCache[key] = { rev = knownRev, ids = ids }
	return ids
end

------------------------------------------------------------------------
-- Text form
------------------------------------------------------------------------
local function ToB36(n)
	local s = ""
	repeat
		local d = n % 36
		s = ("0123456789abcdefghijklmnopqrstuvwxyz"):sub(d + 1, d + 1) .. s
		n = floor(n / 36)
	until n == 0
	return s
end

-- { [id] = ready at } -> text, or nil when it was never read.
function GH:EncodeCooldowns(c)
	if type(c) ~= "table" then return nil end
	local groups, order, now, total = {}, {}, U.Now(), 0
	for id, at in pairs(c) do
		if total >= MAX_IDS then break end
		total = total + 1
		at = at > now and floor(at) or 0
		if not groups[at] then
			groups[at] = {}
			order[#order + 1] = at
		end
		table.insert(groups[at], id)
	end
	table.sort(order)
	local parts = {}
	for i, at in ipairs(order) do parts[i] = ToB36(at) .. ":" .. self:EncodeRecipes(groups[at]) end
	local s = table.concat(parts, ";")
	return #s <= MAX_CHARS and s or ""
end

-- Text -> table; nil if anything in it is wrong.
function GH:DecodeCooldowns(s)
	if type(s) ~= "string" or U.IsSecret(s) or #s > MAX_CHARS then return nil end
	local c, n, max = {}, 0, U.Now() + MAX_CD
	if s == "" then return c end
	for part in (s .. ";"):gmatch("([^;]*);") do
		local a, b = part:match("^([0-9a-z]+):([0-9a-z,]+)$")
		local at = a and #a <= 7 and tonumber(a, 36)
		local ids = b and self:DecodeRecipes(b)
		if not at or at > max or not ids then return nil end
		for _, id in ipairs(ids) do
			n = n + 1
			if n > MAX_IDS then return nil end
			c[id] = at
		end
	end
	return c
end

-- The part of a received profession entry (Professions.lua CleanEntry).
function GH:ReceivedCooldowns(s)
	if s == nil then return nil end
	local c = self:DecodeCooldowns(s)
	if not c then
		self.cdStats.dropped = self.cdStats.dropped + 1
		return nil
	end
	self.cdStats.got = self.cdStats.got + 1
	Learn(self, c)
	return c
end

------------------------------------------------------------------------
-- Reading our own (the profession window is open)
------------------------------------------------------------------------
-- learned = recipe IDs of the open window. Returns true when guildmates should hear about it.
function GH:ReadCooldowns(e, learned)
	local T = C_TradeSkillUI
	if not (T and T.GetRecipeCooldown) then return false end
	local now = U.Now()
	local old = type(e.c) == "table" and e.c or nil
	local c, n, changed = {}, 0, old == nil
	for _, id in ipairs(learned) do
		local ok, cd, _, charges = pcall(T.GetRecipeCooldown, id)
		if not ok or U.IsSecret(cd) or U.IsSecret(charges) then return false end -- the game doesn't say: keep what we had
		cd = U.ValidNumber(cd, 0, MAX_CD) or 0
		if type(charges) == "number" and charges > 0 then cd = 0 end -- one more can be made now
		local was = old and old[id]
		local at
		if cd >= MIN_CD or (cd > 0 and was) then
			at = now + floor(cd)
			if was and math.abs(was - at) <= SAME then at = was else changed = true end
		elseif was then
			at = math.min(was, now)
			if was > now + SAME then changed = true end -- ready earlier than we thought
		end
		if at and n < MAX_IDS then
			c[id] = at
			n = n + 1
		end
	end
	e.c = c
	Learn(self, c)
	self.cdStats.read = self.cdStats.read + 1
	return changed
end

------------------------------------------------------------------------
-- What the pages show
------------------------------------------------------------------------
-- One recipe of one entry: "ready" / "wait", ready at / "unknown"; nil = this recipe has no cooldown.
function GH:CooldownState(e, id)
	if type(e) ~= "table" or not self:IsCooldownRecipe(id) then return nil end
	if type(e.c) ~= "table" then return "unknown" end
	local at = e.c[id]
	if type(at) == "number" and at > U.Now() then return "wait", at end
	return "ready"
end

local function Left(sec)
	local min = math.max(1, math.ceil(sec / 60))
	local h = floor(min / 60)
	if h >= 24 then return L.CD_DH:format(floor(h / 24), h % 24) end
	if h >= 10 then return L.CD_H:format(h) end
	if h >= 1 then return L.CD_HM:format(h, min % 60) end
	return L.CD_M:format(min)
end

-- "ready", "ready in 3 d 22 h", "not known yet" (own = the same with a capital, for "Your cooldowns").
function GH:CooldownText(state, at, own)
	if state == "ready" then return own and L.CD_READY_YOU or L.CD_READY end
	if state == "wait" then return (own and L.CD_WAIT_YOU or L.CD_WAIT):format(Left(at - U.Now())) end
	return L.CD_UNKNOWN
end

-- "Transmute: Arcanite" -> "Transmute" (recipes that share one cooldown share the word before the colon).
local function Family(name)
	local a = type(name) == "string" and name:match("^(.-)%s*:")
	return a and a ~= "" and a or nil
end

-- The cooldowns of one entry, ready ones first: { { id, name, state, at, count } ... }. Recipes with the same word
-- before the colon and the same time are one line, named after that word. Never read = an empty list.
function GH:EntryCooldowns(e)
	local out = {}
	if type(e) ~= "table" or type(e.c) ~= "table" then return out end
	local ids, seen = {}, {}
	for _, id in ipairs(EntryIDs(self, e)) do ids[#ids + 1] = id; seen[id] = true end
	for id in pairs(e.c) do if not seen[id] and self:IsCooldownRecipe(id) then ids[#ids + 1] = id end end
	table.sort(ids)
	for _, id in ipairs(ids) do
		local state, at = self:CooldownState(e, id)
		local name = self:RecipeName(id)
		local family = Family(name)
		local hit
		for _, x in ipairs(out) do
			if family and x.family == family and x.state == state and math.abs((x.at or 0) - (at or 0)) <= SAME then hit = x end
		end
		if hit then
			hit.count, hit.name = hit.count + 1, family
		else
			out[#out + 1] = { id = id, name = name or ("#" .. id), family = family, state = state, at = at, count = 1 }
		end
	end
	table.sort(out, function(a, b)
		if (a.at or 0) ~= (b.at or 0) then return (a.at or 0) < (b.at or 0) end
		return a.id < b.id
	end)
	return out
end

-- Our own, for "Your cooldowns" on the Crafters page.
function GH:OwnCooldowns()
	local own, out = self:OwnProf(), {}
	for _, line in ipairs(self.PROF_ORDER) do
		for _, x in ipairs(own and self:EntryCooldowns(own.p[line]) or {}) do out[#out + 1] = x end
	end
	return out
end

-- For Crafters() (Professions.lua): fills c.cd, c.cdAt and c.cdSort (ready, soonest, not known yet).
function GH:CrafterCooldown(c, id)
	local gdb = self:GetGuildDB()
	local m = gdb and gdb.members[c.name]
	local prof = type(m) == "table" and type(m.prof) == "table" and type(m.prof.p) == "table" and m.prof
	c.cd, c.cdAt = self:CooldownState(prof and prof.p[c.line], id)
	c.cdSort = c.cd == "wait" and c.cdAt or c.cd == "unknown" and math.huge or 0
end

------------------------------------------------------------------------
-- Ready again: the page follows; one note for your own, only when you switched it on
------------------------------------------------------------------------
function GH:CooldownTick()
	local own = self:OwnProf()
	if not own then return end
	local now = U.Now()
	local from = U.ValidNumber(own.cdSeen, 0, now) or now
	own.cdSeen = now
	local names = {}
	for _, line in ipairs(self.PROF_ORDER) do
		local e = own.p[line]
		if e and type(e.c) == "table" then
			local done = {}
			for id, at in pairs(e.c) do
				if type(at) == "number" and at > from and at <= now then done[id] = at end
			end
			if next(done) then
				for _, x in ipairs(self:EntryCooldowns({ l = "", c = done })) do names[#names + 1] = x end
			end
		end
	end
	if #names == 0 then return end
	self:RefreshProfTab()
	if self.db.profile.cooldownNote ~= true then return end
	for _, x in ipairs(names) do
		self.cdStats.notes = self.cdStats.notes + 1
		self:QueueToast({ kind = "cooldown", tab = "professions", tall = true, title = L.CD_NOTE_TITLE, text = L.CD_NOTE:format(x.name),
			action = { text = L.CD_NOTE_OPEN, fn = function() GH:OpenCrafters() end } })
	end
end

function GH:OpenCrafters()
	self:CreateMainFrame():Show()
	self:ShowPage("crafters")
end

-- Part of the professions feature: its switch turns this off too.
GH:RegisterFeature({
	key = "cooldowns", core = true,
	defaults = { profile = { cooldownNote = false } },
	enable = function()
		GH:Every("cooldowns", "tick", 20, function() if GH.profStarted then GH:CooldownTick() end end)
	end,
	selftest = function(api)
		api.Count()
		if GH:JobCount("cooldowns") < 1 then api.Problem("COOLDOWNS", "tick", "the ready-again job is not running") end
		local own, read, run = GH:OwnProf(), 0, 0
		for line, e in pairs(own and own.p or {}) do
			if type(e.c) == "table" then
				read = read + 1
				api.Count()
				local back = GH:DecodeCooldowns(GH:EncodeCooldowns(e.c))
				if not back or U.Count(back) ~= math.min(U.Count(e.c), MAX_IDS) then
					api.Problem("COOLDOWNS", tostring(line), "doesn't survive sending")
				end
				for _, at in pairs(e.c) do if at > U.Now() then run = run + 1 end end
			end
		end
		local st = GH.cdStats
		api.Info(("cooldowns api=%s professions=%d running=%d recipes=%d read=%d got=%d dropped=%d notes=%d note=%s"):format(
			C_TradeSkillUI and C_TradeSkillUI.GetRecipeCooldown and "y" or "n", read, run, U.Count(Known(GH)), st.read, st.got,
			st.dropped, st.notes, GH.db.profile.cooldownNote and "y" or "n"))
	end,
})
