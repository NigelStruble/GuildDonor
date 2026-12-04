local _, ns = ...
local L, U = ns.L, ns.U
local Store = ns.Store

-- Reading the bank log. When the guild bank opens, each tab's log is asked
-- for in turn, then the money log, and each is read when the game says it
-- arrived (the game keeps only the newest lines of each, so reading often
-- is what keeps the history whole). While the bank stays open, a deposit or
-- withdrawal reads the current tab and the money log again.
--
-- Only an answer to our own request is read: a log the game has kept from
-- earlier says "2 hours ago" as of when it came, so its times would be off.

local Scan = {}
ns.Scan = Scan

local WAIT = 2.5 -- seconds for a log to arrive before moving on
local GAP = 0.3 -- between two requests
local CHANGE_DELAY = 3 -- after a deposit or withdrawal, before reading again
local REREAD = 300 -- while the bank stays open, read everything again this often
-- A log can come before the game has the names in it (Blizzard's own frame
-- shows "Unknown" for those). Then it is asked for again a little later.
local NAME_WAIT = 1.5
local NAME_TRIES = 3

local MONEY_TAB -- what QueryGuildBankLog takes for the money log

local queue = {}
local waitingFor -- the tab whose log we asked for
local waitTimer, changeTimer, rereadTicker
local found -- { [tab] = { lines } } new in this read, for the guild
local tries = {} -- [tab] = times its log came without every name
local open = false
Scan.reads = 0

local KINDS = { deposit = "d", withdraw = "w", move = "m" }
local MONEY_KINDS = {
	deposit = "d", withdraw = "w", repair = "r", withdrawForTab = "f", buyTab = "b",
	depositSummary = "s", buyRename = "n", refundRename = "u",
}

function Scan.IsOpen()
	return open
end

local UNKNOWN = ns.Store.UNKNOWN

local function ReadItems(tab, now)
	local lines, nameless = {}, 0
	for i = 1, GetNumGuildBankTransactions(tab) or 0 do
		local kind, name, link, count, tab1, tab2, years, months, days, hours = GetGuildBankTransaction(tab, i)
		local id = U.ParseItem(link)
		if id and KINDS[kind] then
			local lo, hi = U.LogInterval(now, years, months, days, hours)
			if not name or name == "" then
				name, nameless = UNKNOWN, nameless + 1
			end
			lines[#lines + 1] = {
				k = KINDS[kind], n = name, i = id, c = count or 1,
				x = kind == "move" and ((tab1 or 0) * 10 + (tab2 or 0)) or nil, lo = lo, hi = hi,
			}
			local _, quality = U.ParseItem(link)
			if quality and not ns.db.items[id] then
				ns.db.items[id] = { q = quality }
			end
		end
	end
	return lines, nameless
end

