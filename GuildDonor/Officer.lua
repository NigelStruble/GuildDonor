local _, ns = ...
local L, U = ns.L, ns.U

-- Officer records: settings, point adjustments, voided log lines, seasons.
-- Each is an immutable record with an ID (node-counter); everything officers
-- change is a new record, so records can be passed around in any order and
-- every client works out the same settings from the same set.
--
--   k = "set":    key, v (a setting; the newest record per key wins)
--   k = "adj":    n (name key), p (points) or i + c (item credit) or g (copper); r (reason)
--   k = "void":   tab, ek, en, ei, ec, ex, lo, hi (the log line), r
--   k = "season": s (start time), v (name)
--   k = "undo":   ref (the record taken back)
--   k = "raffle": a raffle drawn (Raffle.lua): s (start of its window), b
--                 (what counted: "gold" or "points"), p (prize pool, copper),
--                 gd (gold donated in the window), q (pool %), gp (grand
--                 prize %), wt (1 weighted), mn (least to enter), xo (1
--                 officers left out), d (the draw's seed), w (winners,
--                 "<name key>*<prize>+..." in place order), x (entrants,
--                 "<name key>*<weight>+...")
--   k = "paid":   ref (the raffle), n (the winner's name key), g (copper)
-- plus id, a (author's name) and t (time) on every record.
--
-- Settings keys: gold (points per gold), wfac (share of a withdrawal taken
-- off), repair (share of guild-paid repairs taken off), tiers ("100,500,..."),
-- rank (highest rank index that counts as officer; guild master only),
-- item:<id> (points each), cat:<class> or cat:<class>.<subclass>
-- (multiplier), want:<id> ("multiplier,goal"; "" ends it), excl:<name key>
-- (1 leaves the member off the leaderboard), mreset:<name key> (points count
-- from this time), raffle (the raffle's settings, Raffle.lua), rx:<name key>
-- (1 leaves the member out of raffles).
--
-- Who may add records: only members at or above the officer rank. A client
-- takes records only from a sender who is an officer by its own roster, so
-- a guild mate who isn't an officer can't invent or pass them on.

local O = {}
ns.Officer = O

local pairs, ipairs, type, tonumber, tostring = pairs, ipairs, type, tonumber, tostring

O.DEFAULTS = {
	gold = 1,
	wfac = 1,
	repair = 0,
	tiers = "100,500,1500,5000,15000",
	rank = 1,
}

O.TIER_NAMES = {
	L["Newcomer"], L["Supporter"], L["Contributor"], L["Benefactor"], L["Patron"], L["Pillar of the Guild"],
}

local MAX_REASON = 80

local settings = setmetatable({}, { __mode = "k" }) -- [guild] = computed settings
local pending = {} -- records waiting for the roster: { g, rec, sender }

ns.On("CHANGED", function(g, what)
	if what ~= "events" then
		settings[g] = nil
	end
end)

--------------------------------------------------------------------------------
-- Settings worked out from the records
--------------------------------------------------------------------------------

local function Newer(a, b)
	if a.t ~= b.t then
		return a.t > b.t
	end
	return a.id > b.id
end

local function ParseTiers(text)
	local tiers = {}
	for value in tostring(text or ""):gmatch("[%d%.]+") do
		local n = tonumber(value)
		if n and n > 0 and (#tiers == 0 or n > tiers[#tiers]) then
			tiers[#tiers + 1] = n
		end
		if #tiers >= #O.TIER_NAMES - 1 then
			break
		end
	end
	return tiers
end

function O.Settings(g)
	local st = settings[g]
	if st then
		return st
	end
	st = {
		items = {}, cats = {}, wanted = {}, excluded = {}, mreset = {},
		adjustments = {}, voids = {}, seasons = {}, undone = {}, records = {}, raffles = {}, paid = {},
	}
	local latest = {} -- [key] = record
	for _, rec in pairs(g.officer) do
		st.records[#st.records + 1] = rec
		if rec.k == "undo" and rec.ref then
			st.undone[rec.ref] = true
		end
	end
	table.sort(st.records, function(a, b) return Newer(b, a) end) -- oldest first
	for _, rec in ipairs(st.records) do
		if not st.undone[rec.id] then
			if rec.k == "set" and type(rec.key) == "string" then
				local prev = latest[rec.key]
				if not prev or Newer(rec, prev) then
					latest[rec.key] = rec
				end
				local id = tonumber(rec.key:match("^want:(%d+)$"))
				if id then
					local history = st.wanted[id] or {}
					st.wanted[id] = history
					local mult, goal = tostring(rec.v or ""):match("^([%d%.]+),?(%d*)$")
					history[#history + 1] = { t = rec.t, m = tonumber(mult), goal = tonumber(goal), id = rec.id }
				end
			elseif rec.k == "adj" then
				st.adjustments[#st.adjustments + 1] = rec
			elseif rec.k == "void" then
				st.voids[#st.voids + 1] = rec
			elseif rec.k == "season" and type(rec.s) == "number" then
				st.seasons[#st.seasons + 1] = rec
			elseif rec.k == "raffle" then
				st.raffles[#st.raffles + 1] = rec
			elseif rec.k == "paid" then
				st.paid[#st.paid + 1] = rec
			end
		end
	end
	st.latest = latest -- [key] = the newest set record
	local function Value(key)
		local rec = latest[key]
		return rec and rec.v
	end
	local function Number(key)
		local v = tonumber(Value(key))
		if v and v >= 0 then
			return v
		end
		return O.DEFAULTS[key]
	end
	st.gold, st.wfac, st.repair, st.rank = Number("gold"), Number("wfac"), Number("repair"), Number("rank")
	local tiers = Value("tiers")
	st.tiers = ParseTiers(tiers ~= nil and tiers ~= "" and tiers or O.DEFAULTS.tiers)
	st.tiersText = table.concat(st.tiers, ",")
	for key, rec in pairs(latest) do
		local v = tonumber(rec.v)
		local id = tonumber(key:match("^item:(%d+)$"))
		if id then
			st.items[id] = v
		end
		local cat = key:match("^cat:([%d%.]+)$")
		if cat then
			st.cats[cat] = v
		end
		local who = key:match("^excl:(.+)$")
		if who and v == 1 then
			st.excluded[who] = true
		end
		who = key:match("^mreset:(.+)$")
		if who and v then
			st.mreset[who] = v
		end
	end
	-- What is wanted now: the newest record per item, if it is still on.
	st.wantNow = {}
	for id, history in pairs(st.wanted) do
		table.sort(history, function(a, b)
			if a.t ~= b.t then return a.t < b.t end
			return a.id < b.id
		end)
		local now = history[#history]
		if now.m then
			st.wantNow[id] = now
		end
	end
	table.sort(st.seasons, function(a, b)
		if a.s ~= b.s then return a.s < b.s end
		return a.id < b.id
	end)
	settings[g] = st
	return st
end

-- The bounty multiplier for an item at a moment (1 when none was on).
function O.WantedAt(st, id, t)
	local history = st.wanted[id]
	if not history then
		return 1
	end
	local m = 1
	for _, entry in ipairs(history) do
		if entry.t > t then
			break
		end
		m = entry.m or 1
	end
	return m
end

-- The season running at a moment: its record, or nil before the first one.
function O.SeasonAt(st, t)
	local current
	for _, rec in ipairs(st.seasons) do
		if rec.s <= t then
			current = rec
		else
			break
		end
	end
	return current
end

function O.Tier(st, points)
	local index = 1
	for i, threshold in ipairs(st.tiers) do
		if points >= threshold then
			index = i + 1
		end
	end
	return index, O.TIER_NAMES[index], st.tiers[index] -- the next threshold, if any
end

--------------------------------------------------------------------------------
-- Who is an officer
--------------------------------------------------------------------------------

function O.IsOfficerRank(g, rank)
	return type(rank) == "number" and rank <= O.Settings(g).rank
end

function O.PlayerIsOfficer(g)
	g = g or ns.guild
	return g and O.IsOfficerRank(g, ns.Roster.MyRank()) or false
end

function O.PlayerIsGM()
	return ns.Roster.MyRank() == 0
end

--------------------------------------------------------------------------------
-- Records from others
--------------------------------------------------------------------------------

local KINDS = { set = true, adj = true, void = true, season = true, undo = true, raffle = true, paid = true }

local function Valid(rec)
	if type(rec) ~= "table" or type(rec.id) ~= "string" or #rec.id > 24 or not KINDS[rec.k] then
		return false
	end
	if type(rec.a) ~= "string" or type(rec.t) ~= "number" then
		return false
	end
	if rec.r ~= nil and (type(rec.r) ~= "string" or #rec.r > MAX_REASON) then
		return false
	end
	if rec.k == "set" then
		return type(rec.key) == "string" and #rec.key <= 64 and (type(rec.v) == "string" or type(rec.v) == "number")
	elseif rec.k == "adj" then
		return type(rec.n) == "string" and (type(rec.p) == "number" or type(rec.g) == "number"
			or (type(rec.i) == "number" and type(rec.c) == "number"))
	elseif rec.k == "void" then
		return type(rec.tab) == "number" and type(rec.ek) == "string" and type(rec.en) == "string"
			and type(rec.ec) == "number" and type(rec.lo) == "number" and type(rec.hi) == "number"
	elseif rec.k == "season" then
		return type(rec.s) == "number"
	elseif rec.k == "undo" then
		return type(rec.ref) == "string"
	elseif rec.k == "raffle" then
		return type(rec.s) == "number" and type(rec.p) == "number" and rec.p >= 0 and type(rec.d) == "number"
			and type(rec.w) == "string" and type(rec.x) == "string" and (rec.b == "gold" or rec.b == "points")
	elseif rec.k == "paid" then
		return type(rec.ref) == "string" and type(rec.n) == "string" and type(rec.g) == "number"
	end
	return false
end
O.Valid = Valid

-- Takes records that came from a sender (their name as the message gave
-- it). Returns how many were new. Records wait if the roster isn't in yet.
function O.Receive(g, records, sender)
	local senderKey = U.NameKey(sender)
	if not ns.Roster.loaded then
		for _, rec in ipairs(records) do
			pending[#pending + 1] = { g = g, rec = rec, sender = sender }
		end
		return 0
	end
	local rank = ns.Roster.Rank(senderKey)
	if not O.IsOfficerRank(g, rank) then
		-- Maybe a rank change in this same batch makes them an officer.
		local promoted = false
		for _, rec in ipairs(records) do
			if rec.k == "set" and rec.key == "rank" and Valid(rec) and ns.Roster.Rank(U.NameKey(rec.a)) == 0
				and rank and rank <= (tonumber(rec.v) or -1) then
				promoted = true
			end
		end
		if not promoted then
			ns.Debug("officer records from %s ignored (not an officer)", tostring(sender))
			return 0
		end
	end
	local added = 0
	-- Rank changes first: they decide who else counts.
	for pass = 1, 2 do
		for _, rec in ipairs(records) do
			local isRank = rec.k == "set" and rec.key == "rank"
			if (pass == 1) == isRank and Valid(rec) and not g.officer[rec.id] then
				local ok = true
				if isRank then
					-- Only the guild master decides who counts as an officer.
					ok = ns.Roster.Rank(U.NameKey(rec.a)) == 0
				end
				if ok then
					g.officer[rec.id] = rec
					added = added + 1
					settings[g] = nil
				end
			end
		end
	end
	if added > 0 then
		ns.Store.Changed(g, "officer")
	end
	return added
end

ns.On("ROSTER", function()
	if #pending == 0 or not ns.Roster.loaded then
		return
	end
	local waiting = pending
	pending = {}
	for _, item in ipairs(waiting) do
		O.Receive(item.g, { item.rec }, item.sender)
	end
end)

--------------------------------------------------------------------------------
-- Records from this officer
--------------------------------------------------------------------------------

function O.Add(rec)
	local g = ns.guild
	if not g then
		U.Print(L["You are not in a guild."])
		return nil
	end
	if not O.PlayerIsOfficer(g) and not (rec.k == "set" and rec.key == "rank" and O.PlayerIsGM()) then
		U.Print(L["Only officers can do that."])
		return nil
	end
	g.seq = (g.seq or 0) + 1
	rec.id = ns.Store.Node() .. "-" .. U.To36(g.seq)
	rec.a = U.PlayerName()
	rec.t = U.Now()
	if rec.r then
		rec.r = rec.r:sub(1, MAX_REASON)
	end
	g.officer[rec.id] = rec
	settings[g] = nil
	ns.Store.Changed(g, "officer")
	ns.Fire("OFFICER_ADDED", g, rec)
	return rec
end

function O.Set(key, value)
	if key == "rank" and not O.PlayerIsGM() then
		U.Print(L["Only the guild master can change which ranks are officers."])
		return nil
	end
	return O.Add({ k = "set", key = key, v = value })
end

function O.Adjust(nameKey, points, reason)
	return O.Add({ k = "adj", n = nameKey, p = points, r = reason })
end

function O.CreditItem(nameKey, itemID, count, reason)
	return O.Add({ k = "adj", n = nameKey, i = itemID, c = count, r = reason })
end

function O.CreditGold(nameKey, copper, reason)
	return O.Add({ k = "adj", n = nameKey, g = copper, r = reason })
end

function O.Void(e, tab, reason)
	return O.Add({
		k = "void", tab = tab, ek = e.k, en = e.n, ei = e.i, ec = e.c, ex = e.x, lo = e.lo, hi = e.hi, r = reason,
	})
end

function O.NewSeason(name)
	return O.Add({ k = "season", s = U.Now(), v = name or "" })
end

function O.Undo(id)
	return O.Add({ k = "undo", ref = id })
end

-- A record in words, for the officer history.
function O.Describe(rec, g)
	local who = rec.n and ns.Stats.DisplayName(g, rec.n) or ""
	if rec.k == "set" then
		local key, v = rec.key, rec.v
		local id = tonumber(key:match("^item:(%d+)$") or key:match("^want:(%d+)$") or "")
		local item = id and (U.ItemLink(id) or ("item " .. id))
		if key == "gold" then return L["Points per gold set to %s"]:format(v) end
		if key == "wfac" then return L["Withdrawals count %s"]:format(O.Share(v)) end
		if key == "repair" then return L["Guild repairs count %s"]:format(O.Share(v)) end
		if key == "tiers" then return L["Tier thresholds set to %s"]:format(v) end
		if key == "rank" then return L["Officer ranks set to 0-%s"]:format(v) end
		if key:find("^item:") then
			if v == "" then return L["%s back to its normal value"]:format(item) end
			return L["%s worth %s points each"]:format(item, U.Points(tonumber(v)))
		end
		if key:find("^want:") then
			if v == "" then return L["%s no longer wanted"]:format(item) end
			local mult, goal = tostring(v):match("^([%d%.]+),?(%d*)$")
			if goal and goal ~= "" then
				return L["%s wanted: x%s, goal %s"]:format(item, mult or "?", goal)
			end
			return L["%s wanted: x%s"]:format(item, mult or "?")
		end
		if key:find("^cat:") then return L["Category %s multiplier set to %s"]:format(key:sub(5), v) end
		local name = key:match("^excl:(.+)$")
		if name then
			name = ns.Stats.DisplayName(g, name)
			return tonumber(v) == 1 and L["%s left off the leaderboard"]:format(name)
				or L["%s back on the leaderboard"]:format(name)
		end
		name = key:match("^mreset:(.+)$")
		if name then return L["%s's points reset"]:format(ns.Stats.DisplayName(g, name)) end
		return key .. " = " .. tostring(v)
	elseif rec.k == "adj" then
		local text
		if rec.p then
			text = L["%s %s points"]:format(who, (rec.p >= 0 and "+" or "") .. U.Points(rec.p))
		elseif rec.g then
			text = L["%s credited %s"]:format(who, U.Money(rec.g))
		else
			text = L["%s credited %dx %s"]:format(who, rec.c or 0, U.ItemLink(rec.i) or ("item " .. tostring(rec.i)))
		end
		if rec.r and rec.r ~= "" then
			text = text .. " (" .. rec.r .. ")"
		end
		return text
	elseif rec.k == "void" then
		return L["Voided: %s"]:format(ns.Stats.DescribeEvent({
			k = rec.ek, n = rec.en, i = rec.ei, c = rec.ec, x = rec.ex, lo = rec.lo, hi = rec.hi,
		}, rec.tab, g))
	elseif rec.k == "season" then
		return L["New season started: %s"]:format(rec.v ~= "" and rec.v or U.Date(rec.s))
	elseif rec.k == "undo" then
		local target = g.officer[rec.ref]
		return L["Took back: %s"]:format(target and O.Describe(target, g) or rec.ref)
	elseif rec.k == "raffle" then
		local first = tostring(rec.w):match("^(.-)%*")
		return L["Raffle drawn: pool %s, grand prize to %s"]:format(U.Money(rec.p), first and ns.Stats.DisplayName(g, first)
			or "?")
	elseif rec.k == "paid" then
		return L["Raffle prize paid to %s: %s"]:format(ns.Stats.DisplayName(g, rec.n), U.Money(rec.g))
	end
	return rec.k
end

function O.Share(v)
	v = tonumber(v) or 0
	if v <= 0 then return L["not at all"] end
	if v >= 1 then return L["in full"] end
	return L["at %d%%"]:format(v * 100 + 0.5)
end
