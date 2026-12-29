-- Guild Hub: search everything (road map item 9; examples with pictures approved 2026-12-28). No frames here
-- (UI\SearchBox.lua draws the box and its list). It looks only in what Guild Hub already has: tonight's raid and
-- your raid plans, people online, crafters and their recipes, recipes the guild lacks, offers.
-- Nothing is sent for a search; as on the Crafters page, the first one starts fetching recipe lists we miss.
-- What you type is never saved.
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util

local MIN_LETTERS = 2
local PER_GROUP   = 4   -- lines of one kind
local MAX_LINES   = 12  -- lines in all: the longest kinds get shorter first
GH.SEARCH_RULES = { letters = MIN_LETTERS, group = PER_GROUP, lines = MAX_LINES }

local function Has(text, q) return type(text) == "string" and not U.IsSecret(text) and text:lower():find(q, 1, true) ~= nil end
local function Colored(name, class) return GH:ListName(name, class) end
local function Icon(gh, line) return gh.PROF_ICON[line] or "INV_Misc_Note_01" end

------------------------------------------------------------------------
-- One kind each: a list of { icon, left, right, open = fn }
------------------------------------------------------------------------
local function Raids(gh, q)
	local out = {}
	if not gh:FeatureOn("raid") then return out end
	local ev = gh.tonight and gh.tonight.event
	if ev then
		local raid = ev.raid and gh.RAID_BY_D[ev.raid]
		if Has(ev.title, q) or (raid and Has(raid.name, q)) then
			out[#out + 1] = { icon = "INV_Misc_Head_Dragon_01", left = ev.title .. "  " .. date("%a %H:%M", ev.start), right = L.MENU_TONIGHT,
				open = function() GH:ShowPage("tonight") end }
		end
	end
	for key, plan in pairs(gh:RaidPlans() or {}) do -- officers only
		local bosses = type(plan.bosses) == "table" and plan.bosses or {}
		local name, hit = gh:PlanRaidName(key, plan), nil
		for _, b in ipairs(bosses) do if Has(b.n, q) then hit = b.n end end
		if #bosses > 0 and (Has(name, q) or hit) then
			out[#out + 1] = { icon = "INV_Misc_Book_09", left = L.SEARCH_PLAN:format(name) .. (hit and "  " .. hit or ""), right = L.MENU_PLAN, sort = name,
				open = function() GH:SetPlanRaid(key); GH:ShowPage("plan") end }
		end
	end
	return out
end

