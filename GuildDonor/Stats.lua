local _, ns = ...
local L, U = ns.L, ns.U

-- Totals per member, worked out from the history and the officer records.
--
-- Points: deposits add their value, withdrawals take it off again (times
-- the officers' withdrawal share, in full by default, so putting something
-- in and taking it back out earns nothing), and guild-paid repairs take off
-- their share (nothing by default). Officer adjustments add or take off
-- points; credited gold and items (say, a donation sent by mail) count as
-- deposits. A voided log line counts for nothing. An item held for the guild
-- and given to someone who asked for it (Held.lua) counts as a deposit by
-- its holder and a withdrawal by whoever asked. An item an officer took out
-- of the guild bank and handed to someone who asked for it from there is a
-- withdrawal by whoever asked; the officer gets back what taking it out
-- cost them (their withdrawal then counts for nothing, as if voided).
--
-- Periods: this week (since the weekly reset), this month, this season
-- (since an officer last started one; all time before the first) and all
-- time. A member's points reset by an officer count from the reset, in every
-- period but all time. The log only gives the hour, so a line counts in a
-- period (or for a bounty) when it may have happened in it: its latest
-- possible time is what is compared.

local St = {}
ns.Stats = St

local pairs, ipairs, floor = pairs, ipairs, math.floor
local Mid = ns.Store.Mid

St.PERIODS = { "week", "month", "season", "all" }
St.HELD = -1 -- the "tab" of items given from a member's bags (Held.lua)
St.PERIOD_NAMES = {
	week = L["This week"], month = L["This month"], season = L["Season"], all = L["All time"],
}

local cache = setmetatable({}, { __mode = "k" }) -- [guild] = { [period] = result, voided, canon }

local function Drop(g)
	if g then
		cache[g] = nil
	else
		for k in pairs(cache) do
			cache[k] = nil
		end
	end
end
ns.On("CHANGED", function(g) Drop(g) end)
ns.On("ROSTER", function() Drop() end)
ns.On("ITEMS", function() Drop() end)

local function Cache(g)
	local c = cache[g]
	if not c then
		c = { canon = {} }
		cache[g] = c
	end
	return c
end

-- A name key as the roster knows it (so "vedek" and "vedek md" are one
-- member); names no longer in the roster stay as the log has them.
function St.Canon(g, key)
	local c = Cache(g).canon
	local found = c[key]
	if found == nil then
		local _, rosterKey = ns.Roster.Find(key)
		found = rosterKey or key
		c[key] = found
	end
	return found
end

function St.DisplayName(g, key)
	if key == "?" then
		return U.Who(key)
	end
	local m = ns.Roster.Find(key)
	if m then
		return m.name
	end
	local name
	if g then
		ns.Store.Each(g, function(e)
			if not name and U.NameKey(e.n) == key then
				name = e.n
			end
		end)
	end
	if name then
		return name
	end
	-- "vedek md" -> "Vedek Md"
	return (key:gsub("(%a)([%w']*)", function(a, b) return a:upper() .. b end))
end

--------------------------------------------------------------------------------
-- Voided lines
--------------------------------------------------------------------------------

-- Each void record takes out the stored line it describes: same contents,
-- an overlapping time window, the nearest in time; two voids of look-alike
-- lines take out two different lines.
function St.Voided(g)
	local c = Cache(g)
	if c.voided then
		return c.voided
	end
	local voided = {}
	local st = ns.Officer.Settings(g)
	for _, rec in ipairs(st.voids) do
		local log = g.log[rec.tab]
		if log then
			local best, bestGap
			local mid = (rec.lo + rec.hi) / 2
			for _, e in ipairs(log) do
				if not voided[e] and e.k == rec.ek and ns.Store.SameName(e.n, rec.en) and e.i == rec.ei and e.c == rec.ec
					and e.x == rec.ex and e.lo <= rec.hi and rec.lo <= e.hi then
					local gap = math.abs(Mid(e) - mid)
					if not best or gap < bestGap then
						best, bestGap = e, gap
					end
				end
			end
			if best then
				voided[best] = rec
			end
		end
	end
	c.voided = voided
	return voided
end

--------------------------------------------------------------------------------
-- Points of single lines
--------------------------------------------------------------------------------

