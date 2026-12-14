-- Guild Hub: N1 name mention note (1.0.3 X6, plans\next-batch-3-1.0.x; tos-check.md N1).
-- A guild chat (or, for officers, officer chat) line that has your name or one of your own characters'
-- names as a whole word gives a small note "Bob mentioned you in guild chat" through the note queue
-- (UI\Toasts.lua: budget, quiet rules, mute). Events only (no chat frame hooks); a secret text or sender is
-- skipped and counted; nothing in an instance or lockdown; it never replies. Setting: Status board >
-- "Note when my name is mentioned" (profile.mentionNote, on).
local _, ns = ...
local GH, L, U = ns.GH, ns.L, ns.Util

local SAME_SENDER_GAP = 60 -- at most one note per sender per minute (the note budget limits the rest)
GH.mentionStats = { seen = 0, secret = 0, skipped = 0, hits = 0 }
local lastFrom = {}

local function IsLetter(byte)
	return byte and ((byte >= 65 and byte <= 90) or (byte >= 97 and byte <= 122) or byte >= 128 or (byte >= 48 and byte <= 57))
end

-- Does the text have the word (case-insensitive, whole word: "Kael" never matches "Kaelith")?
function GH.MentionHas(text, word)
	if type(text) ~= "string" or type(word) ~= "string" or #word < 3 then return false end
	local t, w = text:lower(), word:lower()
	local from = 1
	while true do
		local a, b = t:find(w, from, true)
		if not a then return false end
		if not IsLetter(t:byte(a - 1)) and not IsLetter(t:byte(b + 1)) then return true end
		from = a + 1
	end
end

-- The words that count as "me": each own character's name ("Mira Ashford" and "Mira").
function GH:MentionWords()
	local words, seen = {}, {}
	local function Add(w)
		if type(w) == "string" and #w >= 3 and not seen[w:lower()] then seen[w:lower()] = true; words[#words + 1] = w end
	end
	local chars = self.OwnChars and self:OwnChars() or {}
	local list = { self:MyName() }
	for k, v in pairs(chars) do list[#list + 1] = type(k) == "string" and k or v end
	for _, name in ipairs(list) do
		if type(name) == "string" then
			local short = U.ShortName(name)
			Add(short)
			Add(short:match("^(%S+)"))
		end
	end
	return words
end

local function InInstance()
	local ok, i = pcall(IsInInstance)
	return ok and not U.IsSecret(i) and i and true or false
end

-- CHAT_MSG_GUILD / CHAT_MSG_OFFICER (text, author, ...)
function GH:OnMentionChat(event, text, author)
	if self.db.profile.mentionNote == false then return end
	local st = self.mentionStats
	if U.IsSecret(text) or U.IsSecret(author) then st.secret = st.secret + 1 return end
	if type(text) ~= "string" or type(author) ~= "string" then return end
	if InInstance() or self:InLockdown() then st.skipped = st.skipped + 1 return end
	local officer = event == "CHAT_MSG_OFFICER"
	if officer and not (self.rosterReady and self:IsOfficer(self:MyName())) then return end
	st.seen = st.seen + 1
	local from = U.FullName(author)
	if not from or from == self:MyName() or (self.IsMyChar and self:IsMyChar(from)) then return end -- own lines never
	local hit = false
	for _, w in ipairs(self:MentionWords()) do
		if GH.MentionHas(text, w) then hit = true break end
	end
	if not hit then return end
	local now = GetTime()
	if now - (lastFrom[from] or -1000) < SAME_SENDER_GAP then return end
	lastFrom[from] = now
	st.hits = st.hits + 1
	local short = U.CleanText(U.ShortName(from), 40) or "?"
	self:QueueToast({
		kind = "mention", sender = from, tab = "status", tall = true,
		title = officer and L.MENTION_TITLE_OFFICER or L.MENTION_TITLE_GUILD,
		text = (officer and L.MENTION_TEXT_OFFICER or L.MENTION_TEXT_GUILD):format(short),
	})
end

function GH:MentionStart()
	self:On("mention", "CHAT_MSG_GUILD", function(_, ...) GH:OnMentionChat("CHAT_MSG_GUILD", ...) end)
	self:On("mention", "CHAT_MSG_OFFICER", function(_, ...) GH:OnMentionChat("CHAT_MSG_OFFICER", ...) end)
end

-- A part of the status board (core: on for everyone; the setting turns the note off).
GH:RegisterFeature({
	key = "mention", core = true,
	defaults = { profile = { mentionNote = true } },
	enable = function() GH:MentionStart() end,
	selftest = function(api)
		api.Count()
		if GH:EventCount("mention") ~= 2 then api.Problem("MENTION", "events", "not listening to guild / officer chat") end
		local st = GH.mentionStats
		api.Info(("mention on=%s seen=%d secret=%d skipped=%d hits=%d words=%d"):format(
			GH.db.profile.mentionNote == false and "n" or "y", st.seen, st.secret, st.skipped, st.hits, #GH:MentionWords()))
	end,
})
