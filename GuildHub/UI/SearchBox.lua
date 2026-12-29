-- Guild Hub: the box "Search everything" in the window's title line and the list under it (what it finds:
-- Features\Search.lua). A click on a line, or Enter for the first one, opens its page. Esc, a click beside the list
-- or another page closes it. The box never takes the keyboard by itself.
local _, ns = ...
local GH, L = ns.GH, ns.L
local W = ns.Widgets

local BOX_W, LIST_W = 170, 432
local ROW_H, HEAD_H, PAD = 28, 24, 8
local MAX_HEADS = 5
local WAIT = 0.2 -- seconds after the last letter

local function MakeRow(list)
	local r = CreateFrame("Button", nil, list)
	r:SetSize(LIST_W - 2, ROW_H)
	W.RowHighlight(r)
	r.icon = W.Icon(r, 20)
	r.icon:SetPoint("LEFT", 13, 0)
	r.right = W.Text(r, "GameFontHighlightSmall", nil, "RIGHT")
	r.right:SetPoint("RIGHT", -14, 0)
	r.left = W.Text(r, "GameFontHighlightSmall")
	r.left:SetPoint("LEFT", 43, 0)
	r.left:SetPoint("RIGHT", r.right, "LEFT", -10, 0)
	r.left:SetWordWrap(false)
	r:SetScript("OnClick", function(s) GH:OpenSearchResult(s.data) end)
	r:Hide()
	return r
end

function GH:BuildSearchBox(f)
	local e = W.EditBox(f, BOX_W, 22, 40, L.SEARCH_ALL, "search")
	e:SetPoint("RIGHT", f.miniButton, "LEFT", -14, 0)
	e:HookScript("OnTextChanged", function() GH:SearchSoon() end)
	e:HookScript("OnEditFocusGained", function() GH:SearchSoon() end)
	e:HookScript("OnEnterPressed", function() GH:SearchEnter() end)
	e:HookScript("OnEscapePressed", function() GH:HideSearch(true) end)
	f.search = e
	-- a long line beside the page's title stops at the box
	f.titleSub:SetPoint("RIGHT", e, "LEFT", -16, 0)
	f.titleSub:SetWordWrap(false)

	-- the page behind the list goes dark; a click there closes the list
	local dim = CreateFrame("Button", nil, f)
	dim:SetPoint("TOPLEFT", f.content, "TOPLEFT", -8, 0)
	dim:SetPoint("BOTTOMRIGHT", f.content, "BOTTOMRIGHT", 6, -6)
	dim:SetFrameStrata("DIALOG")
	dim.tex = dim:CreateTexture(nil, "BACKGROUND")
	dim.tex:SetAllPoints()
	dim.tex:SetColorTexture(0.03, 0.02, 0.02, 0.6)
	dim:SetScript("OnClick", function() GH:HideSearch() end)
	dim:Hide()
	local list = W.Popup("GuildHubSearchList", dim)
	list:SetWidth(LIST_W)
	list:SetPoint("TOPRIGHT", e, "BOTTOMRIGHT", 0, -6)
	list:EnableMouse(true)
	list.heads, list.rows = {}, {}
	for i = 1, MAX_HEADS do
		list.heads[i] = W.Caption(list, "")
		list.heads[i]:Hide()
	end
	for i = 1, GH.SEARCH_RULES.lines do list.rows[i] = MakeRow(list) end
	list.none = W.Text(list, "GameFontHighlight")
	list.none:SetPoint("TOPLEFT", 14, -16)
	list.none:SetWidth(LIST_W - 28)
	list.where = W.Text(list, "GameFontHighlightSmall", L.SEARCH_WHERE)
	list.where:SetPoint("TOPLEFT", 14, -38)
	list.where:SetWidth(LIST_W - 28)
	list.where:SetWordWrap(true)
	list.where:SetTextColor(W.COLOR.quiet[1], W.COLOR.quiet[2], W.COLOR.quiet[3])
	f.searchDim, f.searchList = dim, list
end

function GH:SearchSoon()
	if self.searchTimer then self:CancelTimer(self.searchTimer) end
	self.searchTimer = self:ScheduleTimer(function()
		GH.searchTimer = nil
		GH:DrawSearch()
	end, WAIT)
end

local function StopTimer()
	if GH.searchTimer then GH:CancelTimer(GH.searchTimer); GH.searchTimer = nil end
end

function GH:DrawSearch()
	local f = self.mainFrame
	local list = f and f.searchList
	if not list then return end
	local text = f.search:GetText() or ""
	local groups = f:IsShown() and self:SearchAll(text) or nil
	f.searchDim:SetShown(groups ~= nil)
	list.first = nil
	if not groups then return end
	local y, n = -PAD, 0
	for i, h in ipairs(list.heads) do
		local g = groups[i]
		h:SetShown(g ~= nil)
		if g then
			h:SetText(g.count > #g.lines and L.SEARCH_HEAD_MORE:format(g.title, #g.lines, g.count) or g.title)
			h:ClearAllPoints()
			h:SetPoint("TOPLEFT", 14, y - 6)
			y = y - HEAD_H
			for _, d in ipairs(g.lines) do
				n = n + 1
				local r = list.rows[n]
				r.data = d
				r.icon:SetIcon(d.icon)
				r.right:SetText(d.right or "")
				local c = d.green and W.COLOR.good or W.COLOR.quiet
				r.right:SetTextColor(c[1], c[2], c[3])
				r.left:SetText(d.left)
				r:ClearAllPoints()
				r:SetPoint("TOPLEFT", 1, y)
				r:Show()
				list.first = list.first or d
				y = y - ROW_H
			end
		end
	end
	for i = n + 1, #list.rows do list.rows[i]:Hide(); list.rows[i].data = nil end
	list.none:SetShown(n == 0)
	list.where:SetShown(n == 0)
	if n == 0 then
		list.none:SetText(L.SEARCH_NONE:format((text:gsub("|", "||"))))
		y = -78
	end
	list:SetHeight(-y + PAD)
end

function GH:OpenSearchResult(d)
	if not d then return end
	self:HideSearch(true)
	d.open()
end

function GH:SearchEnter()
	StopTimer()
	self:DrawSearch() -- what is typed now, not what was found before
	local list = self.mainFrame and self.mainFrame.searchList
	if list and list.first then self:OpenSearchResult(list.first) end
end

-- clear = also empty the box
function GH:HideSearch(clear)
	local f = self.mainFrame
	if not (f and f.searchDim) then return end
	if clear then f.search:SetText("") end
	f.search:ClearFocus()
	StopTimer()
	f.searchDim:Hide()
end
