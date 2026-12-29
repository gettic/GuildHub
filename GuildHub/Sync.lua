-- Guild Hub: login sync.
-- 1. A player who logs in sends HELLO (with the time they were last online).
-- 2. Everyone with Guild Hub makes the same sorted list of possible responders, so they
--    agree who answers: #1 after 1 s, #2 after 4 s, #3 after 10 s, #4 after 13 s.
--    The one who answers first sends SYNCING to the guild, and the others stay quiet.
--    Nobody after #4 ever answers, so there is no retry storm.
-- 3. The answer goes by WHISPER (not throttled outside instances), in batches.
--    No answers to players who are in an instance (whispers are throttled there);
--    they send HELLO again when they come out.
local _, ns = ...
local GH, U = ns.GH, ns.Util

local RESPONDER_DELAYS = { 1, 4, 10, 13 }
local BATCH_SIZE = 6 -- members per SYNC batch (records carry statuses since step 2)
local ACTIVE_SECONDS = 600 -- a Guild Hub user heard from in the last 10 minutes
local ONLINE_LIST_MAX = 40 -- names in a sync answer's "online with Guild Hub" list
local ONLINE_MAX_AGE = 660 -- seconds; same window as IsAddonUserOnline
local floor = math.floor

GH.syncSeen = {} -- [asker] = GetTime() when someone announced SYNCING for them

function GH:SendHello()
	self.helloPending = false
	local gdb = self:GetGuildDB()
	if not gdb then return end
	local info = self:SelfInfo()
	-- the catch-up starts where we last left off, and stays there until a sync really arrived (saved): a
	-- login inside a dungeon gets no answer, and lastOnline has moved on by the time we ask again
	gdb.syncFrom = gdb.syncFrom or gdb.lastOnline or 0
	info.since = gdb.syncFrom
	info.ct = gdb.cfg.direct and gdb.cfg.ts or 0 -- 1.1.4: the officer ranks we got from the Guild Master (Comm.lua)
	self:SendMsg("HELLO", info)
	self:ResendOwnCfg(nil, 0) -- we are the Guild Master: everyone online gets the officer ranks from us
	if self.AfterSelfInfo then self:AfterSelfInfo(info, true) end -- only its hash fitted: whole REC (1.0.1)
	if self.RecruitHelloSent then self:RecruitHelloSent() end -- ad posting waits for the guild's post times
	gdb.lastOnline = U.Now()
	-- tell the guild our status right away (if we have one)
	if self:HasStatusToShare() then self:SendStatus() end
	if self.LaterOnHello then self:LaterOnHello() end -- 1.1.3: our open plan (Features\Later.lua)
	if self.OffersOnHello then self:OffersOnHello() end -- our open offer (Features\Offers.lua)
	if self.LinksOnHello then self:LinksOnHello() end -- which characters are mine, if shared (Features\Links.lua)
	if self.QuestsOnHello then self:QuestsOnHello() end -- 1.1.4: our quest list (Features\Quests.lua)
end

