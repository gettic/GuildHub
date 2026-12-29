-- Guild Hub: alt linking (road map item 10; examples with pictures approved 2026-12-28).
-- "These characters are all me", off until ticked (People > My status, or Settings > What I share).
-- Then guildmates who share theirs too see "main: Edric Vale" in the list, on the hover card, in the name menu,
-- and behind the name of a guild chat line in their own chat window (nothing is written to chat).
--
-- Message ALTS (hidden addon message, GUILD, or WHISPER as an answer to a HELLO):
--   { m = main, l = { my characters in THIS guild } } or, no longer shared: { o = 1, l = { ... } }
-- A claim counts only from the character that sent it, never relayed. Two characters are linked only when each
-- one's own claim names the other: only somebody who can log in on both can do that, so nobody can call another
-- player their alt. The price: you need to have been online while each of the two was.
-- Saved: gdb.links[character] = { m, l, at = heard }; global.links[guild] = { on, main, off = when it was unticked }.
-- Characters in other guilds are never sent. Leavers are hidden at once and deleted after 90 days.
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util

local MAX_CHARS = 10
local KEEP      = 90 * 86400
local HELLO_GAP = 300
local SPREAD_MIN, SPREAD_MAX = 3, 40 -- answers to someone who logs in don't all arrive at once
GH.LINK_RULES = { chars = MAX_CHARS, keep = KEEP, spread = SPREAD_MAX }

GH.linkHelloAns = {} -- [name] = GetTime() of our last answer
GH.linkStats = { sent = 0, got = 0, dropped = 0 }

local function Changed(gh)
	if gh.RefreshBoard then gh:RefreshBoard() end
	if gh.optionsChanged then gh:optionsChanged() end
end

------------------------------------------------------------------------
-- My side
------------------------------------------------------------------------
local function State(gh, create)
	local g = gh.db and gh.db.global
	local gk = gh:GuildKey()
	if not g or not gk then return nil end
	local all = rawget(g, "links")
	if type(all) ~= "table" then
		if not create then return nil end
		all = {}
		g.links = all
	end
	if type(all[gk]) ~= "table" then
		if not create then return nil end
		all[gk] = {}
	end
	return all[gk]
end

local function SharesLinks(gh)
	local s = State(gh)
	return s ~= nil and s.on == true
end

local function Sharing(gh) return SharesLinks(gh) and gh:CanUse("alts") end

