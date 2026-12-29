-- Guild Hub: the side menu of the /ghub window (places on the left, the open place's pages under it).
-- The whole layout of the window is the PLACES table below: which places there are, which pages each has,
-- and who sees them. A page points at the frame that draws it (tab = a key of GH:RegisterTab, UI\MainFrame.lua)
-- and, when that frame draws more than one page, at its part (side) and its view (views, Raid only).
-- Nothing here knows how a page looks; the menu's own look is W.MenuButton (UI\Widgets.lua).
--   GH:ShowPage(key)   opens a page (a click, or code); GH:CurrentPage() -> page, place
--   GH:ShowTab(key)    still opens a frame by its key; the menu then lights the page that frame shows
local _, ns = ...
local GH, L = ns.GH, ns.L
local W = ns.Widgets

local MENU_W = 168
GH.MENU_W = MENU_W

local function Officer(gh) return gh:MenuOfficer() end
local function Member(gh) return not gh:MenuOfficer() end

-- feature / when: the page shows only while that is on / true. A place without a visible page is not shown.
GH.PLACES = {
	{ key = "today", label = "MENU_TODAY", tip = "MENU_TIP_TODAY", icon = "INV_Misc_PocketWatch_01", pages = {
		{ key = "today", label = "MENU_TODAY", tab = "today" },
	} },
	{ key = "people", label = "MENU_PEOPLE", tip = "MENU_TIP_PEOPLE", icon = "INV_Misc_GroupNeedMore", pages = {
		{ key = "online", label = "MENU_ONLINE", tab = "status" },
		{ key = "map", label = "MENU_MAP", tab = "map", feature = "map" },
		{ key = "groups", label = "MENU_GROUPS", tab = "groups" },
	} },
	{ key = "help", label = "MENU_HELP", tip = "MENU_TIP_HELP", icon = "Trade_BlackSmithing", pages = {
		{ key = "offers", label = "MENU_OFFERS", tab = "offers" },
		{ key = "crafters", label = "MENU_CRAFTERS", tab = "professions", feature = "prof" },
		{ key = "lacks", label = "MENU_LACKS", tab = "lacks", feature = "prof" },
	} },
	{ key = "raid", label = "MENU_RAID", tip = "MENU_TIP_RAID", icon = "INV_Misc_Head_Dragon_01", pages = {
		{ key = "tonight", label = "MENU_TONIGHT", tab = "boards", side = "raid", views = { "tonight" }, feature = "raid" },
		{ key = "ready", label = "MENU_READY", tab = "boards", side = "raid", views = { "ready", "lockouts", "resist" }, feature = "raid" },
		{ key = "plan", label = "MENU_PLAN", tab = "boards", side = "plan", feature = "raid" },
		{ key = "makeup", label = "MENU_MAKEUP", tab = "boards", side = "raid", views = { "makeup" }, feature = "raid" },
	} },
	{ key = "guild", label = "MENU_GUILD", tip = "MENU_TIP_GUILD", icon = "INV_Shirt_GuildTabard_01", pages = {
		{ key = "m_recruit", label = "MENU_RECRUITING", tab = "members", side = "recruit", feature = "recruit", when = Member },
		{ key = "m_newmem", label = "MENU_NEWMEM", tab = "members", side = "newmem", feature = "recruit", when = Member },
	} },
	{ key = "officers", label = "MENU_OFFICERS", tip = "MENU_TIP_OFFICERS", icon = "INV_Crown_01", pages = {
		{ key = "recruit", label = "MENU_RECRUITING", tab = "members", side = "recruit", feature = "recruit", when = Officer },
		{ key = "newmem", label = "MENU_NEWMEM", tab = "members", side = "newmem", feature = "recruit", when = Officer },
		{ key = "adbuild", label = "MENU_ADBUILD", tab = "members", side = "adbuild", feature = "recruit", when = Officer },
		{ key = "officer", label = "MENU_OFFLISTS", tab = "members", side = "officer", feature = "recruit", when = Officer },
		{ key = "trials", label = "MENU_TRIALS", tab = "members", side = "trials", feature = "recruit", when = Officer },
		{ key = "audit", label = "MENU_AUDIT", tab = "boards", side = "audit", feature = "raid", when = Officer },
	} },
}
GH.HOME_PAGE = "today"

function GH:MenuOfficer()
	if IsInGuild and not IsInGuild() then return false end
	return self.rosterReady and self:IsOfficer(self:MyName()) and true or false
end

function GH:PageByKey(key)
	for _, place in ipairs(self.PLACES) do
		for _, page in ipairs(place.pages) do
			if page.key == key then return page, place end
		end
	end
	return nil
end

function GH:PageAllowed(page)
	if not page or not self.tabDefs[page.tab] or not self:TabAllowed(page.tab) then return false end
	if page.feature and not self:FeatureOn(page.feature) then return false end
	return not page.when or page.when(self) and true or false
end

-- The pages of a place that can be opened now.
function GH:PlacePages(place)
	local r = {}
	for _, page in ipairs(place.pages) do if self:PageAllowed(page) then r[#r + 1] = page end end
	return r
end

------------------------------------------------------------------------
-- A frame with more than one page keeps which one it shows here (tab.side): .selected, :Select(key),
-- .buttons[key] (the menu's buttons). Select lights the menu; onPick is what a click on the menu runs.
------------------------------------------------------------------------
GH.menuSides = GH.menuSides or {}

function GH:MenuSide(tabKey, onPick)
	local side = { tab = tabKey, onPick = onPick }
	side.buttons = setmetatable({}, { __index = function(_, key)
		local menu = GH.menu
		if not menu then return nil end
		local first
		for _, place in ipairs(GH.PLACES) do
			for _, page in ipairs(place.pages) do
				if page.tab == tabKey and page.side == key then
					local b = menu.pages[page.key]
					first = first or b
					if GH:PageAllowed(page) then return b end
				end
			end
		end
		return first
	end })
	function side:Select(key)
		self.selected = key
		GH:DrawMenu()
	end
	self.menuSides[tabKey] = side
	return side
end

local function Has(list, v)
	for _, x in ipairs(list) do if x == v then return true end end
	return false
end

-- The page on screen (nil for Settings), and its place.
function GH:CurrentPage()
	local f = self.mainFrame
	local tab = f and f.currentTab
	local side = tab and self.menuSides[tab]
	local view = self.db.profile.raidView
	local hit, hitPlace
	for _, place in ipairs(self.PLACES) do
		for _, page in ipairs(place.pages) do
			if page.tab == tab and (not page.side or (side and side.selected == page.side)) and (not page.views or Has(page.views, view)) then
				if self:PageAllowed(page) then return page, place end
				hit, hitPlace = hit or page, hitPlace or place
			end
		end
	end
	return hit, hitPlace
end

-- Opens a page. A page that isn't there now (switched off, officers only) opens the home page.
function GH:ShowPage(key)
	local page = self:PageByKey(key)
	if not self:PageAllowed(page) then page = self:PageByKey(self.HOME_PAGE) end
	local f = self:CreateMainFrame()
	if page.views then
		local p = self.db.profile
		if not Has(page.views, p.raidView) then
			p.raidView = Has(page.views, self.raidLastView) and self.raidLastView or page.views[1]
		end
	end
	self:HideSearch()
	if f.currentTab ~= page.tab then self:ShowTab(page.tab) end
	local side = page.side and self.menuSides[page.tab]
	if side then
		side:Select(page.side)
		if side.onPick then side.onPick(page.side) end
	end
	self:DrawMenu()
	return page.key
end

-- A click on a place: the page you last had open there, else its first one.
function GH:ShowPlace(key)
	for _, place in ipairs(self.PLACES) do
		if place.key == key then
			local pages = self:PlacePages(place)
			local last = self.menu and self.menu.last[key]
			for _, page in ipairs(pages) do if page.key == last then return self:ShowPage(last) end end
			return pages[1] and self:ShowPage(pages[1].key)
		end
	end
end

------------------------------------------------------------------------
-- Building and drawing
------------------------------------------------------------------------
function GH:BuildMenu(f)
	local inset = CreateFrame("Frame", nil, f) -- on the window's dark strip
	inset:SetPoint("TOPLEFT", 1, -58)
	inset:SetPoint("BOTTOMLEFT", 1, 44)
	inset:SetWidth(MENU_W + 2)
	local menu = { frame = inset, places = {}, pages = {}, last = {} }
	self.menu = menu
	for _, place in ipairs(self.PLACES) do
		local b = W.MenuButton(inset, L[place.label] or place.key, MENU_W + 2, false, place.icon)
		b:SetScript("OnClick", function() GH:ShowPlace(place.key) end)
		b.ghTip = L[place.tip]
		W.Tooltip(b, b.ghTip)
		b.place = place.key
		menu.places[place.key] = b
		for _, page in ipairs(place.pages) do
			local s = W.MenuButton(inset, L[page.label] or page.key, MENU_W + 2, true)
			s:SetScript("OnClick", function() GH:ShowPage(page.key) end)
			s.page = page.key
			menu.pages[page.key] = s
		end
	end
	local set = W.MenuButton(f, L.TAB_SETTINGS, MENU_W + 2, false, "INV_Misc_Gear_01")
	set:SetPoint("BOTTOMLEFT", 1, 8)
	set:SetScript("OnClick", function()
		if f.currentTab == "settings" then GH:ShowPage(menu.back or GH.HOME_PAGE) else GH:ShowTab("settings") end
	end)
	W.Tooltip(set, L.SETTINGS_TIP)
	f.settingsButton = set
	return menu
end

-- Which menu button stands for a frame now (the badges sit on it): its page when that is on screen, else its place.
function GH:MenuButtonFor(tabKey)
	local menu = self.menu
	if not menu then return nil end
	for _, place in ipairs(self.PLACES) do
		for _, page in ipairs(place.pages) do
			if page.tab == tabKey and self:PageAllowed(page) then
				local s = menu.pages[page.key]
				if s:IsShown() then return s end
				return menu.places[place.key]
			end
		end
	end
	return nil
end

function GH:DrawMenu()
	local menu, f = self.menu, self.mainFrame
	if not (menu and f) then return end
	local cur, curPlace = self:CurrentPage()
	if cur then
		menu.open, menu.last[curPlace.key], menu.back = curPlace.key, cur.key, cur.key
		if cur.views and #cur.views > 1 then self.raidLastView = self.db.profile.raidView end
	end
	local y = 0
	local function Put(b)
		b:ClearAllPoints()
		b:SetPoint("TOPLEFT", 0, y)
		b:Show()
		y = y - b.h
	end
	for _, place in ipairs(self.PLACES) do
		local pages = self:PlacePages(place)
		local b = menu.places[place.key]
		local open = place.key == menu.open
		for _, page in ipairs(place.pages) do menu.pages[page.key]:Hide() end
		if #pages == 0 then
			b:Hide()
		else
			Put(b)
			local sub = open and (#pages > 1 or (place.pages[2] ~= nil))
			b:SetActive(open and cur ~= nil)
			if sub then
				for _, page in ipairs(pages) do
					local s = menu.pages[page.key]
					Put(s)
					s:SetActive(cur ~= nil and page.key == cur.key)
				end
				y = y - 5
			end
		end
	end
	menu.bottom = y
	f.settingsButton:SetActive(f.currentTab == "settings")
	self:DrawPageTitle(cur)
	if self.DrawBadges then self:DrawBadges() end
end

-- The title over the page: the page's name, or what its own function says (GH.pageTitles[page key] =
-- fn(GH) -> title, quiet line).
GH.pageTitles = GH.pageTitles or {}
function GH:DrawPageTitle(page)
	local f = self.mainFrame
	if not f then return end
	if not page then page = self:CurrentPage() end
	if not page then return W.SetWindowTitle(f, f.currentTab == "settings" and L.TAB_SETTINGS or L.WIN_TITLE) end
	local title, sub
	local fn = self.pageTitles[page.key]
	if fn then title, sub = fn(self) end
	W.SetWindowTitle(f, title or L[page.label], sub)
end
