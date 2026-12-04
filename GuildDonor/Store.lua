local _, ns = ...
local U = ns.U

-- The saved data and the guild bank history in it.
--
-- GuildDonorDB (account wide):
--   guilds[guildKey] = {
--     name = guild name,
--     log = { [tab] = { event, ... } }, -- tab 0 is the money log, 1-8 the item tabs; oldest first
--     officer = { [id] = record },        -- officer actions and settings (Officer.lua)
--     held = { [id] = record },           -- items members hold for the guild, and requests (Held.lua)
--     seq = n,                            -- counter for this character's record IDs (officer and held)
--   }
--   items[itemID] = { c = classID, s = subclassID, l = itemLevel, q = quality, n = name }
--   nodes[character GUID] = node ID (names this client in sync messages)
--   options, ui
--
-- An event is one line of the bank log:
--   k = kind: d deposit, w withdraw, m move (items); d, w, r repair, f withdraw
--       for a tab, b buy tab, s deposit summary, n rename, u rename refund,
--       o other (money)
--   n = the name the log shows, i = item ID (items), c = count or copper,
--   x = from and to tab of a move (tab1 * 10 + tab2),
--   lo, hi = the earliest and latest server time it can have happened.
-- The log only says "3 hours ago", so the same line read at two different
-- moments gives two windows that overlap; lines are matched that way.

local S = {}
ns.Store = S

local floor, max, min = math.floor, math.max, math.min
local ipairs, pairs, type, tostring = ipairs, pairs, type, tostring

S.MONEY = 0
S.MAX_TABS = 8

local OPTIONS = {
	tooltip = true, -- item tooltips show what an item is worth
	notify = true, -- say how many points your own deposits earned
	sync = true, -- share records with guild mates
	minimap = true, -- the button on the minimap
	debug = false,
	-- Messages in chat (Held.lua):
	asks = true, -- someone asks for an item the player holds
	fill = true, -- a request to the guild the player could fill
	updates = true, -- what happens to the player's requests, held items and enchants
	login = true, -- after logging in, what is waiting on the player
	sound = true, -- a sound with request messages
	raffle = true, -- a guild raffle drawn (Raffle.lua)
}

local VERSION = 2

function S.Init()
	local db = _G.GuildDonorDB
	if type(db) ~= "table" then
		db = {}
		_G.GuildDonorDB = db
	end
	local version = tonumber(db.version) or VERSION -- (a new file needs no repairs)
	db.version = VERSION
	db.guilds = type(db.guilds) == "table" and db.guilds or {}
	if version < 2 then
		-- The first test build (then named Tithe) kept a line read before
		-- the game had its name as a line of its own, next to the same line
		-- read later with the name.
		for _, g in pairs(db.guilds) do
			if type(g) == "table" and type(g.log) == "table" then
				for tab, log in pairs(g.log) do
					g.log[tab] = S.DropNamelessCopies(log)
				end
			end
		end
	end
	db.items = type(db.items) == "table" and db.items or {}
	db.nodes = type(db.nodes) == "table" and db.nodes or {}
	db.options = type(db.options) == "table" and db.options or {}
	db.ui = type(db.ui) == "table" and db.ui or {}
	for key, value in pairs(OPTIONS) do
		if db.options[key] == nil then
			db.options[key] = value
		end
	end
	ns.db = db
	return db
end

-- This character's node ID, made once.
function S.Node()
	local guid = UnitGUID("player") or "?"
	local node = ns.db.nodes[guid]
	if not node then
		local parts = {}
		for i = 1, 6 do
			local d = math.random(0, 35)
			parts[i] = ("0123456789abcdefghijklmnopqrstuvwxyz"):sub(d + 1, d + 1)
		end
		node = table.concat(parts)
		ns.db.nodes[guid] = node
	end
	return node
end

-- Guilds are told apart by name and server. The server comes from the
-- player's GUID ("Player-6796-..."), since Forever's realm name has come back
-- empty on some days.
function S.GuildKey()
	local guild = GetGuildInfo("player")
	if not guild or guild == "" then
		return nil
	end
	local guid = UnitGUID("player")
	local server = guid and guid:match("^Player%-(%d+)%-")
	if not server then
		server = GetNormalizedRealmName and GetNormalizedRealmName() or ""
	end
	return guild .. "-" .. server, guild
end

