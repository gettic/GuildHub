-- Guild Hub: the addon object, start-up, timers and the /ghub command.
local ADDON_NAME, ns = ...
local L, U = ns.L, ns.Util

local GH = LibStub("AceAddon-3.0"):NewAddon("GuildHub",
	"AceEvent-3.0", "AceTimer-3.0", "AceConsole-3.0", "AceComm-3.0", "AceSerializer-3.0")
ns.GH = GH
_G.GuildHub = GH -- for /dump GuildHub and for other modules; holds no secrets

GH.VERSION  = (C_AddOns and C_AddOns.GetAddOnMetadata(ADDON_NAME, "Version")) or "0.0.0"
GH.PROTO    = 1          -- protocol number in every message; raise only for incompatible changes
GH.PREFIX   = "GuildHub" -- addon message prefix (max 16 characters)

GH.HEARTBEAT_SECONDS = 300   -- "I'm here" every 5 minutes
GH.ROSTER_SECONDS    = 60    -- ask the server for a fresh guild list
GH.PRUNE_DAYS        = 90    -- forget members not seen for this long

------------------------------------------------------------------------
-- Output (every line starts with "Guild Hub:" so nothing looks like a Blizzard message)
------------------------------------------------------------------------
function GH:Msg(text, ...)
	if select("#", ...) > 0 then text = text:format(...) end
	DEFAULT_CHAT_FRAME:AddMessage(L.PREFIX .. text)
end

function GH:Debug(text, ...)
	if not (self.db and self.db.profile.debug) then return end
	if select("#", ...) > 0 then text = text:format(...) end
	DEFAULT_CHAT_FRAME:AddMessage(L.DEBUG_PREFIX .. text)
end

-- Our key, the same form others see us as: "Name-Realm". On WoW Forever, UnitName gives only
-- "Mira" while the game (chat, guild list) uses "Mira Ashford", which GetUnitName(.., true) returns.
function GH:MyName()
	if not self.myName then
		local name = GetUnitName and GetUnitName("player", true)
		if type(name) ~= "string" or U.IsSecret(name) or name == "" then
			name = UnitName("player")
		end
		self.myName = U.FullName(name)
	end
	return self.myName
end

------------------------------------------------------------------------
-- Start-up
------------------------------------------------------------------------
function GH:OnInitialize()
	self:InitStore()      -- Store.lua
	self:InitOptions()    -- Options.lua
	self:RegisterChatCommand("ghub", "OnSlash")
end

function GH:OnEnable()
	self.loginAt = GetTime() -- 1.0.0-beta.1: no pop-up notes in the first minute (UI\Toasts.lua)
	self:InitComm()       -- Comm.lua
	self:InitRoster()     -- Roster.lua
	-- events go through the one dispatcher (Events.lua)
	self:On("core", "PLAYER_GUILD_UPDATE", function(...) GH:OnGuildChanged(...) end)
	self:On("core", "PLAYER_ENTERING_WORLD", function(...) GH:OnEnteringWorld(...) end)
	self:On("core", "PLAYER_LEVEL_UP", function(...) GH:OnLevelUp(...) end)
	self:On("core", "PLAYER_LOGOUT", function(...) GH:OnLogout(...) end)
	-- The message of the day only comes from this event (it arrives at login, before the
	-- history feature starts). Never ask with C_GuildInfo.GetMOTD: it is a restricted
	-- function and the game blocks it for addons (ADDON_ACTION_BLOCKED).
	self:On("core", "GUILD_MOTD", function(_, text)
		GH.lastMOTD = text
		if GH.recStarted and GH.SaveMOTD then GH:SaveMOTD(text) end
	end)

	self:CheckTrialAccount()
	self:NoteOwnChar()       -- Alts.lua: this character is one of yours (local only, never sent)
	self:InitMinimapButton() -- UI\MainFrame.lua
	self:InitInviteWatch()   -- UI\StatusTab.lua
	-- give the game a few seconds to load the guild before we talk
	self:ScheduleTimer("Startup", 5)
end

