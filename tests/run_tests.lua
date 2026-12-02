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
	check(client.Printed("You earned"), "told about the points")
	client.CloseBank()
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
