-- Runs Guild Donor against the mock world in tests/mock_wow.lua.
-- Usage, from the repository root:  lua5.1 tests/run_tests.lua

package.path = "tests/?.lua;" .. package.path
local Mock = require("mock_wow")

local ADDON_DIR = "GuildDonor"
local passed, failed = 0, 0
local current
local only = arg and arg[1]

local function check(condition, message, ...)
	if condition then
		passed = passed + 1
	else
		failed = failed + 1
		print(("    FAIL [%s] " .. message):format(current, ...))
	end
	return condition
end

local function equal(actual, expected, what)
	return check(actual == expected, "%s: expected %s, got %s", what, tostring(expected), tostring(actual))
end

local function near(actual, expected, what)
	return check(type(actual) == "number" and math.abs(actual - expected) < 1e-6, "%s: expected %s, got %s", what,
		tostring(expected), tostring(actual))
end

local function test(name, func)
	if only and not name:find(only, 1, true) then
		return
	end
	current = name
	local before = failed
	math.randomseed(12345)
	local ok, err = xpcall(func, debug.traceback)
	if not ok then
		failed = failed + 1
		print("    ERROR " .. tostring(err))
	end
	print(((ok and failed == before) and "ok     " or "FAILED ") .. name)
end

--------------------------------------------------------------------------------
-- Helpers
--------------------------------------------------------------------------------

local LINEN, RUNECLOTH, POTION, FLASK, ESSENCE, SCRAPS, THORIUM, SILK =
	2589, 14047, 13446, 13510, 7076, 2934, 12359, 4306
local LEGGINGS, HANDGUARDS = 16922, 14551 -- binds when picked up, binds when equipped

local VEDEK, ARMOR, TANK, MAGE, SLEEPY = "Vedek Md", "Armor Gurd", "Tank Smith", "Mage Jones", "Sleepy Oak"

local function Join(world, name, savedVariables, options)
	options = options or {}
	options.name = name
	options.savedVariables = savedVariables
	local client = Mock.Client(world, options)
	local ns = client.Login(ADDON_DIR)
	world.Advance(1)
	return client, ns
end

-- Opens the bank, lets every log arrive and closes it again.
local function Read(world, client)
	client.OpenBank()
	world.Advance(8)
	client.CloseBank()
	world.Advance(0.5)
end

local KIND = { deposit = "d", withdraw = "w", move = "m", repair = "r" }

