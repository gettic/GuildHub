-- Guild Hub: the same-zone note (road map: same-zone nudge).
-- A guildmate within 5 levels who has been in your zone for 2 minutes gives one quiet note "Mira (47) is in
-- Tanaris too" through the note queue (UI\Toasts.lua: quiet rules, budget, mute). At most one note per zone
-- per 30 minutes; several people share one note. It reads only the guild list the addon already has: it asks
-- for nothing extra, sends nothing and works for guildmates without Guild Hub. Never in capitals, dungeons,
-- raids or battlegrounds, never on a flight path, never for your own characters or someone you grouped with.
-- Setting: Status board > "Note when a guildmate near my level is in my zone" (profile.zoneNote, off).
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util

local STAY = 120        -- together in the zone this long before a note
local ZONE_GAP = 1800   -- one note per zone in this time
local LEVEL_RANGE = 5
local NAMES_MAX = 3     -- more people than this: "... and 2 more"
GH.ZONE_NOTE_RULES = { stay = STAY, gap = ZONE_GAP, range = LEVEL_RANGE, names = NAMES_MAX }
GH.zoneNoteStats = { notes = 0, people = 0 }

local here = {}         -- [name] = { at = GetTime() first seen in my zone, told = already named / was in my group }
local hereZone          -- the zone "here" is about
GH.zoneMatesHere = here

local function Reset(zone)
	wipe(here)
	hereZone = zone
end

-- The zone I'm in when it counts for this note, else nil.
function GH:ZoneNoteZone()
	local ok, inInst = pcall(IsInInstance)
	if not ok or U.IsSecret(inInst) or inInst then return nil end
	if UnitOnTaxi then
		local okT, taxi = pcall(UnitOnTaxi, "player")
		if okT and not U.IsSecret(taxi) and taxi then return nil end
	end
	local zone = self:LiveZone()
	if not zone or self.INSTANCE_BY_NAME[zone] or self:InCapital() then return nil end
	return zone
end

-- When each zone last gave a note (server time, saved so a /reload doesn't repeat it); old ones dropped.
local function LastNotes(gh)
	local c = gh.db.char
	local list = rawget(c, "zoneNotes")
	if type(list) ~= "table" then
		list = {}
		c.zoneNotes = list
	end
	local now = U.Now()
	for zone, at in pairs(list) do
		if type(at) ~= "number" or now - at >= ZONE_GAP or at > now + 60 then list[zone] = nil end
	end
	return list
end

local function Names(people)
	local shown = {}
	for i = 1, math.min(#people, NAMES_MAX) do
		local p = people[i]
		shown[i] = L.ZONE_NOTE_WHO:format(U.CleanText(U.ShortName(p.name), 40) or "?", p.level)
	end
	local more = #people - #shown
	if more > 0 then return L.ZONE_NOTE_MORE:format(table.concat(shown, ", "), more) end
	if #shown == 1 then return shown[1] end
	local last = table.remove(shown)
	return L.ZONE_NOTE_AND:format(table.concat(shown, ", "), last)
end

-- Every rebuild of the guild list (Roster.lua, about once a minute).
function GH:ZoneMatesCheck(roster)
	if not self.db.profile.zoneNote then
		if hereZone then Reset(nil) end
		return
	end
	local zone = self:ZoneNoteZone()
	if zone ~= hereZone then Reset(zone) end
	if not zone then return end
	local mine = UnitLevel("player")
	if type(mine) ~= "number" or U.IsSecret(mine) then return end

	local now = GetTime()
	for name in pairs(here) do
		local r = roster[name]
		if not (r and r.online and not U.IsSecret(r.zone) and r.zone == zone) then here[name] = nil end
	end
	local people = {}
	for name, r in pairs(roster) do
		if r.online and not U.IsSecret(r.zone) and r.zone == zone and not self:IsMyChar(name) then
			local h = here[name]
			if not h then
				h = { at = now }
				here[name] = h
			end
			if self.myGroup[name] then h.told = true end -- you know they're here, also after the group ends
			if not h.told and now - h.at >= STAY and type(r.level) == "number" and not U.IsSecret(r.level)
				and math.abs(r.level - mine) <= LEVEL_RANGE and not self:IsMuted(name) and not self:IsIgnored(name) then
				people[#people + 1] = { name = name, level = r.level }
			end
		end
	end
	if #people == 0 then return end
	local last = LastNotes(self)
	if last[zone] then return end
	last[zone] = U.Now()

	-- nearest level first, then by name
	table.sort(people, function(a, b)
		local da, db = math.abs(a.level - mine), math.abs(b.level - mine)
		if da ~= db then return da < db end
		return a.name < b.name
	end)
	for _, p in ipairs(people) do here[p.name].told = true end
	self.zoneNoteStats.notes = self.zoneNoteStats.notes + 1
	self.zoneNoteStats.people = self.zoneNoteStats.people + #people
	local one = #people == 1
	-- several people: no sender, so no Whisper button that would pick one of them for you
	self:QueueToast({
		kind = "zone", sender = one and people[1].name or nil, tab = "status", tall = true,
		title = L.ZONE_NOTE_TITLE,
		text = (one and L.ZONE_NOTE_ONE or L.ZONE_NOTE_MANY):format(Names(people), zone),
	})
end

-- A part of the status board (core: there for everyone; the setting turns the note on).
GH:RegisterFeature({
	key = "zone", core = true,
	defaults = { profile = { zoneNote = false } },
	selftest = function(api)
		api.Count()
		if type(GH.db.profile.zoneNote) ~= "boolean" then api.Problem("ZONE", "setting", "not on or off") end
		local n = 0
		for _ in pairs(here) do n = n + 1 end
		api.Info(("same-zone note on=%s counts=%s here=%d notes=%d people=%d"):format(GH.db.profile.zoneNote and "y" or "n",
			GH:ZoneNoteZone() and "y" or "n", n, GH.zoneNoteStats.notes, GH.zoneNoteStats.people))
	end,
})
