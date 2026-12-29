-- Guild Hub: favourites, "my people" (road map item 11; examples with pictures approved 2026-12-29).
-- Right-click a guildmate > "Add to favourites": a star behind their name on our lists, their row lights up for a
-- minute when they log in, "Favourites only" on the Online now page, and, if switched on, one small note at login.
-- Kept on this computer for the guild (all your characters in it): gdb.favs[name] = last time they were in the
-- guild list. Nothing is ever sent, nobody is told, and the game's friend list isn't touched.
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util

local LIT_SECONDS = 60
local NOTE_GAP    = 3600 -- one note per person in this time
local KEEP        = 90 * 86400 -- somebody who left the guild is forgotten after this
local MAX_FAVS    = 200
GH.FAV_RULES = { lit = LIT_SECONDS, gap = NOTE_GAP, keep = KEEP, max = MAX_FAVS }

-- Blizzard's own favourites star, cut to its edges
local STAR = "|TInterface\\Common\\FavoritesIcon:%d:%d:0:0:32:32:5:23:4:22|t"
GH.FAV_ICON = "Interface\\Common\\FavoritesIcon"

GH.favLit = {}   -- [name] = GetTime() of the login we saw
GH.favNoted = {} -- [name] = GetTime() of the last note
GH.favStats = { logins = 0, notes = 0 }
local wasOnline -- [name] = true: the guild list before this one (nil = none yet: our own login gives no notes)

local checked
local function Favs(gh, create)
	local gdb = gh:GetGuildDB()
	if not gdb then return nil end
	if type(gdb.favs) ~= "table" then
		gdb.favs = create and {} or nil
		if not create then return nil end
	end
	if checked ~= gdb.favs then -- saved data, once per session
		checked = gdb.favs
		for name, at in pairs(checked) do
			if not U.ValidName(name) or not U.ValidNumber(at, 0, 4e9) then checked[name] = nil end
		end
	end
	return gdb.favs
end

function GH:IsFavourite(name)
	local f = type(name) == "string" and Favs(self)
	return f and f[name] ~= nil or false
end

function GH:HasFavourites()
	return next(Favs(self) or {}) ~= nil
end

function GH:SetFavourite(name, on)
	if not U.ValidName(name) or self:IsMyChar(name) then return false end
	local f = Favs(self, on)
	if not f then return false end
	if on and f[name] == nil and U.Count(f) >= MAX_FAVS then
		self:Msg(L.FAV_FULL, MAX_FAVS)
		return false
	end
	f[name] = on and U.Now() or nil
	self:FavouritesChanged()
	return true
end

function GH:FavouritesChanged()
	if self.RefreshBoard then self:RefreshBoard() end
	if self.RefreshProfTab then self:RefreshProfTab() end
	if self.offersChanged then self.offersChanged() end
end

-- The name as our lists show it: class colour, and the star for a favourite.
function GH:ListName(name, class)
	local text = U.ClassColored(name, class)
	return self:IsFavourite(name) and text .. " " .. STAR:format(12, 12) or text
end

-- Their row is lit for a minute after the login.
function GH:FavouriteLit(name)
	local t = self.favLit[name]
	return t ~= nil and GetTime() - t < LIT_SECONDS
end

-- Every rebuild of the guild list (Roster.lua).
function GH:FavouritesCheck(roster)
	local before = wasOnline
	wasOnline = {}
	for name, r in pairs(roster) do if r.online then wasOnline[name] = true end end
	local favs = Favs(self)
	if not before or not favs then return end
	for name in pairs(favs) do
		local r = roster[name]
		if r then favs[name] = U.Now() end
		if r and r.online and not before[name] then
			self.favStats.logins = self.favStats.logins + 1
			self.favLit[name] = GetTime()
			self:ScheduleTimer(function() GH:RefreshBoard() end, LIT_SECONDS + 1)
			local last = self.favNoted[name]
			if self.db.profile.favNote == true and not (last and GetTime() - last < NOTE_GAP) then
				self.favNoted[name] = GetTime()
				self.favStats.notes = self.favStats.notes + 1
				self:QueueToast({ kind = "fav", sender = name, tab = "status", title = L.FAV_TITLE,
					text = L.FAV_ONLINE:format(U.CleanText(U.ShortName(name), 40) or "?") })
			end
		end
	end
end

function GH:PruneFavourites()
	local favs = self.rosterReady and Favs(self)
	if not favs then return end
	for name, at in pairs(favs) do
		if not self:IsGuildMember(name) and U.Now() - at > KEEP then favs[name] = nil end
	end
end

GH:RegisterFeature({
	key = "favs", core = true,
	defaults = { profile = { favNote = false, favOnly = false } },
	nameMenu = {
		{ kind = "top", order = 30, fn = function(gh, name)
			if gh:IsMyChar(name) then return nil end
			local on = gh:IsFavourite(name)
			if not on and not gh:IsGuildMember(name) then return nil end
			return { { key = "fav", text = STAR:format(14, 14) .. " " .. (on and L.FAV_REMOVE or L.FAV_ADD), ok = true,
				run = function() GH:SetFavourite(name, not on) end } }
		end },
	},
	selftest = function(api)
		api.Count()
		if type(GH.db.profile.favNote) ~= "boolean" then api.Problem("FAV", "setting", "not on or off") end
		local n, gone = 0, 0
		for name in pairs(Favs(GH) or {}) do
			n = n + 1
			if not GH:IsGuildMember(name) then gone = gone + 1 end
		end
		api.Info(("favourites n=%d left=%d only=%s note=%s logins=%d notes=%d"):format(n, gone, GH.db.profile.favOnly and "y" or "n",
			GH.db.profile.favNote and "y" or "n", GH.favStats.logins, GH.favStats.notes))
	end,
})