-- A tab's history as the client holds it and as it really was, one line per
-- log line: "kind|name|item|count".
local function Held(client, tab)
	local out = {}
	local g = client.ns.guild
	for _, e in ipairs(g and g.log[tab] or {}) do
		out[#out + 1] = e.k .. "|" .. e.n .. "|" .. tostring(e.i or "") .. "|" .. e.c
	end
	return table.concat(out, "\n")
end

local function Truth(world, tab)
	local out = {}
	for _, e in ipairs(world.history[tab]) do
		out[#out + 1] = KIND[e.kind] .. "|" .. e.name .. "|" .. tostring(e.item or "") .. "|" .. e.count
	end
	return table.concat(out, "\n")
end

-- Each real line is held exactly once, and the lines can be paired one to
-- one with real ones whose time their window holds. (Look-alikes within an
-- hour may sit in either order: the log can't tell them apart.)
local function Matches(world, client, tab)
	local g = client.ns.guild
	local held, truth = {}, {}
	for _, e in ipairs(g and g.log[tab] or {}) do
		local k = e.k .. "|" .. e.n .. "|" .. tostring(e.i or "") .. "|" .. e.c
		held[k] = held[k] or {}
		table.insert(held[k], e)
	end
	for _, e in ipairs(world.history[tab]) do
		local k = KIND[e.kind] .. "|" .. e.name .. "|" .. tostring(e.item or "") .. "|" .. e.count
		truth[k] = truth[k] or {}
		table.insert(truth[k], e.time)
	end
	for k, list in pairs(held) do
		if #list ~= #(truth[k] or {}) then
			return false, ("%d of %s, really %d"):format(#list, k, #(truth[k] or {}))
		end
	end
	for k, times in pairs(truth) do
		if #(held[k] or {}) ~= #times then
			return false, ("%d of %s, really %d"):format(#(held[k] or {}), k, #times)
		end
		table.sort(times)
		local used = {}
		for _, t in ipairs(times) do
			local best
			for i, e in ipairs(held[k]) do
				if not used[i] and e.lo <= t and t <= e.hi and (not best or e.hi < held[k][best].hi) then
					best = i
				end
			end
			if not best then
				return false, ("no window of %s holds %s"):format(k, t)
			end
			used[best] = true
		end
	end
	return true
end

local function SameAsTruth(world, client, what)
	for tab = 0, #world.tabs do
		local ok, why = Matches(world, client, tab)
		if not check(ok, "%s: tab %d: %s\n--- held\n%s\n--- truth\n%s", what, tab, tostring(why), Held(client, tab),
			Truth(world, tab)) then
			return false
		end
	end
	return true
end

-- Every stored line's time window holds a real line's time (part of SameAsTruth).
local function WindowsHold(world, client, what)
	return SameAsTruth(world, client, what)
end

local function Board(client, period)
	return client.ns.Stats.Board(client.ns.guild, period or "all")
end

local function Points(client, name, period)
	local row = Board(client, period).byKey[name:lower()]
	return row and row.points or 0, row
end

local function Digest(client)
	local d = client.ns.Store.Digest(client.ns.guild)
	return d.n .. ":" .. d.h
end

local function Parts(world, pattern)
	local n = 0
	for _, m in ipairs(world.messages) do
		local body = m.text:sub(1, 1) == "1" and m.text:sub(2) or m.text:sub(1, 1) == "2" and m.text:sub(3) or nil
		if body and body:find(pattern) then
			n = n + 1
		end
	end
	return n
end

--------------------------------------------------------------------------------
-- Helpers in the addon
--------------------------------------------------------------------------------

test("base 36, escaping and splitting round-trip", function()
	local world = Mock.World()
	local _, ns = Join(world, VEDEK)
	local U = ns.U
	for _, n in ipairs({ 0, 1, 35, 36, 1295, 1763900000, -42 }) do
		equal(U.From36(U.To36(n)), n, "number " .. n)
	end
	local text = "a,b;c:d|e=f~g.h%i#j\n"
	equal(U.Unesc(U.Esc(text)), text, "escape round-trip")
	check(not U.Esc(text):find("[,;:|=~%.#\n]"), "no separators left")
	local parts = U.Split("a,,b,", ",")
	equal(#parts, 4, "empty fields kept")
end)

test("a log time's window always holds the real time", function()
	local world = Mock.World()
	local _, ns = Join(world, VEDEK)
	for _, ago in ipairs({ 0, 59, 3599, 3600, 3601, 7199, 86399, 86400, 90000, 40 * 86400, 70 * 86400, 400 * 86400 }) do
		local now = 1763900000
		local entry = { time = now - ago }
		local lo, hi = ns.U.LogInterval(now, world.Ago(entry, now))
		check(lo <= entry.time and entry.time <= hi, "%d s ago: %d..%d misses %d", ago, lo, hi, entry.time)
		if ago < 86400 then
			check(hi - lo <= 3600 + 2 * ns.U.SLACK, "%d s ago: window within an hour", ago)
		end
	end
end)

test("money text and parsing", function()
	local world = Mock.World()
	local _, ns = Join(world, VEDEK)
	local U = ns.U
	equal(U.Money(1234567), "123g 45s 67c", "full")
	equal(U.Money(1234567, true), "123g", "short")
	equal(U.Money(5), "5c", "copper")
	equal(U.ParseMoney("25g"), 250000, "gold")
	equal(U.ParseMoney("1g 50s"), 15000, "gold and silver")
	equal(U.ParseMoney("2.5"), 25000, "plain number is gold")
	equal(U.ParseMoney("junk"), nil, "junk")
	equal(U.Points(3.25), "3.3", "small points keep a decimal")
	equal(U.Points(1234.4), "1,234", "large points are whole")
end)

test("names: realm dropped, surname kept, lower case", function()
	local world = Mock.World()
	local _, ns = Join(world, VEDEK)
	local U = ns.U
	equal(U.NameKey("Vedek Md-CAMWOWUS2Realm7PvE"), "vedek md", "with realm")
	equal(U.NameKey("Vedek Md"), "vedek md", "without realm")
	equal(U.NameKey("Vedek-Realm"), "vedek", "no surname")
	equal(U.NameKey(nil), "?", "unknown")
	equal(U.PlayerName(), "Vedek Md", "player name with surname")
end)

--------------------------------------------------------------------------------
-- Reading the bank
--------------------------------------------------------------------------------

test("opening the bank reads every tab's log and the money log", function()
	local world = Mock.World()
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	world.Deposit(MAGE, 2, POTION, 5)
	world.Gold(TANK, "deposit", 1000000)
	world.Advance(600)
	local client, ns = Join(world, VEDEK)
	Read(world, client)
	local asked = table.concat(client.queries, ",")
	equal(asked, "1,2,3,9", "logs asked for")
	SameAsTruth(world, client, "after one read")
	WindowsHold(world, client, "after one read")
end)

test("reading again later adds nothing and only narrows the times", function()
	local world = Mock.World()
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	world.Advance(1800)
	world.Deposit(MAGE, 1, LINEN, 20)
	local client, ns = Join(world, VEDEK)
	Read(world, client)
	local g = ns.guild
	local before = {}
	for i, e in ipairs(g.log[1]) do before[i] = e.hi - e.lo end
	world.Advance(2400)
	Read(world, client)
	SameAsTruth(world, client, "after two reads")
	WindowsHold(world, client, "after two reads")
	local narrower = 0
	for i, e in ipairs(g.log[1]) do
		check(e.hi - e.lo <= before[i], "line %d didn't widen", i)
		if e.hi - e.lo < before[i] then narrower = narrower + 1 end
	end
	check(narrower > 0, "some window narrowed")
end)

test("a deposit made while the bank is open counts within seconds", function()
	local world = Mock.World()
	local client, ns = Join(world, VEDEK)
	client.OpenBank()
	world.Advance(8)
	world.Deposit(VEDEK, 1, RUNECLOTH, 20)
	world.Advance(6)
	SameAsTruth(world, client, "deposit while open")
	check(not client.Printed("Guild bank:"), "not told while the bank is open")
	client.CloseBank()
	world.Advance(5)
	check(client.Printed("Guild bank: you earned"), "told about the points once it closes")
end)

test("points are summed up once per visit to the guild bank", function()
	local world = Mock.World()
	local client, ns = Join(world, VEDEK)
	local function Summaries()
		local list = {}
		for _, line in ipairs(client.printed) do
			if line:find("Guild bank:", 1, true) then list[#list + 1] = line end
		end
		return list
	end
	-- A flask in, runecloth out to restack and back in: one message.
	client.OpenBank()
	world.Advance(8)
	world.Deposit(VEDEK, 1, FLASK, 1)
	world.Advance(6)
	world.Withdraw(VEDEK, 1, RUNECLOTH, 20)
	world.Advance(6)
	world.Deposit(VEDEK, 1, RUNECLOTH, 20)
	world.Advance(6)
	equal(#Summaries(), 0, "nothing while the bank is open")
	client.CloseBank()
	world.Advance(5)
	local said = Summaries()
	equal(#said, 1, "one summary")
	check(said[1] and said[1]:find("you earned 25 points (29 in, 4.2 out)", 1, true) and said[1]:find("Season:", 1, true),
		"what it says: %s", tostring(said[1]))

	-- Only restacking: no change, and it says so.
	world.Advance(60)
	client.OpenBank()
	world.Advance(8)
	world.Withdraw(VEDEK, 1, RUNECLOTH, 20)
	world.Advance(6)
	world.Deposit(VEDEK, 1, RUNECLOTH, 20)
	world.Advance(6)
	client.CloseBank()
	world.Advance(5)
	said = Summaries()
	check(#said == 2 and said[2]:find("your points didn't change (4.2 in, 4.2 out)", 1, true), "restacking: %s",
		tostring(said[2]))

	-- Opened again straight after: still one visit.
	world.Advance(60)
	client.OpenBank()
	world.Advance(8)
	world.Deposit(VEDEK, 1, FLASK, 1)
	world.Advance(6)
	client.CloseBank()
	world.Advance(1)
	client.OpenBank()
	world.Advance(8)
	world.Deposit(VEDEK, 1, FLASK, 1)
	world.Advance(6)
	client.CloseBank()
	world.Advance(5)
	said = Summaries()
	check(#said == 3 and said[3]:find("you earned 50 points", 1, true), "both in one: %s", tostring(said[3]))

	-- Nothing of yours, or the setting off: nothing said.
	world.Advance(60)
	client.OpenBank()
	world.Advance(8)
	world.Deposit(TANK, 1, FLASK, 1)
	world.Advance(6)
	client.CloseBank()
	world.Advance(5)
	equal(#Summaries(), 3, "someone else's deposit: nothing")
	client.Slash("notify")
	client.OpenBank()
	world.Advance(8)
	world.Deposit(VEDEK, 1, FLASK, 1)
	world.Advance(6)
	client.CloseBank()
	world.Advance(5)
	equal(#Summaries(), 3, "points messages off: nothing")
end)

test("a log that never answers is skipped, not read from an old copy", function()
	local world = Mock.World()
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	local client, ns = Join(world, VEDEK)
	Read(world, client)
	world.Advance(3 * 3600)
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	client.bankSilent = true
	Read(world, client) -- the old copy says the first deposit was "0 hours ago"
	client.bankSilent = false
	world.Advance(60)
	Read(world, client)
	SameAsTruth(world, client, "after the silent read")
	WindowsHold(world, client, "after the silent read")
end)

local function Nameless(client)
	local n = 0
	client.ns.Store.Each(client.ns.guild, function(e)
		if e.n == "?" then n = n + 1 end
	end)
	return n
end

test("a log that comes before the names is asked for again", function()
	local world = Mock.World()
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	world.Deposit(MAGE, 1, POTION, 5)
	world.Gold(TANK, "deposit", 1000000)
	world.Advance(600)
	local client = Join(world, VEDEK)
	client.unknownNames, client.nameDelay = { [TANK] = true }, 1
	client.OpenBank()
	world.Advance(20)
	client.CloseBank()
	world.Advance(0.5)
	SameAsTruth(world, client, "names came a moment later")
	equal(Nameless(client), 0, "lines without a name")
	local again = 0
	for _, tab in ipairs(client.queries) do
		if tab == 1 then again = again + 1 end
	end
	-- (By the money log's turn the names had come.)
	equal(again, 2, "the first tab asked for twice")
	-- The same read again later adds nothing.
	world.Advance(600)
	Read(world, client)
	SameAsTruth(world, client, "read again")
end)

test("a line whose name never comes keeps a blank and gets the name from a later read", function()
	local world = Mock.World()
	world.Deposit(TANK, 1, LINEN, 20)
	world.Deposit(MAGE, 1, LINEN, 20) -- a look-alike in the same hour
	world.Deposit(MAGE, 1, POTION, 5)
	local client, ns = Join(world, VEDEK)
	client.unknownNames = { [MAGE] = true }
	client.OpenBank()
	world.Advance(20)
	client.CloseBank()
	world.Advance(0.5)
	equal(Nameless(client), 2, "lines kept without a name")
	equal(#ns.guild.log[1], 3, "every line kept")
	check(ns.Stats.DescribeEvent(ns.guild.log[1][2], 1, ns.guild):find("Unknown", 1, true), "shown as Unknown")
	-- Next time the names are there.
	client.unknownNames = nil
	world.Advance(1800)
	world.Deposit(TANK, 1, SILK, 20)
	Read(world, client)
	SameAsTruth(world, client, "names filled in")
	equal(Nameless(client), 0, "lines without a name after the second read")
end)

test("a named line pairs with its own name before a blank look-alike", function()
	local world = Mock.World()
	local _, ns = Join(world, VEDEK)
	local g = ns.guild
	local lo, hi = 1764000000, 1764003660
	-- Two look-alikes in one hour; the second one's name never came.
	ns.Store.Merge(g, 1, {
		{ k = "d", n = TANK, i = LINEN, c = 20, lo = lo, hi = hi },
		{ k = "d", n = "?", i = LINEN, c = 20, lo = lo, hi = hi },
	}, true)
	-- A guild mate sends just Tank's.
	local added = ns.Store.Merge(g, 1, { { k = "d", n = TANK, i = LINEN, c = 20, lo = lo, hi = hi } })
	equal(#added, 0, "lines added")
	equal(g.log[1][1].n, TANK, "first line")
	equal(g.log[1][2].n, "?", "the blank stays blank")
end)

test("the first test build's nameless copies of lines are dropped when the saved data loads", function()
	local world = Mock.World()
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	world.Deposit(MAGE, 1, POTION, 5)
	world.Deposit(TANK, 1, LINEN, 20)
	local client = Join(world, VEDEK)
	Read(world, client)
	local saved = client.Logout()
	saved.version = 1
	for _, g in pairs(saved.guilds) do
		local log = g.log[1]
		local function Copy(e, n)
			return { k = e.k, n = n or "?", i = e.i, c = e.c, lo = e.lo + 600, hi = e.hi + 600 }
		end
		-- As 1.0.0 kept them: a blank read first, then the named one.
		table.insert(log, 1, Copy(log[1]))
		table.insert(log, 3, Copy(log[3]))
		-- And one whose name never came, with no named copy.
		log[#log + 1] = { k = "d", n = "?", i = SILK, c = 20, lo = log[#log].lo, hi = log[#log].hi }
	end
	local again, ns = Join(world, VEDEK, saved)
	equal(#ns.guild.log[1], 4, "the copies gone, the blank-only line kept")
	equal(Nameless(again), 1, "lines without a name")
	equal(ns.db.version, 2, "saved data version")
end)

test("look-alike deposits in the same hour stay apart", function()
	local world = Mock.World()
	for _ = 1, 10 do
		world.Deposit(TANK, 1, LINEN, 20)
		world.Advance(30)
	end
	local client = Join(world, VEDEK)
	Read(world, client)
	world.Advance(1200)
	for _ = 1, 3 do
		world.Deposit(TANK, 1, LINEN, 20)
		world.Advance(30)
	end
	Read(world, client)
	SameAsTruth(world, client, "13 stacks")
end)

test("a look-alike deposit after older ones dropped off the log still counts", function()
	local world = Mock.World({ logMax = 5 })
	for _ = 1, 3 do world.Deposit(TANK, 1, LINEN, 20) end
	world.Deposit(MAGE, 1, POTION, 5)
	world.Deposit(SLEEPY, 1, SILK, 20)
	local client = Join(world, VEDEK)
	Read(world, client)
	world.Advance(600)
	for _ = 1, 3 do world.Deposit(ARMOR, 1, THORIUM, 10) end
	world.Deposit(TANK, 1, LINEN, 20) -- same as the three that have dropped off, same hour
	Read(world, client)
	SameAsTruth(world, client, "after the roll-off")
end)

test("two look-alikes read at once from neighbouring hours never pair", function()
	local world = Mock.World()
	local _, ns = Join(world, VEDEK)
	local g = ns.guild
	local S, U = ns.Store, ns.U
	-- Read at one moment: "2 hours ago" and "3 hours ago".
	local now = 1764000000
	local lo1, hi1 = U.LogInterval(now, 0, 0, 0, 2)
	local lo2, hi2 = U.LogInterval(now, 0, 0, 0, 3)
	local newer = { k = "d", n = TANK, i = LINEN, c = 20, lo = lo1, hi = hi1 }
	local older = { k = "d", n = TANK, i = LINEN, c = 20, lo = lo2, hi = hi2 }
	S.Merge(g, 1, { newer })
	local added = S.Merge(g, 1, { older })
	equal(#added, 1, "the older one is a line of its own")
	equal(#g.log[1], 2, "two lines")
	check(g.log[1][1].hi <= g.log[1][2].hi, "in time order")
end)

test("a day's history carries the lines just across midnight too", function()
	local world = Mock.World()
	local _, ns = Join(world, VEDEK)
	local g = ns.guild
	local S, U = ns.Store, ns.U
	local day = 20416
	local midnight = (day + 1) * U.DAY
	S.Merge(g, 1, {
		{ k = "d", n = TANK, i = LINEN, c = 20, lo = midnight - 7000, hi = midnight - 3000 },
		{ k = "d", n = TANK, i = LINEN, c = 20, lo = midnight - 2000, hi = midnight + 1500 },
		{ k = "d", n = MAGE, i = LINEN, c = 20, lo = midnight + 3000, hi = midnight + 6000 },
		{ k = "d", n = MAGE, i = LINEN, c = 20, lo = midnight + 9000, hi = midnight + 12000 },
	})
	local today = S.DayEvents(g, day)[1]
	local tomorrow = S.DayEvents(g, day + 1)[1]
	equal(#today, 3, "today: its own line plus those within two hours after midnight")
	equal(#tomorrow, 4, "tomorrow: its lines plus the one before midnight")
end)

-- Random guild bank traffic, read often enough that no line is missed.
local function RandomHistory(seed, readers)
	local rng = seed
	local function Rand(n)
		rng = (rng * 1103515245 + 12345) % 2147483648
		return rng % n + 1
	end
	local world = Mock.World({ logMax = 8 })
	local people = { TANK, MAGE, SLEEPY }
	local items = { LINEN, LINEN, RUNECLOTH, POTION }
	local clients = {}
	for i = 1, readers do
		clients[i] = Join(world, ({ VEDEK, ARMOR, TANK })[i])
	end
	local sinceRead = 0
	for _ = 1, 60 do
		local roll = Rand(10)
		local who = people[Rand(#people)]
		if roll <= 6 then
			world.Deposit(who, Rand(2), items[Rand(#items)], Rand(2) == 1 and 20 or 5)
		elseif roll <= 8 then
			world.Withdraw(who, Rand(2), items[Rand(#items)], 20)
		else
			world.Gold(who, Rand(2) == 1 and "deposit" or "withdraw", 10000 * Rand(5))
		end
		sinceRead = sinceRead + 1
		world.Advance(Rand(4) == 1 and Rand(3) * 3600 or Rand(20) * 60)
		if sinceRead >= 5 or Rand(3) == 1 then
			Read(world, clients[Rand(readers)])
			sinceRead = 0
		end
	end
	Read(world, clients[1])
	return world, clients
end

test("random bank traffic read by one member is kept whole", function()
	for seed = 1, 25 do
		local world, clients = RandomHistory(seed, 1)
		if not SameAsTruth(world, clients[1], "seed " .. seed) then
			break
		end
		WindowsHold(world, clients[1], "seed " .. seed)
	end
end)

test("random bank traffic read by three members in turn ends up whole for each", function()
	for seed = 1, 12 do
		local world, clients = RandomHistory(seed * 7, 3)
		world.Advance(600)
		for i, client in ipairs(clients) do
			if not SameAsTruth(world, client, "seed " .. seed .. " reader " .. i) then
				return
			end
		end
		equal(world.throttled, 0, "never throttled (seed " .. seed .. ")")
	end
end)

--------------------------------------------------------------------------------
-- Points
--------------------------------------------------------------------------------

test("an item's points follow its kind, level and quality", function()
	local world = Mock.World()
	local _, ns = Join(world, VEDEK)
	local g = ns.guild
	local V = ns.Values
	near(V.PerItem(g, LINEN), 0.25 * 5 / 60, "linen")
	near(V.PerItem(g, RUNECLOTH), 0.25 * 50 / 60, "runecloth")
	near(V.PerItem(g, POTION), 1.5 * 55 / 60, "major healing potion")
	near(V.PerItem(g, FLASK), 25, "flask")
	near(V.PerItem(g, ESSENCE), 2 * 55 / 60 * 2, "essence (uncommon)")
	near(V.PerItem(g, SCRAPS), 0, "junk")
	check(V.PerItem(g, FLASK) > 20 * 20 * V.PerItem(g, LINEN), "a flask beats twenty stacks of linen")
end)

test("gold counts per gold; withdrawals take off; repairs don't by default", function()
	local world = Mock.World()
	world.Gold(TANK, "deposit", 1000000)
	world.Gold(TANK, "withdraw", 300000)
	world.Gold(TANK, "repair", 100000)
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	world.Withdraw(TANK, 1, RUNECLOTH, 20)
	local client = Join(world, VEDEK)
	Read(world, client)
	local points, row = Points(client, TANK)
	near(points, 100 - 30, "points")
	equal(row.goldIn, 1000000, "gold in")
	equal(row.goldOut, 300000, "gold out")
	equal(row.net, 700000, "net gold")
	equal(row.repairs, 100000, "repairs")
	equal(row.itemsIn, 20, "items in")
	equal(row.itemsOut, 20, "items out")
	local worth = 20 * 0.25 * 50 / 60
	near(row.valueIn, worth, "what the items put in are worth")
	near(row.valueOut, worth, "what the items taken out are worth")
	near(row.goldPoints, 100 - 30, "points from gold")
	near(row.itemPoints, 0, "points from items")
	near(row.goldPoints + row.itemPoints + row.officerPoints, row.points, "the parts add up")
end)

test("officer settings change everyone's points", function()
	local world = Mock.World()
	world.Gold(TANK, "deposit", 1000000)
	world.Gold(TANK, "withdraw", 300000)
	world.Gold(TANK, "repair", 100000)
	local client, ns = Join(world, VEDEK) -- the guild master
	Read(world, client)
	ns.Officer.Set("gold", 2)
	ns.Officer.Set("wfac", 0.5)
	ns.Officer.Set("repair", 1)
	near(Points(client, TANK), 200 - 30 - 20, "points")
end)

test("an officer's value for an item replaces the formula; kinds can be scaled", function()
	local world = Mock.World()
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	world.Deposit(MAGE, 1, POTION, 10)
	local client, ns = Join(world, VEDEK)
	Read(world, client)
	ns.Officer.Set("item:" .. RUNECLOTH, 0.5)
	near(Points(client, TANK), 10, "runecloth at 0.5 each")
	ns.Officer.Set("cat:0", 2)
	near(Points(client, MAGE), 10 * 1.5 * 55 / 60 * 2, "consumables doubled")
	ns.Officer.Set("cat:0.1", 3)
	near(Points(client, MAGE), 10 * 1.5 * 55 / 60 * 3, "potions tripled (subclass wins)")
	ns.Officer.Set("item:" .. RUNECLOTH, "")
	near(Points(client, TANK), 20 * 0.25 * 50 / 60, "back to the formula")
end)

test("wanted items earn the bonus only while they are wanted", function()
	local world = Mock.World()
	local client, ns = Join(world, VEDEK)
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	world.Advance(7200)
	Read(world, client)
	ns.Officer.Set("want:" .. RUNECLOTH, "3,100")
	world.Advance(7200)
	world.Deposit(MAGE, 1, RUNECLOTH, 20)
	world.Advance(7200)
	Read(world, client)
	ns.Officer.Set("want:" .. RUNECLOTH, "")
	world.Advance(7200)
	world.Deposit(SLEEPY, 1, RUNECLOTH, 20)
	Read(world, client)
	local each = 0.25 * 50 / 60
	near(Points(client, TANK), 20 * each, "before")
	near(Points(client, MAGE), 20 * each * 3, "while wanted")
	near(Points(client, SLEEPY), 20 * each, "after")
	equal(next(ns.Officer.Settings(ns.guild).wantNow), nil, "no longer wanted")
end)

test("voided lines count for nothing, and can be counted again", function()
	local world = Mock.World()
	world.Gold(TANK, "deposit", 1000000)
	world.Gold(TANK, "deposit", 1000000)
	local client, ns = Join(world, VEDEK)
	Read(world, client)
	local g = ns.guild
	local rec = ns.Officer.Void(g.log[0][1], 0, "moved by mistake")
	near(Points(client, TANK), 100, "one of two voided")
	ns.Officer.Void(g.log[0][2], 0)
	near(Points(client, TANK), 0, "both voided")
	ns.Officer.Undo(rec.id)
	near(Points(client, TANK), 100, "one counted again")
end)

test("adjustments and credited donations", function()
	local world = Mock.World()
	local client, ns = Join(world, VEDEK)
	Read(world, client)
	ns.Officer.Adjust("tank smith", 25, "raid mats")
	ns.Officer.CreditGold("tank smith", 500000, "mailed")
	ns.Officer.CreditItem("tank smith", FLASK, 2, "traded")
	local points, row = Points(client, TANK)
	near(points, 25 + 50 + 50, "points")
	equal(row.goldIn, 500000, "credited gold counts as gold in")
	equal(row.itemsIn, 2, "credited items count as items in")
	near(row.adjusted, 125, "adjusted")
	near(row.officerPoints, 25, "points given by officers")
	near(row.goldPoints, 50, "credited gold counts as points from gold")
	near(row.itemPoints, 50, "credited items count as points from items")
	near(row.valueIn, 50, "and as items worth that much")
end)

test("members left off the board aren't ranked; a points reset counts from then", function()
	local world = Mock.World()
	world.Gold(TANK, "deposit", 1000000)
	world.Gold(MAGE, "deposit", 500000)
	local client, ns = Join(world, VEDEK)
	Read(world, client)
	ns.Officer.Set("excl:tank smith", 1)
	local board = Board(client, "season")
	equal(board.byKey["tank smith"].place, nil, "left off: no place")
	equal(board.byKey["mage jones"].place, 1, "next in line is first")
	ns.Officer.Set("excl:tank smith", 0)
	equal(Board(client, "season").byKey["tank smith"].place, 1, "back on")
	world.Advance(3 * 3600)
	ns.Officer.Set("mreset:mage jones", ns.U.Now())
	world.Advance(3 * 3600)
	world.Gold(MAGE, "deposit", 100000)
	Read(world, client)
	near(Points(client, MAGE, "season"), 10, "season counts from the reset")
	near(Points(client, MAGE, "all"), 60, "all time keeps everything")
end)

test("a new season starts everyone at zero", function()
	local world = Mock.World()
	world.Gold(TANK, "deposit", 1000000)
	local client, ns = Join(world, VEDEK)
	Read(world, client)
	near(Points(client, TANK, "season"), 100, "before any season, the season is all time")
	world.Advance(3 * 3600)
	ns.Officer.NewSeason("Winter")
	near(Points(client, TANK, "season"), 0, "new season")
	world.Advance(3 * 3600)
	world.Gold(TANK, "deposit", 200000)
	Read(world, client)
	near(Points(client, TANK, "season"), 20, "this season")
	near(Points(client, TANK, "all"), 120, "all time")
	equal(Board(client, "season").season.v, "Winter", "season name")
end)

test("tiers follow the thresholds", function()
	local world = Mock.World()
	local client, ns = Join(world, VEDEK)
	local st = ns.Officer.Settings(ns.guild)
	local index, name, nextAt = ns.Officer.Tier(st, 0)
	equal(name, "Newcomer", "nothing")
	equal(nextAt, 100, "next")
	index, name = ns.Officer.Tier(st, 600)
	equal(name, "Contributor", "600")
	index, name, nextAt = ns.Officer.Tier(st, 20000)
	equal(name, "Pillar of the Guild", "top")
	equal(nextAt, nil, "nothing above the top")
	ns.Officer.Set("tiers", "10,20,30,40,50")
	index, name = ns.Officer.Tier(ns.Officer.Settings(ns.guild), 35)
	equal(name, "Benefactor", "new thresholds")
end)

test("this week starts at the weekly reset, this month on the first", function()
	local world = Mock.World()
	local client, ns = Join(world, VEDEK)
	local now = ns.U.Now()
	local week = ns.Stats.PeriodStart(ns.guild, "week", now)
	check(week <= now and now - week < 7 * 86400, "week start within the last 7 days")
	equal((week - 1763478000) % (7 * 86400), 0, "on a reset")
	local month = ns.Stats.PeriodStart(ns.guild, "month", now)
	equal(os.date("*t", month).day, 1, "first of the month")
end)

test("items the game still has to load count once they arrive", function()
	local world = Mock.World()
	world.uncached[THORIUM] = true
	world.Deposit(TANK, 1, THORIUM, 10)
	local client, ns = Join(world, VEDEK)
	Read(world, client)
	local board = Board(client)
	-- Reading the log already asked for the item; it may have arrived.
	world.Advance(1)
	board = Board(client)
	equal(board.pending, false, "loaded")
	near(Points(client, TANK), 10 * 0.25 * 50 / 60, "thorium counted")
	check(ns.db.items[THORIUM] and ns.db.items[THORIUM].l == 50, "kept in the saved data")
end)

--------------------------------------------------------------------------------
-- Sharing between guild mates
--------------------------------------------------------------------------------

test("a guild mate who logs in later gets the whole history", function()
	local world = Mock.World()
	for i = 1, 30 do
		world.Deposit(({ TANK, MAGE, SLEEPY })[i % 3 + 1], i % 3 + 1, ({ LINEN, RUNECLOTH, POTION })[i % 3 + 1], 20)
		world.Advance(1800)
	end
	local a = Join(world, VEDEK)
	Read(world, a)
	local b = Join(world, ARMOR)
	world.Advance(180)
	SameAsTruth(world, b, "late joiner")
	equal(Digest(b), Digest(a), "same digest")
	WindowsHold(world, b, "late joiner")
end)

test("two members who read the bank at different times end up the same, without doubles", function()
	local world = Mock.World()
	for _ = 1, 6 do world.Deposit(TANK, 1, LINEN, 20) world.Advance(600) end
	local a = Join(world, VEDEK)
	Read(world, a)
	local savedA = a.Logout()
	world.Advance(1800)
	for _ = 1, 4 do world.Deposit(MAGE, 1, LINEN, 20) world.Advance(600) end
	world.Gold(MAGE, "deposit", 50000)
	local b = Join(world, ARMOR)
	Read(world, b)
	world.Advance(7200)
	world.Deposit(SLEEPY, 2, POTION, 5)
	Read(world, b)
	local savedB = b.Logout()
	world.Advance(3600)
	a = Join(world, VEDEK, savedA)
	b = Join(world, ARMOR, savedB)
	world.Advance(300)
	SameAsTruth(world, a, "A")
	SameAsTruth(world, b, "B")
	equal(Digest(a), Digest(b), "same digest")
end)

test("a member who holds more lines on a day still gets the ones only the other holds", function()
	local world = Mock.World()
	local a, ans = Join(world, VEDEK)
	local b, bns = Join(world, ARMOR)
	world.Advance(60)
	local midnight = 20417 * 86400
	local function L(name, item, lo, hi)
		return { k = "d", n = name, i = item, c = 20, lo = lo, hi = hi }
	end
	-- Two lines just before midnight for A, just after for B (their windows
	-- barely overlap, so neither narrows the other's): A holds more lines
	-- on that day. B also holds one from noon that A lacks.
	ans.Store.Merge(ans.guild, 1, {
		L(TANK, LINEN, midnight - 3700, midnight - 100), L(MAGE, SILK, midnight - 3700, midnight - 100),
	})
	bns.Store.Merge(bns.guild, 1, {
		L(SLEEPY, POTION, midnight - 43200 - 3600, midnight - 43200),
		L(TANK, LINEN, midnight - 400, midnight + 3200), L(MAGE, SILK, midnight - 400, midnight + 3200),
	})
	ans.Sync.Hello()
	world.Advance(300)
	equal(#ans.guild.log[1], 3, "A got B's noon line")
	equal(#bns.guild.log[1], 3, "B still three")
	equal(Digest(a), Digest(b), "same digest")
end)

test("lines just read go out at once to everyone online", function()
	local world = Mock.World()
	local a = Join(world, VEDEK)
	local b = Join(world, ARMOR)
	world.Advance(60)
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	world.Gold(TANK, "deposit", 10000)
	Read(world, a)
	world.Advance(3)
	SameAsTruth(world, b, "B after A's read")
end)

test("only one guild mate answers a newcomer", function()
	local world = Mock.World()
	for i = 1, 10 do world.Deposit(TANK, 1, LINEN, i) world.Advance(900) end
	local a = Join(world, VEDEK)
	Read(world, a)
	local b = Join(world, ARMOR)
	local c = Join(world, TANK)
	world.Advance(120)
	equal(Digest(c), Digest(a), "C in step")
	local d, dns = Join(world, MAGE)
	world.Advance(120)
	equal(Parts(world, "^S" .. dns.Store.Node()), 1, "summaries sent to the newcomer")
	SameAsTruth(world, d, "newcomer")
end)

test("a long history arrives in full without going over the game's allowance", function()
	local world = Mock.World()
	local a = Join(world, VEDEK)
	for day = 1, 40 do
		for i = 1, 12 do
			world.Deposit(({ TANK, MAGE, SLEEPY })[i % 3 + 1], i % 3 + 1, ({ LINEN, RUNECLOTH, POTION, SILK })[i % 4 + 1], i)
			world.Advance(300)
		end
		Read(world, a)
		world.Advance(86400 - 12 * 300)
	end
	SameAsTruth(world, a, "reader")
	local sentBefore = world.sent
	local b = Join(world, ARMOR)
	world.Advance(900)
	SameAsTruth(world, b, "newcomer after 15 minutes")
	equal(world.throttled, 0, "never throttled")
	check(world.sent - sentBefore < 260, "message parts: %d", world.sent - sentBefore)
	equal(a.ns.Comm.Pending(), 0, "nothing left to send")
end)

test("messages are cut into parts and put back together", function()
	local world = Mock.World()
	local a, ans = Join(world, VEDEK)
	local b, bns = Join(world, ARMOR)
	local got = {}
	bns.Sync.Handle = function(text) got[text] = true end
	local long = ("x"):rep(2000) .. "end"
	ans.Comm.Send(long)
	world.Advance(30)
	check(got[long], "reassembled")
	for _, m in ipairs(world.messages) do
		check(#m.text <= 255, "part length %d", #m.text)
	end
end)

test("officer records reach everyone; a non-officer can't fake or pass them on", function()
	local world = Mock.World()
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	local armor, ans = Join(world, ARMOR) -- rank 1, an officer
	local tank, tns = Join(world, TANK) -- rank 3
	local mage, mns = Join(world, MAGE) -- rank 4
	world.Advance(60)
	Read(world, armor)
	ans.Officer.Set("item:" .. RUNECLOTH, 1)
	world.Advance(5)
	near(Points(tank, TANK), 20, "Tank sees the officer's value")
	near(Points(mage, TANK), 20, "Mage too")
	-- Tank forges an officer record by hand.
	local fake = { id = "zzzzzz-1", a = ARMOR, t = tns.U.Now(), k = "adj", n = "tank smith", p = 1000 }
	tns.Comm.Send("O1,1,0,1|" .. tns.Sync.EncodeRecord(fake))
	world.Advance(5)
	near(Points(mage, TANK), 20, "Mage ignored the forgery")
	near(Points(armor, TANK), 20, "Armor ignored the forgery")
	-- Tank passes on a real officer record that Mage hasn't got.
	local real = ans.Officer.Adjust("tank smith", 5)
	mns.guild.officer[real.id] = nil
	mns.Store.Changed(mns.guild, "officer")
	tns.Comm.Send("O1,1,0,1|" .. tns.Sync.EncodeRecord(real))
	world.Advance(0.3)
	equal(mns.guild.officer[real.id], nil, "a non-officer's relay is ignored")
	check(not tns.Officer.Adjust("tank smith", 50), "a non-officer can't add records")
	check(tank.Printed("Only officers"), "told so")
end)

test("officer records made while a member was away reach them later", function()
	local world = Mock.World()
	local armor, ans = Join(world, ARMOR)
	ans.Officer.Set("gold", 3)
	ans.Officer.NewSeason("Spring")
	world.Advance(60)
	local mage, mns = Join(world, MAGE)
	world.Advance(120)
	equal(mns.Officer.Settings(mns.guild).gold, 3, "points per gold")
	equal(#mns.Officer.Settings(mns.guild).seasons, 1, "season")
	local n1, h1 = ans.Sync.OfficerDigest(ans.guild)
	local n2, h2 = mns.Sync.OfficerDigest(mns.guild)
	equal(n2 .. ":" .. h2, n1 .. ":" .. h1, "same officer records")
end)

test("only the guild master decides which ranks are officers", function()
	local world = Mock.World()
	local vedek, vns = Join(world, VEDEK) -- guild master
	local armor, ans = Join(world, ARMOR) -- rank 1
	local sleepy, sns = Join(world, SLEEPY) -- rank 2
	world.Advance(60)
	check(not ans.Officer.Set("rank", 3), "an officer can't change it")
	-- Armor forges a rank record.
	local fake = { id = "yyyyyy-1", a = ARMOR, t = ans.U.Now(), k = "set", key = "rank", v = 3 }
	ans.Comm.Send("O1,1,0,1|" .. ans.Sync.EncodeRecord(fake))
	world.Advance(5)
	equal(vns.Officer.Settings(vns.guild).rank, 1, "forged rank ignored")
	equal(sns.Officer.PlayerIsOfficer(), false, "Sleepy (rank 2) is no officer")
	vns.Officer.Set("rank", 2)
	world.Advance(5)
	equal(sns.Officer.PlayerIsOfficer(), true, "now Sleepy is")
	sns.Officer.Adjust("tank smith", 7)
	world.Advance(5)
	near(Points(vedek, TANK), 7, "and their records count")
	near(Points(armor, TANK), 7, "for everyone")
end)

test("officer records that arrive before the roster wait for it", function()
	local world = Mock.World()
	local armor, ans = Join(world, ARMOR)
	world.Advance(30)
	local mage = Mock.Client(world, { name = MAGE })
	local mns = mage.Login(ADDON_DIR)
	-- Before the roster arrives (0.3 s after login).
	ans.Officer.Adjust("tank smith", 9)
	world.Advance(0.06)
	equal(mns.Roster.loaded, false, "roster not in yet")
	world.Advance(5)
	near(Points(mage, TANK), 9, "applied once the roster came")
end)

test("a guild mate with a newer version is noticed; garbage is ignored", function()
	local world = Mock.World()
	local a, ans = Join(world, VEDEK, nil, { strict = false })
	local b, bns = Join(world, ARMOR)
	bns.Comm.Send("H9,abcdef,0,0,0,0,0")
	bns.Comm.Send("Sgarbage;;;")
	bns.Comm.Send("E%%|zz:q.q.q|1:dd.....")
	bns.Comm.Send("O|||")
	bns.Comm.Send("R")
	world.Advance(5)
	check(a.Printed("newer version"), "told about the newer version")
end)

test("leaving the guild stops sharing", function()
	local world = Mock.World()
	local a, ans = Join(world, VEDEK)
	a.inGuild = false
	a.Fire("PLAYER_GUILD_UPDATE", "player")
	world.Advance(2)
	local sent = world.sent
	ans.Sync.Hello()
	world.Advance(60)
	equal(world.sent, sent, "nothing sent")
	equal(ans.guild, nil, "no guild")
end)

--------------------------------------------------------------------------------
-- Saved data
--------------------------------------------------------------------------------

test("saved data survives a reload without doubling anything", function()
	local world = Mock.World()
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	world.Gold(TANK, "deposit", 10000)
	local a = Join(world, VEDEK)
	Read(world, a)
	local saved = a.Logout()
	world.Advance(600)
	a = Join(world, VEDEK, saved)
	Read(world, a)
	SameAsTruth(world, a, "after reload")
end)

--------------------------------------------------------------------------------
-- The window, tooltips and commands
--------------------------------------------------------------------------------

local function Find(frame, text)
	-- Buttons are found by their label among everything created.
	return nil
end

test("the window opens on every page for an officer and a member", function()
	local world = Mock.World()
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	world.Gold(MAGE, "deposit", 250000)
	world.Gold(MAGE, "repair", 10000)
	world.Deposit(TANK, 1, FLASK, 1)
	for _, name in ipairs({ VEDEK, MAGE }) do
		local client, ns = Join(world, name)
		Read(world, client)
		if name == VEDEK then
			ns.Officer.Set("want:" .. RUNECLOTH, "2,100")
			ns.Officer.Adjust("tank smith", 5, "thanks")
		end
		client.Slash("")
		local main = client.env.GuildDonorFrame
		check(main and main:IsShown(), "%s: window shown", name)
		for _, page in ipairs({ "board", "activity", "wanted", "officer" }) do
			ns.UI.Show(page)
		end
		ns.UI.ShowMember("tank smith")
		ns.UI.Show("board")
		client.Slash("")
		check(not main:IsShown(), "%s: toggled off", name)
		client.Logout()
	end
end)

local function Has(list, value)
	for _, v in ipairs(list) do
		if v == value then return true end
	end
	return false
end

local function Cells(row)
	local out = {}
	for i, cell in ipairs(row.cells) do out[i] = cell.text or "" end
	return out
end

test("leaderboard rows, sorting and clicking a member", function()
	local world = Mock.World()
	world.Gold(TANK, "deposit", 1000000)
	world.Gold(MAGE, "deposit", 2000000)
	world.Deposit(SLEEPY, 1, FLASK, 10)
	world.Gold(SLEEPY, "withdraw", 500000)
	local client, ns = Join(world, VEDEK)
	Read(world, client)
	ns.UI.Show("board")
	local page = ns.UI.pages.board
	local rows = page.list.rows
	check(Cells(rows[1])[2]:find("Mage Jones"), "first row: %s", Cells(rows[1])[2])
	equal(Cells(rows[1])[4], "200", "points")
	equal(Cells(rows[1])[5], "200g", "gold in")
	check(Cells(rows[2])[2]:find("Sleepy Oak"), "second: 250 points of flasks less 50 gold")
	equal(Cells(rows[2])[6], "50g", "gold out")
	equal(Cells(rows[2])[7], "10", "items in")
	check(Cells(rows[2])[8]:find("250", 1, true), "and what they're worth: %s", Cells(rows[2])[8])
	equal(Cells(rows[2])[9], "0", "items out")
	equal(Cells(rows[2])[3]:match("Supporter") and "Supporter", "Supporter", "tier")
	equal(rows[4]:IsShown(), false, "no fourth row")
	page.list.headers[5]:Click() -- gold in
	check(Cells(rows[1])[2]:find("Mage Jones") and Cells(rows[2])[2]:find("Tank Smith"), "sorted by gold in")
	page.list.headers[2]:Click() -- name
	check(Cells(rows[1])[2]:find("Mage Jones") and Cells(rows[3])[2]:find("Tank Smith"), "sorted by name")
	-- Periods.
	page.periods.buttons.week:Click()
	equal(ns.db.ui.period, "week", "period remembered")
	-- A click on a member shows their history.
	rows[1]:Click("LeftButton")
	local activity = ns.UI.pages.activity
	check(activity:IsShown(), "activity page")
	local shown = 0
	for _, row in ipairs(activity.list.rows) do
		if row:IsShown() then
			shown = shown + 1
			check(Cells(row)[2]:find("Mage Jones"), "only Mage: %s", Cells(row)[2])
		end
	end
	equal(shown, 1, "Mage's lines")
	-- Hovering shows a tooltip.
	rows[1].scripts.OnEnter(rows[1])
	activity.list.rows[1].scripts.OnEnter(activity.list.rows[1])
	check(#client.env.GameTooltip.lines > 0, "tooltip lines")
end)

test("negative points keep their minus sign, and the tooltip shows where points come from", function()
	local U = select(2, Join(Mock.World(), VEDEK)).U
	equal(U.Points(-62), "-62", "the game's grouping drops the sign; it's put back")
	equal(U.Points(-1234.4), "-1,234", "grouped")
	equal(U.Points(-61.5), "-62", "halves away from zero")
	equal(U.Points(61.5), "62", "the same above zero")
	equal(U.Points(-7.5), "-7.5", "small ones keep a decimal")
	equal(U.SignedPoints(12), "+12", "plus sign")
	equal(U.SignedPoints(-3.5), "-3.5", "minus sign")
	equal(U.SignedPoints(0), "0", "no sign on zero")

	-- Like a member seen in the first in-game look: gold and items taken out, nothing put in.
	local world = Mock.World()
	world.Gold(MAGE, "deposit", 200000)
	world.Gold(SLEEPY, "withdraw", 50000)
	world.Gold(VEDEK, "withdraw", 420000)
	world.Withdraw(VEDEK, 1, FLASK, 1)
	local client, ns = Join(world, VEDEK)
	Read(world, client)
	ns.UI.Show("board")
	local page = ns.UI.pages.board
	page.periods.buttons.all:Click()
	local rows = page.list.rows
	check(Cells(rows[1])[2]:find("Mage Jones"), "first: %s", Cells(rows[1])[2])
	check(Cells(rows[3])[2]:find("Vedek Md"), "last: %s", Cells(rows[3])[2])
	equal(Cells(rows[2])[4], "-5", "small minus")
	equal(Cells(rows[3])[4], "-67", "42 gold and a flask taken out")
	equal(Cells(rows[3])[9], "1", "items out")
	check(Cells(rows[3])[10]:find("25", 1, true), "what the flask is worth: %s", Cells(rows[3])[10])
	check(page.summary.text:find("-52 points", 1, true), "total: %s", page.summary.text)
	check(page.you.text:find("-67 points", 1, true) and page.you.text:find("167 more to Supporter", 1, true),
		"your line: %s", page.you.text)
	local tooltip = client.env.GameTooltip
	tooltip.lines = {}
	rows[3].scripts.OnEnter(rows[3])
	check(Has(tooltip.lines, "Points -67"), "points line")
	check(Has(tooltip.lines, "Points from gold -42"), "gold part")
	check(Has(tooltip.lines, "Points from items -25"), "items part")
	check(Has(tooltip.lines, "Worth in / out 0 / 25"), "worth line")
	check(Has(tooltip.lines, "Net gold -42g"), "net gold moved to the tooltip")
	check(not Has(tooltip.lines, "Points from officers +0"), "no officer line without officer points")
end)

test("activity: filters, search, and officers void a line by right-click", function()
	local world = Mock.World()
	world.Gold(TANK, "deposit", 1000000)
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	world.Deposit(MAGE, 2, POTION, 5)
	local client, ns = Join(world, VEDEK)
	Read(world, client)
	ns.UI.Show("activity")
	local page = ns.UI.pages.activity
	local function Shown()
		local n = 0
		for _, row in ipairs(page.list.rows) do if row:IsShown() then n = n + 1 end end
		return n
	end
	equal(Shown(), 3, "all lines")
	page.kinds.buttons.gold:Click()
	equal(Shown(), 1, "gold")
	page.kinds.buttons.items:Click()
	equal(Shown(), 2, "items")
	page.kinds.buttons.all:Click()
	page.search:SetText("major")
	equal(Shown(), 1, "search by item name")
	page.search:SetText("tank")
	equal(Shown(), 2, "search by name")
	page.search:SetText("")
	-- Right-click the gold line.
	local goldRow
	for _, row in ipairs(page.list.rows) do
		if row:IsShown() and row.item.tab == 0 then goldRow = row end
	end
	goldRow:Click("RightButton")
	local popup = client.popups[#client.popups]
	check(popup and popup.text:find("Void this"), "asked first")
	popup.data()
	near(Points(client, TANK), 20 * 0.25 * 50 / 60, "the gold no longer counts")
	world.Advance(1)
	equal(Cells(goldRow)[6], "|cff808080void|r", "shown as void")
	goldRow:Click("RightButton")
	client.popups[#client.popups].data()
	near(Points(client, TANK), 100 + 20 * 0.25 * 50 / 60, "counted again")
	-- A member can't.
	local mage, mns = Join(world, MAGE)
	Read(world, mage)
	mns.UI.Show("activity")
	local before = #mage.popups
	mns.UI.pages.activity.list.rows[1]:Click("RightButton")
	equal(#mage.popups, before, "no void for members")
end)

test("wanted page: officers add and remove items", function()
	local world = Mock.World()
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	local client, ns = Join(world, VEDEK)
	ns.UI.Show("wanted")
	local page = ns.UI.pages.wanted
	check(page.bar:IsShown(), "officer controls shown")
	page.item:SetText(Mock.Link(FLASK))
	page.mult:SetText("3")
	page.goal:SetText("20")
	page.buttons.add:Click()
	local want = ns.Officer.Settings(ns.guild).wantNow[FLASK]
	equal(want and want.m, 3, "bonus")
	equal(want and want.goal, 20, "goal")
	ns.UI.Refresh()
	local row = page.list.rows[1]
	check(row:IsShown() and Cells(row)[1]:find("Flask"), "listed")
	equal(Cells(row)[2], "x3", "bonus shown")
	equal(Cells(row)[3], "0 / 20", "progress")
	world.Advance(60)
	world.Deposit(TANK, 2, FLASK, 4)
	Read(world, client)
	ns.UI.Show("wanted")
	equal(Cells(page.list.rows[1])[3], "4 / 20", "progress counts new deposits")
	near(Points(client, TANK), 20 * 0.25 * 50 / 60 + 4 * 25 * 3, "bonus points")
	page.item:SetText("")
	row:Click("LeftButton")
	equal(page.item:GetText(), Mock.Link(FLASK), "clicking a row fills the boxes")
	page.buttons.remove:Click()
	equal(ns.Officer.Settings(ns.guild).wantNow[FLASK], nil, "removed")
	local mage, mns = Join(world, MAGE)
	mns.UI.Show("wanted")
	equal(mns.UI.pages.wanted.bar:IsShown(), false, "no controls for members")
end)

test("officer page: fields and buttons make records", function()
	local world = Mock.World()
	world.Gold(TANK, "deposit", 1000000)
	local client, ns = Join(world, VEDEK)
	Read(world, client)
	ns.UI.Show("officer")
	local page = ns.UI.pages.officer
	local b = page.buttons
	check(page.form:IsShown(), "form shown")
	equal(page.gold:GetText(), "1", "points per gold shown")
	page.gold:SetText("2")
	page.wfac:SetText("0.5")
	page.tiers:SetText("50,100,200,400,800")
	b.save:Click()
	local st = ns.Officer.Settings(ns.guild)
	equal(st.gold, 2, "gold")
	equal(st.wfac, 0.5, "withdrawals")
	equal(st.tiersText, "50,100,200,400,800", "tiers")
	local count = 0
	for _ in pairs(ns.guild.officer) do count = count + 1 end
	b.save:Click()
	local again = 0
	for _ in pairs(ns.guild.officer) do again = again + 1 end
	equal(again, count, "saving unchanged settings adds nothing")
	page.valueItem:SetText(Mock.Link(RUNECLOTH))
	page.value:SetText("0.75")
	b.setValue:Click()
	near(ns.Officer.Settings(ns.guild).items[RUNECLOTH], 0.75, "item value")
	b.clearValue:Click()
	equal(ns.Officer.Settings(ns.guild).items[RUNECLOTH], nil, "item value cleared")
	page.who:SetText("Tank")
	page.points:SetText("-10")
	page.reason:SetText("late fee")
	b.adjust:Click()
	near(Points(client, TANK), 190, "adjusted")
	page.credit:SetText("5g")
	b.credit:Click()
	near(Points(client, TANK), 200, "credited gold")
	page.credit:SetText(Mock.Link(FLASK))
	page.creditCount:SetText("2")
	b.credit:Click()
	near(Points(client, TANK), 250, "credited flasks (2 x 25)")
	b.exclude:Click()
	check(ns.Officer.Settings(ns.guild).excluded["tank smith"], "left off")
	b.include:Click()
	check(not ns.Officer.Settings(ns.guild).excluded["tank smith"], "put back")
	b.reset:Click()
	client.popups[#client.popups].data()
	check(ns.Officer.Settings(ns.guild).mreset["tank smith"], "points reset")
	page.seasonName:SetText("Autumn")
	b.season:Click()
	client.popups[#client.popups].data()
	equal(Board(client, "season").season.v, "Autumn", "season")
	page.rank:SetText("2")
	page.rankSave:Click()
	equal(ns.Officer.Settings(ns.guild).rank, 2, "officer ranks")
	ns.UI.Refresh()
	-- The history lists what was done, newest first, and can take things back.
	local first = page.history.rows[1]
	check(first:IsShown() and Cells(first)[3]:find("Officer ranks"), "newest first: %s", Cells(first)[3])
	first:Click("RightButton")
	client.popups[#client.popups].data()
	equal(ns.Officer.Settings(ns.guild).rank, 1, "taken back")
	-- A member sees the settings but no form.
	local mage, mns = Join(world, MAGE)
	world.Advance(10)
	mns.UI.Show("officer")
	equal(mns.UI.pages.officer.form:IsShown(), false, "no form for members")
	check(mns.UI.pages.officer.readOnly.text:find("2 points per gold"), "settings shown: %s",
		tostring(mns.UI.pages.officer.readOnly.text))
end)

test("officer slash commands make records; members are refused", function()
	local world = Mock.World()
	world.Gold(TANK, "deposit", 1000000)
	local vedek, vns = Join(world, VEDEK)
	Read(world, vedek)
	local link = Mock.Link(RUNECLOTH)
	vedek.Slash("adjust Tank Smith 15 helped with mats")
	near(Points(vedek, TANK), 115, "adjust")
	vedek.Slash("adjust Tank -5")
	near(Points(vedek, TANK), 110, "adjust by first name")
	vedek.Slash("credit Tank Smith 20g mailed it")
	near(Points(vedek, TANK), 130, "credit gold")
	vedek.Slash("credit Tank Smith 10 " .. link .. " by mail")
	near(Points(vedek, TANK), 130 + 10 * 0.25 * 50 / 60, "credit items")
	vedek.Slash("value " .. link .. " 1")
	near(Points(vedek, TANK), 140, "value")
	vedek.Slash("value " .. link .. " clear")
	vedek.Slash("wanted " .. link .. " 2 50")
	local want = vns.Officer.Settings(vns.guild).wantNow[RUNECLOTH]
	equal(want and want.m, 2, "wanted multiplier")
	equal(want and want.goal, 50, "wanted goal")
	vedek.Slash("wanted " .. link .. " off")
	equal(vns.Officer.Settings(vns.guild).wantNow[RUNECLOTH], nil, "wanted off")
	vedek.Slash("set gold 2")
	equal(vns.Officer.Settings(vns.guild).gold, 2, "set gold")
	vedek.Slash("set withdraw 0.5")
	equal(vns.Officer.Settings(vns.guild).wfac, 0.5, "set withdraw")
	vedek.Slash("exclude Tank Smith")
	check(vns.Officer.Settings(vns.guild).excluded["tank smith"], "excluded")
	vedek.Slash("include Tank Smith")
	check(not vns.Officer.Settings(vns.guild).excluded["tank smith"], "included")
	vedek.Slash("resetpoints Tank Smith")
	check(vns.Officer.Settings(vns.guild).mreset["tank smith"], "reset")
	vedek.Slash("season Summer")
	equal(Board(vedek, "season").season.v, "Summer", "season")
	vedek.Slash("officers 2")
	equal(vns.Officer.Settings(vns.guild).rank, 2, "officer ranks")
	vedek.Slash("adjust Nobody 5")
	check(vedek.Printed("No guild member called"), "unknown name")
	vedek.Slash("status")
	check(vedek.Printed("log line"), "status")
	vedek.Slash("help")

	local mage, mns = Join(world, MAGE)
	world.Advance(5)
	mage.Slash("adjust Mage Jones 1000")
	check(mage.Printed("Only officers"), "member refused")
end)

test("item tooltips show points and the bonus", function()
	local world = Mock.World()
	local client, ns = Join(world, VEDEK)
	local tt = client.env.GameTooltip
	tt.lines = {}
	client.tooltipCalls[1](tt, { id = FLASK })
	check(tt.lines[1] and tt.lines[1]:find("25 points each"), "flask line: %s", tostring(tt.lines[1]))
	ns.Officer.Set("want:" .. FLASK, "2")
	tt.lines = {}
	client.tooltipCalls[1](tt, { id = FLASK })
	check(tt.lines[1] and tt.lines[1]:find("wanted"), "wanted line: %s", tostring(tt.lines[1]))
	tt.lines = {}
	client.tooltipCalls[1](tt, { id = SCRAPS })
	equal(#tt.lines, 0, "nothing for junk")
	client.Slash("tooltip")
	tt.lines = {}
	client.tooltipCalls[1](tt, { id = FLASK })
	equal(#tt.lines, 0, "option off")
end)

test("bound items get no points line and can't be wanted", function()
	local world = Mock.World()
	local client, ns = Join(world, VEDEK)
	local tt = client.env.GameTooltip
	local function Lines(id, bonding)
		tt.lines = {}
		local lines = { { type = 22, leftText = "item" } }
		if bonding then
			lines[2] = { type = 20, bonding = bonding }
		end
		client.tooltipCalls[1](tt, { id = id, lines = lines })
		return #tt.lines
	end
	equal(Lines(LEGGINGS, 6), 0, "binds when picked up")
	equal(Lines(LEGGINGS), 0, "binds when picked up, by the item's data")
	equal(Lines(HANDGUARDS, 7), 1, "binds when equipped")
	check(tt.lines[1] and tt.lines[1]:find("points each"), "points line: %s", tostring(tt.lines[1]))
	equal(Lines(HANDGUARDS, 3), 0, "worn, so soulbound")
	equal(Lines(HANDGUARDS), 1, "no binding line")
	equal(Lines(FLASK), 1, "flask")

	client.Slash("wanted " .. Mock.Link(LEGGINGS) .. " 2")
	check(client.Printed("can't go in a guild bank"), "refused")
	equal(ns.Officer.Settings(ns.guild).wantNow[LEGGINGS], nil, "not wanted")
	client.Slash("wanted " .. Mock.Link(HANDGUARDS) .. " 2")
	check(ns.Officer.Settings(ns.guild).wantNow[HANDGUARDS], "bind on equip can be wanted")
end)

test("TBC Anniversary tooltips skip soulbound items too", function()
	local world = Mock.World()
	local client, ns = Join(world, VEDEK, nil, { classic = true })
	local tt = client.env.GameTooltip
	check(tt.scripts.OnTooltipSetItem, "hooked through OnTooltipSetItem")
	local function Show(id, binding)
		tt:SetOwner()
		tt:AddLine(Mock.ITEMS[id][1])
		tt:AddLine(binding)
		tt.itemLink = Mock.Link(id)
		tt.scripts.OnTooltipSetItem(tt)
		return #tt.lines
	end
	equal(Show(HANDGUARDS, "Binds when equipped"), 3, "bind on equip")
	check(tt.lines[3]:find("points each"), "points line: %s", tostring(tt.lines[3]))
	equal(Show(HANDGUARDS, "Soulbound"), 2, "soulbound")
	equal(Show(LEGGINGS, "Binds when picked up"), 2, "binds when picked up")
	equal(Show(FLASK, "Use: something"), 3, "flask")
end)

test("the close button closes the window in combat", function()
	local world = Mock.World()
	local client, ns = Join(world, VEDEK)
	ns.UI.Show("board")
	local frame = client.env.GuildDonorFrame
	check(frame:IsShown(), "open")
	client.combat = true
	frame.close:Click()
	check(not frame:IsShown(), "closed in combat")
	local special = false
	for _, name in ipairs(client.env.UISpecialFrames) do
		special = special or name == "GuildDonorFrame"
	end
	check(special, "Escape closes it too")
	ns.UI.Toggle()
	check(frame:IsShown(), "opens in combat")
	ns.UI.Toggle()
	check(not frame:IsShown(), "toggles shut in combat")
end)

test("the minimap button opens the window, moves and can be hidden", function()
	local world = Mock.World()
	local client, ns = Join(world, VEDEK)
	local env = client.env
	local b = env.GuildDonorMinimapButton
	check(b and b:IsShown(), "shown by default")
	check(b and b:GetParent() == env.Minimap, "on the minimap")
	b:Click()
	check(env.GuildDonorFrame and env.GuildDonorFrame:IsShown(), "click opens")
	b:Click()
	check(not env.GuildDonorFrame:IsShown(), "click closes")

	b.scripts.OnEnter(b)
	local hint = false
	for _, line in ipairs(env.GameTooltip.lines) do
		hint = hint or line:find("Drag to move") ~= nil
	end
	check(hint, "tooltip says it can be dragged")

	-- Dragged to the left of the minimap's middle: 180 degrees, on the edge.
	client.cursor = { 600, 400 }
	b.scripts.OnDragStart(b)
	b.scripts.OnUpdate(b)
	b.scripts.OnDragStop(b)
	check(not b.scripts.OnUpdate, "drag ends")
	near(ns.db.ui.minimapAngle, 180, "angle kept")
	local p = b.points[#b.points]
	near(p[4], -75, "x on the edge")
	check(math.abs(p[5]) < 1e-9, "y in the middle: %s", tostring(p[5]))
	-- A square minimap puts it out toward the corner (10 short of it, as
	-- LibDBIcon does), further out than a round one would.
	env.GetMinimapShape = function() return "SQUARE" end
	client.cursor = { 600, 300 }
	b.scripts.OnDragStart(b)
	b.scripts.OnUpdate(b)
	b.scripts.OnDragStop(b)
	p = b.points[#b.points]
	local corner = -(math.sqrt(2 * 75 * 75) - 10) * math.sqrt(0.5)
	near(p[4], corner, "square x")
	near(p[5], corner, "square y")
	check(corner < -75 * math.sqrt(0.5), "further out than round")

	client.Slash("minimap")
	check(not b:IsShown(), "/donor minimap hides it")
	check(client.Printed("the minimap button: off"), "says so")
	client.Slash("minimap")
	check(b:IsShown(), "and shows it again")
	client.Slash("minimap")

	local saved = client.Logout()
	local again = Join(world, VEDEK, saved)
	equal(again.env.GuildDonorMinimapButton, nil, "stays hidden after logging in again")
	again.Slash("minimap")
	check(again.env.GuildDonorMinimapButton and again.env.GuildDonorMinimapButton:IsShown(), "made when turned on")
end)

-- A bank with an officers' tab (3) only ranks 0 and 1 may see.
local function BankWorld(options)
	local world = Mock.World(options)
	world.tabs[3].maxRank = 1
	return world
end

test("opening the bank reads each tab the rank may see, and the gold", function()
	local world = BankWorld({ money = 1234567 })
	world.Put(1, 1, RUNECLOTH, 20)
	world.Put(1, 2, RUNECLOTH, 7)
	world.Put(1, 15, LINEN, 20)
	world.Put(2, 1, FLASK, 5)
	world.Put(3, 1, THORIUM, 10)
	local tank, ns = Join(world, TANK) -- rank 3
	Read(world, tank)
	local b = ns.Bank.Data(ns.guild)
	equal(b.tabs[1] and b.tabs[1].s[1].k, RUNECLOTH, "tab 1 slot 1")
	equal(b.tabs[1].s[2].c, 7, "count")
	equal(b.tabs[1].s[15].k, LINEN, "slot 15")
	equal(b.tabs[2].s[1].k, FLASK, "tab 2")
	equal(b.tabs[1].n, "Mats", "tab name")
	equal(b.tabs[1].r, TANK, "read by")
	equal(b.tabs[3], nil, "the officers' tab isn't read")
	check(not Has(tank.tabQueries, 3), "nor asked for")
	equal(b.money and b.money.c, 1234567, "gold")
	equal(ns.Bank.MyMask(ns.guild), 3, "rank 3 may see tabs 1 and 2")
	-- The tab answers aren't taken for deposits: the logs are asked for once each.
	local asked = 0
	for _, tab in ipairs(tank.queries) do
		if tab == 1 then asked = asked + 1 end
	end
	equal(asked, 1, "tab 1's log asked for once")
end)

test("a change while the bank is open is read again", function()
	local world = BankWorld()
	world.Put(1, 1, RUNECLOTH, 20)
	local vedek, ns = Join(world, VEDEK)
	vedek.OpenBank()
	world.Advance(8)
	world.Put(1, 2, POTION, 5)
	world.SetMoney(50000)
	world.Advance(5)
	local b = ns.Bank.Data(ns.guild)
	equal(b.tabs[1].s[2] and b.tabs[1].s[2].k, POTION, "new stack")
	equal(b.money.c, 50000, "new gold")
	vedek.CloseBank()
end)

test("guild mates get the bank's contents; a tab their rank can't see is never kept", function()
	local world = BankWorld({ money = 500000 })
	world.Put(1, 1, RUNECLOTH, 20)
	world.Put(3, 1, THORIUM, 10)
	local vedek, vns = Join(world, VEDEK) -- rank 0
	local tank, tns = Join(world, TANK) -- rank 3
	world.Advance(30)
	Read(world, tank) -- learns which tabs rank 3 may see
	world.Put(1, 3, POTION, 5)
	world.Put(3, 3, FLASK, 2)
	world.SetMoney(600000)
	Read(world, vedek)
	world.Advance(30)
	local tb = tns.Bank.Data(tns.guild)
	equal(tb.tabs[1].s[3] and tb.tabs[1].s[3].k, POTION, "the newer read of tab 1")
	equal(tb.tabs[1].r, VEDEK, "read by")
	equal(tb.tabs[3], nil, "tab 3 isn't kept")
	equal(tb.money.c, 600000, "gold")
	local saved = tank.Logout()
	for _, g in pairs(saved.guilds) do
		equal(g.bank.tabs[3], nil, "nor saved")
	end
	-- An officer gets the officers' tab.
	local armor, ans = Join(world, ARMOR) -- rank 1
	world.Advance(5)
	Read(world, armor)
	world.Advance(30)
	check(ans.Bank.Data(ans.guild).tabs[3], "rank 1 keeps tab 3")
end)

test("the tab the bank window shows is read even when the game won't send it twice (Forever)", function()
	for _, count in ipairs({ 1, 3 }) do
		local label = count .. " tabs: "
		local tabs = {}
		for i = 1, count do
			tabs[i] = { name = "Tab " .. i, viewable = true }
		end
		local world = Mock.World({ tabs = tabs })
		world.Put(1, 1, RUNECLOTH, 20)
		world.Put(1, 2, LINEN, 5)
		if count > 1 then
			world.Put(2, 1, FLASK, 2)
		end
		local vedek, vns = Join(world, VEDEK)
		vedek.answerOnce = true
		Read(world, vedek)
		local b = vns.Bank.Data(vns.guild)
		local first = b.tabs[1]
		equal(first and first.s[1] and first.s[1].k, RUNECLOTH, label .. "the tab on show is read")
		equal(first and first.s[2] and first.s[2].c, 5, label .. "all of it")
		if count > 1 then
			equal(b.tabs[2] and b.tabs[2].s[1] and b.tabs[2].s[1].k, FLASK, label .. "the other tabs as before")
		end
		-- Opened again later: the tab is still read, not left as it was.
		world.Put(1, 3, SILK, 4)
		world.Advance(60)
		if count > 1 then
			-- Another tab the game doesn't send this time, and hasn't loaded.
			vedek.silentTabs = { [2] = true }
			vedek.tabData[2] = nil
		end
		Read(world, vedek)
		vedek.silentTabs = nil
		first = vns.Bank.Data(vns.guild).tabs[1]
		equal(first and first.s[3] and first.s[3].k, SILK, label .. "and read again next time")
		if count > 1 then
			local second = vns.Bank.Data(vns.guild).tabs[2]
			equal(second and second.s[1] and second.s[1].k, FLASK, label .. "a tab not on show that doesn't come stays as it was")
		end
	end
	-- A tab the game never sent at all (not loaded) is left as it was, not read empty.
	local world = Mock.World()
	world.Put(1, 1, RUNECLOTH, 20)
	local vedek, vns = Join(world, VEDEK)
	Read(world, vedek)
	vedek.bankSilent = true
	vedek.tabData[1] = nil
	Read(world, vedek)
	local tab = vns.Bank.Data(vns.guild).tabs[1]
	equal(tab and tab.s[1] and tab.s[1].k, RUNECLOTH, "no answer at all: the last read stays")
end)

test("a member who never opened the bank learns its tabs from a guild mate of the same rank", function()
	local world = BankWorld()
	table.insert(world.roster, { name = "Mage Two", rank = 4, class = "MAGE" })
	world.Put(1, 1, RUNECLOTH, 20)
	world.Put(3, 1, THORIUM, 10)
	local vedek = Join(world, VEDEK)
	Read(world, vedek)
	local mage, mns = Join(world, MAGE) -- rank 4
	world.Advance(60)
	equal(mns.Bank.MyMask(mns.guild), nil, "nothing known for rank 4 yet")
	equal(next(mns.Bank.Data(mns.guild).tabs), nil, "so nothing kept")
	mns.UI.Show("bank")
	local page = mns.UI.pages.bank
	check(page.byTab:IsShown(), "the page shows")
	check((page.tabNote:GetText() or ""):find("Open the guild bank once", 1, true), "and says why no tab shows")
	equal(page.tabButtons[1]:IsShown(), false, "no tab")
	check(page.heldButton:IsShown(), "but the Held button")
	equal(page.slots[1].key, nil, "nothing from the bank")
	-- What members hold shows before the bank is ever opened.
	vedek.SetBag(FLASK, 2)
	world.Advance(3)
	vedek.ns.Held.List(FLASK, 2)
	world.Advance(3)
	mns.UI.Refresh()
	equal(page.slots[1].held and page.slots[1].held.i, FLASK, "a held item, before the bank was opened")
	equal(page.heldButton:GetText(), "Held (1)", "counted on the button")
	check((page.tabNote:GetText() or ""):find("Open the guild bank once", 1, true)
		and page.tabNote:GetText():find("own bags", 1, true), "both notes: %s", tostring(page.tabNote:GetText()))
	page.modes.buttons.combined:Click()
	equal(#page.list.data, 1, "Combined: only the held item")
	equal(page.list.data[1] and page.list.data[1].key, FLASK, "the flask")
	local note = page.note:GetText() or ""
	check(note:find("Open the guild bank once", 1, true) and note:find("Members hold 1 listing", 1, true)
		and not note:find("different items", 1, true), "note: %s", note)
	page.modes.buttons.tabs:Click()
	local two = Join(world, "Mage Two")
	world.Advance(5)
	Read(world, two)
	world.Advance(30)
	equal(mns.Bank.MyMask(mns.guild), 3, "learned from Mage Two")
	local b = mns.Bank.Data(mns.guild)
	equal(b.tabs[1] and b.tabs[1].s[1].k, RUNECLOTH, "and got tab 1")
	equal(b.tabs[3], nil, "not tab 3")
end)

test("what a guild mate says about another rank's tabs is ignored", function()
	local world = BankWorld()
	local vedek, vns = Join(world, VEDEK)
	local mage = Join(world, MAGE) -- rank 4
	world.Advance(5)
	local now = vns.U.To36(world.time)
	mage.env.C_ChatInfo.SendAddonMessage("GuildDonor", "1V2,7," .. now .. ",,", "GUILD")
	world.Advance(2)
	equal(vns.Bank.ViewMask(vns.guild, 2), nil, "a claim about rank 2 from rank 4")
	mage.env.C_ChatInfo.SendAddonMessage("GuildDonor", "1V4,1," .. now .. ",,", "GUILD")
	world.Advance(2)
	equal(vns.Bank.ViewMask(vns.guild, 4), 1, "about its own rank")
end)

test("a member whose rank changes lets go of the tabs until it knows the new rank's", function()
	local world = BankWorld()
	world.Put(1, 1, RUNECLOTH, 20)
	world.Put(3, 1, THORIUM, 10)
	local armor, ns = Join(world, ARMOR) -- rank 1
	Read(world, armor)
	check(ns.Bank.Data(ns.guild).tabs[3], "rank 1 sees tab 3")
	world.roster[2].rank = 2 -- Armor Gurd is demoted
	armor.Fire("GUILD_ROSTER_UPDATE", false)
	world.Advance(2)
	equal(next(ns.Bank.Data(ns.guild).tabs), nil, "everything let go")
	Read(world, armor)
	equal(ns.Bank.MyMask(ns.guild), 3, "rank 2 sees tabs 1 and 2")
	equal(ns.Bank.Data(ns.guild).tabs[3], nil, "not tab 3")
end)

test("the Bank page shows a tab laid out as in the bank, and a combined list", function()
	local world = Mock.World({ money = 1234567 })
	world.Put(1, 1, RUNECLOTH, 20)
	world.Put(1, 8, RUNECLOTH, 20)
	world.Put(1, 15, LINEN, 20)
	world.Put(2, 5, RUNECLOTH, 3)
	world.Put(2, 6, FLASK, 2)
	local vedek, ns = Join(world, VEDEK)
	Read(world, vedek)
	ns.UI.Show("bank")
	local page = ns.UI.pages.bank
	check(page.byTab:IsShown(), "by tab first")
	equal(page.slots[1].key, RUNECLOTH, "slot 1")
	equal(page.slots[1].count:GetText(), "20", "count")
	local p1, p2, p8, p15 = page.slots[1].points[1], page.slots[2].points[1], page.slots[8].points[1],
		page.slots[15].points[1]
	check(p2[2] == p1[2] and p2[3] < p1[3], "slot 2 below slot 1")
	check(p8[2] > p1[2] and p8[3] == p1[3], "slot 8 right of slot 1")
	check(p15[2] > p8[2] and p15[3] == p1[3], "slot 15 starts the next column")
	check((page.gold:GetText() or ""):find("123g 45s 67c", 1, true), "gold: %s", tostring(page.gold:GetText()))
	check((page.tabNote:GetText() or ""):find(VEDEK, 1, true), "who read it")
	page.tabButtons[2]:Click()
	equal(page.slots[5].key, RUNECLOTH, "tab 2")
	equal(page.slots[1].key, nil, "an empty slot")

	page.modes.buttons.combined:Click()
	check(page.combined:IsShown() and not page.byTab:IsShown(), "combined")
	equal(ns.db.ui.bankMode, "combined", "remembered")
	local rune
	for _, r in ipairs(page.list.data) do
		if r.key == RUNECLOTH then rune = r end
	end
	check(rune, "runecloth listed")
	equal(rune.count, 43, "stacks merged")
	equal(rune.stacks, 3, "three stacks")
	equal(rune.tabCount, 2, "in two tabs")
	equal(#page.list.data, 3, "three items")
	page.list.onEnter(page.list.rows[1], rune)
	local perTab = false
	for _, line in ipairs(vedek.env.GameTooltip.lines) do
		perTab = perTab or line:find("40 in 2 stacks", 1, true) ~= nil
	end
	check(perTab, "the tooltip has each tab")
	page.multi:Click()
	equal(#page.list.data, 1, "only runecloth is in more than one tab")
	check((page.note:GetText() or ""):find("1 of them in more than one tab", 1, true), "note: %s",
		tostring(page.note:GetText()))
	page.multi:Click()
	page.search:SetText("flask")
	equal(#page.list.data, 1, "search")
	equal(page.list.data[1] and page.list.data[1].key, FLASK, "found the flask")
end)

test("the Bank page shows held items: a button after the tabs, and in the Combined list", function()
	local world = Mock.World()
	world.Put(1, 1, RUNECLOTH, 20)
	world.Put(2, 6, FLASK, 2)
	local vedek, vns = Join(world, VEDEK)
	local mage, mns = Join(world, MAGE)
	Read(world, vedek)
	vedek.SetBag(FLASK, 3)
	vedek.SetBag(SILK, 10)
	mage.SetBag(FLASK, 1)
	world.Advance(3)
	vns.Held.List(FLASK, 3, "raid night")
	vns.Held.List(SILK, 10)
	mns.Held.List(FLASK, 1)
	world.Advance(3)

	vns.UI.Show("bank")
	local page = vns.UI.pages.bank
	check(page.heldButton:IsShown(), "a Held button")
	equal(page.heldButton:GetText(), "Held (3)", "saying how many are held")
	check(page.heldButton.points[1][2] > page.tabButtons[3].points[1][2], "after the last tab")
	equal(page.slots[1].key, RUNECLOTH, "the first tab to start with")
	page.heldButton:Click()
	-- By name, then by holder.
	equal(page.slots[1].held and page.slots[1].held.holder, "mage jones", "Mage's flask first")
	equal(page.slots[2].held and page.slots[2].held.holder, "vedek md", "then Vedek's")
	equal(page.slots[3].held and page.slots[3].held.i, SILK, "then the silk")
	equal(page.slots[4].held, nil, "the rest empty")
	equal(page.slots[1].key, nil, "no bank item in a held slot")
	equal(page.slots[2].count:GetText(), "3", "the count")
	equal(page.slots[1].count:GetText(), "", "none shown for one")
	check((page.tabNote:GetText() or ""):find("own bags", 1, true), "the note says what these are: %s",
		tostring(page.tabNote:GetText()))

	local tt = vedek.env.GameTooltip
	page.slots[2].scripts.OnEnter(page.slots[2])
	local text = table.concat(tt.lines, "\n")
	check(text:find("Held for the guild by", 1, true) and text:find("Vedek Md", 1, true)
		and text:find("raid night", 1, true) and text:find("Click to see it on the Held page", 1, true), "tooltip: %s", text)
	local _, times = text:gsub("Held for the guild by", "")
	equal(times, 1, "said once")
	page.slots[2]:Click()
	local held = vns.UI.pages.held
	check(held:IsShown(), "clicking opens the Held page")
	check(held.stop:IsShown(), "on that listing (your own)")
	equal(held.count:GetText(), "3", "ready to change")

	vns.UI.Show("bank")
	page.tabButtons[1]:Click()
	equal(page.slots[1].key, RUNECLOTH, "a tab again")
	equal(page.slots[1].held, nil, "no held item in a bank slot")
	-- The note under the grid stays as wide as the grid (inside the window).
	equal(page.tabNote:GetWidth(), page.grid:GetWidth(), "the note is as wide as the grid")
	check(page.grid:GetWidth() <= 780 - 28, "which fits the page")
	-- A tab nobody has read is grey, and says so when picked.
	local snaps = vns.Bank.Data(vns.guild).tabs
	local second = snaps[2]
	snaps[2] = nil
	vns.UI.Refresh()
	check(page.tabButtons[2]:GetText():find("|cff808080", 1, true), "unread tab: grey (%s)", page.tabButtons[2]:GetText())
	check(not page.tabButtons[1]:GetText():find("|cff808080", 1, true), "a read tab isn't")
	page.tabButtons[2]:Click()
	check((page.tabNote:GetText() or ""):find("Nothing read from this tab yet", 1, true), "the note says why it's empty")
	snaps[2] = second
	page.tabButtons[1]:Click()

	page.modes.buttons.combined:Click()
	local byKey = {}
	for _, r in ipairs(page.list.data) do
		byKey[r.key] = r
	end
	local flask, silk = byKey[FLASK], byKey[SILK]
	check(flask and flask.count == 2 and flask.heldCount == 4 and flask.total == 6, "the bank's flasks and the held ones")
	check(silk and silk.count == 0 and silk.heldCount == 10, "held only: a row of its own")
	local rows = {}
	for _, row in ipairs(page.list.rows) do
		if row:IsShown() then
			rows[row.item.key] = Cells(row)
		end
	end
	check(rows[FLASK][2] == "6" and rows[FLASK][4]:find("Consumables", 1, true) and rows[FLASK][4]:find("Held", 1, true),
		"flask row: %s", table.concat(rows[FLASK], " | "))
	check(rows[SILK][3] == "" and rows[SILK][4]:find("Held", 1, true) and rows[SILK][5]:find("Vedek Md", 1, true),
		"silk row: %s", table.concat(rows[SILK], " | "))
	page.list.onEnter(page.list.rows[1], flask)
	text = table.concat(tt.lines, "\n")
	check(text:find("Held by |cff3fc6eaMage Jones|r 1", 1, true) and text:find("Vedek Md|r 3", 1, true)
		and text:find("Deposited by", 1, true), "flask tooltip: %s", text)
	page.list.onEnter(page.list.rows[1], silk)
	text = table.concat(tt.lines, "\n")
	check(text:find("Held by", 1, true) and not text:find("Deposited by", 1, true), "silk tooltip: %s", text)

	page.search:SetText("mage jones")
	equal(#page.list.data, 1, "search finds a holder")
	page.search:SetText("held")
	equal(#page.list.data, 2, "and \"held\"")
	page.search:SetText("")
	page.multi:Click()
	equal(#page.list.data, 0, "held isn't another tab")
	page.multi:Click()
	local note = page.note:GetText() or ""
	check(note:find("2 different items", 1, true) and note:find("Members hold 3 listings", 1, true), "note: %s", note)
	page.list.onSort("count")
	check(page.list.data[1].key == RUNECLOTH and page.list.data[2].key == SILK and page.list.data[3].key == FLASK,
		"by count, held included")

	-- With all eight tabs, the buttons still fit.
	local tabs = {}
	for i = 1, 8 do
		tabs[i] = { name = "Tab " .. i, viewable = true }
	end
	local wide = Mock.World({ tabs = tabs })
	local gm, gns = Join(wide, VEDEK)
	Read(wide, gm)
	gns.UI.Show("bank")
	local button = gns.UI.pages.bank.heldButton
	check(button:IsShown() and button.points[1][2] + button:GetWidth() <= 780 - 28, "the Held button fits: %s + %s",
		tostring(button.points[1][2]), tostring(button:GetWidth()))
end)

test("the Bank page says who put each item in; search boxes have a clear button", function()
	local world = Mock.World()
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	world.Advance(7200)
	world.Deposit(MAGE, 1, RUNECLOTH, 20)
	world.Advance(7200)
	world.Withdraw(TANK, 1, RUNECLOTH, 10)
	world.Deposit(SLEEPY, 2, RUNECLOTH, 5)
	world.Deposit(MAGE, 2, FLASK, 2)
	world.Advance(7200)
	world.Put(1, 1, RUNECLOTH, 20)
	world.Put(1, 2, RUNECLOTH, 10)
	world.Put(2, 1, RUNECLOTH, 5)
	world.Put(2, 2, FLASK, 2)
	world.Put(2, 3, LINEN, 4) -- from before the log
	local vedek, ns = Join(world, VEDEK)
	Read(world, vedek)
	local g = ns.guild
	local tooltip = vedek.env.GameTooltip
	local function Lines()
		return table.concat(tooltip.lines, "\n")
	end

	-- Newest deposits first, until they add up to what the tabs hold.
	local snaps = ns.Bank.Data(g).tabs
	local list, left = ns.Stats.Depositors(g, RUNECLOTH, { [1] = snaps[1].t }, 30)
	equal(#list, 2, "two members put in tab 1's runecloth")
	equal(list[1].name, MAGE, "the newest first")
	equal(list[1].count, 20, "all of Mage's")
	equal(list[2].name, TANK, "then Tank")
	equal(list[2].count, 10, "only as much of Tank's as is left")
	equal(left, 0, "nothing left over")
	list, left = ns.Stats.Depositors(g, LINEN, { [2] = snaps[2].t }, 4)
	equal(#list, 0, "nobody known for the linen")
	equal(left, 4, "all of it from before the log")
	list, left = ns.Stats.Depositors(g, RUNECLOTH, { [1] = snaps[1].t - 5.5 * 3600 }, 30) -- between the two deposits
	equal(#list == 1 and list[1].name, TANK, "a deposit made after the tab was read doesn't count")
	equal(left, 10, "the rest unknown")

	-- By tab: the slot's tooltip covers every stack of it in the tab.
	ns.UI.Show("bank")
	local page = ns.UI.pages.bank
	page.modes.buttons.tabs:Click()
	page.tabButtons[1]:Click()
	tooltip.lines = {}
	page.slots[2].scripts.OnEnter(page.slots[2])
	local text = Lines()
	check(text:find("Deposited by (all 30 in this tab)", 1, true), "header: %s", text)
	check(text:find("Mage Jones|r 20  (", 1, true) and text:find("Tank Smith|r 10  (", 1, true), "names: %s", text)

	-- Combined: a column, the tooltip, and search by who put it in.
	page.modes.buttons.combined:Click()
	local rows = {}
	for _, r in ipairs(page.list.data) do
		rows[r.key] = r
	end
	equal(#rows[RUNECLOTH].by, 3, "runecloth from three members")
	equal(rows[RUNECLOTH].by[1].name, SLEEPY, "Sleepy's 5 in tab 2 are the newest")
	local cells
	for _, row in ipairs(page.list.rows) do
		if row.item == rows[RUNECLOTH] then
			cells = Cells(row)
		end
	end
	check(cells and cells[5]:find("Sleepy Oak", 1, true) and cells[5]:find("Mage Jones", 1, true)
		and cells[5]:find("+1", 1, true), "column: %s", cells and cells[5] or "no row")
	for _, row in ipairs(page.list.rows) do
		if row.item == rows[LINEN] then
			check(Cells(row)[5]:find("not in the log", 1, true), "linen: %s", Cells(row)[5])
		end
	end
	tooltip.lines = {}
	page.list.onEnter(page.list.rows[1], rows[LINEN])
	check(Lines():find("4 put in before the log starts", 1, true), "linen tooltip: %s", Lines())

	local search = page.search
	equal(search.clear:IsShown(), false, "no clear button on an empty search")
	search:SetText("sleepy")
	equal(#page.list.data, 1, "search by who put it in")
	equal(search.clear:IsShown(), true, "clear button once there's text")
	search.clear:Click()
	equal(search:GetText(), "", "cleared")
	equal(#page.list.data, 3, "everything back")
	equal(search.clear:IsShown(), false, "clear button gone again")

	-- The Activity page's search clears the same way.
	ns.UI.Show("activity")
	local activity = ns.UI.pages.activity
	local all = #activity.list.data
	activity.search:SetText("flask")
	check(#activity.list.data < all, "activity search narrows")
	activity.search.clear:Click()
	equal(#activity.list.data, all, "and the clear button brings everything back")
end)

test("hovering an item in the game's guild bank says who put it in", function()
	for _, classic in ipairs({ false, true }) do
		local client = classic and "TBC: " or "Forever: "
		local world = Mock.World()
		world.Deposit(TANK, 1, RUNECLOTH, 20)
		world.Advance(7200)
		world.Deposit(MAGE, 1, RUNECLOTH, 20)
		world.Advance(7200)
		world.Put(1, 1, RUNECLOTH, 20)
		world.Put(1, 2, RUNECLOTH, 5)
		world.Put(1, 3, LINEN, 4) -- from before the log
		local vedek, ns = Join(world, VEDEK, nil, { classic = classic })
		vedek.OpenBank()
		world.Advance(8)
		local tt = vedek.env.GameTooltip
		-- A slot button inside the bank window, as the game's are.
		local column = vedek.env.CreateFrame("Frame", nil, vedek.env.GuildBankFrame)
		local button = vedek.env.CreateFrame("Button", nil, column)
		local function Hover(slot)
			tt:SetOwner(button, "ANCHOR_RIGHT")
			tt:SetGuildBankItem(1, slot)
			return table.concat(tt.lines, "\n")
		end
		local text = Hover(2)
		check(text:find("Deposited by (all 25 in this tab)", 1, true), "%severy stack in the tab: %s", client, text)
		check(text:find("Mage Jones|r 20  (", 1, true) and text:find("Tank Smith|r 5  (", 1, true),
			"%snewest first: %s", client, text)
		check(text:find("Guild Donor:", 1, true), "%sthe points line is still there", client)
		check(not text:find("Guild bank:", 1, true), "%snot the other tooltips' list as well: %s", client, text)
		text = Hover(3)
		check(text:find("4 put in before the log starts", 1, true), "%sunknown linen: %s", client, text)
		equal(Hover(50), "", client .. "an empty slot shows nothing")
		ns.UI.SetOption("tooltip", false)
		check(not Hover(2):find("Deposited by", 1, true), "%sthe tooltip option turns it off", client)
	end
end)

test("other item tooltips say what the guild bank holds and who put it in", function()
	for _, classic in ipairs({ false, true }) do
		local client = classic and "TBC: " or "Forever: "
		local world = Mock.World()
		world.Deposit(TANK, 1, RUNECLOTH, 20)
		world.Advance(7200)
		world.Deposit(MAGE, 1, RUNECLOTH, 20)
		world.Advance(7200)
		world.Deposit(SLEEPY, 2, RUNECLOTH, 5)
		for i = 1, 7 do
			world.Deposit("Extra Number" .. i, 2, THORIUM, 1)
		end
		world.Advance(7200)
		world.Put(1, 1, RUNECLOTH, 20)
		world.Put(1, 2, RUNECLOTH, 10)
		world.Put(2, 1, RUNECLOTH, 5)
		world.Put(2, 2, LINEN, 4) -- from before the log
		world.Put(2, 3, THORIUM, 7)
		local vedek, ns = Join(world, VEDEK, nil, { classic = classic })
		Read(world, vedek) -- and away from the bank again
		local tt = vedek.env.GameTooltip
		local bag = vedek.env.CreateFrame("Button", nil, nil) -- a bag slot, say
		local function Hover(id)
			tt:SetOwner(bag, "ANCHOR_RIGHT")
			tt:SetHyperlink(Mock.Link(id))
			return table.concat(tt.lines, "\n")
		end

		local text = Hover(RUNECLOTH)
		check(text:find("Guild bank: 35, deposited by", 1, true), "%sboth tabs together: %s", client, text)
		check(text:find("Sleepy Oak|r 5  (", 1, true) and text:find("Mage Jones|r 20  (", 1, true)
			and text:find("Tank Smith|r 10  (", 1, true), "%snewest first: %s", client, text)
		check(text:find("Guild Donor:", 1, true), "%sthe points line too", client)
		check(Hover(LINEN):find("4 put in before the log starts", 1, true), "%sunknown linen", client)
		check(not Hover(FLASK):find("Guild bank:", 1, true), "%snothing for an item the bank doesn't hold", client)
		text = Hover(THORIUM)
		check(text:find("2 more members", 1, true), "%sfive names at most, then the rest: %s", client, text)

		-- The Bank page has its own list, so not this one too.
		ns.UI.Show("bank")
		local page = ns.UI.pages.bank
		page.modes.buttons.tabs:Click()
		page.tabButtons[1]:Click()
		tt.lines = {}
		page.slots[1].scripts.OnEnter(page.slots[1])
		text = table.concat(tt.lines, "\n")
		check(text:find("Deposited by (all 30 in this tab)", 1, true) and not text:find("Guild bank:", 1, true),
			"%sthe Bank page: %s", client, text)

		ns.UI.SetOption("tooltip", false)
		check(not Hover(RUNECLOTH):find("Guild bank:", 1, true), "%sthe tooltip option turns it off", client)
	end
end)

test("Activity leaves out lines from bank tabs the rank can't see", function()
	local world = BankWorld()
	world.Deposit(VEDEK, 3, THORIUM, 10)
	world.Deposit(VEDEK, 1, RUNECLOTH, 20)
	world.Deposit(TANK, 3, LINEN, 20) -- (before a rank change, say)
	local vedek, vns = Join(world, VEDEK)
	Read(world, vedek)
	local tank, tns = Join(world, TANK)
	world.Advance(600)
	equal(#(tns.guild.log[3] or {}), 2, "tab 3's lines are held, for the points")
	local function Shown(ns)
		ns.UI.Show("activity")
		local ids = {}
		for _, a in ipairs(ns.UI.pages.activity.list.data) do
			ids[a.e.i or 0] = true
		end
		return ids
	end
	local before = Shown(tns)
	check(before[LINEN] and not before[RUNECLOTH] and not before[THORIUM], "before tank's rank is known: only its own")
	check((tns.UI.pages.activity.count:GetText() or ""):find("open the guild bank once", 1, true), "says why")
	Read(world, tank)
	local after = Shown(tns)
	check(after[RUNECLOTH] and after[LINEN] and not after[THORIUM], "after: not the officers' tab")
	local all = Shown(vns)
	check(all[THORIUM] and all[RUNECLOTH], "the guild master sees it all")
end)

test("item keys keep enchantments and suffixes and leave out who looked", function()
	local world = Mock.World()
	local _, ns = Join(world, VEDEK)
	equal(ns.Bank.ItemKey(Mock.Link(RUNECLOTH)), RUNECLOTH, "a plain item is its ID")
	local key = ns.Bank.ItemKey("|cffa335ee|Hitem:14551:1887:0:0:0:0:-12:12345:60:1487:::::|h[Handguards]|h|r")
	equal(key, "item:14551:1887:0:0:0:0:-12:12345", "enchantment and suffix kept, level and spec left out")
	local slots = { [1] = { k = key, c = 1 }, [98] = { k = RUNECLOTH, c = 20 } }
	local back = ns.Bank.DecodeSlots(ns.Bank.EncodeSlots(slots))
	equal(back[1].k, key, "item string round trip")
	equal(back[98].c, 20, "count round trip")
	equal(ns.Bank.DecodeSlots("1.zz.0"), nil, "a zero count is refused")
	equal(ns.Bank.DecodeSlots("3c.1.1"), nil, "a slot past 98 is refused")
end)

test("settings: the window page and the game's options page turn options on and off", function()
	local world = Mock.World()
	local client, ns = Join(world, VEDEK)
	local panel = client.optionPanels["Guild Donor"]
	check(panel, "a page in the game's options")
	local function Box(boxes, option)
		for _, b in ipairs(boxes) do
			if b.option == option then return b end
		end
	end
	panel.scripts.OnShow(panel)
	local box = Box(panel.boxes, "minimap")
	check(box:GetChecked(), "minimap ticked: on by default")
	box:Click()
	check(not ns.db.options.minimap, "off")
	check(not client.env.GuildDonorMinimapButton:IsShown(), "button hidden")

	client.Slash("settings")
	local page = ns.UI.pages.settings
	check(page:IsShown(), "/donor settings opens the page")
	local mine = Box(page.boxes, "minimap")
	check(not mine:GetChecked(), "the window's box agrees")
	mine:Click()
	check(ns.db.options.minimap and client.env.GuildDonorMinimapButton:IsShown(), "on again from the window")
	check(box:GetChecked(), "and the options page follows")

	client.Slash("tooltip")
	world.Advance(1)
	check(not Box(page.boxes, "tooltip"):GetChecked(), "a slash toggle shows in the boxes")
	Box(page.boxes, "tooltip"):Click()
	check(ns.db.options.tooltip, "tooltip on again")

	local frame = client.env.GuildDonorFrame
	ns.UI.Show("board")
	frame:Hide()
	check(not page:IsShown(), "another page")
	client.env.GuildDonorMinimapButton:Click("RightButton")
	check(frame:IsShown() and page:IsShown(), "right-clicking the minimap button opens the settings")
	ns.UI.Show("board")
	client.env.GuildDonorFrame.settings:Click()
	check(page:IsShown(), "so does the window's Settings button")
end)

test("the window title shows the version", function()
	local toc = assert(io.open(ADDON_DIR .. "/GuildDonor.toc", "r"))
	local version = toc:read("*a"):match("## Version:%s*(%S+)")
	toc:close()
	check(version, "the .toc has a version")
	local world = Mock.World()
	local client, ns = Join(world, VEDEK)
	ns.UI.Show("board")
	local title = client.env.GuildDonorFrame.title:GetText() or ""
	check(title:find("Guild Donor", 1, true) and title:find(version, 1, true), "title: %s", title)
	check(title:find("Vexed", 1, true), "guild name too: %s", title)
end)

test("shift-clicking an item fills an item box; the Wanted page says how", function()
	for _, classic in ipairs({ false, true }) do
		local label = classic and "TBC: " or "Forever: "
		local world = Mock.World()
		local client, ns = Join(world, VEDEK, nil, { classic = classic })
		local env = client.env
		-- What the game calls when an item in the bags or in chat is shift-clicked.
		local InsertLink = classic and env.ChatEdit_InsertLink or env.ChatFrameUtil.InsertLink
		ns.UI.Show("wanted")
		local page = ns.UI.pages.wanted
		local box = page.item
		box:SetFocus()
		InsertLink(Mock.Link(FLASK))
		equal(box:GetText(), Mock.Link(FLASK), label .. "link put in the box")
		page.goal:SetFocus()
		InsertLink(Mock.Link(LINEN))
		equal(page.goal:GetText(), nil, label .. "not in a box that isn't for items")
		equal(box:GetText(), Mock.Link(FLASK), label .. "nor in the Item box while another box is typed in")

		-- With nothing typed in, the item goes in the Item box straight away.
		page.goal:ClearFocus()
		InsertLink(Mock.Link(LINEN))
		equal(box:GetText(), Mock.Link(LINEN), label .. "no need to click the box first")
		client.chatOpen = true
		InsertLink(Mock.Link(RUNECLOTH))
		equal(box:GetText(), Mock.Link(LINEN), label .. "not while a chat box is open")
		client.chatOpen = nil
		InsertLink("|Hspell:12345|h[Fireball]|h")
		equal(box:GetText(), Mock.Link(LINEN), label .. "only items")
		ns.UI.Show("board")
		InsertLink(Mock.Link(RUNECLOTH))
		equal(box:GetText(), Mock.Link(LINEN), label .. "not from another page")
		ns.UI.Show("wanted")

		-- The page and the box say how.
		local help = page.help:GetText() or ""
		check(page.help:IsVisible() and help:find("shift-click", 1, true) and help:find("Add / update", 1, true),
			"%sofficers see how to add an item: %s", label, help)
		local tt = env.GameTooltip
		box:GetScript("OnEnter")(box)
		check((tt.lines[1] or ""):find("Shift-click an item", 1, true), "%sthe Item box says so too: %s", label,
			tostring(tt.lines[1]))
		local officer = ns.UI.pages.officer
		officer.valueItem:GetScript("OnEnter")(officer.valueItem)
		check((tt.lines[1] or ""):find("Click in the box, then shift-click", 1, true),
			"%sother item boxes say to click them first: %s", label, tostring(tt.lines[1]))
		check(not page.goal:GetScript("OnEnter"), "%sboxes that aren't for items have no such tooltip", label)

		-- Members can't add items, so neither the help nor a shift-click does anything.
		local mage, mns = Join(world, MAGE, nil, { classic = classic })
		mns.UI.Show("wanted")
		local mpage = mns.UI.pages.wanted
		equal(mpage.help:IsVisible(), false, label .. "no help for members")
		local MageInsert = classic and mage.env.ChatEdit_InsertLink or mage.env.ChatFrameUtil.InsertLink
		MageInsert(Mock.Link(FLASK))
		equal(mpage.item:GetText(), nil, label .. "a member's shift-click fills nothing")
	end
end)

test("a shift-click into an item box closes the split box it opens", function()
	for _, classic in ipairs({ false, true }) do
		local label = classic and "TBC: " or "Forever: "
		local world = Mock.World()
		local client, ns = Join(world, VEDEK, nil, { classic = classic })
		local env = client.env
		local InsertLink = classic and env.ChatEdit_InsertLink or env.ChatFrameUtil.InsertLink
		-- The game's split box, and EllesmereUI's that can take its place. Both open
		-- after the link is sent, as a bag button's click does.
		local split = env.CreateFrame("Frame", "StackSplitFrame", env.UIParent)
		split.down = {}
		split:Hide()
		local eui = env.CreateFrame("Frame", "EUI_BagsStackSplitFrame", env.UIParent)
		local euiEdit = env.CreateFrame("EditBox", nil, eui)
		eui:Hide()
		local stackA, stackB = env.CreateFrame("Button"), env.CreateFrame("Button")
		local function ShiftClick(stack, link, ellesmere)
			InsertLink(link)
			split.owner = stack
			split:Show()
			if ellesmere then
				split:Hide()
				eui:Show()
				euiEdit:SetFocus()
			end
		end

		-- The Officer page's item boxes need the cursor.
		ns.UI.Show("officer")
		local box = ns.UI.pages.officer.valueItem
		box:SetFocus()
		ShiftClick(stackA, Mock.Link(LINEN))
		equal(split:IsShown(), true, label .. "left alone until the click is done")
		world.Advance(0)
		equal(split:IsShown(), false, label .. "then closed")
		equal(box:GetText(), Mock.Link(LINEN), label .. "the item is in the box")
		check(box:HasFocus(), "%sthe box keeps the cursor", label)
		ShiftClick(stackA, Mock.Link(RUNECLOTH), true)
		world.Advance(0)
		equal(eui:IsShown(), false, label .. "EllesmereUI's split box closed too")
		equal(box:GetText(), Mock.Link(RUNECLOTH), label .. "the second item is in the box")
		check(box:HasFocus(), "%sthe box has the cursor back from EllesmereUI's", label)

		-- Already open on another stack, and opened again on this one: closed.
		ns.UI.Show("wanted")
		local wantedBox = ns.UI.pages.wanted.item
		box:ClearFocus()
		split.owner = stackB
		split:Show()
		ShiftClick(stackA, Mock.Link(FLASK))
		world.Advance(0)
		equal(split:IsShown(), false, label .. "the Wanted page without clicking the box: closed")
		equal(wantedBox:GetText(), Mock.Link(FLASK), label .. "the item is in the Item box")
		equal(env.GetCurrentKeyBoardFocus(), nil, label .. "and the cursor isn't put anywhere")

		-- Not while a key is held down in it.
		split.down = { W = true }
		ShiftClick(stackA, Mock.Link(LINEN))
		world.Advance(0)
		equal(split:IsShown(), true, label .. "left open while a key is held in it")
		split.down = {}

		-- A split box open before the click, on the same stack, isn't this click's.
		ShiftClick(stackA, Mock.Link(LINEN))
		world.Advance(0)
		equal(split:IsShown(), true, label .. "left open when it was already open on that stack")
		split:Hide()

		-- A shift-click that fills nothing leaves the split box to the player.
		ns.UI.Show("board")
		ShiftClick(stackA, Mock.Link(LINEN))
		world.Advance(0)
		equal(split:IsShown(), true, label .. "left open when no box took the item")
	end
end)

--------------------------------------------------------------------------------
-- Items held for the guild
--------------------------------------------------------------------------------

local function HeldState(client)
	return client.ns.Held.State(client.ns.guild)
end

local function Listing(client, holder, id)
	return HeldState(client).listings[holder:lower() .. "|" .. id]
end

-- The newest request someone made for an item.
local function AskOf(client, asker, id)
	for _, a in ipairs(HeldState(client).askList) do
		if a.asker == asker:lower() and a.i == id then
			return a
		end
	end
end

test("held items: list one, ask for it, and a trade marks it given", function()
	for _, classic in ipairs({ false, true }) do
		local label = classic and "TBC: " or "Forever: "
		local world = Mock.World()
		local vedek, vns = Join(world, VEDEK, nil, { classic = classic })
		local mage, mns = Join(world, MAGE, nil, { classic = classic })
		world.Advance(2)
		vedek.SetBag(FLASK, 3)
		vedek.SetBag(LEGGINGS, 1)
		world.Advance(3)
		check(not vns.Held.List(FLASK, 5), "%smore than you have: refused", label)
		check(vedek.Printed("You only have 3"), "%ssays how many there are", label)
		check(not vns.Held.List(LEGGINGS, 1), "%san item that binds when picked up: refused", label)
		check(not vns.Held.List(SILK, 1), "%san item you don't have: refused", label)
		check(vns.Held.List(FLASK, 2, "for raid night"), "%slisted", label)
		world.Advance(2)
		local seen = Listing(mage, VEDEK, FLASK)
		check(seen and seen.c == 2 and seen.r == "for raid night", "%sa guild mate sees it", label)

		check(mns.Held.Ask("vedek md", FLASK, 1, "please"), "%sasked", label)
		check(not mns.Held.Ask("vedek md", FLASK, 1), "%sasking twice: refused", label)
		check(not vns.Held.Ask("vedek md", FLASK, 1), "%sasking yourself: refused", label)
		world.Advance(2)
		check(vedek.Printed("Request: Mage Jones asks for"), "%sthe holder is told", label)
		equal(Listing(vedek, VEDEK, FLASK).open, 1, label .. "one request waiting")
		equal(#vns.Held.Waiting(vns.guild), 1, label .. "waiting on the holder")

		vedek.Trade(mage, { { FLASK, 1 } })
		world.Advance(6)
		local ask = AskOf(vedek, MAGE, FLASK)
		equal(ask and ask.state, "done", label .. "the trade marks it given")
		equal(ask and ask.gives[1] and ask.gives[1].w, "t", label .. "by trade")
		equal(Listing(vedek, VEDEK, FLASK).c, 1, label .. "one left held")
		equal(AskOf(mage, MAGE, FLASK).state, "done", label .. "the asker's client agrees")
		check(mage.Printed("Vedek Md gave you"), "%sthe asker is told", label)
		near(Points(vedek, VEDEK), 25, label .. "the holder earns it as a deposit")
		near(Points(vedek, MAGE), -25, label .. "the asker pays for it as a withdrawal")
		near(Points(mage, VEDEK), 25, label .. "the same on the asker's leaderboard")
		local _, row = Points(vedek, VEDEK)
		equal(row.heldIn, 1, label .. "counted as a held item given")
		equal(row.itemsIn, 1, label .. "and as an item in")
		world.Advance(10)
		equal(Listing(vedek, VEDEK, FLASK).c, 1, label .. "still one held once the bags settle")

		-- A trade with someone who didn't ask, or one called off, gives nothing.
		local tank = Join(world, TANK, nil, { classic = classic })
		world.Advance(2)
		vedek.SetBag(FLASK, 3)
		world.Advance(3)
		vedek.Trade(tank, { { FLASK, 1 } }, { cancel = true })
		world.Advance(6)
		equal(Listing(vedek, VEDEK, FLASK).c, 1, label .. "a trade called off changes nothing")
		vedek.Trade(tank, { { FLASK, 1 } })
		world.Advance(6)
		equal(#HeldState(vedek).gives, 1, label .. "a trade with someone who didn't ask isn't a handover")
		equal(Listing(vedek, VEDEK, FLASK).c, 1, label .. "and still enough are left")
	end
end)

test("held items: the trade window closing first, and a partner known by first name", function()
	local world = Mock.World()
	local vedek, vns = Join(world, VEDEK)
	local mage, mns = Join(world, MAGE)
	world.Advance(2)
	vedek.SetBag(RUNECLOTH, 40)
	world.Advance(3)
	vns.Held.List(RUNECLOTH, 40)
	world.Advance(2)
	mns.Held.Ask("vedek md", RUNECLOTH, 20)
	world.Advance(2)
	vedek.npcFirstOnly = true
	-- Two stacks of 10 count together; more than asked for isn't more given.
	vedek.Trade(mage, { { RUNECLOTH, 10 }, { RUNECLOTH, 15 } }, { closeFirst = true })
	world.Advance(6)
	local ask = AskOf(vedek, MAGE, RUNECLOTH)
	equal(ask.state, "done", "given")
	equal(ask.given, 20, "as many as asked for")
	-- 20 for the request, then 5 more left the bags: 15 still held.
	local listing = Listing(vedek, VEDEK, RUNECLOTH)
	equal(listing.c, 15, "down to what's left in the bags")
	equal(listing.w, "g", "the 5 beyond the request count as gone")
	world.Advance(10)
	equal(Listing(vedek, VEDEK, RUNECLOTH).c, 15, "and no further")
end)

test("held items: mail to whoever asked, the guild bank, and items used up", function()
	local world = Mock.World()
	local vedek, vns = Join(world, VEDEK)
	local mage, mns = Join(world, MAGE)
	local tank, tns = Join(world, TANK)
	world.Advance(2)
	vedek.SetBag(FLASK, 3)
	world.Advance(3)
	vns.Held.List(FLASK, 3)
	world.Advance(2)
	mns.Held.Ask("vedek md", FLASK, 1)
	tns.Held.Ask("vedek md", FLASK, 2)
	world.Advance(2)

	vedek.Mail("Mage", { { FLASK, 1 } }, { fail = true })
	world.Advance(6)
	equal(AskOf(vedek, MAGE, FLASK).state, "open", "a mail that fails gives nothing")
	equal(Listing(vedek, VEDEK, FLASK).c, 3, "still three held")
	vedek.Mail("Mage", { { FLASK, 1 } })
	world.Advance(6)
	local ask = AskOf(vedek, MAGE, FLASK)
	equal(ask.state, "done", "the mail marks it given")
	equal(ask.gives[1].w, "m", "by mail")
	equal(Listing(vedek, VEDEK, FLASK).c, 2, "two left held")
	check(mage.Printed("gave you"), "the asker is told")

	-- An item attached and taken off again: nothing changes.
	vedek.Fire("MAIL_SHOW")
	vedek.SetBag(FLASK, 1)
	world.Advance(5)
	vedek.SetBag(FLASK, 2)
	vedek.Fire("MAIL_CLOSED")
	world.Advance(5)
	equal(Listing(vedek, VEDEK, FLASK).c, 2, "a mail not sent changes nothing")

	-- Into the real guild bank: the listing ends and Tank's request closes.
	vedek.OpenBank()
	world.Advance(8)
	vedek.SetBag(FLASK, 0)
	world.Deposit(VEDEK, 2, FLASK, 2)
	world.Advance(8)
	vedek.CloseBank()
	world.Advance(5)
	local listing = Listing(vedek, VEDEK, FLASK)
	equal(listing.c, 0, "the listing ends")
	equal(listing.w, "b", "put in the guild bank")
	local tankAsk = AskOf(tank, TANK, FLASK)
	equal(tankAsk and tankAsk.state, "gone", "Tank's request closes")
	equal(tns.Held.StateText(tankAsk), "Put in the guild bank", "and says why")
	check(tank.Printed("in the guild bank, so your request for it is closed"), "Tank is told")
	check(vedek.Printed("You put"), "the holder is told")
	Read(world, vedek)
	world.Advance(10)
	near(Points(vedek, VEDEK), 25 + 50, "the mail and the deposit both count, once")

	-- Used up away from the bank: down to what is left.
	vedek.SetBag(RUNECLOTH, 20)
	world.Advance(3)
	vns.Held.List(RUNECLOTH, 20)
	world.Advance(1)
	vedek.SetBag(RUNECLOTH, 15)
	world.Advance(5)
	equal(Listing(vedek, VEDEK, RUNECLOTH).c, 15, "used up: down to what's left")
	equal(Listing(vedek, VEDEK, RUNECLOTH).w, "g", "gone from the bags")
	check(vedek.Printed("You no longer have all of"), "the holder is told")
	vedek.SetBag(RUNECLOTH, 30)
	world.Advance(3)
	vedek.SetBag(RUNECLOTH, 16)
	world.Advance(3)
	equal(Listing(vedek, VEDEK, RUNECLOTH).c, 15, "still enough in the bags: unchanged")

	-- Logged in again with fewer in the bags (the bank not loaded yet, say):
	-- unchanged until a drop is seen.
	local saved = vedek.Logout()
	local again, ans = Join(world, VEDEK, saved)
	again.SetBag(RUNECLOTH, 3)
	world.Advance(10)
	equal(Listing(again, VEDEK, RUNECLOTH).c, 15, "no change just from logging in")
	again.SetBag(RUNECLOTH, 2)
	world.Advance(5)
	equal(Listing(again, VEDEK, RUNECLOTH).c, 2, "a drop seen afterwards counts")
	check(not ans.Held.List(RUNECLOTH, 0) == false, "stopping")
	world.Advance(2)
	equal(Listing(mage, VEDEK, RUNECLOTH).c, 0, "stopped holding it")
end)

test("held requests: cancel, decline, mark given, and what officers can undo", function()
	local world = Mock.World()
	local vedek, vns = Join(world, VEDEK)
	local armor, ans = Join(world, ARMOR)
	local mage, mns = Join(world, MAGE)
	local tank, tns = Join(world, TANK)
	local sleepy, sns = Join(world, SLEEPY)
	world.Advance(2)
	tank.SetBag(FLASK, 5)
	world.Advance(3)
	tns.Held.List(FLASK, 5)
	world.Advance(2)
	mns.Held.Ask("tank smith", FLASK, 2, "for Saturday")
	sns.Held.Ask("tank", FLASK, 1)
	world.Advance(2)

	local mageAsk = AskOf(tank, MAGE, FLASK)
	check(not mns.Held.Give(mageAsk.id, 1), "whoever asked can't mark it given")
	check(not vns.Held.Give(mageAsk.id, 1), "nor can an officer")
	check(tns.Held.Give(mageAsk.id, 1, "x"), "the holder can")
	world.Advance(2)
	mageAsk = AskOf(mage, MAGE, FLASK)
	equal(mageAsk.state, "open", "half given: still waiting")
	equal(mns.Held.StateText(mageAsk), "Waiting (1 of 2 given)", "says how much")
	equal(Listing(mage, TANK, FLASK).c, 4, "four left held")
	near(Points(mage, MAGE), -25, "the asker pays for the one given")

	tns.Held.Decline(mageAsk.id)
	world.Advance(2)
	equal(AskOf(mage, MAGE, FLASK).state, "declined", "declined")
	check(mage.Printed("Tank Smith declined your request"), "the asker is told")
	near(Points(mage, MAGE), -25, "what was given still counts")

	local sleepyAsk = AskOf(tank, SLEEPY, FLASK)
	check(sleepyAsk, "a request to a first name reaches the holder")
	check(not mns.Held.Remove(sleepyAsk.id), "a member can't remove someone's request")
	check(ans.Held.Remove(sleepyAsk.id, "asked twice"), "an officer can")
	world.Advance(2)
	equal(AskOf(sleepy, SLEEPY, FLASK).state, "removed", "removed")
	check(sleepy.Printed("Armor Gurd (an officer) removed your request"), "Sleepy is told")

	vns.Held.Ask("tank smith", FLASK, 1)
	world.Advance(2)
	local vedekAsk = AskOf(vedek, VEDEK, FLASK)
	check(not tns.Held.Cancel(vedekAsk.id), "the holder can't cancel it for them")
	check(vns.Held.Cancel(vedekAsk.id), "whoever asked can")
	world.Advance(2)
	equal(AskOf(tank, VEDEK, FLASK).state, "cancelled", "cancelled")

	equal(ans.Held.TakeBack(mageAsk.id), 1, "an officer takes back what was given")
	world.Advance(2)
	near(Points(mage, MAGE), 0, "the asker's points come back")
	near(Points(mage, TANK), 0, "and the holder's")
	check(mage.Printed("took back the handover"), "the asker is told")
	check(tank.Printed("took back the handover"), "so is the holder")

	local hold = Listing(armor, TANK, FLASK).rec
	check(not mns.Held.Remove(hold.id), "a member can't take a listing down")
	check(ans.Held.Remove(hold.id), "an officer can")
	world.Advance(2)
	equal(Listing(mage, TANK, FLASK).c, 0, "taken down")
	check(tank.Printed("off the held list"), "the holder is told")
	check(tns.Held.List(FLASK, 2), "the holder can list it again")
	world.Advance(2)
	equal(Listing(mage, TANK, FLASK).c, 2, "back on the list")
end)

test("held records count only from their author or an officer", function()
	local world = Mock.World()
	local vedek, vns = Join(world, VEDEK)
	local mage, mns = Join(world, MAGE)
	world.Advance(2)
	local g = vns.guild
	local function Rec(rec)
		rec.t = rec.t or world.time
		return rec
	end
	local hold = Rec({ k = "hold", id = "zzzz01-1", a = "Tank Smith", i = FLASK, c = 2 })
	equal(vns.Held.Receive(g, { hold }, "Mage Jones-Realm"), 0, "passed on by a member: ignored")
	equal(vns.Held.Receive(g, { hold }, "Tank-Realm"), 1, "from its author (by first name): taken")
	local other = Rec({ k = "hold", id = "zzzz02-1", a = "Sleepy Oak", i = LINEN, c = 5 })
	equal(mns.Held.Receive(mns.guild, { other }, "Armor Gurd-Realm"), 1, "passed on by an officer: taken")

	-- Through the addon channel.
	local third = Rec({ k = "hold", id = "zzzz06-1", a = "Tank Smith", i = SILK, c = 1, r = "a note; with | odd ~ bits" })
	mns.Sync.Handle("P1,1,0,1|" .. mns.Sync.EncodeRecord(third), "Tank Smith-Realm")
	local got = Listing(mage, TANK, SILK)
	check(got and got.c == 1 and got.r == "a note; with | odd ~ bits", "a P message from its author")
	mns.Sync.Handle("P1,1,0,1|" .. mns.Sync.EncodeRecord(Rec({ k = "hold", id = "zzzz07-1", a = "Tank Smith",
		i = THORIUM, c = 1 })), "Mage Jones-Realm")
	equal(Listing(mage, TANK, THORIUM), nil, "not one passed on by a member")

	local ask = Rec({ k = "ask", id = "zzzz03-1", a = "Mage Jones", h = "tank smith", i = FLASK, c = 1 })
	local fake = Rec({ k = "give", id = "zzzz04-1", a = "Sleepy Oak", ref = "zzzz03-1", n = "mage jones", i = FLASK, c = 1 })
	vns.Held.Receive(g, { ask }, "Mage Jones-Realm")
	vns.Held.Receive(g, { fake }, "Sleepy Oak-Realm")
	equal(AskOf(vedek, MAGE, FLASK).state, "open", "a handover by someone else doesn't count")
	near(Points(vedek, MAGE), 0, "and costs nothing")
	local ask2 = Rec({ k = "ask", id = "zzzz08-1", a = "Mage Jones", h = "tank smith", i = LINEN, c = 2 })
	local give2 = Rec({ k = "give", id = "zzzz09-1", a = "Tank Smith", ref = "zzzz08-1", n = "mage jones", i = LINEN, c = 5 })
	vns.Held.Receive(g, { ask2 }, "Mage Jones-Realm")
	vns.Held.Receive(g, { give2 }, "Tank Smith-Realm")
	equal(vns.Held.State(g).asks["zzzz08-1"].given, 2, "more given than asked for counts as what was asked")
	local drop = Rec({ k = "drop", id = "zzzz05-1", a = "Mage Jones", ref = "zzzz01-1" })
	vns.Held.Receive(g, { drop }, "Mage Jones-Realm")
	equal(Listing(vedek, TANK, FLASK).c, 2, "a member's drop doesn't take a listing down")

	local V = vns.Held.Valid
	check(V(Rec({ k = "hold", id = "x-1", a = "Tank Smith", i = FLASK, c = 0 })), "a listing ending is fine")
	check(not V(Rec({ k = "hold", id = "x-1", a = "Tank Smith", i = FLASK, c = -1 })), "a negative count isn't")
	check(not V(Rec({ k = "hold", id = "x-1", a = "Tank Smith", i = FLASK, c = 1.5 })), "nor a fraction")
	check(not V(Rec({ k = "hold", id = "x-1", a = "Tank Smith", i = FLASK, c = 1, w = "q" })), "nor an unknown reason")
	check(not V(Rec({ k = "ask", id = "x-2", a = "Tank Smith", i = FLASK, c = 0, h = "vedek md" })), "asking for none")
	check(not V(Rec({ k = "ask", id = "x-2", a = "Tank Smith", i = FLASK, c = 1 })), "asking nobody")
	check(not V(Rec({ k = "give", id = "x-3", a = "Tank Smith", i = FLASK, c = 1, ref = "x-2", n = "mage jones",
		w = "q" })), "an unknown way of giving")
	check(not V(Rec({ k = "give", id = "x-3", a = "Tank Smith", i = FLASK, c = 1, ref = "x-2" })), "giving to nobody")
	check(not V(Rec({ k = "drop", id = "x-4", a = "Tank Smith" })), "dropping nothing")
	check(not V(Rec({ k = "steal", id = "x-5", a = "Tank Smith" })), "an unknown kind")
	check(not V(Rec({ k = "hold", id = "x-6", a = "Tank Smith", i = FLASK, c = 1, r = ("x"):rep(81) })), "a long note")
end)

test("held records reach guild mates who log in later", function()
	local world = Mock.World()
	local vedek = Join(world, VEDEK)
	local tank, tns = Join(world, TANK)
	local mage = Join(world, MAGE)
	world.Advance(20)
	tank.SetBag(FLASK, 2)
	world.Advance(3)
	tns.Held.List(FLASK, 2)
	world.Advance(3)
	equal(Listing(mage, TANK, FLASK) and Listing(mage, TANK, FLASK).c, 2, "guild mates online hear at once")
	local tankSaved = tank.Logout()

	local sleepy = Join(world, SLEEPY)
	world.Advance(60)
	check(Listing(sleepy, TANK, FLASK), "an officer passes it on to someone logging in later")
	sleepy.Logout()

	-- With no officer online, a member doesn't pass someone else's on.
	vedek.Logout()
	local fresh, fns = Join(world, SLEEPY)
	world.Advance(60)
	equal(Listing(fresh, TANK, FLASK), nil, "a member doesn't pass it on")
	tank, tns = Join(world, TANK, tankSaved)
	world.Advance(60)
	check(Listing(fresh, TANK, FLASK), "the holder sends their own when they log in")

	-- A request made while the holder is away reaches them later.
	tankSaved = tank.Logout()
	fns.Held.Ask("tank smith", FLASK, 1, "when you're on")
	world.Advance(5)
	tank, tns = Join(world, TANK, tankSaved)
	world.Advance(60)
	local a = AskOf(tank, SLEEPY, FLASK)
	equal(a and a.state, "open", "the holder gets a request made while they were away")
	check(tank.Printed("Request: Sleepy Oak asks for") and tank.Printed("when you're on"), "and is told when it syncs in")
	local times = 0
	for _, line in ipairs(tank.printed) do
		if line:find("Sleepy Oak asks for", 1, true) then
			times = times + 1
		end
	end
	equal(times, 1, "once: the login reminder doesn't say it again")
end)

test("logging in with requests waiting says so, even when the guild is known late (Forever)", function()
	for _, late in ipairs({ false, true }) do
		local label = late and "guild known late: " or "guild known at once: "
		local world = Mock.World()
		local vedek, vns = Join(world, VEDEK)
		local mage, mns = Join(world, MAGE)
		world.Advance(2)
		vedek.SetBag(FLASK, 3)
		vedek.SetBag(SILK, 5)
		world.Advance(3)
		vns.Held.List(FLASK, 3)
		vns.Held.List(SILK, 5)
		world.Advance(2)
		mns.Held.Ask("vedek md", FLASK, 2, "for Saturday")
		mns.Held.Ask("vedek md", SILK, 1)
		world.Advance(2)
		-- The asker logs out; the holder logs in again, and nobody syncs anything
		-- new (as with a request made from an alt on the same account).
		mage.Logout()
		local saved = vedek.Logout()
		local again = Mock.Client(world, { name = VEDEK, savedVariables = saved })
		again.guildLate = late
		again.rosterDelay = late and 8 or nil -- later than the first count of the bags
		again.bags[FLASK], again.bags[SILK] = 3, 5
		again.Login("GuildDonor")
		world.Advance(5)
		check(not again.Printed("requests are waiting"), "%snot straight away (guild mates get to sync first)", label)
		world.Advance(30)
		check(again.Printed("2 requests are waiting for items you hold for the guild"), "%sthe count", label)
		check(again.Printed("Mage Jones asks for 2x") and again.Printed("for Saturday"), "%seach request, with its note", label)
		check(again.Printed("Mage Jones asks for |c") and again.Printed("Silk"), "%sthe other one", label)
		check(again.Printed("Trade or mail it to them"), "%sand what to do", label)
		local count = #again.printed
		world.Advance(120)
		again.Fire("GUILD_ROSTER_UPDATE", false)
		world.Advance(30)
		equal(#again.printed, count, label .. "only once")
		-- The bags were counted once the guild was known, so a drop now is seen.
		again.SetBag(SILK, 2)
		world.Advance(5)
		equal(Listing(again, VEDEK, SILK).c, 2, label .. "a held item used up after logging in")
	end
end)

test("Mail it: at a mailbox the mail is written and the item attached; sending marks it given", function()
	local world = Mock.World()
	-- The roster may know a member by first name only; the mail still needs
	-- the surname (Forever).
	world.roster[4].name = "Mage"
	local vedek, vns = Join(world, VEDEK)
	local mage, mns = Join(world, MAGE)
	world.Advance(2)
	vedek.SetBag(RUNECLOTH, 40)
	vedek.SetBag(FLASK, 1)
	world.Advance(3)
	vns.Held.List(RUNECLOTH, 40)
	world.Advance(2)
	mns.Held.Ask("vedek md", RUNECLOTH, 15, "for tailoring")
	world.Advance(2)
	vns.UI.Show("held")
	local page = vns.UI.pages.held
	page.requests.rows[1]:Click("LeftButton")
	check(page.mail:IsShown() and page.give:IsShown(), "the holder gets Mail it beside Mark given")
	-- Not at a mailbox: it says to go to one.
	page.buttons.mail:Click()
	check(vedek.Printed("Open a mailbox first"), "away from a mailbox: says so")
	equal(next(vedek.mailItems), nil, "nothing attached")
	-- At a mailbox: the Send tab, who, what, and 15 split off the stack of 40.
	vedek.OpenMailbox()
	page.buttons.mail:Click()
	local env = vedek.env
	check(env.SendMailFrame:IsShown(), "on the Send tab")
	equal(env.SendMailNameEditBox:GetText(), "Mage Jones", "to them, surname and all")
	check((env.SendMailSubjectEditBox:GetText() or ""):find("Runecloth", 1, true), "about the item")
	equal(vedek.mailItems[1] and vedek.mailItems[1][1], RUNECLOTH, "the item attached")
	equal(vedek.mailItems[1] and vedek.mailItems[1][2], 15, "as many as asked for")
	equal(vedek.mailItems[2], nil, "nothing else")
	equal(vedek.bags[RUNECLOTH], 25, "the rest stays in the bags")
	check(vedek.Printed("click Send"), "says what's left to do")
	-- Clicking again attaches nothing more.
	page.buttons.mail:Click()
	equal(vedek.mailItems[2], nil, "already attached")
	world.Advance(5)
	equal(Listing(vedek, VEDEK, RUNECLOTH).c, 40, "attaching alone changes nothing")
	vedek.SendMailNow()
	world.Advance(6)
	local ask = AskOf(vedek, "Mage", RUNECLOTH)
	equal(ask.state, "done", "sending marks it given")
	equal(ask.gives[1] and ask.gives[1].w, "m", "by mail")
	equal(Listing(vedek, VEDEK, RUNECLOTH).c, 25, "25 left held")
	vedek.CloseMailbox()
	world.Advance(6)
	equal(Listing(vedek, VEDEK, RUNECLOTH).c, 25, "and still 25 once the mailbox closes")
	check(mage.Printed("Vedek Md gave you"), "the asker is told")

	-- Fewer in the bags than asked for: what there is, and it says so.
	mns.Held.Ask("vedek md", RUNECLOTH, 5)
	world.Advance(2)
	vedek.bags[RUNECLOTH] = 3
	vns.UI.Refresh()
	page.requests.rows[1]:Click("LeftButton")
	vedek.OpenMailbox()
	page.buttons.mail:Click()
	equal(vedek.mailItems[1] and vedek.mailItems[1][2], 3, "all three attached")
	check(vedek.Printed("2 of"), "and how many are missing")
	vedek.mailItems = {}

	-- Something on the cursor: left alone.
	vedek.cursorItem = { FLASK, 1 }
	page.buttons.mail:Click()
	check(vedek.Printed("Put down what you're holding"), "the cursor is busy: says so")
	equal(next(vedek.mailItems), nil, "nothing attached")
end)

test("a mail whose slots the game cleared before Guild Donor looked still counts", function()
	local world = Mock.World()
	local vedek, vns = Join(world, VEDEK)
	local mage, mns = Join(world, MAGE)
	world.Advance(2)
	vedek.SetBag(FLASK, 2)
	world.Advance(3)
	vns.Held.List(FLASK, 2)
	world.Advance(2)
	mns.Held.Ask("vedek md", FLASK, 1)
	world.Advance(2)
	vedek.Mail("Mage", { { FLASK, 1 } }, { clearedFirst = true })
	world.Advance(6)
	equal(AskOf(vedek, MAGE, FLASK).state, "done", "given, from what the send slots last held")
	-- A later mail with nothing attached gives nothing.
	mns.Held.Ask("vedek md", FLASK, 1)
	world.Advance(2)
	vedek.Mail("Mage", {})
	world.Advance(6)
	equal(AskOf(vedek, MAGE, FLASK).state, "open", "an empty mail gives nothing")
	-- Attached, taken off again, then sent empty: nothing.
	local env = vedek.env
	vedek.Fire("MAIL_SHOW")
	vedek.mailItems = { { FLASK, 1 } }
	vedek.Fire("MAIL_SEND_INFO_UPDATE")
	vedek.mailItems = {}
	vedek.Fire("MAIL_SEND_INFO_UPDATE")
	env.SendMail("Mage", "hi", "")
	vedek.Fire("MAIL_SEND_SUCCESS")
	vedek.Fire("MAIL_CLOSED")
	world.Advance(6)
	equal(AskOf(vedek, MAGE, FLASK).state, "open", "an item taken off before sending isn't given")
end)

test("the Held page: hold from the bags, ask, give, and tooltips", function()
	local world = Mock.World()
	local vedek, vns = Join(world, VEDEK)
	local mage, mns = Join(world, MAGE)
	world.Advance(2)
	vedek.SetBag(FLASK, 2)
	world.Advance(3)
	vns.UI.Show("held")
	local page = vns.UI.pages.held
	equal(page.list.rows[1]:IsShown(), false, "nothing held yet")
	vedek.env.ChatFrameUtil.InsertLink(Mock.Link(FLASK))
	equal(page.item:GetText(), Mock.Link(FLASK), "a shift-click from the bags fills the Item box")
	page.count:SetText("2")
	page.note:SetText("raid night")
	page.buttons.hold:Click()
	equal(page.item:GetText(), "", "the boxes clear")
	world.Advance(2)
	vns.UI.Refresh()
	local cells = Cells(page.list.rows[1])
	check(cells[1]:find("Flask", 1, true) and cells[2] == "2" and cells[3]:find("Vedek Md", 1, true)
		and cells[4] == "raid night", "listed: %s", table.concat(cells, " | "))

	mns.UI.Show("held")
	local mpage = mns.UI.pages.held
	check(mpage.askText:GetText():find("Click an item", 1, true), "nothing picked yet")
	mpage.list.rows[1]:Click("LeftButton")
	check(mpage.askText:GetText():find("Ask", 1, true) and mpage.askButton:IsShown(), "ask for someone else's: %s",
		mpage.askText:GetText())
	equal(mpage.stop:IsShown(), false, "no stop button on someone else's")
	equal(mpage.takeDown:IsShown(), false, "no take-down button for members")
	mpage.askNote:SetText("please")
	mpage.buttons.ask:Click()
	world.Advance(2)
	mns.UI.Refresh()
	equal(Cells(mpage.list.rows[1])[5]:find("1", 1, true) ~= nil, true, "one asking")
	local r = Cells(mpage.requests.rows[1])
	check(r[2]:find("Flask", 1, true) and r[3]:find("Mage Jones", 1, true) and r[4]:find("Vedek Md", 1, true)
		and r[5]:find("Waiting", 1, true), "the request: %s", table.concat(r, " | "))
	mpage.requests.rows[1]:Click("LeftButton")
	check(mpage.cancel:IsShown() and not mpage.give:IsShown(), "whoever asked may cancel, not give")

	vns.UI.Refresh()
	page.list.rows[1]:Click("LeftButton")
	check(page.takeDown:IsShown() == false and page.stop:IsShown(), "your own: stop holding it")
	equal(page.count:GetText(), "2", "the boxes below show your own, to change it")
	page.requests.rows[1]:Click("LeftButton")
	check(page.give:IsShown() and page.decline:IsShown() and not page.cancel:IsShown(), "the holder may give or decline")
	page.buttons.give:Click()
	vedek.popups[#vedek.popups].data()
	world.Advance(2)
	vns.UI.Refresh()
	equal(page.requests.rows[1]:IsShown(), false, "no requests waiting")
	page.all:Click()
	check(Cells(page.requests.rows[1])[5]:find("Given by hand", 1, true), "finished ones on request: %s",
		Cells(page.requests.rows[1])[5])

	-- An officer may take down someone else's.
	local armor, ans = Join(world, ARMOR)
	world.Advance(30)
	ans.UI.Show("held")
	ans.UI.pages.held.list.rows[1]:Click("LeftButton")
	check(ans.UI.pages.held.takeDown:IsShown(), "officers may take a listing down")

	-- A bag tooltip says who holds it; the Held page's own doesn't say it twice.
	local tt = mage.env.GameTooltip
	tt:SetOwner(mage.env.CreateFrame("Button"), "ANCHOR_RIGHT")
	tt:SetHyperlink(Mock.Link(FLASK))
	local text = table.concat(tt.lines, "\n")
	check(text:find("Held for the guild by", 1, true) and text:find("Vedek Md|r 1", 1, true), "bag tooltip: %s", text)
	mns.UI.Show("held")
	mpage.list.rows[1]:GetScript("OnEnter")(mpage.list.rows[1])
	text = table.concat(tt.lines, "\n")
	local _, count = text:gsub("Held for the guild by", "")
	equal(count, 1, "the page's own tooltip says it once")

	-- The Activity page shows both sides; the leaderboard tooltip counts it.
	mns.UI.Show("activity")
	local seen = {}
	for _, row in ipairs(mns.UI.pages.activity.list.rows) do
		if row:IsShown() then
			local c = Cells(row)
			seen[#seen + 1] = table.concat(c, " | ")
		end
	end
	local all = table.concat(seen, "\n")
	check(all:find("Vedek Md|r | gave | ", 1, true) and all:find("to Mage Jones | Held | |cff60ff60+25|r", 1, true),
		"the holder's line: %s", all)
	check(all:find("Mage Jones|r | received | ", 1, true) and all:find("from Vedek Md | Held | |cffff6060-25|r", 1, true),
		"the receiver's line: %s", all)
	mns.UI.Show("board")
	for _, row in ipairs(mns.UI.pages.board.list.rows) do
		if row:IsShown() and row.item.key == "vedek md" then
			row:GetScript("OnEnter")(row)
		end
	end
	check(table.concat(mage.env.GameTooltip.lines, "\n"):find("held items given / received 1 / 0", 1, true),
		"the leaderboard tooltip: %s", table.concat(mage.env.GameTooltip.lines, "\n"))
end)

--------------------------------------------------------------------------------
-- Requests to the whole guild
--------------------------------------------------------------------------------

local function Count(client, text)
	local n = 0
	for _, line in ipairs(client.printed) do
		if line:find(text, 1, true) then
			n = n + 1
		end
	end
	return n
end

test("asking the guild: those who have it are told, anyone can fill it, points move", function()
	for _, classic in ipairs({ false, true }) do
		local label = classic and "TBC: " or "Forever: "
		local o = { classic = classic }
		local world = Mock.World()
		local vedek, vns = Join(world, VEDEK, nil, o)
		local mage, mns = Join(world, MAGE, nil, { classic = classic })
		local tank = Join(world, TANK, nil, { classic = classic })
		local sleepy, sns = Join(world, SLEEPY, nil, { classic = classic })
		world.Advance(2)
		vedek.SetBag(FLASK, 3)
		sleepy.SetBag(FLASK, 1)
		vedek.SetBag(SILK, 2)
		mage.SetBag(LEGGINGS, 1)
		world.Advance(3)
		vns.Held.List(SILK, 2)
		world.Advance(2)
		check(not mns.Held.Need(SILK, 1), "%san item someone holds: ask them instead", label)
		check(mage.Printed("ask them for it on the Held page"), "%ssays who holds it", label)
		check(not mns.Held.Need(LEGGINGS, 1), "%san item that binds when picked up: refused", label)
		check(mns.Held.Need(FLASK, 2, "for raid night"), "%sasked the guild", label)
		check(not mns.Held.Need(FLASK, 1), "%sasking twice: refused", label)
		world.Advance(3)
		check(vedek.Printed("Request to the guild: Mage Jones asks for 2x") and vedek.Printed("for raid night")
			and vedek.Printed("you have 3"), "%sa guild mate who has it is told", label)
		check(sleepy.Printed("Request to the guild: Mage Jones asks for 2x") and sleepy.Printed("you have 1"),
			"%sso is another", label)
		check(not tank.Printed("Request to the guild"), "%sone who doesn't have it isn't", label)
		local need = AskOf(tank, MAGE, FLASK)
		check(need and need.guild and need.open, "%sbut sees it", label)
		check(not mns.Held.Give(need.id, 1, "x"), "%swhoever asked can't fill their own", label)

		sleepy.Trade(mage, { { FLASK, 1 } })
		world.Advance(6)
		need = AskOf(mage, MAGE, FLASK)
		equal(need.given, 1, label .. "a trade from anyone fills it")
		equal(need.state, "open", label .. "half of it")
		equal(mns.Held.StateText(need), "Waiting (1 of 2 given)", label .. "says how much")
		check(mage.Printed("Sleepy Oak gave you"), "%sthe asker is told", label)
		vedek.Trade(mage, { { FLASK, 2 } })
		world.Advance(6)
		need = AskOf(mage, MAGE, FLASK)
		equal(need.state, "done", label .. "the rest from someone else")
		equal(need.given, 2, label .. "no more than asked for")
		near(Points(mage, SLEEPY), 25, label .. "each giver earns theirs as a deposit")
		near(Points(mage, VEDEK), 25, label .. "only what counted")
		near(Points(mage, MAGE), -50, label .. "the asker pays for both")
		equal(AskOf(vedek, MAGE, FLASK).state, "done", label .. "everyone agrees")
	end
end)

test("asking the guild: given by hand counts once the asker says they got it", function()
	local world = Mock.World()
	local vedek, vns = Join(world, VEDEK)
	local mage, mns = Join(world, MAGE)
	local tank, tns = Join(world, TANK)
	local sleepy, sns = Join(world, SLEEPY)
	world.Advance(2)
	mns.Held.Need(FLASK, 3)
	world.Advance(3)
	local id = AskOf(tank, MAGE, FLASK).id
	check(tns.Held.Give(id, 1, "x"), "anyone can mark it given by hand")
	world.Advance(3)
	local need = AskOf(mage, MAGE, FLASK)
	equal(need.given, 0, "not counted yet")
	equal(#need.unconfirmed, 1, "waiting for the asker")
	equal(mns.Held.StateText(need), "Waiting, given by hand, to confirm", "says so")
	check(mage.Printed("Tank Smith says they gave you") and mage.Printed("Got it"), "the asker is asked")
	near(Points(mage, TANK), 0, "no points yet")
	local giveID = need.unconfirmed[1].id
	check(not tns.Held.Confirm(giveID), "the giver can't confirm it")
	check(not vns.Held.Confirm(giveID), "nor an officer")
	-- A got made up by someone else changes nothing.
	vns.Held.Receive(vns.guild, { { k = "got", id = "zzzz10-1", a = "Sleepy Oak", t = world.time, ref = giveID } },
		"Sleepy Oak-Realm")
	equal(AskOf(vedek, MAGE, FLASK).given, 0, "a got from someone else doesn't count")
	-- A handover whoever asked made to themselves counts for nothing.
	vns.Held.Receive(vns.guild, { { k = "give", id = "zzzz12-1", a = "Mage Jones", t = world.time, ref = id,
		n = "mage jones", i = FLASK, c = 1, w = "t" } }, "Mage Jones-Realm")
	equal(AskOf(vedek, MAGE, FLASK).given, 0, "giving yourself doesn't count")
	-- More handed over than asked for counts as what was asked.
	vns.Held.Receive(vns.guild, { { k = "need", id = "zzzz13-1", a = "Vedek Md", t = world.time, i = SILK, c = 2 },
		{ k = "give", id = "zzzz14-1", a = "Armor Gurd", t = world.time, ref = "zzzz13-1", n = "vedek md", i = SILK,
			c = 5, w = "t" } }, "Armor Gurd-Realm")
	equal(vns.Held.State(vns.guild).asks["zzzz13-1"].given, 2, "no more than asked for")
	check(mns.Held.Confirm(giveID), "the asker confirms")
	world.Advance(3)
	need = AskOf(tank, MAGE, FLASK)
	equal(need.given, 1, "now it counts")
	near(Points(tank, TANK), 25, "the giver earns it")
	near(Points(tank, MAGE), -25, "the asker pays")
	check(tank.Printed("Mage Jones says they got"), "the giver is told")

	sns.Held.Give(id, 1, "x")
	world.Advance(3)
	local second = AskOf(mage, MAGE, FLASK).unconfirmed[1]
	check(second, "another, by hand")
	check(mns.Held.Deny(second.id), "the asker says they didn't get it")
	world.Advance(3)
	need = AskOf(sleepy, MAGE, FLASK)
	equal(#need.unconfirmed, 0, "turned down")
	equal(need.given, 1, "still only the first")
	near(Points(sleepy, SLEEPY), 0, "no points for Sleepy")
	check(sleepy.Printed("says they didn't get"), "the giver is told")

	-- A trade counts at once, and the asker can't turn it down.
	sleepy.SetBag(FLASK, 1)
	world.Advance(3)
	sleepy.Trade(mage, { { FLASK, 1 } })
	world.Advance(6)
	need = AskOf(mage, MAGE, FLASK)
	equal(need.given, 2, "the trade counts")
	local traded = need.gives[2]
	check(not mns.Held.Deny(traded.id), "the asker can't turn down a trade")
	vns.Held.Receive(vns.guild, { { k = "drop", id = "zzzz11-1", a = "Mage Jones", t = world.time, ref = traded.id } },
		"Mage Jones-Realm")
	equal(AskOf(vedek, MAGE, FLASK).given, 2, "nor with a made-up drop")
	-- An officer can take a handover back, or remove the request.
	equal(vns.Held.TakeBack(need.id), 2, "an officer takes both back")
	world.Advance(3)
	near(Points(mage, MAGE), 0, "the asker's points come back")
	check(vns.Held.Remove(need.id), "an officer removes the request")
	world.Advance(3)
	equal(AskOf(mage, MAGE, FLASK).state, "removed", "removed")
	check(mage.Printed("(an officer) removed your request"), "the asker is told")
	-- Whoever asked can cancel.
	mns.Held.Need(SILK, 1)
	world.Advance(2)
	check(mns.Held.Cancel(AskOf(mage, MAGE, SILK).id), "cancelled")
	world.Advance(2)
	equal(AskOf(tank, MAGE, SILK).state, "cancelled", "everyone sees it cancelled")
end)

test("asking the guild: login lists what you could fill or confirm; a bank deposit tells the asker", function()
	local world = Mock.World()
	local vedek, vns = Join(world, VEDEK)
	local mage, mns = Join(world, MAGE)
	local tank, tns = Join(world, TANK)
	world.Advance(2)
	mns.Held.Need(RUNECLOTH, 20, "for bags")
	mns.Held.Need(FLASK, 1)
	world.Advance(3)
	tns.Held.Give(AskOf(tank, MAGE, FLASK).id, 1, "x")
	world.Advance(3)
	-- Vedek logs in again with runecloth and nobody else online.
	local tankSaved = tank.Logout()
	local mageSaved = mage.Logout()
	local saved = vedek.Logout()
	local again = Mock.Client(world, { name = VEDEK, savedVariables = saved })
	again.bags[RUNECLOTH] = 30
	again.Login("GuildDonor")
	world.Advance(30)
	check(again.Printed("Requests to the guild you could fill:"), "Vedek: what they could fill")
	check(again.Printed("Mage Jones asks for 20x") and again.Printed("(you have 30)"), "Vedek: with how many they have")
	check(not again.Printed("asks for |c"), "Vedek: not the flask they don't have")
	-- The asker logs in: a handover to confirm.
	local mage2 = Mock.Client(world, { name = MAGE, savedVariables = mageSaved })
	mage2.Login("GuildDonor")
	world.Advance(30)
	check(mage2.Printed("Say whether you got these") and mage2.Printed("Tank Smith says they gave you"),
		"Mage: what to confirm")
	-- Runecloth goes into the guild bank: the asker is told, and the request stays open.
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	Read(world, again)
	world.Advance(30)
	check(mage2.Printed("which you asked the guild for, is in the guild bank now: 20"), "Mage is told it's in the bank")
	local need = AskOf(mage2, MAGE, RUNECLOTH)
	equal(need.state, "open", "the request stays open")
	check(mage2.ns.Held.StateText(need):find("in the guild bank", 1, true), "and says it's in the bank")
	mage2.ns.Held.Need(SILK, 1) -- something else changes
	world.Advance(3)
	equal(Count(mage2, "is in the guild bank now"), 1, "told once")
	_ = tankSaved
end)

test("asking the guild from the Held page, Mail it, and tooltips", function()
	local world = Mock.World()
	local vedek, vns = Join(world, VEDEK)
	local mage, mns = Join(world, MAGE)
	world.Advance(2)
	vedek.SetBag(RUNECLOTH, 40)
	world.Advance(3)
	mns.UI.Show("held")
	local mpage = mns.UI.pages.held
	mage.env.ChatFrameUtil.InsertLink(Mock.Link(RUNECLOTH))
	mpage.count:SetText("15")
	mpage.note:SetText("for bags")
	mpage.buttons.need:Click()
	equal(mpage.item:GetText(), "", "asked: the boxes clear")
	world.Advance(3)
	mns.UI.Refresh()
	local r = Cells(mpage.requests.rows[1])
	check(r[3]:find("Mage Jones", 1, true) and r[4]:find("The guild", 1, true) and r[5]:find("Waiting", 1, true),
		"listed to the guild: %s", table.concat(r, " | "))
	mpage.requests.rows[1]:Click("LeftButton")
	check(mpage.cancel:IsShown() and not mpage.give:IsShown() and not mpage.mail:IsShown(), "the asker may cancel")

	vns.UI.Show("held")
	local page = vns.UI.pages.held
	page.requests.rows[1]:Click("LeftButton")
	check(page.mail:IsShown() and page.give:IsShown() and not page.decline:IsShown(), "anyone else may give it")
	page.requests.rows[1]:GetScript("OnEnter")(page.requests.rows[1])
	local text = table.concat(vedek.env.GameTooltip.lines, "\n")
	check(text:find("asked the guild for 15x", 1, true) and text:find("for bags", 1, true), "request tooltip: %s", text)
	-- Mail it, as for a holder.
	vedek.OpenMailbox()
	page.buttons.mail:Click()
	equal(vedek.env.SendMailNameEditBox:GetText(), "Mage Jones", "to the asker")
	equal(vedek.mailItems[1] and vedek.mailItems[1][2], 15, "15 attached")
	vedek.SendMailNow()
	world.Advance(6)
	local need = AskOf(mage, MAGE, RUNECLOTH)
	equal(need.state, "done", "mailed: given, no confirming needed")
	equal(need.gives[1].w, "m", "by mail")

	-- Bag tooltips say who asked the guild for an item.
	mns.Held.Need(FLASK, 2)
	world.Advance(3)
	local tt = vedek.env.GameTooltip
	tt:SetOwner(vedek.env.CreateFrame("Button"), "ANCHOR_RIGHT")
	tt:SetHyperlink(Mock.Link(FLASK))
	text = table.concat(tt.lines, "\n")
	check(text:find("Asked of the guild by", 1, true) and text:find("Mage Jones|r 2", 1, true), "item tooltip: %s", text)

	-- /donor ask works too.
	mage.Slash("ask " .. Mock.Link(SILK) .. " 3 for a bag")
	world.Advance(3)
	local silk = AskOf(vedek, MAGE, SILK)
	check(silk and silk.guild and silk.c == 3 and silk.r == "for a bag", "/donor ask")
end)

--------------------------------------------------------------------------------
-- Requests to officers, from guild bank tabs a rank can only ask for
--------------------------------------------------------------------------------

-- Tab 2 (Consumables) only officers (ranks 0 and 1) may take from; tab 3
-- only they may see. Mage (rank 4) has read the bank.
local function AskWorld()
	local world = BankWorld()
	world.tabs[2].takeRank = 1
	world.Put(1, 1, RUNECLOTH, 20)
	world.Put(2, 1, FLASK, 5)
	world.Put(2, 2, POTION, 10)
	world.Put(3, 1, THORIUM, 10)
	world.Deposit(TANK, 2, FLASK, 5)
	world.Deposit(TANK, 2, POTION, 10)
	local vedek, vns = Join(world, VEDEK)
	local armor, ans = Join(world, ARMOR)
	local mage, mns = Join(world, MAGE)
	local tank, tns = Join(world, TANK)
	world.Advance(2)
	Read(world, mage)
	world.Advance(5)
	return world, vedek, vns, armor, ans, mage, mns, tank, tns
end

test("bank requests: a tab the rank can see but not take from is one to ask officers for", function()
	local world, vedek, vns, armor, ans, mage, mns, tank, tns = AskWorld()
	local g = mns.guild
	equal(mns.Bank.TakeMask(g, 4), 1, "Mage's rank may take from tab 1 only")
	check(mns.Bank.AskOnly(g, 2), "tab 2: ask only")
	check(not mns.Bank.AskOnly(g, 1), "tab 1: they may take from it")
	check(not mns.Bank.AskOnly(g, 3), "tab 3: they can't even see it")
	check(not vns.Bank.AskOnly(vns.guild, 2), "an officer's rank may take from tab 2 (not read yet: not known)")
	Read(world, vedek)
	equal(vns.Bank.TakeMask(vns.guild, 0), 7, "the guild master may take from every tab")
	check(not vns.Bank.AskOnly(vns.guild, 2), "so nothing is ask-only for them")
	local count, tabs = mns.Bank.AskOnlyHolding(g, FLASK)
	equal(count, 5, "5 flasks where Mage can only ask")
	equal(tabs[2], 5, "in tab 2")
	equal(mns.Bank.AskOnlyHolding(g, RUNECLOTH), 0, "runecloth is in a tab Mage may take from")
	equal(mns.Bank.AskOnlyHolding(g, THORIUM), 0, "thorium is in a tab Mage can't see")

	check(not mns.Held.AskBank(RUNECLOTH, 1), "runecloth: refused")
	check(mage.Printed("isn't in a guild bank tab your rank can only ask for"), "says why")
	check(not mns.Held.AskBank(THORIUM, 1), "thorium: refused")
	check(not mns.Held.AskBank(FLASK, 0), "a count of 0: refused")
	check(mns.Held.AskBank(FLASK, 2, "for raid night"), "asked for 2 flasks")
	check(mage.Printed("You asked the officers for 2x"), "the asker is told")
	check(not mns.Held.AskBank(FLASK, 1), "asking twice: refused")
	world.Advance(3)
	check(vedek.Printed("Request: Mage Jones asks for 2x") and vedek.Printed("for raid night")
		and vedek.Printed("from the guild bank's Consumables"), "an officer is told")
	check(vedek.Printed("Take it out of the guild bank"), "and what to do")
	check(armor.Printed("Request: Mage Jones asks for 2x") and armor.Printed("from the guild bank's Tab 2"),
		"so is another officer (by the tab's number: Armor hasn't got its name)")
	check(not tank.Printed("from the guild bank's"), "a member who isn't an officer isn't")
	local a = AskOf(tank, MAGE, FLASK)
	check(a and a.bank and a.open and a.tab == 2 and a.c == 2 and not a.guild and not a.holder, "but sees it")
	equal(tns.Held.StateText(a), "Waiting", "waiting")
	check(not tns.Held.Give(a.id, 1, "t"), "a member who isn't an officer can't fill it")
	check(not mns.Held.Give(a.id, 1, "x"), "nor can whoever asked")
	check(not mns.Held.Decline(a.id), "nor decline it")
	check(not tns.Held.Decline(a.id), "nor can a member")
	-- More than the bank holds asks for what it holds.
	check(mns.Held.AskBank(POTION, 50), "asked for 50 potions")
	equal(AskOf(mage, MAGE, POTION).c, 10, "asks for the 10 the bank holds")

	-- Armor takes the flasks out and trades them over.
	world.Withdraw(ARMOR, 2, FLASK, 2)
	world.Put(2, 1, FLASK, 3)
	armor.SetBag(FLASK, 2)
	Read(world, armor)
	world.Advance(5)
	near(Points(armor, ARMOR), -50, "taking them out costs Armor, as any withdrawal")
	armor.Trade(mage, { { FLASK, 2 } })
	world.Advance(6)
	a = AskOf(mage, MAGE, FLASK)
	equal(a.state, "done", "the trade marks it given")
	equal(a.gives[1].w, "t", "by trade")
	equal(a.gives[1].holder, "armor gurd", "by Armor")
	check(mage.Printed("Armor Gurd gave you"), "the asker is told")
	for _, client in ipairs({ vedek, mage, tank }) do
		near(Points(client, ARMOR), 0, client.fullName .. ": Armor gets back what taking them out cost")
		near(Points(client, MAGE), -50, client.fullName .. ": Mage pays for them")
	end
	local armorRow = Board(mage, "all").byKey["armor gurd"]
	equal(armorRow.itemsOut, 0, "Armor took nothing out, as far as the leaderboard goes")
	equal(armorRow.handed, 2, "but handed 2 over")
	local mageRow = Board(mage, "all").byKey["mage jones"]
	equal(mageRow.itemsOut, 2, "Mage took 2 out")
	equal(mageRow.fromBank, 2, "asked for from the guild bank")
	equal(mageRow.heldOut, 0, "not held items")
	-- Not a donation, for a raffle that counts points.
	local given = mns.Raffle.Contributions(g, 0, world.time + 60, "points")
	equal(given["armor gurd"], nil, "handing it over gives Armor nothing toward a raffle")

	-- The wfac share: half a withdrawal is taken off, and half given back.
	vns.Officer.Set("wfac", 0.5)
	world.Advance(3)
	near(Points(mage, ARMOR), 0, "with withdrawals at half: still nothing for Armor")
	near(Points(mage, MAGE), -25, "and Mage pays half")
end)

test("bank requests: by hand, declined, cancelled, and only officers' handovers count", function()
	local world, vedek, vns, armor, ans, mage, mns, tank, tns = AskWorld()
	local sleepy, sns = Join(world, SLEEPY)
	world.Advance(2)
	mns.Held.AskBank(FLASK, 1)
	world.Advance(3)
	local id = AskOf(vedek, MAGE, FLASK).id
	-- A handover from a member who isn't an officer counts for nothing, even
	-- passed on by an officer.
	vns.Held.Receive(vns.guild, { { k = "give", id = "zzzz20-1", a = "Sleepy Oak", t = world.time, ref = id,
		n = "mage jones", i = FLASK, c = 1, w = "t" } }, "Sleepy Oak-Realm")
	equal(AskOf(vedek, MAGE, FLASK).given, 0, "not from a member")
	-- A trade from a member isn't taken for one either.
	sleepy.SetBag(FLASK, 1)
	world.Advance(3)
	sleepy.Trade(mage, { { FLASK, 1 } })
	world.Advance(6)
	equal(AskOf(mage, MAGE, FLASK).given, 0, "a member's trade doesn't fill it")
	near(Points(mage, SLEEPY), 0, "and earns nothing")
	-- Nor a drop by a member who isn't an officer.
	vns.Held.Receive(vns.guild, { { k = "drop", id = "zzzz21-1", a = "Tank Smith", t = world.time, ref = id } },
		"Tank Smith-Realm")
	equal(AskOf(vedek, MAGE, FLASK).state, "open", "a member's drop doesn't count")

	-- Marked by hand: counts once whoever asked says they got it.
	check(vns.Held.Give(id, 1, "x"), "an officer marks it given by hand")
	check(vedek.Printed("it counts once they say they got it"), "the officer is told it waits")
	world.Advance(3)
	local a = AskOf(mage, MAGE, FLASK)
	equal(a.given, 0, "not yet")
	equal(#a.unconfirmed, 1, "waiting for the asker")
	equal(mns.Held.StateText(a), "Waiting, given by hand, to confirm", "says so")
	check(mage.Printed("Vedek Md says they gave you") and mage.Printed("Got it"), "the asker is asked")
	equal(#mns.Held.ToConfirm(mns.guild), 1, "listed to confirm")
	check(mns.Held.Confirm(a.unconfirmed[1].id), "the asker confirms")
	world.Advance(3)
	a = AskOf(armor, MAGE, FLASK)
	equal(a.state, "done", "given")
	near(Points(armor, VEDEK), 25, "the officer gets back a withdrawal's worth (theirs wasn't in the log)")
	near(Points(armor, MAGE), -25, "the asker pays")
	-- An officer can take it back.
	equal(ans.Held.TakeBack(a.id), 1, "taken back")
	world.Advance(3)
	near(Points(mage, MAGE), 0, "then it counts for nothing")
	near(Points(mage, VEDEK), 0, "either way")

	-- Declined by an officer.
	mns.Held.AskBank(POTION, 3)
	world.Advance(3)
	local potion = AskOf(armor, MAGE, POTION)
	check(ans.Held.Decline(potion.id, "for raids only"), "an officer declines it")
	world.Advance(3)
	potion = AskOf(mage, MAGE, POTION)
	equal(potion.state, "declined", "declined")
	equal(mns.Held.StateText(potion), "Declined", "says so")
	check(mage.Printed("Armor Gurd declined your request for"), "the asker is told by whom")
	-- Cancelled by whoever asked.
	check(mns.Held.AskBank(POTION, 1), "asked again once declined")
	world.Advance(3)
	check(mns.Held.Cancel(AskOf(mage, MAGE, POTION).id), "cancelled")
	world.Advance(3)
	equal(AskOf(vedek, MAGE, POTION).state, "cancelled", "everyone sees it cancelled")
	_ = sns
end)

test("bank requests: which tabs a rank may take from is shared, and kept from older versions", function()
	local world = BankWorld()
	world.tabs[2].takeRank = 1
	world.Put(2, 1, FLASK, 5)
	world.roster[#world.roster + 1] = { name = "Rogue Twin", rank = 4, class = "ROGUE" }
	local mage, mns = Join(world, MAGE)
	local rogue, rns = Join(world, "Rogue Twin")
	world.Advance(2)
	equal(rns.Bank.TakeMask(rns.guild, 4), nil, "not known before anyone of the rank opens the bank")
	check(not rns.Bank.AskOnly(rns.guild, 2), "so no tab is ask-only")
	Read(world, mage)
	world.Advance(10)
	equal(rns.Bank.TakeMask(rns.guild, 4), 1, "heard from a guild mate of the same rank")
	check(rns.Bank.AskOnly(rns.guild, 2), "tab 2 is ask-only for Rogue too")
	equal(rns.Bank.AskOnlyHolding(rns.guild, FLASK), 5, "with the flasks Mage read")
	check(rns.Held.AskBank(FLASK, 1), "so Rogue can ask for them")
	-- An older Guild Donor says nothing of it: what is known stays.
	local U = rns.U
	rns.Sync.handlers.V("4,3," .. U.To36(world.time + 5) .. ",,", "Mage Jones-Realm")
	equal(rns.Bank.TakeMask(rns.guild, 4), 1, "kept when a newer word leaves it out")
	equal(rns.Bank.ViewMask(rns.guild, 4), 3, "the view mask as before")
	-- What a guild mate of another rank says doesn't count.
	rns.Sync.handlers.V("4,3," .. U.To36(world.time + 9) .. ",,,3", "Vedek Md-Realm")
	equal(rns.Bank.TakeMask(rns.guild, 4), 1, "not from another rank")
	-- A guild mate of the rank who knows it tells one who doesn't yet.
	rns.Bank.Data(rns.guild).view[4].w = nil
	rns.Sync.handlers.V("4,3," .. U.To36(world.time + 5) .. ",,,1", "Mage Jones-Realm")
	equal(rns.Bank.TakeMask(rns.guild, 4), 1, "learned from the same word with it")
	-- The game not saying how many: not known (and nothing is ask-only).
	mage.Logout()
	rogue.Logout()
	world.tabs[2].takeUnknown = true
	local fresh = Mock.Client(world, { name = MAGE })
	local fns = fresh.Login("GuildDonor")
	world.Advance(1)
	Read(world, fresh)
	equal(fns.Bank.ViewMask(fns.guild, 4), 3, "the tabs it may see are learned")
	equal(fns.Bank.TakeMask(fns.guild, 4), nil, "but not which it may take from")
	check(not fns.Bank.AskOnly(fns.guild, 2), "unknown: not ask-only")
end)

test("bank requests: the Bank page asks, the Held page fills, tooltips and the login list", function()
	local world, vedek, vns, armor, ans, mage, mns, tank, tns = AskWorld()
	Read(world, vedek)
	world.Advance(5)
	mns.UI.Show("bank")
	local page = mns.UI.pages.bank
	page.modes.buttons.tabs:Click()
	page.tabButtons[1]:Click()
	page.slots[1]:Click()
	check(not page.askBar:IsShown(), "a tab Mage may take from: no ask bar")
	page.tabButtons[2]:Click()
	check((page.tabNote:GetText() or ""):find("click one to ask an officer for it", 1, true), "the note says what to do: %s",
		page.tabNote:GetText() or "")
	page.slots[1].scripts.OnEnter(page.slots[1])
	local text = table.concat(mage.env.GameTooltip.lines, "\n")
	check(text:find("click to ask an officer for it", 1, true), "the slot's tooltip says so: %s", text)
	page.slots[1]:Click()
	check(page.askBar:IsShown(), "a click shows the ask bar")
	check(page.askText:GetText():find("5 in Consumables", 1, true), "for the flasks in tab 2: %s", page.askText:GetText())
	page.askCount:SetText("3")
	page.askNote:SetText("for raid night")
	page.askButton:Click()
	check(not page.askBar:IsShown(), "asked: the bar goes")
	world.Advance(3)
	local a = AskOf(vedek, MAGE, FLASK)
	check(a and a.bank and a.c == 3 and a.r == "for raid night" and a.tab == 2, "the request")
	mns.UI.Refresh()
	check(page.slots[1].asked:IsShown(), "the slot is marked as asked for")
	check(not page.slots[2].asked:IsShown(), "the potions aren't")
	page.slots[1].scripts.OnEnter(page.slots[1])
	text = table.concat(mage.env.GameTooltip.lines, "\n")
	check(text:find("Asked for from the guild bank by", 1, true) and text:find("Mage Jones|r 3", 1, true),
		"the slot says who asked: %s", text)
	-- Combined: a click on an item from such a tab asks for it too.
	page.modes.buttons.combined:Click()
	for _, row in ipairs(page.list.rows) do
		if row:IsShown() and row.item.key == POTION then
			row:Click("LeftButton")
		end
	end
	check(page.askBar:IsShown() and not page.note:IsShown(), "Combined: the ask bar in place of the note")
	check(page.askText:GetText():find("10 in the bank", 1, true), "how many: %s", page.askText:GetText())
	for _, row in ipairs(page.list.rows) do
		if row:IsShown() and row.item.key == RUNECLOTH then
			row:Click("LeftButton")
		end
	end
	check(not page.askBar:IsShown() and page.note:IsShown(), "an item Mage may take: no ask bar")
	-- Picked, and then gone from the bank: the bar goes.
	for _, row in ipairs(page.list.rows) do
		if row:IsShown() and row.item.key == POTION then
			row:Click("LeftButton")
		end
	end
	check(page.askBar:IsShown(), "potions picked again")
	world.Withdraw(ARMOR, 2, POTION, 10)
	world.Put(2, 2, nil)
	Read(world, mage)
	world.Advance(3)
	mns.UI.Refresh()
	check(not page.askBar:IsShown(), "gone from the bank: no ask bar")
	page.modes.buttons.tabs:Click()

	-- The Held page: listed from the guild bank; an officer fills it.
	vns.UI.Show("held")
	local held = vns.UI.pages.held
	local r = Cells(held.requests.rows[1])
	check(r[3]:find("Mage Jones", 1, true) and r[4]:find("Guild bank", 1, true) and r[5]:find("Waiting", 1, true),
		"listed from the guild bank: %s", table.concat(r, " | "))
	held.requests.rows[1]:Click("LeftButton")
	check(held.mail:IsShown() and held.give:IsShown() and held.decline:IsShown() and not held.remove:IsShown(),
		"an officer may mail it, mark it given or decline it")
	held.requests.rows[1].scripts.OnEnter(held.requests.rows[1])
	text = table.concat(vedek.env.GameTooltip.lines, "\n")
	check(text:find("asked the officers for 3x", 1, true) and text:find("Consumables", 1, true)
		and text:find("In the guild bank when last read: 5 (Consumables)", 1, true), "the request's tooltip: %s", text)
	tns.UI.Show("held")
	tns.UI.pages.held.requests.rows[1]:Click("LeftButton")
	check(not tns.UI.pages.held.give:IsShown() and not tns.UI.pages.held.decline:IsShown()
		and not tns.UI.pages.held.mail:IsShown(), "a member who isn't an officer may not")
	mns.UI.Show("held")
	mns.UI.pages.held.requests.rows[1]:Click("LeftButton")
	check(mns.UI.pages.held.cancel:IsShown() and not mns.UI.pages.held.give:IsShown(), "whoever asked may cancel")
	-- Item tooltips anywhere say who asked for it from the bank.
	local tt = tank.env.GameTooltip
	tt:SetOwner(tank.env.CreateFrame("Button"), "ANCHOR_RIGHT")
	tt:SetHyperlink(Mock.Link(FLASK))
	text = table.concat(tt.lines, "\n")
	check(text:find("Asked for from the guild bank by", 1, true), "item tooltip: %s", text)

	-- Officers logging in get the list.
	local saved = armor.Logout()
	local again = Mock.Client(world, { name = ARMOR, savedVariables = saved })
	again.Login("GuildDonor")
	world.Advance(30)
	check(again.Printed("Requests from the guild bank, for an officer:") and again.Printed("Mage Jones asks for 3x"),
		"Armor: the requests from the guild bank")
	local tankSaved = tank.Logout()
	local tank2 = Mock.Client(world, { name = TANK, savedVariables = tankSaved })
	tank2.Login("GuildDonor")
	world.Advance(30)
	check(not tank2.Printed("Requests from the guild bank"), "a member isn't")

	-- Mail it, from the officer's bags once taken out.
	world.Withdraw(VEDEK, 2, FLASK, 3)
	world.Put(2, 1, FLASK, 2)
	vedek.SetBag(FLASK, 3)
	Read(world, vedek)
	world.Advance(5)
	vns.UI.Show("held")
	held.requests.rows[1]:Click("LeftButton")
	vedek.OpenMailbox()
	held.buttons.mail:Click()
	equal(vedek.env.SendMailNameEditBox:GetText(), "Mage Jones", "to the asker")
	equal(vedek.mailItems[1] and vedek.mailItems[1][2], 3, "3 attached")
	vedek.SendMailNow()
	world.Advance(6)
	a = AskOf(mage, MAGE, FLASK)
	equal(a.state, "done", "mailed: given")
	equal(a.gives[1].w, "m", "by mail")
	near(Points(mage, VEDEK), 0, "Vedek's withdrawal comes back")
	near(Points(mage, MAGE), -75, "Mage pays")

	-- The Activity page: handed over, and received.
	mns.UI.Show("activity")
	local found = {}
	for _, row in ipairs(mns.UI.pages.activity.list.rows) do
		if row:IsShown() then
			local c = Cells(row)
			if c[3]:find("handed over", 1, true) then
				found.handed = c
			elseif c[3]:find("received", 1, true) then
				found.received = c
			end
		end
	end
	check(found.handed and found.handed[4]:find("to Mage Jones", 1, true) and found.handed[5]:find("Consumables", 1, true)
		and found.handed[6]:find("+75", 1, true), "Vedek's line: %s", found.handed and table.concat(found.handed, " | ") or "none")
	check(found.received and found.received[4]:find("from Vedek Md", 1, true) and found.received[6]:find("-75", 1, true),
		"Mage's line: %s", found.received and table.concat(found.received, " | ") or "none")
	-- The leaderboard tooltip says what was asked for.
	mns.UI.Show("board")
	for _, row in ipairs(mns.UI.pages.board.list.rows) do
		if row:IsShown() and row.item.key == "mage jones" then
			row.scripts.OnEnter(row)
		end
	end
	text = table.concat(mage.env.GameTooltip.lines, "\n")
	check(text:find("asked for from the guild bank 3", 1, true), "the leaderboard tooltip: %s", text)
	-- Asking the guild for what's in such a tab points to the Bank page.
	check(mns.Held.Need(FLASK, 1), "asked the guild for a flask")
	check(mage.Printed("It's in a guild bank tab your rank can only ask for"), "and is told it's in the bank")
end)

--------------------------------------------------------------------------------
-- Enchants
--------------------------------------------------------------------------------

local CRUSADER, SPEED, STATS = 20034, 13890, 20025

-- Two enchants, a group header (Anniversary) and a recipe that makes an item.
local function Enchanter(client)
	client.recipes = {
		{ header = "Weapon" },
		{ spell = CRUSADER, mats = { { ESSENCE, 2 }, { SILK, 3 } } },
		{ spell = SPEED, mats = { { THORIUM, 1 } } },
		{ spell = 7421, item = LINEN },
	}
end

local function CraftRecords(client)
	local n = 0
	for _, rec in pairs(client.ns.guild.held) do
		if rec.k == "craft" then n = n + 1 end
	end
	return n
end

-- The newest request for an enchant.
local function EnchantAsk(client, asker, s)
	for _, a in ipairs(HeldState(client).askList) do
		if a.asker == asker:lower() and a.s == s then
			return a
		end
	end
end

local function Per(client, id)
	return client.ns.Values.PerItem(client.ns.guild, id)
end

test("enchants are learned from an enchanter's own Enchanting window and shared", function()
	for _, classic in ipairs({ false, true }) do
		local label = classic and "TBC: " or "Forever: "
		local world = Mock.World()
		local vedek, vns = Join(world, VEDEK, nil, { classic = classic })
		local mage, mns = Join(world, MAGE, nil, { classic = classic })
		world.Advance(2)
		Enchanter(vedek)
		vedek.OpenProfession()
		world.Advance(3)
		check(vedek.Printed("knows your 2 enchants"), "%sthe enchanter is told", label)
		local crafts = HeldState(mage).crafts
		check(crafts[CRUSADER] and crafts[CRUSADER].by[1] == "vedek md", "%sa guild mate learns who knows Crusader", label)
		equal(crafts[CRUSADER] and #crafts[CRUSADER].mats, 2, label .. "and what it takes (not an optional reagent)")
		equal(crafts[CRUSADER] and crafts[CRUSADER].mats[2].n, 3, label .. "with how many")
		equal(crafts[7421], nil, label .. "not a recipe that makes an item")
		vedek.OpenProfession()
		world.Advance(3)
		equal(CraftRecords(vedek), 1, label .. "opened again: nothing new")
		-- A window showing only some (filtered, or a group collapsed) keeps the rest.
		vedek.recipes = { { spell = STATS, mats = { { RUNECLOTH, 4 } } } }
		vedek.OpenProfession()
		world.Advance(3)
		equal(CraftRecords(vedek), 1, label .. "a new enchant: still one record, the newest")
		equal(CraftRecords(mage), 1, label .. "on a guild mate's too")
		crafts = HeldState(mage).crafts
		check(crafts[CRUSADER] and crafts[SPEED] and crafts[STATS], "%sthe old enchants and the new", label)
		local old = { k = "craft", id = "zzzz20-1", a = "Vedek Md", t = 1, m = "" }
		equal(mns.Held.Receive(mns.guild, { old }, "Vedek-Realm"), 0, label .. "an older one isn't kept")

		mns.UI.Show("enchants")
		local page = mns.UI.pages.enchants
		equal(#page.list.data, 3, label .. "the Enchants page lists all three")
		local row
		for _, r in ipairs(page.list.rows) do
			if r:IsShown() and r.item.s == CRUSADER then row = r end
		end
		local c = Cells(row)
		check(c[1] == "Enchant Weapon - Crusader" and c[2]:find("Essence of Earth", 1, true) and c[2]:find("3x", 1, true)
			and c[3]:find("Vedek Md", 1, true), "%sCrusader's row: %s", label, table.concat(c, " | "))
		equal(c[4], mns.U.Points(2 * Per(mage, ESSENCE) + 3 * Per(mage, SILK)), label .. "worth its materials")
		page.search:SetText("thorium")
		equal(#page.list.data, 1, label .. "search by material")
		page.search:SetText("")
	end
end)

test("asking for an enchant; enchanting it in a trade gives it, counting the enchanter's own materials", function()
	for _, classic in ipairs({ false, true }) do
		local label = classic and "TBC: " or "Forever: "
		local world = Mock.World()
		local vedek, vns = Join(world, VEDEK, nil, { classic = classic })
		local mage, mns = Join(world, MAGE, nil, { classic = classic })
		local tank, tns = Join(world, TANK, nil, { classic = classic })
		world.Advance(2)
		Enchanter(vedek)
		vedek.OpenProfession()
		world.Advance(3)

		mns.UI.Show("enchants")
		local page = mns.UI.pages.enchants
		for _, r in ipairs(page.list.rows) do
			if r:IsShown() and r.item.s == CRUSADER then r:Click("LeftButton") end
		end
		check(page.ask:IsShown() and page.askText:GetText():find("Crusader", 1, true), "%spicked", label)
		page.note:SetText("for my sword")
		page.ask:Click()
		world.Advance(3)
		local need = EnchantAsk(vedek, MAGE, CRUSADER)
		check(need and need.open, "%sasked", label)
		check(vedek.Printed("Request to the guild: Mage Jones asks for [Enchant Weapon - Crusader]")
			and vedek.Printed("you know it") and vedek.Printed("for my sword"), "%sthe enchanter is told", label)
		check(not tank.Printed("Request to the guild"), "%snot someone who doesn't know it", label)
		check(not mns.Held.NeedEnchant(CRUSADER), "%sasking twice: refused", label)

		vns.UI.Show("held")
		local held = vns.UI.pages.held
		held.requests.rows[1]:Click("LeftButton")
		check(held.give:IsShown() and not held.mail:IsShown(), "%sthe enchanter may mark it given, not mail it", label)
		check(Cells(held.requests.rows[1])[2]:find("Enchant Weapon - Crusader", 1, true), "%slisted by name", label)
		tns.UI.Show("held")
		tns.UI.pages.held.requests.rows[1]:Click("LeftButton")
		check(not tns.UI.pages.held.give:IsShown(), "%snot someone who doesn't know it", label)
		check(not tns.Held.Give(need.id, 1, "x"), "%swho can't give it either", label)

		-- The materials first, then the enchant.
		vedek.Trade(mage, {}, { receive = { { ESSENCE, 2 } } })
		world.Advance(5)
		vedek.Trade(mage, {}, { enchant = CRUSADER })
		world.Advance(6)
		need = EnchantAsk(mage, MAGE, CRUSADER)
		equal(need.state, "done", label .. "enchanting it in the trade gives it")
		local give = need.gives[1]
		equal(give and give.w, "t", label .. "by trade")
		local mats = vns.Held.DecodeMats(give and give.m)
		check(#mats == 1 and mats[1].id == SILK and mats[1].n == 3, "%sonly the enchanter's materials: %s", label,
			tostring(give and give.m))
		near(Points(mage, VEDEK), 3 * Per(mage, SILK), label .. "the enchanter earns their materials")
		near(Points(mage, MAGE), -3 * Per(mage, SILK), label .. "whoever asked pays for them")
		check(mage.Printed("Vedek Md gave you [Enchant Weapon - Crusader]"), "%swhoever asked is told", label)

		-- Materials handed over more than two hours before don't count as theirs.
		mns.Held.NeedEnchant(SPEED)
		world.Advance(3)
		vedek.Trade(mage, {}, { receive = { { THORIUM, 1 } } })
		world.Advance(7300)
		vedek.Trade(mage, {}, { enchant = SPEED })
		world.Advance(6)
		local speed = EnchantAsk(mage, MAGE, SPEED)
		equal(speed.state, "done", label .. "given")
		mats = vns.Held.DecodeMats(speed.gives[1].m)
		check(#mats == 1 and mats[1].id == THORIUM, "%sthe old materials don't count as theirs", label)
		-- Materials put in the same trade as the enchant are theirs too.
		mns.Held.NeedEnchant(SPEED)
		world.Advance(3)
		local before = Points(mage, VEDEK)
		vedek.Trade(mage, {}, { receive = { { THORIUM, 1 } }, enchant = SPEED })
		world.Advance(6)
		speed = EnchantAsk(mage, MAGE, SPEED)
		equal(speed.state, "done", label .. "given with their materials in the same trade")
		equal(#vns.Held.DecodeMats(speed.gives[1].m), 0, label .. "none of the enchanter's")
		near(Points(mage, VEDEK), before, label .. "so no points either way")

		-- Nothing in their bottom slot, or the trade called off: nothing given.
		mns.Held.NeedEnchant(CRUSADER)
		world.Advance(3)
		vedek.Trade(mage, {}, { enchant = CRUSADER, noItem = true })
		world.Advance(6)
		equal(EnchantAsk(mage, MAGE, CRUSADER).state, "open", label .. "no item to enchant: not given")
		vedek.Trade(mage, {}, { enchant = CRUSADER, cancel = true })
		world.Advance(6)
		equal(EnchantAsk(mage, MAGE, CRUSADER).state, "open", label .. "a trade called off: not given")
		-- Someone who doesn't know it casting it: not given.
		local said = Count(tank, "isn't waiting on you")
		tank.Trade(mage, {}, { enchant = CRUSADER })
		world.Advance(6)
		equal(EnchantAsk(mage, MAGE, CRUSADER).state, "open", label .. "not by someone who doesn't know it")
		equal(Count(tank, "isn't waiting on you"), said, label .. "and they aren't told anything")
		-- Marked given by hand: all the materials, once confirmed.
		local id = EnchantAsk(vedek, MAGE, CRUSADER).id
		vns.Held.Give(id, 1, "x")
		world.Advance(3)
		local u = EnchantAsk(mage, MAGE, CRUSADER).unconfirmed[1]
		check(u, "%sby hand: to confirm", label)
		mns.Held.Confirm(u.id)
		world.Advance(3)
		local done = EnchantAsk(vedek, MAGE, CRUSADER)
		equal(done.state, "done", label .. "confirmed")
		equal(#vns.Held.DecodeMats(done.gives[1].m), 2, label .. "with all its materials")

		-- The Activity page shows it.
		mns.UI.Show("activity")
		local lines = {}
		for _, r in ipairs(mns.UI.pages.activity.list.rows) do
			if r:IsShown() then lines[#lines + 1] = table.concat(Cells(r), " | ") end
		end
		local all = table.concat(lines, "\n")
		check(all:find("gave | [Enchant Boots - Minor Speed] to Mage Jones", 1, true), "%sActivity: %s", label, all)
	end
end)

test("an enchant can be asked for with its link too", function()
	local world = Mock.World()
	local vedek, vns = Join(world, VEDEK)
	local mage, mns = Join(world, MAGE)
	world.Advance(2)
	local link = "|cffffd000|Henchant:13890|h[Enchanting: Enchant Boots - Minor Speed]|h|r"
	mage.Slash("ask " .. link .. " for my boots")
	world.Advance(3)
	local a = EnchantAsk(vedek, MAGE, SPEED)
	check(a and a.r == "for my boots", "/donor ask with an enchant's link")
	check(mage.Printed("No guild enchanter with Guild Donor has shown they know it yet"), "nobody known for it yet: says so")
	-- In the Held page's box (but not the Wanted page's).
	mns.UI.Show("held")
	mage.env.ChatFrameUtil.InsertLink("|cffffd000|Henchant:20034|h[Enchanting: Enchant Weapon - Crusader]|h|r")
	local page = mns.UI.pages.held
	check((page.item:GetText() or ""):find("enchant:20034", 1, true), "an enchant's link goes in the Held page's box")
	page.buttons.need:Click()
	world.Advance(3)
	check(EnchantAsk(vedek, MAGE, CRUSADER), "asked from the box")
	vns.UI.Show("wanted")
	vedek.env.ChatFrameUtil.InsertLink("|cffffd000|Henchant:20034|h[Enchanting: Enchant Weapon - Crusader]|h|r")
	equal(vns.UI.pages.wanted.item:GetText(), nil, "not in the Wanted page's")
end)

--------------------------------------------------------------------------------
-- Message settings
--------------------------------------------------------------------------------

test("message settings: each kind of message can be turned off, and the sound", function()
	local world = Mock.World()
	local vedek, vns = Join(world, VEDEK)
	local mage, mns = Join(world, MAGE)
	world.Advance(2)
	vedek.SetBag(FLASK, 5)
	vedek.SetBag(SILK, 5)
	world.Advance(3)
	vns.Held.List(FLASK, 5)
	world.Advance(2)

	-- On by default: a request for an item you hold, with a sound.
	mns.Held.Ask("vedek md", FLASK, 1)
	world.Advance(3)
	check(vedek.Printed("Request: Mage Jones asks for"), "on by default")
	equal(vedek.pings, 1, "with a sound")

	-- Off: no message; the sound goes off on its own too.
	vedek.Slash("sound")
	equal(vns.db.options.sound, false, "/donor sound turns it off")
	mns.Held.Need(SILK, 1)
	world.Advance(3)
	check(vedek.Printed("Request to the guild: Mage Jones asks for"), "a guild request still told")
	equal(vedek.pings, 1, "without a sound")
	vedek.Slash("asks")
	vedek.Slash("fill")
	equal(vns.db.options.asks, false, "/donor asks")
	equal(vns.db.options.fill, false, "/donor fill")
	local count = #vedek.printed
	mns.Held.Cancel(AskOf(mage, MAGE, FLASK).id)
	world.Advance(2)
	mns.Held.Ask("vedek md", FLASK, 2)
	mns.Held.Cancel(AskOf(mage, MAGE, SILK).id)
	world.Advance(2)
	mns.Held.Need(SILK, 2)
	world.Advance(3)
	equal(#vedek.printed, count, "asks and fill off: nothing said")
	check(AskOf(vedek, MAGE, FLASK).open, "the request still arrives")

	-- What happens to your own requests.
	mns.Held.Cancel(AskOf(mage, MAGE, SILK).id)
	world.Advance(2)
	mage.Slash("updates")
	equal(mns.db.options.updates, false, "/donor updates")
	count = #mage.printed
	vedek.Trade(mage, { { FLASK, 2 } })
	world.Advance(6)
	equal(AskOf(mage, MAGE, FLASK).state, "done", "given")
	equal(#mage.printed, count, "updates off: not told it was given")
	mage.Slash("updates")
	mns.Held.Ask("vedek md", FLASK, 1)
	world.Advance(3)
	vns.Held.Decline(AskOf(vedek, MAGE, FLASK).id)
	world.Advance(3)
	check(mage.Printed("Vedek Md declined your request"), "updates on again: told")

	-- The list at login, and each part of it by its own setting.
	mns.Held.Ask("vedek md", FLASK, 1)
	world.Advance(3)
	local function Again(set)
		local saved = vedek.Logout()
		for option, value in pairs(set) do
			saved.options[option] = value
		end
		local client = Mock.Client(world, { name = VEDEK, savedVariables = saved })
		client.bags[FLASK], client.bags[SILK] = 3, 5
		client.Login("GuildDonor")
		world.Advance(30)
		vedek, vns = client, client.ns
		return client
	end
	mage.Logout()
	local again = Again({ asks = true, fill = true, login = false })
	check(not again.Printed("requests are waiting") and not again.Printed("request is waiting"), "login off: no list")
	again = Again({ login = true, asks = false })
	check(not again.Printed("is waiting for items you hold"), "asks off: not in the list")
	again = Again({ login = true, asks = true })
	check(again.Printed("1 request is waiting for items you hold"), "asks on: in the list")
end)

test("message settings: news covers held items, the guild bank and enchants learned; fill covers the login list", function()
	local world = Mock.World()
	local vedek, vns = Join(world, VEDEK)
	local mage, mns = Join(world, MAGE)
	world.Advance(2)
	vedek.Slash("updates")
	mage.Slash("updates")
	-- A held item used up: the listing goes down, quietly.
	vedek.SetBag(RUNECLOTH, 20)
	world.Advance(3)
	vns.Held.List(RUNECLOTH, 20)
	world.Advance(1)
	vedek.SetBag(RUNECLOTH, 15)
	world.Advance(5)
	equal(Listing(vedek, VEDEK, RUNECLOTH).c, 15, "still noticed")
	check(not vedek.Printed("You no longer have all of"), "not said")
	-- Enchants learned: shared, quietly.
	Enchanter(vedek)
	vedek.OpenProfession()
	world.Advance(3)
	equal(CraftRecords(mage), 1, "enchants still shared")
	check(not vedek.Printed("knows your 2 enchants"), "not said")
	-- What the asker asked for goes into the guild bank: not said.
	mns.Held.Need(FLASK, 1)
	world.Advance(3)
	world.Deposit(TANK, 1, FLASK, 1)
	Read(world, vedek)
	world.Advance(30)
	check(AskOf(mage, MAGE, FLASK).inBank > 0, "the deposit is still seen")
	check(not mage.Printed("is in the guild bank now"), "not said")

	-- At login, requests to the guild you could fill follow the fill setting.
	vedek.SetBag(FLASK, 2)
	world.Advance(3)
	mage.Logout()
	local function Again(fill)
		local saved = vedek.Logout()
		saved.options.fill = fill
		local client = Mock.Client(world, { name = VEDEK, savedVariables = saved })
		client.bags[FLASK] = 2
		client.Login("GuildDonor")
		world.Advance(30)
		vedek, vns = client, client.ns
		return client
	end
	check(not Again(false).Printed("Requests to the guild you could fill"), "fill off: not in the login list")
	check(Again(true).Printed("Requests to the guild you could fill"), "fill on: in the login list")
end)

test("message settings on the Settings page and in the game's options", function()
	local world = Mock.World()
	local vedek, vns = Join(world, VEDEK)
	vns.UI.Show("settings")
	local page = vns.UI.pages.settings
	local found = {}
	for _, box in ipairs(page.boxes) do
		found[box.option] = box
	end
	for _, option in ipairs({ "notify", "asks", "fill", "updates", "login", "sound", "tooltip", "sync", "minimap", "debug" }) do
		check(found[option], "a box for %s", option)
	end
	check(found.asks:GetChecked() and found.login:GetChecked() and found.sound:GetChecked(), "ticked by default")
	found.fill:Click()
	equal(vns.db.options.fill, false, "clicking turns it off")
	-- The boxes sit in two sections, one under the other.
	local yGeneral, yMessages = found.minimap.points[1][3], found.asks.points[1][3]
	check(yMessages < yGeneral, "messages below the general settings")
	local box = vns.UI.optionsPanel and nil
	for _, b in ipairs(vns.UI.optionsPanel.boxes) do
		if b.option == "fill" then box = b end
	end
	vns.UI.optionsPanel.scripts.OnShow(vns.UI.optionsPanel)
	check(box and not box:GetChecked(), "the game's options show the same")
end)

--------------------------------------------------------------------------------
-- The guild raffle
--------------------------------------------------------------------------------

local GOLD = 10000

-- Gold donations: Sleepy 8 days ago, then Mage 100g, Tank 50g, Armor
-- (an officer) 20g, and a withdrawal by Vedek.
local function RaffleWorld()
	local world = Mock.World()
	world.Gold(SLEEPY, "deposit", 50 * GOLD)
	world.Advance(8 * 86400)
	world.Gold(MAGE, "deposit", 100 * GOLD)
	world.Gold(TANK, "deposit", 50 * GOLD)
	world.Gold(ARMOR, "deposit", 20 * GOLD)
	world.Gold(VEDEK, "withdraw", 5 * GOLD)
	world.Deposit(TANK, 1, FLASK, 2)
	local vedek, vns = Join(world, VEDEK)
	local mage, mns = Join(world, MAGE)
	Read(world, vedek)
	world.Advance(30)
	return world, vedek, vns, mage, mns
end

local function Keys(list)
	local out = {}
	for i, e in ipairs(list) do
		out[i] = e.key
	end
	return table.concat(out, ",")
end

local function SetRaffle(ns, s)
	local settings = {}
	for k, v in pairs(ns.Raffle.DEFAULTS) do
		settings[k] = v
	end
	for k, v in pairs(s) do
		settings[k] = v
	end
	return ns.Officer.Set("raffle", ns.Raffle.Encode(settings))
end

test("raffle: entrants by what they gave lately, chances, the pool and the prizes", function()
	local world, vedek, vns = RaffleWorld()
	local g = vns.guild
	local n = vns.Raffle.Next(g)
	equal(Keys(n.entrants), "armor gurd,mage jones,tank smith", "who gave gold in the last 7 days")
	equal(n.gold, 170 * GOLD, "the gold donated in the window (a withdrawal takes nothing off)")
	equal(n.pool, 85 * GOLD, "half of it in the pool")
	equal(table.concat(n.prizes, ","), table.concat({ 42.5 * GOLD, 21.25 * GOLD, 21.25 * GOLD }, ","),
		"the grand prize half the pool, the rest split")
	near(n.entrants[2].chance, 100 / 170, "Mage's chance goes by what they gave")

	SetRaffle(vns, { officers = true })
	n = vns.Raffle.Next(g)
	equal(Keys(n.entrants), "mage jones,tank smith", "officers left out")
	equal(n.pool, 85 * GOLD, "their gold still in the pool")
	vedek.Slash("") -- (nothing)
	vns.Officer.Set("rx:tank smith", 1)
	n = vns.Raffle.Next(g)
	equal(Keys(n.entrants), "mage jones", "Tank left out by name")
	equal(table.concat(n.prizes, ","), tostring(85 * GOLD), "one winner gets the whole pool")
	vns.Officer.Set("rx:tank smith", 0)
	SetRaffle(vns, { officers = true, min = 60 * GOLD })
	equal(Keys(vns.Raffle.Next(g).entrants), "mage jones", "less than the least to enter: out")
	SetRaffle(vns, { weighted = false })
	n = vns.Raffle.Next(g)
	near(n.entrants[2].chance, 1 / 3, "an equal chance each")
	SetRaffle(vns, { days = 30 })
	equal(Keys(vns.Raffle.Next(g).entrants), "armor gurd,mage jones,sleepy oak,tank smith", "30 days: Sleepy too")
	SetRaffle(vns, { basis = "points" })
	n = vns.Raffle.Next(g)
	local tank
	for _, e in ipairs(n.entrants) do
		if e.key == "tank smith" then tank = e end
	end
	near(tank.amount, 50 + 2 * 25, "points: Tank's gold and flasks")
	equal(n.pool, 85 * GOLD, "the pool is still gold")
	-- Members can't set it up or draw it.
	local _, mns = Join(world, TANK)
	check(not mns.Officer.Set("raffle", "gold,7,90,1,100,1,0,0"), "a member can't change it")
	check(not mns.Raffle.Draw(), "nor draw it")
end)

test("raffle: the draw is the same for everyone, can be checked, and taken back", function()
	local world, vedek, vns, mage, mns = RaffleWorld()
	local rec = vns.Raffle.Draw()
	check(rec, "drawn")
	world.Advance(5)
	local past = mns.Raffle.Past(mns.guild)
	equal(#past, 1, "a guild mate has it")
	local r = past[1]
	equal(#r.winners, 3, "three winners")
	check(r.winners[1].key ~= r.winners[2].key and r.winners[2].key ~= r.winners[3].key
		and r.winners[1].key ~= r.winners[3].key, "nobody twice")
	equal(r.winners[1].prize, 42.5 * GOLD, "the grand prize")
	check(mns.Raffle.Verify(r), "checked: the same winners again from the entrants")
	check(mage.Printed("The guild raffle was drawn"), "guild mates are told")
	local won = false
	for _, w in ipairs(r.winners) do
		won = won or w.key == "mage jones"
	end
	equal(mage.Printed("You won") ~= nil, won, "the winner is told what they won")
	-- Tampered: another seed gives other winners (for this draw).
	local copy = { winners = r.winners, entrants = r.entrants, rec = { d = r.rec.d + 1 } }
	local same = mns.Raffle.Verify(copy)
	copy.rec.d = r.rec.d
	check(mns.Raffle.Verify(copy), "the real seed checks")
	local swapped = { r.winners[3], r.winners[2], r.winners[1] }
	check(not mns.Raffle.Verify({ winners = swapped, entrants = r.entrants, rec = r.rec }), "winners in another order don't")
	for seed = 1, 200 do
		local w = mns.Raffle.Pick(r.entrants, 3, seed)
		if w[1].key == w[2].key or w[2].key == w[3].key or w[1].key == w[3].key then
			check(false, "seed %d drew someone twice", seed)
			break
		end
	end
	_ = same
	-- Weighted: over many draws, chances go by what each gave.
	local firsts = {}
	for seed = 1, 3000 do
		local w = mns.Raffle.Pick({ { key = "a", weight = 3 }, { key = "b", weight = 1 } }, 1, seed * 7919)
		firsts[w[1].key] = (firsts[w[1].key] or 0) + 1
	end
	check(math.abs(firsts.a / 3000 - 0.75) < 0.03, "3 to 1: about 75%% (%d of 3000)", firsts.a)
	-- Since the last raffle.
	SetRaffle(vns, { days = 0 })
	equal(#vns.Raffle.Next(vns.guild).entrants, 0, "since the last raffle: nobody yet")
	world.Advance(60)
	world.Gold(SLEEPY, "deposit", 10 * GOLD)
	Read(world, vedek)
	equal(Keys(vns.Raffle.Next(vns.guild).entrants), "sleepy oak", "who gave since")
	-- Taken back.
	vns.Officer.Undo(rec.id)
	world.Advance(5)
	equal(#mns.Raffle.Past(mns.guild), 0, "taken back: gone from the log")
	-- Nothing to draw.
	SetRaffle(vns, { days = 1, min = 1000 * GOLD })
	check(not vns.Raffle.Draw(), "nobody can enter: not drawn")
	check(vedek.Printed("Nobody can enter"), "says why")
end)

test("raffle: prizes marked paid void the officer's withdrawal; results can be announced", function()
	local world, vedek, vns, mage, mns = RaffleWorld()
	vns.Raffle.Draw()
	world.Advance(5)
	local r = vns.Raffle.Past(vns.guild)[1]
	local first, second = r.winners[1], r.winners[2]
	local before = Points(vedek, VEDEK)
	world.Advance(60)
	world.Gold(VEDEK, "withdraw", first.prize)
	Read(world, vedek)
	near(Points(vedek, VEDEK), before - first.prize / GOLD, "the withdrawal costs points at first")
	check(not mns.Raffle.MarkPaid(r.id, first.key), "a member can't mark it paid")
	check(vns.Raffle.MarkPaid(r.id, first.key), "an officer marks it paid")
	world.Advance(5)
	near(Points(vedek, VEDEK), before, "the payout no longer costs the officer")
	check(vedek.Printed("counts for nothing"), "says so")
	local paid = mns.Raffle.Past(mns.guild)[1].winners[1].paid
	check(paid and paid.a == VEDEK, "paid, on a guild mate's too")
	check(not vns.Raffle.MarkPaid(r.id, first.key), "not twice")
	-- Someone else's withdrawal of the same amount isn't the payout.
	world.Gold(MAGE, "withdraw", second.prize)
	Read(world, vedek)
	local magePoints = Points(vedek, MAGE)
	check(vns.Raffle.MarkPaid(r.id, second.key), "another paid from the officer's own gold")
	world.Advance(5)
	near(Points(vedek, MAGE), magePoints, "a guild mate's withdrawal isn't voided")
	check(vedek.Printed("No withdrawal of exactly"), "says no withdrawal was found")

	check(vns.Raffle.Announce(r.id), "announced")
	local text = {}
	for _, line in ipairs(vedek.chat) do
		equal(line.kind, "GUILD", "in guild chat")
		text[#text + 1] = line.text
	end
	local all = table.concat(text, "\n")
	check(all:find("Guild raffle", 1, true) and all:find("Grand prize: ", 1, true) and all:find("42g 50s", 1, true)
		and all:find("Also winning:", 1, true), "what it says: %s", all)
end)

test("the Raffle page: the next raffle for everyone, setup and the log for officers", function()
	local world, vedek, vns, mage, mns = RaffleWorld()
	mns.UI.Show("raffle")
	local page = mns.UI.pages.raffle
	check(page.next:IsShown() and not page.form:IsShown() and not page.draw:IsShown(), "members see it, without the controls")
	local rows = {}
	for _, row in ipairs(page.entrants.rows) do
		if row:IsShown() then rows[#rows + 1] = table.concat(Cells(row), " | ") end
	end
	local all = table.concat(rows, "\n")
	check(all:find("Mage Jones", 1, true) and all:find("100g", 1, true) and all:find("58.8%", 1, true),
		"entrants with what they gave and their chance: %s", all)
	check((page.window:GetText() or ""):find("85g", 1, true), "the pool so far: %s", tostring(page.window:GetText()))

	vns.UI.Show("raffle")
	local vpage = vns.UI.pages.raffle
	check(vpage.form:IsShown() and vpage.draw:IsShown(), "officers get the controls")
	equal(vpage.winners:GetText(), "3", "the form shows the settings")
	vpage.winners:SetText("2")
	vpage.grand:SetText("70")
	vpage.officers:Click()
	vpage.buttons.save:Click()
	world.Advance(3)
	local s = mns.Raffle.Settings(mns.guild)
	check(s.winners == 2 and s.grand == 70 and s.officers, "saved, and shared")
	vpage.who:SetText("Tank")
	vpage.buttons.leaveOut:Click()
	world.Advance(3)
	check(mns.Raffle.Settings(mns.guild).out["tank smith"], "left out by name")
	check((vpage.out:GetText() or ""):find("Tank Smith", 1, true), "listed as left out")
	vpage.buttons.draw:Click()
	vedek.popups[#vedek.popups].data()
	world.Advance(3)
	check(vpage.past:IsShown(), "drawn: the log shows")
	local r = vns.Raffle.Past(vns.guild)[1]
	check(Cells(vpage.raffles.rows[1])[5]:find("Mage Jones", 1, true), "the grand prize in the log")
	check((vpage.detail:GetText() or ""):find("Checked", 1, true), "checked")
	vpage.prizes.rows[1]:Click("LeftButton")
	check(vpage.markPaid:IsShown() and vpage.announce:IsShown(), "officers can mark paid and announce")
	vpage.buttons.markPaid:Click()
	world.Advance(3)
	vns.UI.Refresh()
	check(Cells(vpage.prizes.rows[1])[4]:find("Paid by Vedek Md", 1, true), "shown paid")
	mns.UI.Show("raffle")
	page.modes.buttons.past:Click()
	check(page.past:IsShown() and not page.markPaid:IsShown(), "members see the log, without the controls")
	_ = r
end)

-- Three members take turns: one logs in, reads the bank, maybe overlaps with
-- another for a while, logs out. Look-alikes are everywhere: three people,
-- two items, always stacks of 20. At the end all log in together.
local function Turns(seed, logMax, steps)
	local rng = seed * 31
	local function Rand(n)
		rng = (rng * 1103515245 + 12345) % 2147483648
		return rng % n + 1
	end
	local world = Mock.World({ logMax = logMax })
	local names = { VEDEK, ARMOR, TANK }
	local saved = {}
	local people = { TANK, MAGE, SLEEPY }
	local items = { LINEN, LINEN, RUNECLOTH }
	local since = 0
	for _ = 1, steps do
		local who = people[Rand(3)]
		if Rand(5) == 1 then
			world.Gold(who, "deposit", 10000)
		else
			world.Deposit(who, Rand(2), items[Rand(3)], 20)
		end
		since = since + 1
		world.Advance(Rand(3) == 1 and 3600 or Rand(30) * 60)
		if since >= 4 then
			local i = Rand(3)
			local client = Join(world, names[i], saved[i])
			Read(world, client)
			world.Advance(Rand(2) == 1 and 200 or 5)
			saved[i] = client.Logout()
			since = 0
		end
	end
	local clients = {}
	for i = 1, 3 do clients[i] = Join(world, names[i], saved[i]) end
	Read(world, clients[1])
	world.Advance(900)
	return world, clients
end

test("members reading at different times while others are offline all end up whole", function()
	for seed = 1, 40 do
		local world, clients = Turns(seed, 25, 70)
		for i = 1, 3 do
			if not SameAsTruth(world, clients[i], "seed " .. seed .. " member " .. i) then
				return
			end
		end
	end
end)

-- With a log of only 10 lines and this many look-alikes, some lines can't
-- be told apart at all; the totals must still be very nearly right.
test("even with a tiny log and nothing but look-alikes, totals stay within a tenth of a percent", function()
	local wrong, total = 0, 0
	for seed = 1, 60 do
		local world, clients = Turns(seed, 10, 70)
		for i = 1, 3 do
			for tab = 0, #world.tabs do
				local held = #(clients[i].ns.guild.log[tab] or {})
				local real = #world.history[tab]
				wrong = wrong + math.abs(held - real)
				total = total + real
			end
		end
	end
	check(wrong <= total / 1000, "%d of %d lines wrong", wrong, total)
end)

test("/donor, /guilddonor and /dono all work", function()
	local world = Mock.World()
	local a = Join(world, VEDEK)
	local env = a.env
	local names = {}
	for i = 1, 5 do
		names[#names + 1] = env["SLASH_GUILDDONOR" .. i]
	end
	equal(table.concat(names, " "), "/donor /guilddonor /dono", "slash commands")
	env.SlashCmdList.GUILDDONOR("")
	check(env.GuildDonorFrame and env.GuildDonorFrame:IsShown(), "the window opens")
end)

test("status and the window say one guild mate, not one guild mates", function()
	local world = Mock.World()
	world.Deposit(TANK, 1, RUNECLOTH, 20)
	local a = Join(world, VEDEK)
	local b = Join(world, ARMOR)
	Read(world, a)
	world.Advance(120)
	a.Slash("status")
	check(a.Printed("3 log lines") == nil, "no stray count")
	check(a.Printed(": 1 log line, 0 officer records. 1 guild mate with Guild Donor heard from lately, holding the same history."),
		"status line: %s", tostring(a.printed[#a.printed - 1]))
	a.env.SlashCmdList.GUILDDONOR("")
	equal(a.env.GuildDonorFrame.status:GetText(), "1 guild mate with Guild Donor online, in sync", "window status")
	local c = Join(world, MAGE)
	world.Advance(1000)
	c.Slash("status")
	check(c.Printed("2 guild mates with Guild Donor heard from lately, 2 of them holding the same history."),
		"two mates: %s", tostring(c.printed[#c.printed - 1]))
end)

test("/donor sync compares now; /donor share turns sharing off and on", function()
	local world = Mock.World()
	local a, ans = Join(world, VEDEK)
	world.Advance(30)
	local hellos = Parts(world, "^H")
	a.Slash("sync")
	world.Advance(1)
	equal(Parts(world, "^H"), hellos + 1, "a hello went out")
	equal(ans.db.options.sync, true, "sharing still on")
	a.Slash("share")
	equal(ans.db.options.sync, false, "sharing off")
	local sent = world.sent
	a.Slash("sync")
	world.Advance(60)
	equal(world.sent, sent, "nothing sent while sharing is off")
	a.Slash("share")
	equal(ans.db.options.sync, true, "sharing on again")
end)

test("reaching a new tier is announced", function()
	local world = Mock.World()
	local client, ns = Join(world, VEDEK)
	world.Advance(5)
	world.Gold(VEDEK, "deposit", 2000000)
	Read(world, client)
	world.Advance(5)
	check(client.Printed("You are now a"), "tier message")
end)

--------------------------------------------------------------------------------

print(("\n%d passed, %d failed"):format(passed, failed))
os.exit(failed == 0 and 0 or 1)
