local _, ns = ...
local L, U = ns.L, ns.U

-- The guild raffle, run by officers. Members who gave in a window (gold
-- donated, or points earned) are the entrants; the prize pool is a share of
-- the gold donated in it; winners are drawn, weighted by what each gave (or
-- with an equal chance each), and the first gets the grand prize while the
-- rest split what's left evenly.
--
-- A draw is an officer record (Officer.lua, k = "raffle") holding the
-- entrants, the winners with their prizes, and the seed it was drawn with,
-- so every guild mate sees the same result and any Guild Donor can draw it
-- again from the same entrants to check it (R.Verify). Officers mark prizes
-- paid (k = "paid"); the officer's own withdrawal of the prize is then voided
-- so paying out costs them no points.

local R = {}
ns.Raffle = R

local floor, min, max = math.floor, math.min, math.max
local concat = table.concat
local SILVER = 100

R.DEFAULTS = { basis = "gold", days = 7, pool = 50, winners = 3, grand = 50, weighted = true, min = 0, officers = false }

--------------------------------------------------------------------------------
-- Settings
--------------------------------------------------------------------------------

-- The officers' raffle setting ("basis,days,pool,winners,grand,weighted,
-- least,officers"), and the members left out (rx:<name key> = 1).
function R.Settings(g)
	local st = ns.Officer.Settings(g)
	local rec = st.latest and st.latest.raffle
	local f = U.Split(tostring(rec and rec.v or ""), ",")
	local d = R.DEFAULTS
	local function N(i, lo, hi, default)
		local n = tonumber(f[i])
		if n and n >= lo and n <= hi then
			return n
		end
		return default
	end
	local s = {
		basis = f[1] == "points" and "points" or "gold",
		days = N(2, 0, 365, d.days),
		pool = N(3, 0, 100, d.pool),
		winners = floor(N(4, 1, 10, d.winners)),
		grand = N(5, 0, 100, d.grand),
		weighted = (f[6] == nil or f[6] == "") and d.weighted or f[6] == "1",
		min = N(7, 0, 1e12, d.min),
		officers = f[8] == "1",
		out = {},
	}
	for key, set in pairs(st.latest or {}) do
		local who = key:match("^rx:(.+)$")
		if who and tonumber(set.v) == 1 then
			s.out[who] = true
		end
	end
	return s
end

function R.Encode(s)
	return concat({ s.basis, s.days, s.pool, s.winners, s.grand, s.weighted and 1 or 0, s.min, s.officers and 1 or 0 }, ",")
end

-- The settings in words.
function R.Describe(s)
	local what = s.basis == "gold" and L["gold donated"] or L["points earned by donating"]
	local when = s.days == 0 and L["since the last raffle"] or L["in the last %s"]:format(U.Plural(s.days, L["day"], L["days"]))
	local text = L["Entrants: %s %s"]:format(what, when)
	if s.min > 0 then
		text = text .. ", " .. L["at least %s"]:format(s.basis == "gold" and U.Money(s.min) or U.Points(s.min))
	end
	text = text .. (s.officers and (", " .. L["officers left out"]) or "") .. ". "
	text = text .. L["Prize pool: %d%% of the gold donated. %s, the grand prize %d%% of the pool, the rest split evenly."]:format(
		s.pool, U.Plural(s.winners, L["winner"], L["winners"]), s.winners > 1 and s.grand or 100)
	text = text .. " " .. (s.weighted and L["Chances go by what each gave."] or L["Everyone has the same chance."])
	return text
end

--------------------------------------------------------------------------------
-- The next raffle, as it stands
--------------------------------------------------------------------------------