function GH:Startup()
	if not IsInGuild() then
		self:Debug("not in a guild yet, waiting")
		return
	end
	if self.started then return end
	self.started = true

	self:MigrateOwnKey()  -- Store.lua
	self:NoteOwnChar()    -- Alts.lua (now with the guild key)
	self:RequestRoster()
	self:Prune()
	-- repeating jobs on the one ticker (Events.lua)
	self:Every("core", "roster", self.ROSTER_SECONDS, function() GH:RequestRoster() end)
	self:Every("core", "heartbeat", self.HEARTBEAT_SECONDS, function() GH:SendHeartbeat() end)
	self:Every("core", "prune", 86400, function() GH:Prune() end)
	-- every feature that is on (Features.lua), in load order: Status.lua (activity checks, the
	-- 1-hour clear), Professions.lua (skills, scans, recipe lists, tooltip), Features\Recorders.lua
	self:EnableFeatures()

	-- HELLO goes out once the guild list has loaded (Roster.lua calls OnRosterReady),
	-- or after 15 s at the latest.
	self.helloPending = true
	self:ScheduleTimer(function() if GH.helloPending then GH:SendHello() end end, 15)
	-- the welcome card that asks (Features\Map.lua, UI\Card.lua): a little after start-up
	if self.ShowWelcome then self:ScheduleTimer(function() GH:ShowWelcome() end, self.WELCOME_DELAY or 10) end
end

function GH:OnRosterReady()
	if self.helloPending then
		self:SendHello()
	end
end

function GH:OnGuildChanged()
	self:NoteOwnChar() -- Alts.lua: the guild this character is in
	if IsInGuild() and not self.started then
		self:ScheduleTimer("Startup", 2)
	end
end

function GH:OnEnteringWorld(_, isLogin, isReload)
	if isLogin or isReload then return end
	-- Coming out of an instance without a sync yet: ask again (sync answers are skipped in instances).
	if self.started and not self.syncedThisSession and not IsInInstance() then
		self:SendHello()
	end
end

function GH:OnLevelUp()
	-- tell the guild a bit later (level is read after the event settles)
	self:ScheduleTimer("SendHeartbeat", 3)
end

function GH:OnLogout()
	local gdb = self:GetGuildDB()
	if gdb then gdb.lastOnline = U.Now() end
end

------------------------------------------------------------------------
-- /ghub
------------------------------------------------------------------------
function GH:OnSlash(input)
	local cmd, rest = (input or ""):lower():match("^%s*(%S*)%s*(.-)%s*$")
	local rawRest = (input or ""):match("^%s*%S*%s*(.-)%s*$") or "" -- 1.0.0-beta.2: case kept (notes, search)
	if cmd == "" then
		self:ToggleMainFrame()
	elseif cmd == "status" then
		self:PrintStatus()
	elseif cmd == "debug" then
		self.db.profile.debug = not self.db.profile.debug
		self:Msg(self.db.profile.debug and L.DEBUG_ON or L.DEBUG_OFF)
	elseif cmd == "test" and rest == "big" then
		self:SendBigTest()
	elseif cmd == "test" and rest == "activity" then
		self:TestActivity()
	elseif cmd == "test" and rest == "expire" then
		self:TestExpire()
	elseif cmd == "test" and rest == "ui" then
		self:TestUI() -- UI\MainFrame.lua
	elseif cmd == "test" and rest == "prof" then
		self:TestProf() -- Professions.lua
	elseif cmd == "test" and rest == "api" then
		self:TestApi() -- ApiTest.lua
	elseif cmd == "test" and rest == "map" then
		self:TestMap() -- UI\MapPins.lua
	elseif cmd == "pause" then
		self:TogglePauseAlerts() -- UI\Toasts.lua (1.0.0-beta.1)
	elseif cmd == "test" and rest == "toast" then
		self:TestToasts() -- UI\Toasts.lua: 5 local notes through the queue
	elseif cmd == "findme" then
		self:FindMe() -- Features\Map.lua (click only: a typed command or a macro the player presses)
	elseif cmd == "map" then
		-- 0.6.0-beta.3: the Map tab (UI\MapTab.lua); Status when the map feature is off
		if self.miniFrame and self.miniFrame:IsShown() then self.miniFrame:Hide() end
		local f = self:CreateMainFrame()
		self:ShowTab("map")
		f:Show()
	-- 1.0.0-beta.2 (Q2) shortcuts: the same paths as the window's own controls; nothing is posted
	elseif cmd == "prof" then
		self:OpenTabSearch("professions", rawRest)
	elseif cmd == "who" then
		self:OpenTabSearch("status", rawRest)
	elseif cmd == "lfg" then
		local first, after = rawRest:match("^(%S+)%s*(.-)$")
		local d = first and self:DungeonByShort(first)
		local note = d and after or rawRest
		if self:SlashLfg(d, note ~= "" and note or nil) then
			self:Msg(L.SLASH_LFG_SET, self:DungeonName((self:GetOwnStatus() or {}).d))
		end
	elseif cmd == "later" and self.SlashLater then
		self:SlashLater(rawRest) -- 1.1.3 LFG later (Features\Later.lua)
	elseif cmd == "clear" then
		self:ClearAllOwn()
		self:Msg(L.SLASH_CLEARED)
	elseif cmd == "test" and rest:match("^post") and self.TestPost then
		self:TestPost(rest:match("^post%s*(.*)$")) -- Features\Recruit.lua
	elseif cmd == "ad" and self.PostAd then
		self:PostAd(rest) -- Features\Recruit.lua (the recruitment macro)
	elseif cmd == "recruit" and self.RecruitCopy then
		self:RecruitCopy()
	elseif cmd == "selftest" then
		ns.SelfTest:Start(rest == "full" and "full" or "quick") -- SelfTest.lua
	elseif cmd == "options" or cmd == "config" or cmd == "settings" then
		self:OpenOptions()
	elseif cmd == "start" or cmd == "guide" then
		self:ShowGuide() -- UI\Guide.lua
	else
		self:Msg(L.HELP_HEADER)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_OPEN)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_START)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_STATUS)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_DEBUG)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_TEST)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_TEST2)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_TEST3)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_TEST4)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_TESTAPI)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_MAP)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_PROF)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_WHO)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_LFG)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_LATER)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_CLEAR)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_FINDME)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_PAUSE)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_TESTTOAST)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_TESTMAP)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_RECRUIT)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_AD)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_TESTPOST)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_SELFTEST)
		DEFAULT_CHAT_FRAME:AddMessage(L.HELP_OPTIONS)
	end