-- The points a log line is worth (negative for withdrawals), or nil when it
-- earns none either way (moves, tab purchases) or its item is still loading
-- (second value true).
function St.EventPoints(g, e, tab, st)
	st = st or ns.Officer.Settings(g)
	if tab == ns.Store.MONEY then
		if e.k == "d" then
			return ns.Values.Gold(g, e.c)
		elseif e.k == "w" then
			return -ns.Values.Gold(g, e.c) * st.wfac
		elseif e.k == "r" then
			return -ns.Values.Gold(g, e.c) * st.repair
		end
		return nil
	end
	if e.k ~= "d" and e.k ~= "w" or not e.i then
		return nil
	end
	local per = ns.Values.PerItem(g, e.i, e.hi)
	if not per then
		return nil, true
	end
	if e.k == "d" then
		return per * e.c
	end
	return -per * e.c * st.wfac
end

function St.AdjustPoints(g, rec)
	if rec.p then
		return rec.p
	elseif rec.g then
		return ns.Values.Gold(g, rec.g)
	elseif rec.i then
		local per = ns.Values.PerItem(g, rec.i, rec.t)
		if not per then
			return 0, true
		end
		return per * (rec.c or 0)
	end
	return 0
end

--------------------------------------------------------------------------------
-- Periods and the leaderboard
--------------------------------------------------------------------------------

function St.PeriodStart(g, period, now)
	now = now or U.Now()
	if period == "week" then
		local untilReset = C_DateAndTime and C_DateAndTime.GetSecondsUntilWeeklyReset
			and C_DateAndTime.GetSecondsUntilWeeklyReset()
		if untilReset and untilReset > 0 then
			return now + untilReset - 7 * U.DAY
		end
		return now - 7 * U.DAY
	elseif period == "month" then
		local d = date("*t", now)
		return time({ year = d.year, month = d.month, day = 1, hour = 0, min = 0, sec = 0 })
	elseif period == "season" then
		local season = ns.Officer.SeasonAt(ns.Officer.Settings(g), now)
		return season and season.s or 0, season
	end
	return 0
end

-- A member's row. valueIn and valueOut are what the items put in and taken
-- out are worth in points (before the withdrawal share). The points split
-- three ways: goldPoints + itemPoints + officerPoints = points, with
-- credited gold and items counted as gold and items; adjusted is every
-- officer record, credits included. heldIn and heldOut are the items given
-- and received from members' bags (counted in itemsIn and itemsOut too).
-- fromBank: items asked for from the guild bank and received from an officer
-- (counted in itemsOut); handed: items an officer took out for someone who
-- asked (taken off their itemsOut).
local function NewRow(key, name)
	return {
		key = key, name = name, points = 0, goldIn = 0, goldOut = 0, repairs = 0,
		itemsIn = 0, itemsOut = 0, valueIn = 0, valueOut = 0, heldIn = 0, heldOut = 0, fromBank = 0, handed = 0,
		goldPoints = 0, itemPoints = 0, officerPoints = 0, adjusted = 0, last = 0,
	}
end