-- My characters in this guild: this one first, then the last played.
function GH:LinkChars()
	local gk, me = self:GuildKey(), self:MyName()
	local list, chars = {}, self:OwnChars() or {}
	if not gk or not me then return list end
	for name, e in pairs(chars) do
		if name ~= me and e.g == gk and (not self.rosterReady or self:IsGuildMember(name)) then list[#list + 1] = name end
	end
	table.sort(list, function(a, b)
		local x, y = chars[a].ts or 0, chars[b].ts or 0
		if x ~= y then return x > y end
		return a < b
	end)
	table.insert(list, 1, me)
	for i = #list, MAX_CHARS + 1, -1 do list[i] = nil end
	return list
end

-- My main here: the picked one, else the highest level.
function GH:MyMain()
	local s, list = State(self), self:LinkChars()
	local best, bestLevel
	for _, name in ipairs(list) do
		if s and s.main == name then return name end
		local r = self.roster[name]
		local level = r and type(r.level) == "number" and r.level or 0
		if not best or level > bestLevel or (level == bestLevel and name < best) then best, bestLevel = name, level end
	end
	return best
end

function GH:SendLinks(target)
	local list = self:LinkChars()
	if #list == 0 then return false end
	if Sharing(self) then
		self:SendMsg("ALTS", { m = self:MyMain(), l = list }, target)
		return true
	end
	-- unticked: told for as long as others may still have it
	local s = State(self)
	if s and type(s.off) == "number" and U.Now() - s.off < KEEP then
		self:SendMsg("ALTS", { o = 1, l = list }, target)
		return true
	end
	return false
end

function GH:SetShareLinks(on)
	local s = State(self, true)
	if not s or (s.on == true) == (on and true or false) then return end
	s.on = on and true or nil
	s.off = not on and U.Now() or nil
	self:SendLinks()
	Changed(self)
end

function GH:PickMain(name)
	local s = State(self, true)
	if not s then return false end
	for _, n in ipairs(self:LinkChars()) do
		if n == name then
			s.main = name
			if Sharing(self) then self:SendLinks() end
			Changed(self)
			return true
		end
	end
	return false
end

-- A waiting message leaves only while it is still true.
local function Gate(gh, data)
	return type(data) == "table" and (data.o == 1) == not Sharing(gh)
end

function GH:LinksOnHello() self:SendLinks() end

-- Somebody logged in. They only need it if they were last online before we told the guild.
function GH:LinksAnswerHello(sender, data)
	if type(data) ~= "table" or data.inst == true or self:IsMyChar(sender) then return end
	local told = self.linkTold
	if not told or told <= (U.ValidTime(data.since) or 0) then return end
	local last = self.linkHelloAns[sender]
	if last and GetTime() - last < HELLO_GAP then return end
	self.linkHelloAns[sender] = GetTime()
	self:ScheduleTimer(function()
		if GH:FeatureOn("alts") and GH:IsOnline(sender) then GH:SendLinks(sender) end
	end, math.random(SPREAD_MIN, SPREAD_MAX))
end

------------------------------------------------------------------------
-- Others: claims
------------------------------------------------------------------------
local function Finite(n) return U.ValidNumber(n, 0, 4e9) end

local function CleanList(l)
	if type(l) ~= "table" then return nil end
	local r, seen = {}, {}
	for i = 1, MAX_CHARS do
		local n = U.ValidName(l[i])
		if n and not seen[n] then seen[n] = true; r[#r + 1] = n end
	end
	return r, seen
end

local checked
local function Claims(gh, create)
	local gdb = gh:GetGuildDB()
	if not gdb then return nil end
	if type(gdb.links) ~= "table" then
		if not create then gdb.links = nil return nil end
		gdb.links = {}
	end
	if checked ~= gdb.links then -- saved data, once per session
		checked = gdb.links
		for name, c in pairs(checked) do
			local l = type(c) == "table" and CleanList(c.l)
			if not U.ValidName(name) or not l or not U.ValidName(c.m) or not Finite(c.at) then checked[name] = nil else c.l = l end
		end
	end
	return gdb.links
end

local function Names(c, name)
	for _, n in ipairs(c and c.l or {}) do if n == name then return true end end
	return false
end

local function Linked(all, a, b) return Names(all[a], b) and Names(all[b], a) end

function GH:LinksReceive(sender, data)
	if type(data) ~= "table" then return end
	local l, has = CleanList(data.l)
	if not l or not has[sender] or not self:IsGuildMember(sender) or self:IsMyChar(sender) then
		self.linkStats.dropped = self.linkStats.dropped + 1
		return
	end
	local all = Claims(self, true)
	if not all then return end
	if data.o == 1 then
		local drop = { sender }
		for _, n in ipairs(l) do if n ~= sender and Linked(all, sender, n) then drop[#drop + 1] = n end end
		for _, n in ipairs(drop) do all[n] = nil end
	else
		local main = U.ValidName(data.m)
		if not main or not has[main] then
			self.linkStats.dropped = self.linkStats.dropped + 1
			return
		end
		all[sender] = { m = main, l = l, at = U.Now() }
	end
	self.linkStats.got = self.linkStats.got + 1
	Changed(self)
end

function GH:PruneLinks()
	local all = self.rosterReady and Claims(self)
	if not all then return end
	for name, c in pairs(all) do
		if not self:IsGuildMember(name) and U.Now() - c.at > KEEP then all[name] = nil end
	end
end

------------------------------------------------------------------------
-- Who is who
------------------------------------------------------------------------
-- The other characters of this player in the guild now, and their main (nil = not known). Only if you share yours.
function GH:LinksOf(name)
	if type(name) ~= "string" or not self:CanUse("alts") then return {}, nil end
	if self:IsMyChar(name) then
		local others, mine = {}, false
		for _, n in ipairs(self:LinkChars()) do if n == name then mine = true else others[#others + 1] = n end end
		if not mine then return {}, nil end
		return others, #others > 0 and self:MyMain() or nil
	end
	local all = Claims(self)
	local c = all and all[name]
	if not c or not self:IsGuildMember(name) then return {}, nil end
	local others, newest = {}, c
	for _, n in ipairs(c.l) do
		if n ~= name and self:IsGuildMember(n) and Linked(all, name, n) then
			others[#others + 1] = n
			if all[n].at > newest.at then newest = all[n] end
		end
	end
	if #others == 0 then return others, nil end
	table.sort(others)
	local main
	if newest.m == name then main = name end
	for _, n in ipairs(others) do if n == newest.m then main = n end end
	return others, main
end

-- The main's name when `name` is somebody's alt, else nil.
function GH:MainOf(name)
	local _, main = self:LinksOf(name)
	return main ~= name and main or nil
end

local function Colored(gh, name)
	local r = gh.roster[name]
	return U.ClassColored(name, r and r.class)
end

-- Hover card: "Main: ..." and "Other characters: ..." (nil when there is nothing to say).
function GH:LinkLines(name)
	local others, main = self:LinksOf(name)
	local rest = {}
	for _, n in ipairs(others) do if n ~= main then rest[#rest + 1] = Colored(self, n) end end
	return main and main ~= name and L.ALTS_MAIN:format(Colored(self, main)) or nil,
		#rest > 0 and L.ALTS_OTHERS:format(table.concat(rest, ", ")) or nil
end

------------------------------------------------------------------------
-- Guild chat: the main's name behind the name, in the player's own chat window
------------------------------------------------------------------------
local function ChatName(event, shown, _, sender)
	if event ~= "CHAT_MSG_GUILD" or type(shown) ~= "string" or type(sender) ~= "string" then return nil end
	if U.IsSecret(shown) or U.IsSecret(sender) then return nil end
	local main = GH:MainOf(U.FullName(sender))
	return main and L.ALTS_CHAT:format(shown, U.ShortName(main)) or nil
end
GH.LinkChatName = ChatName

function GH:UpdateLinkChat()
	local api = ChatFrameUtil
	if not (api and api.AddSenderNameFilter and api.RemoveSenderNameFilter) then return end
	local on = self:FeatureOn("alts") and self.db.profile.altChat ~= false
	if on and not self.linkChatOn then api.AddSenderNameFilter(ChatName)
	elseif not on and self.linkChatOn then api.RemoveSenderNameFilter(ChatName) end
	self.linkChatOn = on
end

GH.handlers.ALTS = function(self, sender, data, distribution, isSelf)
	if isSelf or (distribution ~= "GUILD" and distribution ~= "WHISPER") then return end
	self:LinksReceive(sender, data)
end

GH:RegisterFeature({
	key = "alts", name = "OPT_FEAT_ALTS",
	defaults = { profile = { altChat = true } },
	enable = function()
		local s = State(GH)
		if s and s.on and s.off then -- switched on again
			s.off = nil
			GH:SendLinks()
		end
		GH:UpdateLinkChat()
	end,
	disable = function()
		GH:UpdateLinkChat()
		local s = State(GH)
		if s and s.on and GH.db.profile.features.alts == false then -- your own switch: also take the links back
			s.off = U.Now()
			GH:SendLinks()
		end
	end,
	messages = {
		ALTS = { class = "normal", min = 10, keep = true, latest = true, gate = Gate,
			whenOff = function(_, data) return type(data) == "table" and data.o == 1 end,
			onSend = function(gh, item)
				gh.linkStats.sent = gh.linkStats.sent + 1
				if not item.target then gh.linkTold = U.Now() end
			end },
	},
	hoverLines = {
		{ fn = function(gh, name) return (gh:LinkLines(name)), 1, 1, 1 end },
		{ fn = function(gh, name) return select(2, gh:LinkLines(name)), 0.7, 0.7, 0.7 end },
	},
	selftest = function(api)
		api.Count()
		local list = GH:LinkChars()
		if GH:GuildKey() and #list == 0 then api.Problem("ALTS", "chars", "this character is not in your own list") end
		local n, linked = 0, 0
		for name in pairs(Claims(GH) or {}) do
			n = n + 1
			if GH:MainOf(name) then linked = linked + 1 end
		end
		local st = GH.linkStats
		api.Info(("altlinks shared=%s mine=%d known=%d alts=%d chat=%s sent=%d got=%d dropped=%d"):format(
			Sharing(GH) and "y" or "n", #list, n, linked, GH.linkChatOn and "y" or "n", st.sent, st.got, st.dropped))
	end,
})

GH:RegisterShare({
	key = "alts", order = 8, optKey = "shareAlts", feature = "alts", name = "OPT_SHAREALTS", desc = "OPT_SHAREALTS_DESC",
	get = SharesLinks,
	set = function(gh, on) gh:SetShareLinks(on) end,
})
