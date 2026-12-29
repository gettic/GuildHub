-- Guild Hub: Help and crafting > Guild lacks (logic in Features\Lacks.lua): a button per profession, the recipes
-- nobody in the guild knows yet, where each comes from, and with whose lists they were compared.
local _, ns = ...
local GH, L = ns.GH, ns.L
local W = ns.Widgets

local ROW_H = 28
local TOP = 34
local WIDTH = GH.PAGE_W - 4
local CHIP_W = { all = 50, alch = 80, bs = 108, ench = 92, eng = 96, lw = 118, tail = 82, cook = 78, aid = 76 }
local ICON = GH.PROF_ICON

local function Lines(pick)
	local r = {}
	for _, line in ipairs(GH.LACK_LINES) do
		if pick == "all" or GH.PROFS[line].key == pick then r[#r + 1] = line end
	end
	return r
end

local function RowTip(r, d)
	GameTooltip:SetOwner(r, "ANCHOR_CURSOR")
	GameTooltip:AddLine(d.name, 1, 1, 1)
	GameTooltip:AddLine(L.LACK_TIP_FROM)
	local text = GH:LackSourceText(d.recipe) or GH:LackSource(d.source) or L.LACK_UNKNOWN
	GameTooltip:AddLine(text, 0.9, 0.9, 0.9, true)
	local mats = GH:RecipeMaterials(d.recipe)
	if mats then GameTooltip:AddLine(L.PROF_MATS:format(mats), 0.7, 0.7, 0.7, true) end
	GameTooltip:AddLine(L.LACK_TIP_NOBODY, W.COLOR.quiet[1], W.COLOR.quiet[2], W.COLOR.quiet[3])
	GameTooltip:Show()
end

local function Columns()
	return {
		{ key = "icon", label = "", w = 34, fill = function(c, d)
			c.icons[1]:SetSize(20, 20)
			c.icons[1]:SetTexture("Interface\\Icons\\" .. (ICON[d.line] or "INV_Misc_QuestionMark"))
			c.icons[1]:Show()
		end },
		{ key = "name", label = L.PCOL_RECIPE, w = 440, fill = function(c, d) W.CellText(c, d.name) end },
		{ key = "source", label = L.LACK_COL_FROM, w = WIDTH - 34 - 440 - 40, fill = function(c, d)
			local text = GH:LackSource(d.source)
			W.CellText(c, text or L.LACK_UNKNOWN, text and { 0.85, 0.8, 0.79 } or W.COLOR.quiet)
		end },
	}
end

function GH:BuildLacksPage(page)
	local f = CreateFrame("Frame", nil, page)
	f:SetAllPoints()
	self.lacksPage = f
	f.pick = "all"
	f.chips = {}
	local x = 2
	for i, key in ipairs(GH.LACK_FILTERS) do
		local b = W.Chip(f, L.PROF_FILTER[key], CHIP_W[key], 24)
		b:SetPoint("TOPLEFT", x, -4)
		b:SetScript("OnClick", function() f.pick = key; GH:DrawLacksPage() end)
		b.key = key
		f.chips[i] = b
		x = x + CHIP_W[key] + 5
	end
	f.used = x
	f.head = W.Text(f, "GameFontNormal")
	f.head:SetPoint("TOPLEFT", 6, -TOP - 4)
	f.head:SetWidth(WIDTH - 10)
	local inset = W.Inset(f)
	inset:SetPoint("TOPLEFT", 2, -TOP - 24)
	inset:SetPoint("BOTTOMRIGHT", -2, 28)
	f.inset = inset
	f.table = W.Table(inset, { width = WIDTH - 32, rowH = ROW_H, height = GH.PAGE_H - TOP - 24 - 28 - 36, onEnter = RowTip })
	f.table.frame:SetPoint("TOPLEFT", 8, -4)
	f.table.frame:SetPoint("BOTTOMRIGHT", -8, 4)
	f.table:SetColumns(Columns())
	f.foot = W.Text(f, "GameFontHighlightSmall")
	f.foot:SetPoint("BOTTOMLEFT", 6, 8)
	f.foot:SetWidth(WIDTH - 10)
	f.foot:SetTextColor(W.COLOR.quiet[1], W.COLOR.quiet[2], W.COLOR.quiet[3])

	-- nobody has that profession's list yet / you don't share your professions
	local note = W.Inset(f)
	note:SetPoint("TOPLEFT", 2, -TOP - 4)
	note:SetPoint("BOTTOMRIGHT", -2, 28)
	note.icon = W.Icon(note, 44)
	note.icon:SetPoint("TOP", 0, -110)
	note.title = W.Text(note, "GameFontNormalLarge", "", "CENTER")
	note.title:SetPoint("TOP", 0, -166)
	note.text = W.Text(note, "GameFontHighlight", "", "CENTER")
	note.text:SetPoint("TOP", 0, -194)
	note.text:SetWidth(520)
	note.text:SetWordWrap(true)
	note.button = W.Button(note, L.FAIR_PROF_BUTTON, 200, 26, "GameFontNormal")
	note.button:SetPoint("TOP", note.text, "BOTTOM", 0, -16)
	note.button:SetScript("OnClick", function()
		GH:SetShare("prof", true)
		GH:DrawLacksPage()
	end)
	note:Hide()
	f.note = note
end

local function Foot(infos)
	local crafters, waiting, closed = 0, 0, 0
	for _, i in ipairs(infos) do
		if i.list then crafters, waiting, closed = crafters + i.crafters, waiting + i.waiting, closed + i.closed end
	end
	local parts = { (crafters == 1 and L.LACK_FOOT_ONE or L.LACK_FOOT):format(crafters) }
	if waiting > 0 then parts[#parts + 1] = L.LACK_FOOT_WAIT:format(waiting) end
	if closed > 0 then parts[#parts + 1] = L.LACK_FOOT_CLOSED:format(closed) end
	return table.concat(parts, "  ·  ")
end

function GH:DrawLacksPage(keepPlace)
	local f = self.lacksPage
	if not f then return end
	local can, why = self:CanUse("prof")
	for _, b in ipairs(f.chips) do
		b:SetShown(can)
		b:SetActive(b.key == f.pick)
	end
	local function Note(icon, title, text, button)
		f.note:Show()
		f.note.icon:SetIcon(icon)
		f.note.title:SetText(title)
		f.note.text:SetText(text)
		f.note.button:SetShown(button and true or false)
		for _, part in ipairs({ f.head, f.inset, f.foot }) do part:Hide() end
	end
	if not can then return Note("Trade_Engraving", L.LACK_LOCKED, self:LockedText("prof", L.LACK_LOCKED_TEXT), why == "off") end
	local lines = Lines(f.pick)
	self:WantRecipeLists()
	self:WantFullLists(lines)
	local infos, rows, total, have = {}, {}, 0, 0
	for i, line in ipairs(lines) do
		local info = self:LackInfo(line)
		infos[i] = info
		if info.list then
			have = have + 1
			total = total + #info.list
			if f.pick == "all" and #info.list > 0 then rows[#rows + 1] = { header = self:ProfName(line), count = #info.list } end
			for _, d in ipairs(info.list) do rows[#rows + 1] = d end
		end
	end
	if have == 0 then
		local one = #lines == 1 and self:ProfName(lines[1])
		return Note(one and ICON[lines[1]] or "Trade_BlackSmithing", L.LACK_NOT_YET, one and L.LACK_NOT_YET_ONE:format(one) or L.LACK_NOT_YET_ALL)
	end
	f.note:Hide()
	for _, part in ipairs({ f.head, f.inset, f.foot }) do part:Show() end
	local text = (total == 1 and L.LACK_HEAD_ONE or L.LACK_HEAD):format(total)
	f.head:SetText(#lines == 1 and self:ProfName(lines[1]) .. ": " .. text or L.LACK_HEAD_ALL:format(total))
	f.table:SetRows(rows, true, keepPlace)
	f.table:SetEmpty(total == 0 and L.LACK_NONE or nil)
	f.foot:SetText(Foot(infos))
end

GH.pageTitles = GH.pageTitles or {}
GH.pageTitles.lacks = function() return L.MENU_LACKS, L.LACK_SUB end

-- self-test / tester: the parts of the page
function GH:LacksParts()
	local f = self.lacksPage or {}
	local open = f.inset and f.inset:IsShown()
	return { { name = "lacks.page", obj = f }, { name = "lacks.all", obj = f.chips and f.chips[1], opt = not self:CanUse("prof"), shownOnly = true },
		{ name = "lacks.list", obj = f.inset, opt = not open, shownOnly = not open }, { name = "lacks.note", obj = f.note, opt = open, shownOnly = open } }
end

GH:RegisterTab({ key = "lacks", order = 21, sub = "WIN_SUB", feature = "prof",
	build = function(gh, page)
		gh:BuildLacksPage(page)
	end,
	show = function(gh) gh:DrawLacksPage() end })
