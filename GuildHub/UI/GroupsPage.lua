-- Guild Hub: People > Recent groups (logic in Features\Kudos.lua): the guildmates you did a dungeon with, per
-- dungeon and time, with a Kudos button each.
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util
local W = ns.Widgets

local ROW_H = 28
local WIDTH = GH.PAGE_W - 4
local BTN_W = 96

local function When(at)
	local shift = U.LocalNow() - U.Now() -- shown on the player's own clock
	local day, clock = date("%Y%m%d", at + shift), U.LocalClock(at)
	if day == date("%Y%m%d", U.LocalNow()) then return L.GROUPS_TODAY:format(clock) end
	if day == date("%Y%m%d", U.LocalNow() - 86400) then return L.GROUPS_YESTERDAY:format(clock) end
	return date("%a %d %b", at + shift) .. " " .. clock
end

local function ClassText(d)
	local names = LOCALIZED_CLASS_NAMES_MALE
	local cls = d.class and type(names) == "table" and names[d.class] or ""
	return ((d.level and tostring(d.level) or "") .. " " .. cls):match("^%s*(.-)%s*$")
end

local function ButtonTip(b)
	local d = b.row.data
	if not d or d.header then return end
	local ok, why = GH:KudosState(d.name)
	GameTooltip:SetOwner(b, "ANCHOR_TOP")
	if ok then
		GameTooltip:AddLine(L.KUDOS_TIP:format(U.CleanText(U.ShortName(d.name), 40) or "?"), 1, 1, 1)
		GameTooltip:AddLine(L.KUDOS_TIP_DAY, W.COLOR.quiet[1], W.COLOR.quiet[2], W.COLOR.quiet[3])
	else
		GameTooltip:AddLine(why, 1, 0.5, 0.3, true)
	end
	GameTooltip:Show()
end

local function SetupRow(r)
	local b = W.Button(r, L.KUDOS, BTN_W, 22)
	b:SetPoint("RIGHT", -8, 0)
	b.row = r
	b:SetScript("OnClick", function()
		if r.data and not r.data.header then GH:GiveKudos(r.data.name, r.data.group) end
	end)
	if b.SetMotionScriptsWhileDisabled then b:SetMotionScriptsWhileDisabled(true) end
	b:SetScript("OnEnter", ButtonTip)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	r.kudos = b
	r.given = W.Text(r, "GameFontNormalSmall", L.KUDOS_GIVEN, "CENTER")
	r.given:SetPoint("CENTER", b, "CENTER", 0, 0)
	r.given:SetTextColor(0.48, 0.82, 0.42)
end

local function FillRow(r, d)
	local given = not d.header and GH:KudosGiven(d.name)
	r.given:SetShown(given and true or false)
	r.kudos:SetShown(not d.header and not given)
	if d.header or given then return end
	local ok = GH:KudosState(d.name)
	r.kudos:SetEnabled(ok and true or false)
	r.kudos:SetGreyed(not ok)
end

local function Columns()
	return {
		{ key = "name", label = L.GROUPS_COL_NAME, w = 260, fill = function(c, d) W.CellText(c, GH:ListName(d.name, d.class)) end },
		{ key = "class", label = L.GROUPS_COL_CLASS, w = 260, fill = function(c, d) W.CellText(c, ClassText(d), W.COLOR.quiet) end },
		{ key = "kudos", label = "", w = WIDTH - 32 - 520 },
	}
end

function GH:BuildGroupsPage(page)
	local f = CreateFrame("Frame", nil, page)
	f:SetAllPoints()
	self.groupsPage = f
	f.head = W.Text(f, "GameFontHighlightSmall", L.GROUPS_HEAD)
	f.head:SetPoint("TOPLEFT", 6, -8)
	f.head:SetWidth(WIDTH - 10)
	f.head:SetTextColor(W.COLOR.quiet[1], W.COLOR.quiet[2], W.COLOR.quiet[3])
	local inset = W.Inset(f)
	inset:SetPoint("TOPLEFT", 2, -28)
	inset:SetPoint("BOTTOMRIGHT", -2, 6)
	f.inset = inset
	f.table = W.Table(inset, { width = WIDTH - 32, rowH = ROW_H, height = GH.PAGE_H - 28 - 6 - 36, setupRow = SetupRow, fillRow = FillRow,
		onClick = function(r, d, button) if button == "RightButton" then GH:ShowNameMenu(r, d.name, "groups") end end })
	f.table.frame:SetPoint("TOPLEFT", 8, -4)
	f.table.frame:SetPoint("BOTTOMRIGHT", -8, 4)
	f.table:SetColumns(Columns())
end

-- The list's rows: a header per group ({ header, right }), then its guildmates by name.
function GH:GroupsRows()
	local rows = {}
	for _, g in ipairs(self:RecentGroups()) do
		rows[#rows + 1] = { header = g.d, right = When(g.t) }
		local names = {}
		for name in pairs(g.m) do names[#names + 1] = name end
		table.sort(names)
		for _, name in ipairs(names) do
			local m = self.roster[name] or {}
			rows[#rows + 1] = { name = name, group = g, class = m.class or g.m[name].c, level = m.level or g.m[name].l }
		end
	end
	return rows
end

function GH:DrawGroupsPage(keepPlace)
	local f = self.groupsPage
	if not f then return end
	local rows = self:GroupsRows()
	f.table:SetRows(rows, true, keepPlace)
	f.table:SetEmpty(#rows == 0 and L.GROUPS_NONE or nil)
end

GH.groupsChanged = function()
	local f = GH.groupsPage
	if f and GH.mainFrame:IsShown() and GH.mainFrame.currentTab == "groups" then GH:DrawGroupsPage(true) end
end

-- self-test / tester: the parts of the page
function GH:GroupsParts()
	local f = self.groupsPage or {}
	return { { name = "groups.page", obj = f.head and f }, { name = "groups.head", obj = f.head }, { name = "groups.list", obj = f.inset } }
end

GH:RegisterTab({ key = "groups", order = 12, sub = "WIN_SUB",
	build = function(gh, page)
		gh:BuildGroupsPage(page)
		page:SetScript("OnUpdate", function(_, elapsed) -- who is online
			page.tick = (page.tick or 0) + elapsed
			if page.tick >= 10 then page.tick = 0; gh:DrawGroupsPage(true) end
		end)
	end,
	show = function(gh) gh:DrawGroupsPage() end })
