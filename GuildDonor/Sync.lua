local _, ns = ...
local L, U = ns.L, ns.U
local Store = ns.Store

-- Keeping guild mates' histories the same.
--
-- Messages (all to the guild channel, so everyone listening learns from
-- every answer):
--   H  hello: protocol, node, event count and hash, officer record count
--      and hash, officer flag, held record count and hash. Sent after login,
--      every 15 minutes, and a little after a sync round changed something.
--   S  summary, for one node: the sender's count and hash per day. Sent to
--      a hello whose totals differ from ours; one client answers for all
--      that would say the same.
--   R  request, for one node: days whose history the asker wants.
--   E  history: log lines, per tab, in each tab's order. Days asked for, or
--      lines just read from the bank.
--   O  officer records: new ones, or (from officers only) all of them when
--      a hello shows a different set.
--   P  held records (Held.lua): new ones; all of them from an officer, or
--      their own from anyone else, when a hello shows a different set.
--   V, B, Q  what is in the guild bank (Bank.lua).
-- A summary's receiver compares day by day: days where it holds more go
-- out as E, days where the other side holds more are asked for with R.
-- Merging lines learned twice is harmless, so lost or doubled messages only
-- cost time.

local Sy = {}
ns.Sync = Sy

Sy.PROTO = 1
local HELLO_EVERY = 900
local HELLO_JITTER = 120
local ANSWER_GAP = 60 -- answer one node's hello at most this often
local HELD_ANSWER_GAP = 30 -- say hello in answer to a different set of held records at most this often
local DAY_GAP = 30 -- send one day's history at most this often
local SETTLE_TIME = 1800 -- don't trade the same day with the same node twice in this long
-- A day goes out as one message (Comm cuts it into parts): merged in
-- pieces, two neighbouring lines from different pieces could both pair with
-- the same stored look-alike.
local EVENTS_PER_MESSAGE = 3000
local RECORDS_PER_MESSAGE = 12
local DEFAULT_WIDTH = U.HOUR + 2 * U.SLACK

local pairs, ipairs, tonumber, tostring, type = pairs, ipairs, tonumber, tostring, type
local concat, sort = table.concat, table.sort
local To36, From36 = U.To36, U.From36

local peers = {} -- [node] = { name, seen, n, h, on, oh, officer }
Sy.peers = peers
local answered = {} -- [node] = GetTime() of our last answer
local summaryTimers = {} -- [target node] = { timer, n, h }
local officerTimer
local sentDay = {} -- [day] = GetTime()
local settled = {} -- [node .. "|" .. day] = { pair, at }
local started = false
local lastHello = -math.huge
local soonTimer
local newerSeen = false
local outgoing = {} -- new officer records waiting to go out
local outgoingTimer
local heldOutgoing = {} -- new held records waiting to go out
local heldOutgoingTimer
local heldTimer -- sending our held records to a hello that differs
local heldSettled = {} -- [node] = { pair, at }: held records last sent for this pair of sets
local heldAnswered = {} -- [node] = { pair, at }: hello last said in answer for this pair of sets

local function Enabled()
	return ns.db and ns.db.options.sync and ns.guild ~= nil and IsInGuild()
end
Sy.Enabled = Enabled

local function Random(a, b)
	return a + math.random() * (b - a)
end

local function After(delay, func)
	return C_Timer.NewTimer(delay, func)
end

function Sy.OfficerDigest(g)
	local n, h = 0, 0
	for id in pairs(g.officer) do
		n = n + 1
		h = (h + U.Hash(id)) % U.MOD
	end
	return n, h
end

function Sy.HeldDigest(g)
	local n, h = 0, 0
	for id in pairs(g.held or {}) do
		n = n + 1
		h = (h + U.Hash(id)) % U.MOD
	end
	return n, h
end

--------------------------------------------------------------------------------
-- Encoding
--------------------------------------------------------------------------------