-- The leaderboard for a period: { rows (sorted by points), byKey, from,
-- season, pending (some item still loading), total, members }.
function St.Board(g, period)
	local c = Cache(g)
	local key = "board:" .. period
	if c[key] then
		return c[key]
	end
	local st = ns.Officer.Settings(g)
	local now = U.Now()
	local from, season = St.PeriodStart(g, period, now)
	local useReset = period ~= "all"
	local voided = St.Voided(g)
	local byKey, rows = {}, {}
	local pending = false

	local function Row(member, name)
		local r = byKey[member]
		if not r then
			r = NewRow(member, name)
			byKey[member] = r
			rows[#rows + 1] = r
		end
		return r
	end

	local function Counts(member, t)
		if t < from then
			return false
		end
		local reset = useReset and st.mreset[member]
		return not (reset and t < reset)
	end

	for tab, log in pairs(g.log) do
		local money = tab == ns.Store.MONEY
		for _, e in ipairs(log) do
			local kind = e.k
			if (kind == "d" or kind == "w" or (money and kind == "r")) and not voided[e] then
				local t = e.hi -- "after the season started" counts any line that may have been
				local member = St.Canon(g, U.NameKey(e.n))
				if Counts(member, t) then
					local r = Row(member, U.Who(e.n))
					local points, loading = St.EventPoints(g, e, tab, st)
					if loading then
						pending = true
					end
					points = points or 0
					r.points = r.points + points
					if money then
						r.goldPoints = r.goldPoints + points
						if kind == "d" then
							r.goldIn = r.goldIn + e.c
						elseif kind == "w" then
							r.goldOut = r.goldOut + e.c
						else
							r.repairs = r.repairs + e.c
						end
					else
						r.itemPoints = r.itemPoints + points
						if kind == "d" then
							r.itemsIn = r.itemsIn + e.c
							r.valueIn = r.valueIn + points
						else
							r.itemsOut = r.itemsOut + e.c
							-- Worth in full, whatever share of it the withdrawal costs.
							local per = e.i and ns.Values.PerItem(g, e.i, e.hi)
							r.valueOut = r.valueOut + (per or 0) * e.c
						end
					end
					if t > r.last then
						r.last = t
					end
				end
			end
		end
	end

	for _, rec in ipairs(st.adjustments) do
		local member = St.Canon(g, rec.n)
		if Counts(member, rec.t) then
			local r = Row(member, St.DisplayName(g, member))
			local points, loading = St.AdjustPoints(g, rec)
			if loading then
				pending = true
			end
			r.points = r.points + points
			r.adjusted = r.adjusted + points
			-- The same order as AdjustPoints: a record with points is points.
			if rec.p then
				r.officerPoints = r.officerPoints + points
			elseif rec.g then
				r.goldPoints = r.goldPoints + points
			elseif rec.i then
				r.itemPoints = r.itemPoints + points
				r.valueIn = r.valueIn + points
			else
				r.officerPoints = r.officerPoints + points
			end
			if rec.g then
				r.goldIn = r.goldIn + rec.g
			elseif rec.i then
				r.itemsIn = r.itemsIn + (rec.c or 0)
			end
		end
	end

	-- Held items given for requests: a deposit by the holder, a withdrawal by
	-- whoever asked. From the guild bank: the officer who took it out gets
	-- back what that cost them, and whoever asked pays for it.
	for _, give in ipairs(ns.Held.Gives(g)) do
		-- (An enchant is worth its materials, and counts as them.)
		local value, loading = ns.Held.GiveValue(g, give)
		if loading then
			pending = true
		end
		local count = ns.Held.GiveCount(give)
		if give.bank and Counts(give.holder, give.t) then
			local r = Row(give.holder, St.DisplayName(g, give.holder))
			local back = value * st.wfac
			r.points = r.points + back
			r.itemPoints = r.itemPoints + back
			r.itemsOut = r.itemsOut - count
			r.valueOut = r.valueOut - value
			r.handed = r.handed + count
			if give.t > r.last then
				r.last = give.t
			end
		elseif Counts(give.holder, give.t) then
			local r = Row(give.holder, St.DisplayName(g, give.holder))
			r.points = r.points + value
			r.itemPoints = r.itemPoints + value
			r.itemsIn = r.itemsIn + count
			r.valueIn = r.valueIn + value
			r.heldIn = r.heldIn + count
			if give.t > r.last then
				r.last = give.t
			end
		end
		if Counts(give.asker, give.t) then
			local r = Row(give.asker, St.DisplayName(g, give.asker))
			local points = -value * st.wfac
			r.points = r.points + points
			r.itemPoints = r.itemPoints + points
			r.itemsOut = r.itemsOut + count
			r.valueOut = r.valueOut + value
			if give.bank then
				r.fromBank = r.fromBank + count
			else
				r.heldOut = r.heldOut + count
			end
			if give.t > r.last then
				r.last = give.t
			end
		end
	end

	local total, members = 0, 0
	for _, r in ipairs(rows) do
		r.excluded = st.excluded[r.key] or false
		if r.key ~= "?" then
			local m = ns.Roster.Find(r.key)
			if m then
				r.name = m.name
				r.class = m.class
			end
		end
		r.net = r.goldIn - r.goldOut
		r.tier, r.tierName = ns.Officer.Tier(st, r.points)
		if not r.excluded then
			total = total + r.points
			members = members + 1
		end
	end
	table.sort(rows, function(a, b)
		if a.excluded ~= b.excluded then
			return not a.excluded
		end
		if a.points ~= b.points then
			return a.points > b.points
		end
		return a.key < b.key
	end)
	local place = 0
	for _, r in ipairs(rows) do
		if not r.excluded then
			place = place + 1
			r.place = place
		end
	end
	local result = {
		rows = rows, byKey = byKey, from = from, season = season, pending = pending,
		total = total, members = members, period = period,
	}
	c[key] = result
	return result
end

-- The player's row for a period, if they have one.
function St.Mine(g, period)
	local board = St.Board(g, period)
	for _, r in ipairs(board.rows) do
		if ns.Roster.IsMe(r.key) then
			return r, board
		end
	end
	return nil, board
end

--------------------------------------------------------------------------------
-- The activity list
--------------------------------------------------------------------------------

-- Every log line, newest first, as { e, tab, t, member }. A held item given
-- for a request is two lines on tab St.HELD, with held = the handover: the
-- holder's (e.k "d") and the receiver's ("w"); e is made up to look like a
-- log line. (For a request from the guild bank, the "d" line is the officer
-- who handed it over.)
function St.Activity(g)
	local c = Cache(g)
	if c.activity then
		return c.activity
	end
	local list = {}
	for tab, log in pairs(g.log) do
		for index, e in ipairs(log) do
			list[#list + 1] = { e = e, tab = tab, t = Mid(e), index = index, member = St.Canon(g, U.NameKey(e.n)) }
		end
	end
	for index, give in ipairs(ns.Held.Gives(g)) do
		for _, side in ipairs({ { "d", give.holder, give.asker }, { "w", give.asker, give.holder } }) do
			list[#list + 1] = {
				e = { k = side[1], n = St.DisplayName(g, side[2]), i = give.i, s = give.s, c = give.c, lo = give.t, hi = give.t },
				tab = St.HELD, t = give.t, index = index, member = side[2], other = side[3], held = give,
			}
		end
	end
	table.sort(list, function(a, b)
		if a.t ~= b.t then
			return a.t > b.t
		end
		if a.tab ~= b.tab then
			return a.tab < b.tab
		end
		return a.index > b.index
	end)
	c.activity = list
	return list
end

--------------------------------------------------------------------------------
-- Who put in what the bank holds
--------------------------------------------------------------------------------

-- Every item deposit by item ID, newest first: [id] = { { e, tab, t }... }.
local function DepositIndex(g)
	local c = Cache(g)
	if c.deposits then
		return c.deposits
	end
	local index = {}
	for tab, log in pairs(g.log) do
		if tab ~= ns.Store.MONEY then
			for _, e in ipairs(log) do
				if e.k == "d" and e.i then
					local list = index[e.i]
					if not list then
						list = {}
						index[e.i] = list
					end
					list[#list + 1] = { e = e, tab = tab, t = Mid(e) }
				end
			end
		end
	end
	for _, list in pairs(index) do
		table.sort(list, function(a, b)
			if a.t ~= b.t then
				return a.t > b.t
			end
			return a.tab < b.tab
		end)
	end
	c.deposits = index
	return index
end

-- Who put in the `count` of an item that some tabs hold (tabs = { [tab] =
-- when it was read }). Stacks of an item are all alike, so the newest
-- deposits of it into those tabs, made before the tab was read, get the
-- credit until they add up to the count. Returns { { key, name, class,
-- count, last }... } newest first, and how many are left over: put in
-- before the records start, or moved over from another tab.
function St.Depositors(g, id, tabs, count)
	local list, byKey = {}, {}
	local left = count
	for _, d in ipairs(DepositIndex(g)[id] or {}) do
		if left <= 0 then
			break
		end
		local readAt = tabs[d.tab]
		if readAt and d.e.lo <= readAt then
			local take = math.min(d.e.c, left)
			left = left - take
			local member = St.Canon(g, U.NameKey(d.e.n))
			local who = byKey[member]
			if not who then
				local m = member ~= "?" and ns.Roster.Find(member) or nil
				who = { key = member, name = m and m.name or U.Who(d.e.n), class = m and m.class, count = 0, last = d.t }
				byKey[member] = who
				list[#list + 1] = who
			end
			who.count = who.count + take
		end
	end
	return list, left
end

local VERBS = {
	d = L["deposited"], w = L["withdrew"], m = L["moved"], r = L["repaired for"],
	f = L["withdrew for a tab"], b = L["bought a tab for"], s = L["deposit summary"],
	n = L["renamed the guild for"], u = L["rename refund"], o = L["other"],
}
St.VERBS = VERBS

function St.TabName(tab)
	if tab == ns.Store.MONEY then
		return L["Money"]
	elseif tab == St.HELD then
		return L["Held"]
	end
	local name = GetGuildBankTabInfo and GetGuildBankTabInfo(tab)
	if name and name ~= "" then
		return name
	end
	-- Away from the bank, the name it had when last read.
	return ns.Bank.TabName(ns.guild, tab)
end

-- "20x [Runecloth]" or "12g 50s".
function St.WhatText(e, tab)
	if tab == ns.Store.MONEY then
		return U.Money(e.c)
	end
	local link = e.i and U.ItemLink(e.i)
	local name = link or (e.i and (ns.Values.Name(e.i) or ("item " .. e.i))) or "?"
	if e.k == "m" and e.x then
		local from, to = floor(e.x / 10), e.x % 10
		return L["%dx %s (%s to %s)"]:format(e.c, name, St.TabName(from), St.TabName(to))
	end
	if e.c > 1 then
		return e.c .. "x " .. name
	end
	return name
end

function St.DescribeEvent(e, tab, g)
	return ("%s %s %s (%s)"):format(U.Who(e.n), VERBS[e.k] or e.k, St.WhatText(e, tab), U.When(Mid(e)))
end