local function People(gh, q)
	local first, rest = {}, {}
	for _, d in ipairs(gh:BuildStatusRows({ search = q, sort = "name", showNoAddon = true })) do
		local byName = Has(d.short, q)
		-- found by name: level and zone; found by what they do (or their rank): that
		local about = L.SEARCH_WHO:format(tostring(d.level or "?"), U.CleanText(d.zone, 40) or "?")
		if not byName and Has(d.status, q) then about = d.status elseif not byName and Has(d.rank, q) then about = U.CleanText(d.rank, 40) or about end
		if not byName and d.main and Has(U.ShortName(d.main), q) then about = L.ALTS_ROW:format(U.ShortName(d.main)) end
		local list = byName and first or rest
		list[#list + 1] = { icon = "INV_Misc_GroupNeedMore", left = Colored(d.name, d.class) .. "  |cffb5a8a5" .. about .. "|r", right = L.PROF_ONLINE, green = true,
			open = function()
				GH:ShowPage("online")
				local tab = GH.statusTab
				if tab and tab.search then tab.search:SetText(U.ShortName(d.name)) end -- also shows people in a folded group
				GH:PickMember(d.name)
			end }
	end
	for _, d in ipairs(rest) do first[#first + 1] = d end
	return first
end

local function OpenCrafters(line, text, all)
	local p = GH.db.profile
	p.profFilter = line and GH.PROFS[line] and GH.PROFS[line].key or "all"
	local known = false
	for _, k in ipairs(GH.PROF_FILTERS) do if k == p.profFilter then known = true end end
	if not known then p.profFilter = "all" end
	if all then p.profOnline = false end -- the one you clicked is offline: don't hide them
	GH:ShowPage("crafters")
	local tab = GH.profTab
	if tab and tab.search then tab.search:SetText(text or "") end
	GH:DrawProfessionsTab(true)
end

local function Crafters(gh, q)
	local out = {}
	for _, d in ipairs(gh:BuildProfRows({})) do
		if not d.header and Has(U.ShortName(d.name), q) then
			out[#out + 1] = { icon = Icon(gh, d.line), left = Colored(d.name, d.class), right = gh:ProfName(d.line) .. " " .. tostring(d.rank or ""),
				open = function()
					OpenCrafters(d.line, "", not d.online)
					GH:ScrollListTo(GH.profTab and GH.profTab.scrollBox, function(r) return r.name == d.name and r.line == d.line end)
				end }
		end
	end
	for _, d in ipairs(gh:BuildRecipeRows({ search = q })) do
		if d.recipe then
			local n, ready = #d.crafters, nil
			for _, c in ipairs(d.crafters) do if c.cd then ready = (ready or 0) + (c.cd == "ready" and 1 or 0) end end
			local right = n == 1 and U.ShortName(d.crafters[1].name) or L.SEARCH_CAN:format(n)
			if ready and n > 1 then right = right .. L.SEARCH_READY:format(ready) end
			local offline = true
			for _, c in ipairs(d.crafters) do if c.online then offline = false end end
			out[#out + 1] = { icon = Icon(gh, d.line), left = d.rname, right = right, open = function() OpenCrafters(nil, d.rname, offline) end }
		end
	end
	return out
end

local function Lacks(gh, q)
	local out = {}
	if not gh:FeatureOn("prof") or not gh:CanUse("prof") then return out end
	for _, line in ipairs(gh.LACK_LINES) do
		if gh:FullList(line) then
			for _, d in ipairs(gh:LackInfo(line).list or {}) do
				if Has(d.name, q) then
					out[#out + 1] = { icon = Icon(gh, line), left = d.name, right = L.SEARCH_NOBODY, open = function()
						GH:ShowPage("lacks")
						local f = GH.lacksPage
						if not f then return end
						f.pick = GH.PROFS[line].key
						GH:DrawLacksPage()
						GH:ScrollListTo(f.table.scrollBox, function(r) return r.recipe == d.recipe end)
					end }
				end
			end
		end
	end
	return out
end

local function Offers(gh, q)
	local out = {}
	for _, d in ipairs(gh:OfferRows({ search = q })) do
		local kind = gh:OfferKind(d.offer.k)
		out[#out + 1] = { icon = kind.icon, left = L.OFFER_KIND[kind.key] .. (d.offer.t and ": " .. d.offer.t or ""), right = U.ShortName(d.name),
			open = function()
				GH:ShowPage("offers")
				local f = GH.offersPage
				if not f then return end
				f.pick, f.offset = "all", 0
				f.search:SetText(U.ShortName(d.name))
				GH:DrawOffersPage()
			end }
	end
	return out
end

-- page = the page a click opens: a kind whose page isn't there now is left out.
local KINDS = {
	{ key = "raid", title = "MENU_RAID", page = "tonight", find = Raids },
	{ key = "people", title = "MENU_PEOPLE", page = "online", find = People },
	{ key = "crafters", title = "MENU_CRAFTERS", page = "crafters", find = Crafters },
	{ key = "lacks", title = "MENU_LACKS", page = "lacks", find = Lacks },
	{ key = "offers", title = "MENU_OFFERS", page = "offers", find = Offers },
}

-- { { key, title, count = found, lines = { ... } } ... } ; nil = too few letters
function GH:SearchAll(text)
	if type(text) ~= "string" or U.IsSecret(text) then return nil end
	local q = text:lower():match("^%s*(.-)%s*$")
	if #q < MIN_LETTERS then return nil end
	if self:FeatureOn("prof") then self:WantRecipeLists() end
	local groups, total = {}, 0
	for _, kind in ipairs(KINDS) do
		if self:PageAllowed(self:PageByKey(kind.page)) then
			local found = kind.find(self, q)
			if #found > 0 then
				local g = { key = kind.key, title = L[kind.title], count = #found, lines = {}, found = found, show = math.min(#found, PER_GROUP) }
				groups[#groups + 1] = g
				total = total + g.show
			end
		end
	end
	while total > MAX_LINES do
		local long = groups[1]
		for _, g in ipairs(groups) do if g.show >= long.show then long = g end end
		long.show, total = long.show - 1, total - 1
	end
	for _, g in ipairs(groups) do
		for i = 1, g.show do g.lines[i] = g.found[i] end
		g.found = nil
	end
	return groups
end

-- Scrolls one of our lists to a row, where the game's list can do that.
function GH:ScrollListTo(box, match)
	if box and box.ScrollToElementDataByPredicate then pcall(box.ScrollToElementDataByPredicate, box, match) end
end
