-- Guild Hub: material tooltip (road map item 7; examples with pictures approved 2026-12-28).
-- Hover a material: one line "Guild crafters use this for: Runecloth Bandage (Ana), Runecloth Bag (Mira) and 4 more".
-- Built from the recipe lists we already have (Professions.lua) and the game's own list of what a recipe needs
-- (C_TradeSkillUI.GetRecipeSchematic). Nothing is sent or saved; fair trade like the "crafted by" line.
-- What a recipe needs never changes, so each one is read once per session, a few per second and never in combat.
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util

local PER_TICK = 8    -- recipes read per half second
local REFRESH  = 30   -- seconds between looks for new recipes
local TRIES    = 3    -- the game gave nothing: ask again later, this often
local RETRY    = 120
local SHOW     = 3    -- recipes in the line
local KEEP     = 5    -- seconds a finished line is reused (the game redraws a tooltip many times)
GH.MATERIAL_RULES = { tick = PER_TICK, refresh = REFRESH, tries = TRIES, retry = RETRY, show = SHOW, keep = KEEP }
GH.matStats = { read = 0, empty = 0 }

local byItem = {}    -- [item ID] = { recipe IDs }
local done = {}      -- [recipe ID] = true
local failed = {}    -- [recipe ID] = { n = tries, at = GetTime() of the last one }
local queue, seenIdx, nextLook = {}, nil, 0
local lines = {}     -- [item ID] = { at, idx, text or false }

local function On() return GH.profStarted and GH.db.profile.matTooltip ~= false and GH:CanUse("prof") and true or false end

------------------------------------------------------------------------
-- What each recipe needs
------------------------------------------------------------------------
-- { item IDs }, or nil when the game gives nothing (yet).
local function Reagents(id)
	local ok, s = pcall(C_TradeSkillUI.GetRecipeSchematic, id, false)
	if not ok or U.IsSecret(s) or type(s) ~= "table" or type(s.reagentSlotSchematics) ~= "table" then return nil end
	local basic = Enum and Enum.CraftingReagentType and Enum.CraftingReagentType.Basic
	local items, seen = {}, {}
	for _, slot in ipairs(s.reagentSlotSchematics) do
		-- only what the recipe always needs, no optional extras
		if type(slot) == "table" and type(slot.reagents) == "table" and (basic == nil or slot.reagentType == nil or slot.reagentType == basic) then
			for _, r in ipairs(slot.reagents) do
				local item = type(r) == "table" and (r.itemID or (type(r.reagent) == "table" and r.reagent.itemID))
				if type(item) == "number" and not U.IsSecret(item) and not seen[item] then
					seen[item] = true
					items[#items + 1] = item
				end
			end
		end
	end
	return #items > 0 and items or nil
end

local function Read(id)
	local items = Reagents(id)
	if not items then
		local f = failed[id] or { n = 0 }
		f.n, f.at = f.n + 1, GetTime()
		failed[id] = f
		GH.matStats.empty = GH.matStats.empty + 1
		return
	end
	done[id], failed[id] = true, nil
	GH.matStats.read = GH.matStats.read + 1
	for _, item in ipairs(items) do
		byItem[item] = byItem[item] or {}
		table.insert(byItem[item], id)
		lines[item] = nil
	end
end

function GH:MaterialTick()
	if not (C_TradeSkillUI and C_TradeSkillUI.GetRecipeSchematic) or InCombatLockdown() or not On() then return end
	local now = GetTime()
	if #queue == 0 then
		if now < nextLook then return end
		nextLook = now + REFRESH
		local idx = self:ProfIndex()
		if idx == seenIdx and next(failed) == nil then return end
		seenIdx = idx
		for id in pairs(idx.byRecipe) do
			local f = failed[id]
			if not done[id] and (not f or (f.n < TRIES and now - f.at >= RETRY)) then queue[#queue + 1] = id end
		end
	end
	for _ = 1, math.min(PER_TICK, #queue) do Read(table.remove(queue)) end
end

------------------------------------------------------------------------
-- The line
------------------------------------------------------------------------
-- Recipes that need this item, best first: a guildmate online, a guildmate offline, your own characters.
-- { { id, name, crafter } ... }
function GH:MaterialUses(item)
	local idx, out = self:ProfIndex(), {}
	for _, id in ipairs(byItem[item] or {}) do
		local name = idx.byRecipe[id] and self:RecipeName(id) -- a recipe nobody has any more is not in the index
		local c = name and self:Crafters(idx.byRecipe[id], id)[1]
		if c then out[#out + 1] = { id = id, name = name, crafter = c, sort = c.mine and 3 or c.online and 1 or 2 } end
	end
	table.sort(out, function(a, b)
		if a.sort ~= b.sort then return a.sort < b.sort end
		if a.name ~= b.name then return a.name < b.name end
		return a.id < b.id
	end)
	return out
end

local function Label(use)
	local c = use.crafter
	local who = c.mine == "self" and L.MAT_YOU or c.mine and GH:MineLabel(c) or U.ShortName(c.name)
	if c.online and not c.mine then who = "|cff40ff40" .. who .. "|r" end
	return L.MAT_USE:format(use.name, who)
end

local function Build(item)
	local uses = GH:MaterialUses(item)
	if #uses == 0 then return false end
	-- different crafters first, so one busy tailor doesn't fill the line
	local pick, used, names = {}, {}, {}
	for pass = 1, 2 do
		for _, u in ipairs(uses) do
			if #pick < SHOW and not u.picked and (pass == 2 or not used[u.crafter.name]) then
				u.picked, used[u.crafter.name] = true, true
				pick[#pick + 1] = u
			end
		end
	end
	table.sort(pick, function(a, b)
		if a.sort ~= b.sort then return a.sort < b.sort end
		return a.name < b.name
	end)
	for i, u in ipairs(pick) do names[i] = Label(u) end
	local text = L.MAT_LINE:format(table.concat(names, ", "))
	return #uses > #pick and text .. L.MAT_MORE:format(#uses - #pick) or text
end

-- The tooltip line for one item, or nil (Professions.lua, InitProfTooltip; never in combat).
function GH:MaterialLine(item)
	if type(item) ~= "number" or U.IsSecret(item) or not byItem[item] or not On() then return nil end
	self:WantRecipeLists() -- a known material: fetch missing recipe lists, like the "crafted by" line
	local idx, now = self:ProfIndex(), GetTime()
	local hit = lines[item]
	if not hit or hit.idx ~= idx or now - hit.at > KEEP then
		hit = { at = now, idx = idx, text = Build(item) }
		lines[item] = hit
	end
	return hit.text or nil
end

GH:RegisterFeature({
	key = "materials", core = true,
	defaults = { profile = { matTooltip = true } },
	enable = function() GH:Every("materials", "read", 0.5, function() GH:MaterialTick() end) end,
	selftest = function(api)
		api.Count()
		if GH:JobCount("materials") < 1 then api.Problem("MATERIALS", "read", "the reading job is not running") end
		local st = GH.matStats
		api.Info(("materials api=%s on=%s recipes=%d items=%d empty=%d waiting=%d"):format(
			C_TradeSkillUI and C_TradeSkillUI.GetRecipeSchematic and "y" or "n", On() and "y" or "n", st.read, U.Count(byItem),
			U.Count(failed), #queue))
	end,
})
