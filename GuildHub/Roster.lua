-- Guild Hub: copy of the guild list (who is online, rank, level, class).
local _, ns = ...
local GH, U = ns.GH, ns.Util

GH.roster = {}        -- ["Name-Realm"] = { rankIndex, level, class, zone, online }
GH.rosterReady = false
GH.rosterOnline = 0

function GH:InitRoster()
	self:On("roster", "GUILD_ROSTER_UPDATE", function() GH:OnRosterUpdate() end)
end

function GH:RequestRoster()
	if IsInGuild() and C_GuildInfo and C_GuildInfo.GuildRoster then
		C_GuildInfo.GuildRoster()
	end
end

-- The event can fire many times in a row: rebuild at most once per 2 seconds.
function GH:OnRosterUpdate()
	if self.rosterTimer then return end
	self.rosterTimer = self:ScheduleTimer(function()
		GH.rosterTimer = nil
		GH:RebuildRoster()
	end, 2)
end

function GH:RebuildRoster()
	if not IsInGuild() then return end
	local num = GetNumGuildMembers()
	if not num or num == 0 then return end

	local roster, online = {}, 0
	local now = U.Now()
	local gdb = self:GetGuildDB()
	for i = 1, num do
		local name, rankName, rankIndex, level, _, zone, _, _, isOnline, status, class = GetGuildRosterInfo(i)
		name = U.FullName(name)
		-- 0.6.0-beta.3: a secret online flag is never tested (= offline)
		if U.IsSecret(isOnline) then isOnline = false end
		if name then
			roster[name] = {
				rankIndex = rankIndex, rankName = U.CleanText(rankName, 30), -- CleanText skips secret values
				level = level, class = class,
				zone = zone, online = isOnline and true or false,
				afk = not U.IsSecret(status) and status == 1, -- 0.6.0: a secret flag is never compared (= not AFK)
				idx = i, -- the guild list index (R6 last online; checked against the name before use)
			}
			if isOnline then
				online = online + 1
				local m = gdb and gdb.members[name]
				if m then m.lastSeen = now end
			end
		end
	end
	self.roster = roster
	self.rosterOnline = online
	if self.AltRosterCheck then self:AltRosterCheck(roster) end -- own characters seen online / left (Alts.lua)
	if self.ProfRosterCheck then self:ProfRosterCheck(roster) end -- players who left: professions deleted
	if self.LaterRosterCheck then self:LaterRosterCheck(roster) end -- 1.1.3: plans / joiners of players who left
	if self.QuestsRosterCheck then self:QuestsRosterCheck(roster) end -- 1.1.4: quest lists of players offline / gone
	if self.ZoneMatesCheck then self:ZoneMatesCheck(roster) end -- guildmates in your zone (Features\ZoneMates.lua)
	if self.FavouritesCheck then self:FavouritesCheck(roster) end -- a favourite logged in (Features\Favourites.lua)
	if self.RecordRoster then self:RecordRoster(roster) end         -- guild history (Features\Recorders.lua)
	if self.started then self:ApplyFeatures() end -- a guild switch counts only while its officer still is one
	if self.MapRosterCheck then self:MapRosterCheck() end -- offline players' map dots, zone counts
	if self.RecruitRosterCheck then self:RecruitRosterCheck(roster) end -- joins (Features\Recruit.lua)

	if not self.rosterReady then
		self.rosterReady = true
		self:Debug("guild list loaded: %d members, %d online", num, online)
		self:OnRosterReady()
	end
	self:RefreshBoard()
end

function GH:IsGuildMember(name)
	return self.roster[name] ~= nil
end

function GH:IsOnline(name)
	local r = self.roster[name]
	return r and r.online or false
end

function GH:IsGuildMaster(name)
	local r = self.roster[name]
	return r and r.rankIndex == 0 or false
end

-- Officer check for officer-only actions. Uses OUR copy of the roster, never what the sender claims.
function GH:IsOfficer(name)
	local r = self.roster[name]
	local gdb = self:GetGuildDB()
	if not r or not gdb then return false end
	return r.rankIndex <= (gdb.cfg.officerMaxRank or 1)
end

-- Guild rank names, for the options list (rankIndex 0 = Guild Master).
function GH:GetRankNames()
	local names = {}
	local n = GuildControlGetNumRanks and GuildControlGetNumRanks() or 0
	for i = 1, n do
		names[i - 1] = GuildControlGetRankName(i) or ("Rank " .. i)
	end
	return names
end
