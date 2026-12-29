-- Guild Hub: "Guild lacks" (road map item 8; examples with pictures approved 2026-12-28): recipes nobody in the
-- guild knows yet, per profession. No frames here (UI\LacksPage.lua draws it).
-- The full list of a profession: the game gives it only to someone who has that profession, while the window is
-- open (Professions.lua, ScanOpenWindow). It is not personal, so any guildmate who has it can pass it on:
--   entry.x in PROF / SYNC = how many recipes the full list of that crafter has (older versions ignore it)
--   LREQ (WHISPER) { k = skill line }: "send me the full list"; only after the page was opened, one at a time
--   RALL (WHISPER): the answer in pieces { k, n = recipes, h = hash, i, c, l } or { k, no = 1 }. It waits in the same
--         queue as RLIST (Professions.lua), so both together keep the same bytes per second.
-- Saved: gdb.recipeAll[skill line] = { n = recipes, s = list, own = read by ourselves, t = when }.
-- List as text: "source:recipes;source:recipes" (base 36; source = the game's own number for drop, quest, vendor ...,
-- 0 = it doesn't say; recipes as in GH:EncodeRecipes).
-- Missing = the full list minus every recipe list we have. No skill level: the game doesn't tell it.
local _, ns = ...
local GH, U = ns.GH, ns.Util

local LINES       = { 171, 164, 333, 202, 165, 197, 185, 129 } -- professions with recipes worth hunting
local MAX_IDS     = 800
local MAX_CHARS   = 6000
local MAX_SOURCE  = 35
local CHUNK       = 150          -- = Professions.lua
local GAP         = 4            -- seconds between two requests
local TIMEOUT     = 30           -- nothing (more) came: ask someone else
local BACKOFF     = 300          -- before asking the same player for the same list again
local QUEUE_MAX   = 40           -- answers waiting, RLIST and RALL together
local FIRST       = "1.1.4-beta.1" -- the first version that answers
GH.LACK_LINES = LINES
GH.PROF_ICON = { [171] = "Trade_Alchemy", [164] = "Trade_BlackSmithing", [333] = "Trade_Engraving", [202] = "Trade_Engineering",
	[165] = "Trade_LeatherWorking", [197] = "Trade_Tailoring", [185] = "INV_Misc_Food_15", [129] = "Spell_Holy_SealOfSacrifice",
	[182] = "Trade_Herbalism", [186] = "Trade_Mining", [393] = "INV_Misc_Pelt_Wolf_01", [356] = "Trade_Fishing" }
GH.LACK_FILTERS = { "all", "alch", "bs", "ench", "eng", "lw", "tail", "cook", "aid" }
GH.lackStats = { read = 0, asked = 0, got = 0, answered = 0, dropped = 0 }
GH.lackTried = {}   -- [player .. skill line] = GetTime() until which they are not asked for it

local IS_LINE = {}
for _, line in ipairs(LINES) do IS_LINE[line] = true end
local decoded = {}  -- [list text] = { [recipe] = source }

------------------------------------------------------------------------
-- The full lists
------------------------------------------------------------------------
local function Store(gh)
	local gdb = gh:GetGuildDB()
	if not gdb then return nil end
	if type(gdb.recipeAll) ~= "table" then gdb.recipeAll = {} end
	return gdb.recipeAll
end

local DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"

-- { [recipe] = source } -> text, count
function GH:EncodeFullList(sources)
	local groups, parts, n = {}, {}, 0
	for id, src in pairs(sources) do
		groups[src] = groups[src] or {}
		table.insert(groups[src], id)
		n = n + 1
	end
	for src = 0, MAX_SOURCE do
		if groups[src] then parts[#parts + 1] = DIGITS:sub(src + 1, src + 1) .. ":" .. self:EncodeRecipes(groups[src]) end
	end
	return table.concat(parts, ";"), n
end

-- Text -> { [recipe] = source }, count; nil if anything in it is wrong.
function GH:DecodeFullList(s)
	if type(s) ~= "string" or U.IsSecret(s) or s == "" or #s > MAX_CHARS then return nil end
	local r, n = {}, 0
	for part in (s .. ";"):gmatch("([^;]*);") do
		local a, b = part:match("^([0-9a-z]):([0-9a-z,]+)$")
		local ids = b and self:DecodeRecipes(b)
		if not ids then return nil end
		for _, id in ipairs(ids) do
			if r[id] then return nil end
			r[id] = tonumber(a, 36)
			n = n + 1
		end
	end
	if n > MAX_IDS then return nil end
	return r, n
end

-- { [recipe] = source } of a profession, or nil
function GH:FullList(line)
	local all = Store(self)
	local c = all and all[line]
	if type(c) ~= "table" or type(c.s) ~= "string" then return nil end
	if decoded[c.s] == nil then decoded[c.s] = self:DecodeFullList(c.s) or false end
	return decoded[c.s] or nil
end

-- Our own window (ScanOpenWindow): sources = { [recipe] = source } of everything in it, known = how many we know.
-- Returns true when guildmates should hear that we have it.
function GH:ReadFullList(e, line, sources, known)
	if not IS_LINE[line] then return false end
	local s, n = self:EncodeFullList(sources)
	-- only what we know ourselves = the game didn't give the whole list
	if n <= known or n > MAX_IDS or #s > MAX_CHARS then return false end
	local all = Store(self)
	if not all then return false end
	all[line] = { n = n, s = s, own = true, t = U.Now() }
	self.lackStats.read = self.lackStats.read + 1
	local changed = e.x ~= n
	e.x = n
	return changed
end

------------------------------------------------------------------------
-- What is missing
------------------------------------------------------------------------
-- One profession: crafters (recipe list here), waiting (list still to come), closed (window never opened),
-- list = { { recipe, name, source } ... } or nil without the full list.
function GH:LackInfo(line)
	local info = { line = line, crafters = 0, waiting = 0, closed = 0 }
	local gdb, me = self:GetGuildDB(), self:MyName()
	for name, m in pairs(gdb and gdb.members or {}) do
		local prof = type(m) == "table" and type(m.prof) == "table" and type(m.prof.p) == "table" and m.prof
		local e = prof and prof.p[line]
		if type(e) == "table" and (name == me or self:IsGuildMember(name)) then
			if (e.n or 0) == 0 then info.closed = info.closed + 1
			elseif e.old or not e.l then info.waiting = info.waiting + 1
			else info.crafters = info.crafters + 1 end
		end
	end
	local full = self:FullList(line)
	if full then
		local known = self:ProfIndex().byRecipe
		info.list = {}
		for id, src in pairs(full) do
			local name = not known[id] and self:RecipeName(id)
			if name then info.list[#info.list + 1] = { recipe = id, name = name, source = src, line = line } end
		end
		table.sort(info.list, function(a, b)
			if a.name ~= b.name then return a.name < b.name end
			return a.recipe < b.recipe
		end)
	end
	return info
end

-- "Drop", "Vendor" ... in the player's language (the game's own words), or nil when it doesn't say
function GH:LackSource(src)
	local text = type(src) == "number" and src > 0 and _G["BATTLE_PET_SOURCE_" .. src]
	return type(text) == "string" and not U.IsSecret(text) and text ~= "" and text or nil
end

-- The game's own words about where a recipe comes from, or nil
function GH:LackSourceText(id)
	local T = C_TradeSkillUI
	if not (T and T.GetRecipeSourceText) then return nil end
	local ok, text = pcall(T.GetRecipeSourceText, id)
	if ok and type(text) == "string" and not U.IsSecret(text) and text ~= "" then return text end
	return nil
end

------------------------------------------------------------------------
-- Asking for a full list
------------------------------------------------------------------------
-- The page is open on these professions ({ skill lines }): from now on their lists are fetched.
function GH:WantFullLists(lines)
	if not self:CanUse("prof") then return end
	self.lackWant = self.lackWant or {}
	for _, line in ipairs(lines) do if IS_LINE[line] then self.lackWant[line] = true end end
end

local function CanTalk() return not (GH:InLockdown() or IsInInstance() or GH.cannotSend) end

-- Who to ask: a crafter who said they have it, else anyone online whose version answers.
local function Source(gh, gdb, line, more, now)
	local best, bestKind
	for name in pairs(gh.addonUsers) do
		if name ~= gh:MyName() and gh:IsAddonUserOnline(name) and gh:IsGuildMember(name) and (gh.lackTried[name .. "\001" .. line] or 0) < now then
			local m = gdb.members[name]
			local e = type(m) == "table" and type(m.prof) == "table" and type(m.prof.p) == "table" and m.prof.p[line]
			local x = type(e) == "table" and e.x or nil
			local kind
			if x and x > more then kind = 1
			elseif more == 0 and type(m) == "table" and m.version and U.CompareVersions(m.version, FIRST) >= 0 then kind = 2 end
			if kind and (not best or kind < bestKind or (kind == bestKind and name < best)) then best, bestKind = name, kind end
		end
	end
	return best
end

function GH:LackTick()
	local now = GetTime()
	local req = self.lackReq
	if req then
		if now - req.t < TIMEOUT then return end
		self.lackReq = nil
	end
	if not (self.lackWant and GH.profStarted and CanTalk() and self:CanUse("prof")) or now - (self.lackLast or -1000) < GAP then return end
	local gdb, all = self:GetGuildDB(), Store(self)
	if not all then return end
	for _, line in ipairs(LINES) do
		local c = all[line]
		if self.lackWant[line] and not (c and c.own) then
			local to = Source(self, gdb, line, c and c.n or 0, now)
			if to then
				self.lackTried[to .. "\001" .. line] = now + BACKOFF
				self.lackReq = { to = to, k = line, t = now, got = {}, n = 0 }
				self.lackLast = now
				self.lackStats.asked = self.lackStats.asked + 1
				self:SendMsg("LREQ", { k = line }, to)
				return
			end
		end
	end
end

GH.handlers.LREQ = function(self, sender, data, distribution, isSelf)
	if isSelf or distribution ~= "WHISPER" or type(data) ~= "table" or not IS_LINE[data.k] or IsInInstance() then return end
	if #self.rlistQueue >= QUEUE_MAX then return end
	for _, q in ipairs(self.rlistQueue) do if q.to == sender and q.mtype == "RALL" then return end end -- one at a time
	local all = Store(self)
	local c = all and all[data.k]
	local d = { k = data.k, no = 1 }
	if self:SharesProfessions() and self:FullList(data.k) then d = { k = data.k, n = c.n, h = self:RecipeHash(c.s), l = c.s } end
	self.rlistQueue[#self.rlistQueue + 1] = { to = sender, mtype = "RALL", d = d }
	self.lackStats.answered = self.lackStats.answered + 1
end

GH.handlers.RALL = function(self, sender, data, distribution, isSelf)
	local req = self.lackReq
	if isSelf or distribution ~= "WHISPER" or type(data) ~= "table" or not req or req.to ~= sender or req.k ~= data.k then return end
	if data.no then self.lackReq = nil return end
	local function Drop()
		self.lackReq = nil
		self.lackStats.dropped = self.lackStats.dropped + 1
	end
	local h, n = U.ValidNumber(data.h, 0, 2147483647), U.ValidNumber(data.n, 1, MAX_IDS)
	local c = U.ValidNumber(data.c, 1, math.ceil(MAX_CHARS / CHUNK))
	local i = U.ValidNumber(data.i, 1, c or 1)
	if not (h and n and c and i) or c % 1 ~= 0 or i % 1 ~= 0 or type(data.l) ~= "string" or U.IsSecret(data.l) or #data.l > CHUNK or (req.h and (req.h ~= h or req.c ~= c)) then
		return Drop()
	end
	req.h, req.c, req.t = h, c, GetTime() -- pieces still coming in: the request is alive
	if not req.got[i] then req.got[i], req.n = data.l, req.n + 1 end
	if req.n < c then return end
	local s = table.concat(req.got, "", 1, c)
	local list, count = self:DecodeFullList(s)
	if not list or count ~= n or self:RecipeHash(s) ~= h then return Drop() end
	self.lackReq = nil
	local all = Store(self)
	if not all or (all[data.k] and all[data.k].own) then return end -- our own window is always right
	all[data.k] = { n = n, s = s, t = U.Now() }
	self.lackStats.got = self.lackStats.got + 1
	self:RefreshLacks()
end

-- Comm.lua / OnProfSendFailed: the request didn't leave
function GH:OnLackSendFailed()
	self.lackReq = nil
end

------------------------------------------------------------------------
-- The page follows
------------------------------------------------------------------------
function GH:RefreshLacks()
	local f = self.mainFrame
	if not (self.DrawLacksPage and f and f:IsShown() and f.currentTab == "lacks") or self.lackTimer then return end
	self.lackTimer = self:ScheduleTimer(function()
		GH.lackTimer = nil
		GH:DrawLacksPage(true)
	end, 0.3)
end

GH:RegisterFeature({
	key = "lacks", core = true,
	messages = {
		LREQ = { class = "normal", min = 3 },
		RALL = { class = "bulk", min = 0 }, -- paced in RListTick (bytes per second)
	},
	enable = function() GH:Every("lacks", "fetch", 2, function() GH:LackTick() end) end,
	selftest = function(api)
		api.Count()
		if GH:JobCount("lacks") < 1 then api.Problem("LACKS", "fetch", "the fetching job is not running") end
		local parts = {}
		for line, c in pairs(Store(GH) or {}) do
			api.Count()
			local list, n = GH:DecodeFullList(c.s)
			if not list or n ~= c.n then api.Problem("LACKS", tostring(line), "the saved list is broken") end
			parts[#parts + 1] = line .. (c.own and "o" or "") .. "=" .. tostring(c.n)
		end
		table.sort(parts)
		local st = GH.lackStats
		api.Info(("lacks lists=%s read=%d asked=%d got=%d answered=%d dropped=%d"):format(#parts > 0 and table.concat(parts, ",") or "-",
			st.read, st.asked, st.got, st.answered, st.dropped))
	end,
})