-- Same list on every client: active Guild Hub users, online, not in an instance, not the asker.
function GH:ResponderList(asker)
	local list = {}
	local now = GetTime()
	local me = self:MyName()
	for name, u in pairs(self.addonUsers) do
		if name ~= asker then
			local ok
			if name == me then
				ok = not IsInInstance()
			else
				ok = self:IsOnline(name) and (now - (u.seen or 0)) < ACTIVE_SECONDS and not u.inst
			end
			if ok then list[#list + 1] = name end
		end
	end
	table.sort(list)
	return list
end

GH.handlers.HELLO = function(self, sender, data, distribution, isSelf)
	if isSelf or distribution ~= "GUILD" then return end
	self:ReadSelfInfo(sender, data)
	self:ResendOwnFeatOff(U.ValidTime(data.since) or 0)
	self:ResendOwnCfg(U.ValidTime(data.since) or 0, data.ct == 0 and 0 or U.ValidTime(data.ct))
	if self.BundleOnHello then self:BundleOnHello(sender) end -- whole REC: our HB is hash-only, or they are in our group (1.0.1)
	-- the recruiting text (online officers) and the last hour's ad post times (Features\Recruit.lua)
	if self.RecruitOnHello then self:RecruitOnHello(sender, data) end
	-- 1.1.3: our open plan once by whisper (max once per person per 5 min; Features\Later.lua)
	if self.LaterAnswerHello then self:LaterAnswerHello(sender, data) end
	if self.OffersAnswerHello then self:OffersAnswerHello(sender, data) end -- the same for our open offer
	if self.LinksAnswerHello then self:LinksAnswerHello(sender, data) end -- only if they missed it
	-- 1.1.4: our quest list once by whisper to a group member (max once per person per 5 min; Features\Quests.lua)
	if self.QuestsAnswerHello then self:QuestsAnswerHello(sender) end

	if data.inst == true then
		self:Debug("no sync for %s (they are in an instance)", U.ShortName(sender))
		return
	end

	local list = self:ResponderList(sender)
	local myRank
	for i, name in ipairs(list) do
		if name == self:MyName() then myRank = i break end
	end
	if not myRank or not RESPONDER_DELAYS[myRank] then return end

	local since = U.ValidTime(data.since) or 0
	local helloTime = GetTime()
	self:Debug("I am sync responder #%d for %s", myRank, U.ShortName(sender))
	self:ScheduleTimer(function()
		local seen = GH.syncSeen[sender]
		if myRank > 1 and seen and seen >= helloTime then
			GH:Debug("someone else is syncing %s, staying quiet", U.ShortName(sender))
			return
		end
		GH:AnswerSync(sender, since)
	end, RESPONDER_DELAYS[myRank])
end

GH.handlers.SYNCING = function(self, sender, data, distribution, isSelf)
	if distribution ~= "GUILD" then return end
	local asker = U.ValidName(data.n)
	if asker then self.syncSeen[asker] = GetTime() end
end

-- The part of an offline member's bundle worth relaying: role, attunement, lockouts (durability,
-- reagents, resistances and ticks are stale while they are away). nil if none of these.
local RELAY_FIELDS = { "ro", "at", "lk" }
local function RelayBundle(b)
	local r
	for _, k in ipairs(RELAY_FIELDS) do
		if b[k] ~= nil then r = r or {}; r[k] = b[k] end
	end
	return r
end
GH.RelayBundle = RelayBundle