function S.Guild()
	local key, name = S.GuildKey()
	if not key then
		ns.guild, ns.guildKey = nil, nil
		return nil
	end
	local g = ns.db.guilds[key]
	if not g then
		g = { name = name, log = {}, officer = {}, held = {}, seq = 0 }
		ns.db.guilds[key] = g
	end
	g.log = g.log or {}
	g.officer = g.officer or {}
	g.held = g.held or {}
	if ns.guild ~= g then
		ns.guild, ns.guildKey = g, key
		S.Changed(g)
	end
	return g
end

--------------------------------------------------------------------------------
-- Changes
--------------------------------------------------------------------------------

local digests = setmetatable({}, { __mode = "k" }) -- [guild] = { n, h, days }

-- Anything that changes events or officer records calls this: caches are
-- dropped and the rest of the addon is told.
function S.Changed(g, what)
	digests[g] = nil
	ns.Fire("CHANGED", g, what)
end

--------------------------------------------------------------------------------
-- Events
--------------------------------------------------------------------------------

function S.Key(e)
	return e.k .. "|" .. e.n .. "|" .. (e.i or "") .. "|" .. e.c .. "|" .. (e.x or "")
end

-- The log can give a line before the game has the name in it (Blizzard's
-- own frame then shows "Unknown"). Such a line is stored with this name and
-- pairs with the same line read with a name, which then fills it in.
local UNKNOWN = "?"
S.UNKNOWN = UNKNOWN

-- What a line is, apart from who.
function S.Body(e)
	return e.k .. "|" .. (e.i or "") .. "|" .. e.c .. "|" .. (e.x or "")
end

local function SameName(a, b)
	return a == b or a == UNKNOWN or b == UNKNOWN
end
S.SameName = SameName

local function Mid(e)
	return (e.lo + e.hi) / 2
end
S.Mid = Mid

-- Two windows can be the same line when they share time beyond the
-- padding added to each (U.SLACK on both sides). Two lines read at once from
-- neighbouring hours ("2 hours ago", "3 hours ago") overlap by exactly the
-- padding, so they never pair.
local PADDING = 2 * U.SLACK
local NARROW_MIN = 300 -- shared time (beyond the padding) a pair needs to narrow a window

local function Overlap(a, b)
	local lo = a.lo > b.lo and a.lo or b.lo
	local hi = a.hi < b.hi and a.hi or b.hi
	return hi - lo > PADDING
end

local function Copy(e)
	return { k = e.k, n = e.n, i = e.i, c = e.c, x = e.x, lo = e.lo, hi = e.hi }
end

function S.Valid(e)
	return type(e) == "table" and type(e.k) == "string" and #e.k == 1 and type(e.n) == "string"
		and type(e.c) == "number" and e.c >= 0 and type(e.lo) == "number" and type(e.hi) == "number"
		and e.lo <= e.hi and (e.i == nil or type(e.i) == "number") and (e.x == nil or type(e.x) == "number")
end

-- Lines up stored lines C with incoming lines I, both in log order: as many
-- pairs as possible (same contents, overlapping time windows, in order),
-- then the pairing with the fewest lines skipped between pairs, then the
-- one whose paired windows share the most time. A fresh read of the bank
-- is one unbroken stretch of the log ending at its newest line, so for one,
-- only older stored lines before the stretch and new lines after it are
-- skipped cheaply; skipping a stored line inside it costs as much as a pair
-- gains. (Without that, two look-alike deposits an hour apart could swap
-- partners.) Other lists (from guild mates) may have gaps anywhere, so
-- their ends are free.
-- Returns { [incoming index] = stored index }.
local MATCH = 1000000
local SKIP = 100 -- a line skipped between pairs
local SHARED_MAX = 60 -- the bonus for paired windows sharing an hour (one per minute)
local GUESSED = SHARED_MAX + 1 -- taken off a pair whose names only match through a missing one

local function Shared(a, b)
	local lo = a.lo > b.lo and a.lo or b.lo
	local hi = a.hi < b.hi and a.hi or b.hi
	local minutes = floor((hi - lo - PADDING) / 60)
	return minutes < SHARED_MAX and minutes or SHARED_MAX
end