local function ReadMoney(now)
	local lines, nameless = {}, 0
	for i = 1, GetNumGuildBankMoneyTransactions() or 0 do
		local kind, name, amount, years, months, days, hours = GetGuildBankMoneyTransaction(i)
		local lo, hi = U.LogInterval(now, years, months, days, hours)
		if not name or name == "" then
			name = UNKNOWN
			if kind ~= "depositSummary" then -- (a guild perk's, with no name)
				nameless = nameless + 1
			end
		end
		lines[#lines + 1] = { k = MONEY_KINDS[kind] or "o", n = name, c = amount or 0, lo = lo, hi = hi }
	end
	return lines, nameless
end

local function Finish()
	local byTab = found
	found = nil
	if not byTab then
		return
	end
	local count, gained, spent = 0, 0, 0
	local g = ns.guild
	local st = ns.Officer.Settings(g)
	-- Only what you just did counts for the message, not old lines read for
	-- the first time: points gained by your deposits, spent on withdrawals.
	local recent = U.Now() - 2 * U.HOUR
	for tab, lines in pairs(byTab) do
		count = count + #lines
		for _, e in ipairs(lines) do
			if e.hi >= recent and ns.Roster.IsMe(U.NameKey(e.n)) then
				local points = ns.Stats.EventPoints(g, e, tab, st) or 0
				if points > 0 then
					gained = gained + points
				else
					spent = spent - points
				end
			end
		end
	end
	if count == 0 then
		return
	end
	ns.Debug("read %d new log lines", count)
	ns.Sync.Announce(byTab)
	ns.Fire("SCANNED", g, count, gained - spent, gained, spent)
end

local function Next()
	waitingFor = table.remove(queue, 1)
	if not waitingFor then
		Finish()
		return
	end
	QueryGuildBankLog(waitingFor)
	if waitTimer then
		waitTimer:Cancel()
	end
	waitTimer = C_Timer.NewTimer(WAIT, function()
		-- No answer: skip this one rather than read an old copy.
		waitTimer = nil
		ns.Debug("no answer for log %s", tostring(waitingFor))
		waitingFor = nil
		Next()
	end)
end

local function Read()
	local tab = waitingFor
	waitingFor = nil
	if waitTimer then
		waitTimer:Cancel()
		waitTimer = nil
	end
	local g = ns.guild
	if g and tab then
		local now = U.Now()
		local lines, nameless, stored
		if tab == MONEY_TAB then
			stored = Store.MONEY
			lines, nameless = ReadMoney(now)
		else
			stored = tab
			lines, nameless = ReadItems(tab, now)
		end
		if nameless > 0 and (tries[tab] or 0) < NAME_TRIES then
			-- Ask again once the game has had time to look the names up.
			tries[tab] = (tries[tab] or 0) + 1
			ns.Debug("log %s came with %d lines without a name", tostring(tab), nameless)
			table.insert(queue, 1, tab)
			C_Timer.After(NAME_WAIT, Next)
			return
		end
		-- (Still without some names: those lines keep "?" and get the name
		-- from a later read.)
		tries[tab] = nil
		Scan.reads = Scan.reads + 1
		local added = Store.Merge(g, stored, lines, true)
		if #added > 0 then
			found = found or {}
			local list = found[stored] or {}
			found[stored] = list
			for _, e in ipairs(added) do
				list[#list + 1] = e
			end
		end
	end
	C_Timer.After(GAP, Next)
end

-- GUILDBANKLOG_UPDATE
function Scan.LogUpdated()
	if waitingFor then
		Read()
	end
end

local function Queue(tabs)
	if not ns.guild then
		return
	end
	local busy = waitingFor ~= nil or #queue > 0
	for _, tab in ipairs(tabs) do
		local already = false
		for _, queued in ipairs(queue) do
			if queued == tab then
				already = true
			end
		end
		if not already and tab ~= waitingFor then
			queue[#queue + 1] = tab
		end
	end
	if not busy then
		Next()
	end
end

-- Every tab the player may see, then the money log.
function Scan.All()
	MONEY_TAB = (MAX_GUILDBANK_TABS or Store.MAX_TABS) + 1
	local tabs = {}
	for tab = 1, GetNumGuildBankTabs() or 0 do
		local _, _, viewable = GetGuildBankTabInfo(tab)
		if viewable then
			tabs[#tabs + 1] = tab
		end
	end
	tabs[#tabs + 1] = MONEY_TAB
	Queue(tabs)
end

function Scan.Opened()
	if open then
		return
	end
	open = true
	ns.Store.Guild()
	ns.Fire("BANK_OPENED")
	-- Give the bank a moment to load its tabs.
	C_Timer.After(1, function()
		if open then
			Scan.All()
			ns.Bank.Opened()
		end
	end)
	if rereadTicker then
		rereadTicker:Cancel()
	end
	rereadTicker = C_Timer.NewTicker(REREAD, function()
		if open then
			Scan.All()
			ns.Bank.ReadAll()
		end
	end)
end

function Scan.Closed()
	open = false
	ns.Bank.Closed()
	if rereadTicker then
		rereadTicker:Cancel()
		rereadTicker = nil
	end
	if changeTimer then
		changeTimer:Cancel()
		changeTimer = nil
	end
	-- What has been read so far still goes out.
	if not waitingFor then
		queue = {}
		Finish()
	end
	queue = {}
	tries = {}
	ns.Fire("BANK_CLOSED")
end

-- GUILDBANKBAGSLOTS_CHANGED, GUILDBANK_UPDATE_MONEY: someone put something
-- in or took it out.
function Scan.Changed()
	if not open then
		return
	end
	if changeTimer then
		changeTimer:Cancel()
	end
	changeTimer = C_Timer.NewTimer(CHANGE_DELAY, function()
		changeTimer = nil
		if open then
			MONEY_TAB = (MAX_GUILDBANK_TABS or Store.MAX_TABS) + 1
			local current = GetCurrentGuildBankTab and GetCurrentGuildBankTab()
			local tabs = {}
			if current and current >= 1 and current <= (GetNumGuildBankTabs() or 0) then
				tabs[1] = current
			end
			tabs[#tabs + 1] = MONEY_TAB
			Queue(tabs)
		end
	end)
end