function GH:AnswerSync(asker, since)
	local gdb = self:GetGuildDB()
	if not gdb or not self:IsOnline(asker) then return end
	if self:InLockdown() or IsInInstance() then return end
	local au = self.addonUsers[asker]
	if au and au.inst then return end -- they went into an instance meanwhile; they ask again later

	self:SendMsg("SYNCING", { n = asker })

	local now = U.Now()
	local cutoff = now - self.PRUNE_DAYS * 86400
	local names, newest, statuses = {}, {}, {}
	for name, m in pairs(gdb.members) do
		-- statuses only for members online now, whose preset/note is still within its own duration
		-- (1-8 h) or whose activity changed in the last hour
		local s = m.status
		local useful = type(s) == "table" and self:IsOnline(name)
			and (self:IsStatusFresh(s) or (s.a ~= nil and (now - (s.ts or 0)) < self.STATUS_TTL))
		local sts = useful and (s.ts or 0) or 0
		-- professions (step 3): summaries only; the lists are fetched later, when needed
		local pts = (self:FeatureOn("prof") and type(m.prof) == "table" and type(m.prof.ts) == "number") and m.prof.ts or 0
		if name ~= asker and (m.lastSeen or 0) >= cutoff and ((m.ts or 0) > since or sts > since or pts > since) then
			names[#names + 1] = name
			newest[name] = math.max(m.ts or 0, sts, pts)
			if sts > 0 then statuses[name] = self:StatusPayload(s) end
		end
	end
	-- newest first
	table.sort(names, function(a, b) return newest[a] > newest[b] end)

	-- the officer ranks: only the Guild Master's own copy counts (MergeCfg); ours is for Guild Hub before 1.1.4
	local cfg = ((gdb.cfg.ts or 0) > since and gdb.cfg.by) and self:CfgPayload() or nil
	local fo = (type(gdb.featOff) == "table" and (gdb.featOff.ts or 0) > since and gdb.featOff.by) and gdb.featOff or nil
	local on, oi = self:OnlineUsersFor(asker)
	local batches = math.max(1, math.ceil(#names / BATCH_SIZE))
	for b = 1, batches do
		local part = {}
		for i = (b - 1) * BATCH_SIZE + 1, math.min(b * BATCH_SIZE, #names) do
			local name = names[i]
			local m = gdb.members[name]
			part[name] = { ts = m.ts, class = m.class, level = m.level, version = m.version, lastSeen = m.lastSeen,
				status = statuses[name], -- older clients drop "status", "prof" and "b" (CleanRecord ignores unknown fields)
				prof = (self.ProfSyncPayload and self:FeatureOn("prof")) and self:ProfSyncPayload(name, m) or nil,
				-- 1.0.1: raid info only for members who are offline (online ones send their own: HB, or a
				-- whole REC to their group on HELLO), trimmed to the fields that stay true while away
				b = (type(m.b) == "table" and not self:IsOnline(name)) and RelayBundle(m.b) or nil }
		end
		self:SendMsg("SYNC", { b = b, of = batches, m = part, cfg = (b == 1) and cfg or nil,
			fo = (b == 1) and fo or nil,
			on = (b == 1) and on or nil, oi = (b == 1) and oi or nil }, asker, "BULK")
	end
	self:Debug("sync for %s: %d members in %d batches", U.ShortName(asker), #names, batches)
end

-- Who we hear as online with Guild Hub (ourselves too), for a player who just logged in:
-- on = { [name] = seconds since heard }, oi = { [name] = 1 } for those in an instance. Max 40 names.
function GH:OnlineUsersFor(asker)
	local on, oi, n = {}, nil, 0
	local now = GetTime()
	for name, u in pairs(self.addonUsers) do
		if n >= ONLINE_LIST_MAX then break end
		if name ~= asker and self:IsAddonUserOnline(name) then
			local isMe = name == self:MyName()
			on[name] = isMe and 0 or math.max(0, floor(now - (u.seen or now)))
			n = n + 1
			local inst
			if isMe then inst = IsInInstance() else inst = u.inst end
			if inst then
				oi = oi or {}
				oi[name] = 1
			end
		end
	end
	if n == 0 then return nil, nil end
	return on, oi
end

-- The sync answer's list of online Guild Hub users: marks them as Guild Hub users here
-- (display and responder list only; nothing is sent or done because of it).
function GH:ReadOnlineUsers(on, oi)
	if type(on) ~= "table" then return end
	if type(oi) ~= "table" then oi = {} end
	local now, me, n = GetTime(), self:MyName(), 0
	for name, age in pairs(on) do
		n = n + 1
		if n > ONLINE_LIST_MAX then break end
		name = U.ValidName(name)
		age = U.ValidNumber(age, 0, ONLINE_MAX_AGE)
		if name and age and name ~= me and self:IsGuildMember(name) and self:IsOnline(name) then
			local u = self.addonUsers[name]
			if not u then
				u = { inst = oi[name] == 1 or nil }
				self.addonUsers[name] = u
			end
			u.seen = math.max(u.seen or 0, now - age)
		end
	end
end

GH.handlers.SYNC = function(self, sender, data, distribution, isSelf)
	if isSelf or distribution ~= "WHISPER" then return end
	self:ReadOnlineUsers(data.on, data.oi)
	local count = 0
	if type(data.m) == "table" then
		for name, rec in pairs(data.m) do
			name = U.ValidName(name)
			if name and not self:IsGuildMember(name) then name = nil end
			local clean = name and self:CleanRecord(rec)
			if clean and self:MergeMember(name, clean) then count = count + 1 end
			if name and type(rec) == "table" and type(rec.status) == "table" then
				-- statuses from a sync never show notes
				self:MergeStatus(name, self:CleanStatus(rec.status))
			end
			if name and type(rec) == "table" and type(rec.prof) == "table" and self.MergeProf and self:FeatureOn("prof") then
				self:MergeProf(name, rec.prof, sender) -- summaries; lists come later from the sender
			end
			if name and type(rec) == "table" and type(rec.b) == "table" and name ~= self:MyName() then
				self:ReadBundle(name, rec.b, true, true) -- the bundle record (Features.lua), relayed
			end
		end
	end
	if data.cfg then self:MergeCfg(data.cfg, sender) end -- only when the Guild Master answers us themselves
	-- officers' guild feature switch: only from the officer who set it (a relayed copy could be
	-- forged); otherwise the officer's own FOFF brings it (they answer HELLO with it, Sync.lua)
	if data.fo then self:MergeFeatOff(data.fo, sender) end
	self.syncedThisSession = true
	local b, of = U.ValidNumber(data.b, 1, 1000), U.ValidNumber(data.of, 1, 1000)
	local gdb = self:GetGuildDB()
	if gdb and (not (b and of) or b >= of) then gdb.syncFrom = nil end -- the last batch: caught up
	self:RefreshBoard()
	if self.RefreshProfTab then self:RefreshProfTab() end
	self:Debug("sync batch %s/%s from %s: %d records updated", tostring(data.b), tostring(data.of),
		U.ShortName(sender), count)
end