end

-- 1.0.0-beta.2 (Q2): open the full window on a tab and fill its search box (Status / Professions).
-- A switched-off tab falls back to Status (ShowTab); the text then goes nowhere.
function GH:OpenTabSearch(key, text)
	if self.miniFrame and self.miniFrame:IsShown() then self.miniFrame:Hide() end
	local f = self:CreateMainFrame()
	self:ShowTab(key)
	f:Show()
	if f.currentTab ~= key then return false end
	local tab = key == "status" and self.statusTab or (key == "professions" and self.profTab)
	if tab and tab.search then
		tab.search:SetText(U.CleanText(text or "", 40) or "")
		-- the search box's own OnTextChanged redraws too; drawn here as well so the list never lags
		if key == "status" then
			tab.offset, tab.toTop = 0, true
			self:DrawStatusTab()
		else
			if self.WantRecipeLists then self:WantRecipeLists() end
			if self.DrawProfessionsTab then self:DrawProfessionsTab(true) end
		end
		return true
	end
	return false
end

function GH:PrintStatus()
	if not IsInGuild() then return self:Msg(L.NOT_IN_GUILD) end
	local gdb = self:GetGuildDB()
	if not gdb or not self.rosterReady then return self:Msg(L.ROSTER_WAIT) end

	local now = U.Now()
	local list = {}
	for name, m in pairs(gdb.members) do
		if self.roster[name] and m.version then
			list[#list + 1] = name
		end
	end
	table.sort(list, function(a, b)
		local oa, ob = self:IsAddonUserOnline(a), self:IsAddonUserOnline(b)
		if oa ~= ob then return oa end
		return a < b
	end)

	local onlineWithAddon = 0
	for _, name in ipairs(list) do
		if self:IsAddonUserOnline(name) then onlineWithAddon = onlineWithAddon + 1 end
	end
	self:Msg(L.STATUS_HEADER, self.rosterOnline or 0, onlineWithAddon)

	local shown = 0
	for _, name in ipairs(list) do
		shown = shown + 1
		if shown > 40 then
			DEFAULT_CHAT_FRAME:AddMessage(L.STATUS_MORE:format(#list - 40))
			break
		end
		local m = gdb.members[name]
		local where = self:IsAddonUserOnline(name) and L.STATUS_ONLINE
			or L.STATUS_LASTSEEN:format(U.Ago(now - (m.lastSeen or 0)))
		DEFAULT_CHAT_FRAME:AddMessage(L.STATUS_LINE:format(
			U.ClassColored(name, m.class), m.version or "?", tostring(m.level or "?"), where))
	end
	if #list <= 1 then
		DEFAULT_CHAT_FRAME:AddMessage(L.STATUS_NONE)
	end
	local h = self.RecorderCounts and self:RecorderCounts()
	if h then
		DEFAULT_CHAT_FRAME:AddMessage(L.STATUS_HISTORY:format(h.first, h.hours, h.kills,
			self:BudgetSent(600, "guild"), self:BudgetSent(600, "whisper")))
	end
end