local function Align(C, I, fresh)
	local m, n = #C, #I
	local ckeys, ikeys = {}, {}
	for i = 1, m do ckeys[i] = S.Body(C[i]) end
	for j = 1, n do ikeys[j] = S.Body(I[j]) end
	local function Same(i, j)
		return ckeys[i] == ikeys[j] and SameName(C[i].n, I[j].n)
	end
	-- Costs of skipping before the first pair (lead) and after the last
	-- (trail), and of skipping a stored line between pairs. A fresh read
	-- holds every stored line newer than its first pair, so skipping one of
	-- those costs as much as a pair gains: no pair is worth a missing line.
	local leadI = fresh and SKIP or 0
	local skipStored = fresh and MATCH or SKIP
	local trailC = fresh and MATCH or 0
	-- (Lines before a fresh read's first pair stay cheap to skip: a guild
	-- mate's announcement holds only the lines new to them, so a stored line
	-- can arrive without the ones before it.)
	local W = n + 1
	local NONE = -math.huge
	-- best[i*W + j]: best score of a pairing of C[1..i] with I[1..j] that
	-- has at least one pair; how[...] = 1 pair, 2 skip C[i], 3 skip I[j].
	local best, how = {}, {}
	for i = 0, m do best[i * W] = NONE end
	for j = 0, n do best[j] = NONE end
	for i = 1, m do
		local ci, row, up = C[i], i * W, (i - 1) * W
		for j = 1, n do
			local v, h = NONE, 0
			if Same(i, j) and Overlap(ci, I[j]) then
				-- Pair them, after earlier pairs or after only leading skips.
				local before = best[up + j - 1]
				local lead = -(leadI * (j - 1))
				v = (before > lead and before or lead) + MATCH + Shared(ci, I[j])
					- (ci.n == I[j].n and 0 or GUESSED)
				h = 1
			end
			local skipC = best[up + j] - skipStored
			if skipC > v then
				v, h = skipC, 2
			end
			local skipI = best[row + j - 1] - SKIP
			if skipI > v then
				v, h = skipI, 3
			end
			best[row + j], how[row + j] = v, h
		end
	end
	-- The best place for the last pair, counting what is left after it.
	local endI, endJ, top = 0, 0, NONE
	for i = 1, m do
		for j = 1, n do
			if how[i * W + j] == 1 then
				local v = best[i * W + j] - trailC * (m - i)
				-- On a tie, the later pair: new lines stay at the end.
				if v >= top then
					top, endI, endJ = v, i, j
				end
			end
		end
	end
	local matchOf, pairOf = {}, {} -- [j] = i, [i] = j
	local i, j = endI, endJ
	local firstPaired
	while i > 0 and j > 0 do
		local h = how[i * W + j]
		if h == 1 then
			matchOf[j], pairOf[i] = i, j
			firstPaired = i
			local before = best[(i - 1) * W + j - 1]
			if before <= -(leadI * (j - 1)) then
				break -- this was the first pair
			end
			i, j = i - 1, j - 1
		elseif h == 2 then
			i = i - 1
		elseif h == 3 then
			j = j - 1
		else
			break
		end
	end
	if not firstPaired then
		return matchOf
	end

	-- Look-alikes in the same hour have no order the log can show, and two
	-- clients may hold them in different orders, which pairing in order
	-- can't undo. So lines still unpaired may pair across each other with
	-- look-alikes (an augmenting path, as in bipartite matching). For a fresh
	-- read, only stored lines from its first pair on take part: older ones
	-- have dropped off the log and must not swallow new look-alikes.
	local byKey = {}
	for c = 1, m do
		if not fresh or c >= firstPaired then
			local list = byKey[ckeys[c]]
			if not list then
				list = {}
				byKey[ckeys[c]] = list
			end
			list[#list + 1] = c
		end
	end
	local function Try(jj, seen)
		for _, c in ipairs(byKey[ikeys[jj]] or {}) do
			if not seen[c] and SameName(C[c].n, I[jj].n) and Overlap(C[c], I[jj]) then
				seen[c] = true
				local other = pairOf[c]
				if not other or Try(other, seen) then
					pairOf[c], matchOf[jj] = jj, c
					return true
				end
			end
		end
		return false
	end
	for jj = 1, n do
		if not matchOf[jj] and byKey[ikeys[jj]] then
			Try(jj, {})
		end
	end
	return matchOf
end
S.Align = Align

-- Merges a list of log lines (oldest first) into one tab's history and
-- returns the lines that were new. fresh: the list is a read of the bank
-- log just now (see Align).
--
-- Lines are paired with the stored ones as two sequences rather than one by
-- one, because the log holds only the last 25 or so lines per tab: a
-- deposit identical to one that has dropped off the log is still told apart
-- by where it sits. A stored line paired with an incoming one keeps the
-- narrower time window both allow; the rest are slotted in by time.
function S.Merge(g, tab, incoming, fresh)
	local log = g.log[tab]
	if not log then
		log = {}
		g.log[tab] = log
	end
	local n = #incoming
	if n == 0 then
		return {}
	end
	local minLo, maxHi = math.huge, -math.huge
	for j = 1, n do
		local e = incoming[j]
		if e.lo < minLo then minLo = e.lo end
		if e.hi > maxHi then maxHi = e.hi end
	end

	-- Stored lines whose windows reach into the incoming ones.
	local first, last
	for i = 1, #log do
		local e = log[i]
		if e.hi >= minLo and e.lo <= maxHi then
			first = first or i
			last = i
		end
	end

	local added = {}
	if not first then
		-- Nothing to line up with: the lines go in by time.
		local at = #log
		local start = Mid(incoming[1])
		while at >= 1 and Mid(log[at]) > start do
			at = at - 1
		end
		for j = 1, n do
			local e = Copy(incoming[j])
			table.insert(log, at + j, e)
			added[#added + 1] = e
		end
		S.Changed(g, "events")
		return added
	end

	local C = {}
	for i = first, last do
		C[#C + 1] = log[i]
	end
	local m = #C
	local matchOf = Align(C, incoming, fresh)

	-- Paired stored lines keep their place and take the narrower window.
	-- But if either side could also have paired with another look-alike,
	-- which is which is a guess: the stored line then takes the span of both
	-- windows, so whichever deposit it stands for, its window still holds
	-- it. A new line goes after the stored line paired with the nearest
	-- paired line before it in the incoming list (before the first pair if
	-- none), merged by time with the unpaired stored lines there.
	local ckeys, ikeys = {}, {}
	for c = 1, m do ckeys[c] = S.Body(C[c]) end
	for jj = 1, n do ikeys[jj] = S.Body(incoming[jj]) end
	local function Ambiguous(ii, jj)
		for c = 1, m do
			if c ~= ii and ckeys[c] == ikeys[jj] and SameName(C[c].n, incoming[jj].n)
				and Overlap(C[c], incoming[jj]) then
				return true
			end
		end
		for j2 = 1, n do
			if j2 ~= jj and ikeys[j2] == ckeys[ii] and SameName(C[ii].n, incoming[j2].n)
				and Overlap(C[ii], incoming[j2]) then
				return true
			end
		end
		return false
	end
	local narrowed = false
	local paired = {} -- [stored index] = true
	local front, after = {}, {} -- new lines before any pair; [stored index] = new lines after it
	local anchor
	for jj = 1, n do
		local ii = matchOf[jj]
		if ii then
			paired[ii] = true
			anchor = ii
			local stored, inc = C[ii], incoming[jj]
			local lo, hi = max(stored.lo, inc.lo), min(stored.hi, inc.hi)
			if Ambiguous(ii, jj) then
				lo, hi = min(stored.lo, inc.lo), max(stored.hi, inc.hi)
			elseif hi - lo < PADDING + NARROW_MIN then
				-- A thin overlap is weak evidence that it's the same line;
				-- only a clear one narrows the window.
				lo, hi = stored.lo, stored.hi
			end
			if lo ~= stored.lo or hi ~= stored.hi then
				stored.lo, stored.hi = lo, hi
				narrowed = true
			end
			if stored.n == UNKNOWN and inc.n ~= UNKNOWN then
				stored.n = inc.n
				narrowed = true
			end
		else
			local e = Copy(incoming[jj])
			added[#added + 1] = e
			local list = front
			if anchor then
				list = after[anchor] or {}
				after[anchor] = list
			end
			list[#list + 1] = e
		end
	end
	local merged = {}
	local function Interleave(stored, new)
		local a, b = 1, 1
		while a <= #stored or b <= #new do
			if b > #new or (a <= #stored and Mid(stored[a]) <= Mid(new[b])) then
				merged[#merged + 1] = stored[a]
				a = a + 1
			else
				merged[#merged + 1] = new[b]
				b = b + 1
			end
		end
	end
	local ci = 1
	local run = {}
	while ci <= m and not paired[ci] do
		run[#run + 1] = C[ci]
		ci = ci + 1
	end
	Interleave(run, front)
	while ci <= m do
		local at = ci
		merged[#merged + 1] = C[at]
		ci = ci + 1
		run = {}
		while ci <= m and not paired[ci] do
			run[#run + 1] = C[ci]
			ci = ci + 1
		end
		Interleave(run, after[at] or {})
	end

	if #added > 0 or narrowed then
		local rebuilt = {}
		for k = 1, first - 1 do rebuilt[#rebuilt + 1] = log[k] end
		for k = 1, #merged do rebuilt[#rebuilt + 1] = merged[k] end
		for k = last + 1, #log do rebuilt[#rebuilt + 1] = log[k] end
		g.log[tab] = rebuilt
		S.Changed(g, "events")
	end
	return added
end

-- A tab's history without the nameless lines that have a named copy (same
-- contents, overlapping window; each named line stands in for one). Only
-- for saved data version 1 (the first test build): since then such a line
-- pairs with its named copy when that is read, and two lines of one read
-- are always two lines.
function S.DropNamelessCopies(log)
	local named, any = {}, false
	for index, e in ipairs(log) do
		if type(e) == "table" and e.n ~= UNKNOWN then
			local body = S.Body(e)
			local list = named[body]
			if not list then
				list = {}
				named[body] = list
			end
			list[#list + 1] = index
		elseif type(e) == "table" then
			any = true
		end
	end
	if not any then
		return log
	end
	local used, kept = {}, {}
	for _, e in ipairs(log) do
		local copy
		if type(e) == "table" and e.n == UNKNOWN then
			local gap
			for _, index in ipairs(named[S.Body(e)] or {}) do
				local other = log[index]
				if not used[index] and Overlap(other, e) then
					local g = math.abs(Mid(other) - Mid(e))
					if not copy or g < gap then
						copy, gap = index, g
					end
				end
			end
		end
		if copy then
			used[copy] = true
		else
			kept[#kept + 1] = e
		end
	end
	return kept
end

-- Every event with its tab, for the callers that look at all of them.
function S.Each(g, func)
	for tab, log in pairs(g.log) do
		for _, e in ipairs(log) do
			func(e, tab)
		end
	end
end

function S.Count(g)
	local n = 0
	for _, log in pairs(g.log) do
		n = n + #log
	end
	return n
end

--------------------------------------------------------------------------------
-- Digests: what two clients compare to see whether they hold the same history
--------------------------------------------------------------------------------

-- Lines are bucketed by the day of their latest possible time. A day's
-- digest is its count plus the sum of its lines' hashes, so the order the
-- lines were learned in doesn't matter.
function S.Digest(g)
	local d = digests[g]
	if d then
		return d
	end
	d = { n = 0, h = 0, days = {} }
	local MOD = U.MOD
	for tab, log in pairs(g.log) do
		for _, e in ipairs(log) do
			local day = floor(e.hi / U.DAY)
			local bucket = d.days[day]
			if not bucket then
				bucket = { n = 0, h = 0 }
				d.days[day] = bucket
			end
			local h = U.Hash(tab .. "|" .. S.Key(e))
			bucket.n = bucket.n + 1
			bucket.h = (bucket.h + h) % MOD
			d.n = d.n + 1
			d.h = (d.h + h) % MOD
		end
	end
	digests[g] = d
	return d
end

-- The events of one day, per tab, in each tab's order, with two hours of
-- the days either side. Another client may file a line near midnight under
-- the other day (its window differs a little); with the overlap, such a line
-- travels with both days, so the receiver always sees it next to its
-- neighbours rather than pairing a look-alike in its place.
local DAY_MARGIN = 2 * 3600

function S.DayEvents(g, day)
	local out = {}
	local from, to = day * U.DAY - DAY_MARGIN, (day + 1) * U.DAY + DAY_MARGIN
	for tab, log in pairs(g.log) do
		for _, e in ipairs(log) do
			if e.hi >= from and e.lo < to then
				local list = out[tab]
				if not list then
					list = {}
					out[tab] = list
				end
				list[#list + 1] = e
			end
		end
	end
	return out
end