-- Raffles drawn and not taken back, newest first: { id, rec, t, from, pool,
-- basis, gold, winners = { { place, key, prize, paid } }, entrants = { { key, weight } } }.
function R.Past(g)
	local st = ns.Officer.Settings(g)
	local list, byID = {}, {}
	for _, rec in ipairs(st.raffles) do
		local r = {
			id = rec.id, rec = rec, t = rec.t, from = rec.s, pool = rec.p, basis = rec.b, gold = rec.gd,
			winners = {}, entrants = {},
		}
		for place, part in ipairs(U.Split(rec.w, "+")) do
			local key, prize = part:match("^(.-)%*(%d+)$")
			if key then
				r.winners[#r.winners + 1] = { place = place, key = key, prize = tonumber(prize) }
			end
		end
		for _, part in ipairs(U.Split(rec.x, "+")) do
			local key, weight = part:match("^(.-)%*([%d%.eE%+%-]+)$")
			weight = tonumber(weight)
			if key and weight then
				r.entrants[#r.entrants + 1] = { key = key, weight = weight }
			end
		end
		list[#list + 1] = r
		byID[rec.id] = r
	end
	for _, rec in ipairs(st.paid) do
		local r = byID[rec.ref]
		for _, w in ipairs(r and r.winners or {}) do
			if w.key == rec.n and not w.paid then
				w.paid = rec
				break
			end
		end
	end
	table.sort(list, function(a, b)
		if a.t ~= b.t then return a.t > b.t end
		return a.id > b.id
	end)
	return list
end

-- The window a raffle drawn now covers.
function R.Window(g, s, now)
	now = now or U.Now()
	if s.days == 0 then
		local last = R.Past(g)[1]
		return last and last.t or 0, now
	end
	return now - s.days * U.DAY, now
end

-- What each member gave in a window, by the basis: [name key] = amount
-- (copper, or points); and the gold put in the guild bank in it, for the
-- pool. Donations only: withdrawals don't take anything off.
function R.Contributions(g, from, to, basis)
	local st = ns.Officer.Settings(g)
	local voided = ns.Stats.Voided(g)
	local given, gold = {}, 0
	local function Add(member, n)
		if n and n > 0 then
			given[member] = (given[member] or 0) + n
		end
	end
	for tab, log in pairs(g.log) do
		local money = tab == ns.Store.MONEY
		for _, e in ipairs(log) do
			if e.k == "d" and not voided[e] and e.hi >= from and e.lo <= to then
				local member = ns.Stats.Canon(g, U.NameKey(e.n))
				if money then
					gold = gold + e.c
				end
				if basis == "gold" then
					Add(member, money and e.c or 0)
				else
					Add(member, ns.Stats.EventPoints(g, e, tab, st))
				end
			end
		end
	end
	-- Gold and items officers credited (sent by mail, say).
	for _, rec in ipairs(st.adjustments) do
		if (rec.g or rec.i) and rec.t >= from and rec.t <= to then
			local member = ns.Stats.Canon(g, rec.n)
			if basis == "gold" then
				Add(member, rec.g)
			else
				Add(member, (ns.Stats.AdjustPoints(g, rec)))
			end
		end
	end
	if basis == "points" then
		for _, give in ipairs(ns.Held.Gives(g)) do
			-- (Handing over something from the guild bank gives nothing.)
			if give.t >= from and give.t <= to and not give.bank then
				Add(give.holder, (ns.Held.GiveValue(g, give)))
			end
		end
	end
	return given, gold
end

-- Who may enter: guild members who gave at least the least, not left out.
-- { { key, amount, weight, chance } } by name key, and the total weight.
function R.Entrants(g, s, given)
	local list, total = {}, 0
	for key, amount in pairs(given) do
		local officer = ns.Officer.IsOfficerRank(g, ns.Roster.Rank(key))
		if key ~= "?" and amount >= s.min and not s.out[key] and ns.Roster.Find(key) and not (s.officers and officer) then
			local weight = s.weighted and amount or 1
			list[#list + 1] = { key = key, amount = amount, weight = weight }
			total = total + weight
		end
	end
	table.sort(list, function(a, b) return a.key < b.key end)
	for _, e in ipairs(list) do
		e.chance = total > 0 and e.weight / total or 0
	end
	return list, total
end

-- Prizes for n winners: the grand prize first, the rest split evenly, each
-- rounded down to whole silver.
function R.Prizes(pool, n, grand)
	local prizes = {}
	if n <= 0 then
		return prizes
	end
	if n == 1 then
		prizes[1] = floor(pool / SILVER) * SILVER
		return prizes
	end
	local first = floor(pool * grand / 100 / SILVER) * SILVER
	local each = floor((pool - first) / (n - 1) / SILVER) * SILVER
	prizes[1] = first
	for place = 2, n do
		prizes[place] = each
	end
	return prizes
end

-- The raffle if it were drawn now.
function R.Next(g)
	local s = R.Settings(g)
	local from, to = R.Window(g, s)
	local given, gold = R.Contributions(g, from, to, s.basis)
	local entrants, total = R.Entrants(g, s, given)
	local pool = floor(gold * s.pool / 100)
	return {
		settings = s, from = from, to = to, entrants = entrants, total = total, gold = gold, pool = pool,
		prizes = R.Prizes(pool, min(s.winners, #entrants), s.grand),
	}
end

--------------------------------------------------------------------------------
-- Drawing
--------------------------------------------------------------------------------

-- A random number stream from a seed (Park and Miller's, exact in Lua's
-- numbers), the same on every client.
local function Stream(seed)
	local x = seed % 2147483646 + 1
	return function()
		x = x * 16807 % 2147483647
		return x / 2147483647
	end
end

-- Draws n winners from entrants (in the given order) by weight, nobody
-- twice.
function R.Pick(entrants, n, seed)
	local rand = Stream(seed)
	local left = {}
	for i, e in ipairs(entrants) do
		left[i] = e
	end
	local winners = {}
	for place = 1, min(n, #left) do
		local total = 0
		for _, e in ipairs(left) do
			total = total + e.weight
		end
		local r = rand() * total
		local pick = #left
		for i, e in ipairs(left) do
			r = r - e.weight
			if r < 0 then
				pick = i
				break
			end
		end
		winners[place] = table.remove(left, pick)
	end
	return winners
end

-- Whether a raffle's winners are what its entrants and seed give.
function R.Verify(r)
	local again = R.Pick(r.entrants, #r.winners, r.rec.d)
	for place, w in ipairs(r.winners) do
		if not again[place] or again[place].key ~= w.key then
			return false
		end
	end
	return #again == #r.winners
end

local function EncodeEntrants(entrants)
	local parts = {}
	for i, e in ipairs(entrants) do
		parts[i] = e.key .. "*" .. tostring(e.weight)
	end
	return concat(parts, "+")
end

-- Draws the raffle now (officers only).
function R.Draw()
	local g = ns.guild
	if not g then
		U.Print(L["You are not in a guild."])
		return nil
	end
	if not ns.Officer.PlayerIsOfficer(g) then
		U.Print(L["Only officers can do that."])
		return nil
	end
	local nxt = R.Next(g)
	if #nxt.entrants == 0 then
		U.Print(L["Nobody can enter the raffle: nobody gave enough in its time."])
		return nil
	end
	if nxt.prizes[#nxt.prizes] < SILVER then
		U.Print(L["The prize pool is too small to split: %s."], U.Money(nxt.pool))
		return nil
	end
	-- Drawn from the entrants as written in the record, as every client reads them.
	local x = EncodeEntrants(nxt.entrants)
	local entrants = {}
	for _, part in ipairs(U.Split(x, "+")) do
		local key, weight = part:match("^(.-)%*(.+)$")
		entrants[#entrants + 1] = { key = key, weight = tonumber(weight) }
	end
	local seed = math.random(1, 2147483646)
	local winners = R.Pick(entrants, #nxt.prizes, seed)
	local w = {}
	for place, e in ipairs(winners) do
		w[place] = e.key .. "*" .. nxt.prizes[place]
	end
	local s = nxt.settings
	local rec = ns.Officer.Add({
		k = "raffle", s = nxt.from, b = s.basis, p = nxt.pool, gd = nxt.gold, q = s.pool, gp = s.grand,
		wt = s.weighted and 1 or 0, mn = s.min, xo = s.officers and 1 or 0, d = seed, w = concat(w, "+"), x = x,
	})
	if rec then
		U.Print(L["Raffle drawn: %s won the grand prize of %s."], ns.Stats.DisplayName(g, winners[1].key),
			U.Money(nxt.prizes[1]))
	end
	return rec
end

--------------------------------------------------------------------------------
-- Paying out, and saying so
--------------------------------------------------------------------------------

local function Find(g, raffleID, key)
	for _, r in ipairs(R.Past(g)) do
		if r.id == raffleID then
			for _, w in ipairs(r.winners) do
				if w.key == key then
					return r, w
				end
			end
			return r
		end
	end
end

-- An officer marks a prize paid; their own gold withdrawal of exactly the
-- prize since the draw is voided, so paying out costs them no points.
function R.MarkPaid(raffleID, key)
	local g = ns.guild
	if not g or not ns.Officer.PlayerIsOfficer(g) then
		U.Print(L["Only officers can do that."])
		return nil
	end
	local r, w = Find(g, raffleID, key)
	if not w then
		return nil
	end
	if w.paid then
		U.Print(L["%s's prize is already marked paid."], ns.Stats.DisplayName(g, key))
		return nil
	end
	local rec = ns.Officer.Add({ k = "paid", ref = raffleID, n = key, g = w.prize })
	if not rec then
		return nil
	end
	local me = ns.Stats.Canon(g, U.NameKey(U.PlayerName()))
	local voided = ns.Stats.Voided(g)
	local found
	for _, e in ipairs(g.log[ns.Store.MONEY] or {}) do
		if not found and e.k == "w" and e.c == w.prize and e.hi >= r.t and not voided[e]
			and ns.Stats.Canon(g, U.NameKey(e.n)) == me then
			found = e
		end
	end
	local name = ns.Stats.DisplayName(g, key)
	if found then
		ns.Officer.Void(found, ns.Store.MONEY, L["raffle prize for %s"]:format(name))
		U.Print(L["%s's prize marked paid; your withdrawal of %s counts for nothing."], name, U.Money(w.prize))
	else
		U.Print(L["%s's prize marked paid. No withdrawal of exactly %s by you since the draw was found: void it on the Activity page if it shouldn't cost you points."],
			name, U.Money(w.prize))
	end
	return rec
end

-- The results, as lines for guild chat (plain text, each under 255 characters).
function R.AnnounceLines(g, r)
	local function Name(key)
		return ns.Stats.DisplayName(g, key)
	end
	local lines = {
		L["Guild raffle (%s to %s): a prize pool of %s among %s."]:format(date("%b %d", r.from), date("%b %d", r.t),
			U.Money(r.pool), U.Plural(#r.entrants, L["entrant"], L["entrants"])),
	}
	if r.winners[1] then
		lines[#lines + 1] = L["Grand prize: %s, %s!"]:format(Name(r.winners[1].key), U.Money(r.winners[1].prize))
	end
	local line
	for place = 2, #r.winners do
		local part = ("%s (%s)"):format(Name(r.winners[place].key), U.Money(r.winners[place].prize))
		if line and #line + #part + 2 > 240 then
			lines[#lines + 1] = line
			line = nil
		end
		line = line and (line .. ", " .. part) or (L["Also winning:"] .. " " .. part)
	end
	if line then
		lines[#lines + 1] = line
	end
	return lines
end

-- Posts the results in guild chat (an officer's click).
function R.Announce(raffleID)
	local g = ns.guild
	local r = g and Find(g, raffleID)
	if not r then
		return false
	end
	local Send = C_ChatInfo and C_ChatInfo.SendChatMessage or SendChatMessage
	for _, line in ipairs(R.AnnounceLines(g, r)) do
		Send(line, "GUILD")
	end
	return true
end

-- Members are told when a raffle is drawn, and winners what they won.
-- g.raffleTold is when the newest raffle told of was drawn (kept, so
-- logging in again doesn't tell it twice). Only raffles drawn lately are
-- told, so older ones arriving by sync on a new install aren't.
local TELL_WITHIN = 2 * 86400
ns.On("CHANGED", function(g)
	if g ~= ns.guild then
		return
	end
	local past = R.Past(g)
	local newest = past[1]
	if g.raffleTold == nil then
		g.raffleTold = newest and newest.t or 0
		return
	end
	if not newest or newest.t <= g.raffleTold then
		return
	end
	local me = ns.Stats.Canon(g, U.NameKey(U.PlayerName()))
	local lately = U.Now() - TELL_WITHIN
	for i = #past, 1, -1 do
		local r = past[i]
		if r.t > g.raffleTold and r.t > lately and ns.Held.Wants("raffle") then
			local first = r.winners[1]
			U.Print(L["The guild raffle was drawn: %s won the grand prize of %s (pool %s)."],
				first and ns.Stats.DisplayName(g, first.key) or "?", first and U.Money(first.prize) or "", U.Money(r.pool))
			for _, w in ipairs(r.winners) do
				if w.key == me then
					U.Print(L["|cff40ff40You won %s in the guild raffle!|r"], U.Money(w.prize))
				end
			end
		end
	end
	g.raffleTold = newest.t
end)