-- Log lines as E messages: "E<names>|<tab>:<line>,<line>|<tab>:...". A line
-- is "<kind><name index>.<item>.<count>.<move>.<latest time>.<window>", in
-- base 36; the latest time is absolute for a tab's first line and relative
-- to the line before after that, and the window is left out when it is the
-- usual hour.
function Sy.EncodeEvents(byTab)
	local messages = {}
	local names, nameIndex, segments, count = {}, {}, {}, 0
	local function Flush()
		if count > 0 then
			messages[#messages + 1] = "E" .. concat(names, ",") .. "|" .. concat(segments, "|")
		end
		names, nameIndex, segments, count = {}, {}, {}, 0
	end
	local tabs = {}
	for tab in pairs(byTab) do
		tabs[#tabs + 1] = tab
	end
	sort(tabs)
	for _, tab in ipairs(tabs) do
		local lines, prevHi = {}, nil
		local function EndSegment()
			if #lines > 0 then
				segments[#segments + 1] = To36(tab) .. ":" .. concat(lines, ",")
			end
			lines, prevHi = {}, nil
		end
		for _, e in ipairs(byTab[tab]) do
			if count >= EVENTS_PER_MESSAGE then
				EndSegment()
				Flush()
			end
			local ni = nameIndex[e.n]
			if not ni then
				names[#names + 1] = U.Esc(e.n)
				ni = #names
				nameIndex[e.n] = ni
			end
			local width = e.hi - e.lo
			lines[#lines + 1] = e.k .. To36(ni) .. "." .. (e.i and To36(e.i) or "") .. "." .. To36(e.c) .. "."
				.. (e.x and To36(e.x) or "") .. "." .. To36(prevHi and e.hi - prevHi or e.hi) .. "."
				.. (width == DEFAULT_WIDTH and "" or To36(width))
			prevHi = e.hi
			count = count + 1
		end
		EndSegment()
	end
	Flush()
	return messages
end

function Sy.DecodeEvents(body)
	local sections = U.Split(body, "|")
	local names = {}
	for i, name in ipairs(U.Split(sections[1], ",")) do
		names[i] = U.Unesc(name)
	end
	local byTab = {}
	for s = 2, #sections do
		local tabText, linesText = sections[s]:match("^([^:]+):(.*)$")
		local tab = From36(tabText)
		if tab and tab >= 0 and tab <= Store.MAX_TABS then
			local list = byTab[tab] or {}
			byTab[tab] = list
			local prevHi
			for _, line in ipairs(U.Split(linesText, ",")) do
				local f = U.Split(line, ".")
				if #f == 6 and #f[1] >= 2 then
					local e = {
						k = f[1]:sub(1, 1), n = names[From36(f[1]:sub(2)) or 0],
						i = From36(f[2]), c = From36(f[3]), x = From36(f[4]),
					}
					local hi = From36(f[5])
					if hi and prevHi then
						hi = prevHi + hi
					end
					prevHi = hi
					local width = f[6] == "" and DEFAULT_WIDTH or From36(f[6])
					if hi and width then
						e.hi, e.lo = hi, hi - width
					end
					if Store.Valid(e) and (tab == Store.MONEY) == (e.i == nil) then
						list[#list + 1] = e
					end
				end
			end
		end
	end
	return byTab
end

-- Officer and held records as "key=value~key=value"; numbers are written
-- "#<number>".
function Sy.EncodeRecord(rec)
	local parts = {}
	for key, value in pairs(rec) do
		if type(key) == "string" and key:match("^%a+$") then
			if type(value) == "number" then
				parts[#parts + 1] = key .. "=#" .. tostring(value)
			elseif type(value) == "string" then
				parts[#parts + 1] = key .. "=" .. U.Esc(value)
			end
		end
	end
	sort(parts)
	return concat(parts, "~")
end

function Sy.DecodeRecord(text, Valid)
	local rec = {}
	for _, pair in ipairs(U.Split(text, "~")) do
		local key, value = pair:match("^(%a+)=(.*)$")
		if key then
			if value:sub(1, 1) == "#" then
				rec[key] = tonumber(value:sub(2))
			else
				rec[key] = U.Unesc(value)
			end
		end
	end
	if (Valid or ns.Officer.Valid)(rec) then
		return rec
	end
end

--------------------------------------------------------------------------------
-- Sending
--------------------------------------------------------------------------------

function Sy.Hello()
	if not Enabled() then
		return
	end
	local g = ns.guild
	local d = Store.Digest(g)
	local on, oh = Sy.OfficerDigest(g)
	local hn, hh = Sy.HeldDigest(g)
	lastHello = GetTime()
	ns.Comm.Send(("H%d,%s,%s,%s,%s,%s,%d,%s,%s"):format(Sy.PROTO, Store.Node(), To36(d.n), To36(d.h), To36(on),
		To36(oh), ns.Officer.PlayerIsOfficer(g) and 1 or 0, To36(hn), To36(hh)))
	ns.Bank.SendStamps()
end

-- A hello in answer to one whose held records differ from ours: a guild
-- mate sends their own held records once they see ours differ, and the one
-- whose hello this answers may have just logged in with records we lack.
local answerTimer
function Sy.AnswerHello()
	if answerTimer or GetTime() - lastHello < HELD_ANSWER_GAP then
		return
	end
	answerTimer = After(Random(1, 4), function()
		answerTimer = nil
		Sy.Hello()
	end)
end

-- A hello a little later, once a sync round has settled, so whoever still
-- differs gets to compare again.
function Sy.SoonHello()
	if soonTimer then
		soonTimer:Cancel()
	end
	local wait = math.max(45, 120 - (GetTime() - lastHello))
	soonTimer = After(wait, function()
		soonTimer = nil
		Sy.Hello()
	end)
end

function Sy.SendSummary(target)
	local g = ns.guild
	if not Enabled() then
		return
	end
	local d = Store.Digest(g)
	local days = {}
	for day in pairs(d.days) do
		days[#days + 1] = day
	end
	sort(days, function(a, b) return a > b end)
	local parts = { ("S%s,%s,%s,%s"):format(target, Store.Node(), To36(d.n), To36(d.h)) }
	for _, day in ipairs(days) do
		local b = d.days[day]
		parts[#parts + 1] = To36(day) .. ":" .. To36(b.n) .. ":" .. To36(b.h)
	end
	ns.Comm.Send(concat(parts, ";"))
end

function Sy.ScheduleSummary(target)
	if summaryTimers[target] then
		return
	end
	local d = Store.Digest(ns.guild)
	local entry = { n = d.n, h = d.h }
	entry.timer = After(Random(1, 4), function()
		summaryTimers[target] = nil
		Sy.SendSummary(target)
	end)
	summaryTimers[target] = entry
end

-- Broadcasts lines (byTab = { [tab] = { line, ... } }).
function Sy.SendEvents(byTab)
	if not Enabled() then
		return
	end
	for _, message in ipairs(Sy.EncodeEvents(byTab)) do
		ns.Comm.Send(message, true)
	end
end

function Sy.SendDay(day)
	local now = GetTime()
	if sentDay[day] and now - sentDay[day] < DAY_GAP then
		return
	end
	sentDay[day] = now
	Sy.SendEvents(Store.DayEvents(ns.guild, day))
end

-- Lines just read from the bank, for everyone online.
function Sy.Announce(byTab)
	Sy.SendEvents(byTab)
end

-- mode: 0 new records, 1 all of them (officers), 2 the sender's own (held
-- records only).
local function SendRecords(records, mode, held)
	local g = ns.guild
	local on, oh = (held and Sy.HeldDigest or Sy.OfficerDigest)(g)
	local head = (held and "P" or "O") .. To36(on) .. "," .. To36(oh) .. "," .. (mode or 0) .. ","
	for first = 1, #records, RECORDS_PER_MESSAGE do
		local encoded = {}
		for i = first, math.min(#records, first + RECORDS_PER_MESSAGE - 1) do
			encoded[#encoded + 1] = Sy.EncodeRecord(records[i])
		end
		local last = first + RECORDS_PER_MESSAGE > #records
		ns.Comm.Send(head .. (last and 1 or 0) .. "|" .. concat(encoded, ";"), (mode or 0) ~= 0)
	end
end

function Sy.SendOfficerAll()
	if not Enabled() or not ns.Officer.PlayerIsOfficer(ns.guild) then
		return
	end
	local records = {}
	for _, rec in pairs(ns.guild.officer) do
		records[#records + 1] = rec
	end
	if #records == 0 then
		return
	end
	sort(records, function(a, b) return a.id < b.id end)
	SendRecords(records, 1)
end

function Sy.ScheduleOfficerAll()
	if officerTimer then
		return
	end
	officerTimer = After(Random(2, 6), function()
		officerTimer = nil
		Sy.SendOfficerAll()
	end)
end

ns.On("OFFICER_ADDED", function(g, rec)
	if g ~= ns.guild then
		return
	end
	outgoing[#outgoing + 1] = rec
	if not outgoingTimer then
		outgoingTimer = After(0.5, function()
			outgoingTimer = nil
			local records = outgoing
			outgoing = {}
			if Enabled() then
				SendRecords(records, 0)
			end
		end)
	end
end)

-- Held records: an officer sends all of them, anyone else their own (a
-- guild mate takes records only from their author or an officer).
function Sy.SendHeldAll()
	local g = ns.guild
	if not Enabled() then
		return
	end
	local officer = ns.Officer.PlayerIsOfficer(g)
	local me = ns.Held.Me(g)
	local records = {}
	for _, rec in pairs(g.held) do
		if officer or ns.Held.Canon(g, rec.a) == me then
			records[#records + 1] = rec
		end
	end
	if #records == 0 then
		return
	end
	sort(records, function(a, b) return a.id < b.id end)
	SendRecords(records, officer and 1 or 2, true)
end

-- A hello (or a full set) shows a different set of held records: ours go
-- out a little later, unless the same two sets were already settled.
function Sy.ScheduleHeld(node, theirs)
	local g = ns.guild
	local mine = ("%d:%d"):format(Sy.HeldDigest(g))
	local pair = theirs .. "|" .. mine
	local before = heldSettled[node]
	local now = GetTime()
	if before and before.pair == pair and now - before.at < SETTLE_TIME then
		return
	end
	heldSettled[node] = { pair = pair, at = now }
	if heldTimer then
		return
	end
	heldTimer = After(Random(2, 6), function()
		heldTimer = nil
		Sy.SendHeldAll()
	end)
end

ns.On("HELD_ADDED", function(g, rec)
	if g ~= ns.guild then
		return
	end
	heldOutgoing[#heldOutgoing + 1] = rec
	if not heldOutgoingTimer then
		heldOutgoingTimer = After(0.5, function()
			heldOutgoingTimer = nil
			local records = heldOutgoing
			heldOutgoing = {}
			if Enabled() then
				SendRecords(records, 0, true)
			end
		end)
	end
end)

--------------------------------------------------------------------------------
-- Receiving
--------------------------------------------------------------------------------

local handlers = {}
Sy.handlers = handlers -- (Bank.lua adds its own)

function handlers.H(body, sender)
	local f = U.Split(body, ",")
	local proto, node = tonumber(f[1]), f[2]
	if not proto or not node or node == "" or node == Store.Node() then
		return
	end
	if proto > Sy.PROTO and not newerSeen then
		newerSeen = true
		U.Print(L["A guild mate has a newer version of Guild Donor. Update yours to keep sharing records."])
	end
	if proto ~= Sy.PROTO then
		return
	end
	local n, h, on, oh = From36(f[3]), From36(f[4]), From36(f[5]), From36(f[6])
	if not (n and h and on and oh) then
		return
	end
	peers[node] = { name = sender, seen = U.Now(), n = n, h = h, on = on, oh = oh, officer = f[7] == "1" }
	local g = ns.guild
	local d = Store.Digest(g)
	if n ~= d.n or h ~= d.h then
		local now = GetTime()
		if not answered[node] or now - answered[node] >= ANSWER_GAP then
			answered[node] = now
			Sy.ScheduleSummary(node)
		end
	end
	local myOn, myOh = Sy.OfficerDigest(g)
	if (on ~= myOn or oh ~= myOh) and ns.Officer.PlayerIsOfficer(g) and myOn > 0 then
		Sy.ScheduleOfficerAll()
	end
	-- (Older versions keep no held records and leave these out.)
	local hn, hh = From36(f[8]), From36(f[9])
	if hn and hh then
		local myHn, myHh = Sy.HeldDigest(g)
		if hn ~= myHn or hh ~= myHh then
			if myHn > 0 then
				Sy.ScheduleHeld(node, hn .. ":" .. hh)
			end
			-- They hold records: our hello lets them see we differ and send
			-- theirs (once per pair of sets, as some may be records they
			-- can't pass on).
			local pair = hn .. ":" .. hh .. "|" .. myHn .. ":" .. myHh
			local before = heldAnswered[node]
			local now = GetTime()
			if hn > 0 and not (before and before.pair == pair and now - before.at < SETTLE_TIME) then
				heldAnswered[node] = { pair = pair, at = now }
				Sy.AnswerHello()
			end
		end
	end
	ns.Fire("PEERS")
end

function handlers.S(body, sender)
	local entries = U.Split(body, ";")
	local head = U.Split(entries[1], ",")
	local target, from, n, h = head[1], head[2], From36(head[3]), From36(head[4])
	if not from or from == Store.Node() then
		return
	end
	if target ~= Store.Node() then
		-- Someone answered that node with what we would have said.
		local mine = summaryTimers[target]
		if mine and mine.n == n and mine.h == h then
			mine.timer:Cancel()
			summaryTimers[target] = nil
		end
		return
	end
	local g = ns.guild
	local d = Store.Digest(g)
	local theirs = {}
	for i = 2, #entries do
		local f = U.Split(entries[i], ":")
		local day, dn, dh = From36(f[1]), From36(f[2]), From36(f[3])
		if day and dn and dh then
			theirs[day] = { n = dn, h = dh }
		end
	end
	local want, give = {}, {}
	local now = GetTime()
	local function Consider(day)
		local a, b = d.days[day], theirs[day]
		if a and b and a.n == b.n and a.h == b.h then
			return
		end
		local pair = (a and a.h or 0) .. ":" .. (b and b.h or 0)
		local key = from .. "|" .. day
		local before = settled[key]
		if before and before.pair == pair and now - before.at < SETTLE_TIME then
			return
		end
		settled[key] = { pair = pair, at = now }
		-- Both ways whenever both hold the day: a line can be filed under
		-- the day before on one client and the day after on another, so
		-- holding more lines on a day doesn't mean holding all of its lines.
		if a then
			give[#give + 1] = day
		end
		if b then
			want[#want + 1] = day
		end
	end
	for day in pairs(d.days) do
		Consider(day)
	end
	for day in pairs(theirs) do
		if not d.days[day] then
			Consider(day)
		end
	end
	local newest = function(a, b) return a > b end
	sort(want, newest)
	sort(give, newest)
	if #want > 0 then
		local parts = { "R" .. from .. "," .. Store.Node() }
		for _, day in ipairs(want) do
			parts[#parts + 1] = To36(day)
		end
		ns.Comm.Send(concat(parts, ";"))
	end
	for _, day in ipairs(give) do
		Sy.SendDay(day)
	end
end

function handlers.R(body)
	local entries = U.Split(body, ";")
	local head = U.Split(entries[1], ",")
	if head[1] ~= Store.Node() then
		return
	end
	for i = 2, #entries do
		local day = From36(entries[i])
		if day then
			Sy.SendDay(day)
		end
	end
end

function handlers.E(body, sender)
	local g = ns.guild
	local added = 0
	for tab, list in pairs(Sy.DecodeEvents(body)) do
		if #list > 0 then
			added = added + #Store.Merge(g, tab, list)
		end
	end
	if added > 0 then
		ns.Debug("%d new log lines from %s", added, tostring(sender))
		Sy.SoonHello()
	end
end

function handlers.O(body, sender)
	local head, rest = body:match("^([^|]*)|(.*)$")
	if not head then
		return
	end
	local f = U.Split(head, ",")
	local on, oh, all, last = From36(f[1]), From36(f[2]), f[3] == "1", f[4] == "1"
	local g = ns.guild
	if all and officerTimer then
		local myOn, myOh = Sy.OfficerDigest(g)
		if myOn == on and myOh == oh then
			-- Another officer is sending what we would.
			officerTimer:Cancel()
			officerTimer = nil
		end
	end
	local records = {}
	for _, text in ipairs(U.Split(rest, ";")) do
		local rec = Sy.DecodeRecord(text)
		if rec then
			records[#records + 1] = rec
		end
	end
	ns.Officer.Receive(g, records, sender)
	if all and last and ns.Officer.PlayerIsOfficer(g) then
		-- We hold all of theirs now; if we still differ, they lack some of ours.
		local myOn, myOh = Sy.OfficerDigest(g)
		if myOn ~= on or myOh ~= oh then
			Sy.ScheduleOfficerAll()
		end
	end
end

function handlers.P(body, sender)
	local head, rest = body:match("^([^|]*)|(.*)$")
	if not head then
		return
	end
	local f = U.Split(head, ",")
	local hn, hh, mode, last = From36(f[1]), From36(f[2]), f[3], f[4] == "1"
	local g = ns.guild
	if mode == "1" and heldTimer and ns.Officer.PlayerIsOfficer(g) then
		local myHn, myHh = Sy.HeldDigest(g)
		if myHn == hn and myHh == hh then
			-- Another officer is sending what we would.
			heldTimer:Cancel()
			heldTimer = nil
		end
	end
	local records = {}
	for _, text in ipairs(U.Split(rest, ";")) do
		local rec = Sy.DecodeRecord(text, ns.Held.Valid)
		if rec then
			records[#records + 1] = rec
		end
	end
	local added = ns.Held.Receive(g, records, sender)
	if added > 0 then
		ns.Debug("%d new held records from %s", added, tostring(sender))
	end
	if mode ~= "0" and last and hn and hh then
		-- We hold all they would send now; if we still differ, they may lack ours.
		local myHn, myHh = Sy.HeldDigest(g)
		if (myHn ~= hn or myHh ~= hh) and myHn > 0 then
			for node, peer in pairs(peers) do
				if peer.name == sender then
					Sy.ScheduleHeld(node, hn .. ":" .. hh)
				end
			end
		end
	end
end

function Sy.Handle(text, sender)
	if not Enabled() then
		return
	end
	local handler = handlers[text:sub(1, 1)]
	if not handler then
		return
	end
	local ok, err = pcall(handler, text:sub(2), sender)
	if not ok then
		if ns.strict then
			error(err, 0)
		end
		ns.Debug("bad message from %s: %s", tostring(sender), tostring(err))
	end
end

--------------------------------------------------------------------------------
-- Starting and status
--------------------------------------------------------------------------------

function Sy.Start()
	if started or not Enabled() then
		return
	end
	started = true
	After(Random(6, 12), Sy.Hello)
	C_Timer.NewTicker(HELLO_EVERY, function()
		After(Random(0, HELLO_JITTER), Sy.Hello)
	end)
end

-- Guild mates heard from in the last 20 minutes, and how many of them
-- hold the same history.
function Sy.Status()
	local now = U.Now()
	local g = ns.guild
	local d = g and Store.Digest(g)
	local online, same = 0, 0
	for _, peer in pairs(peers) do
		if now - peer.seen < 1200 then
			online = online + 1
			if d and peer.n == d.n and peer.h == d.h then
				same = same + 1
			end
		end
	end
	return online, same
end

function Sy.Reset()
	wipe(peers)
	wipe(answered)
	wipe(sentDay)
	wipe(settled)
	wipe(heldSettled)
	wipe(heldAnswered)
end
