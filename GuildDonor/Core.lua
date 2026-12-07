local ADDON, ns = ...
local L, U = ns.L, ns.U

local frame = CreateFrame("Frame")
local handlers = {}
ns.handlers = handlers

local rosterTimer

local function Watch()
	ns.Store.Guild()
	if ns.guild then
		ns.Sync.Start()
	end
end

function handlers.ADDON_LOADED(name)
	if name ~= ADDON then
		return
	end
	frame:UnregisterEvent("ADDON_LOADED")
	ns.Store.Init()
	ns.Comm.Register()
end

function handlers.PLAYER_LOGIN()
	ns.Roster.Request()
	ns.UI.Setup()
	Watch()
end

function handlers.PLAYER_GUILD_UPDATE()
	C_Timer.After(1, function()
		local before = ns.guild
		Watch()
		if before and not ns.guild then
			ns.Comm.Clear()
			ns.Sync.Reset()
		end
		ns.Roster.Request()
	end)
end

function handlers.GUILD_ROSTER_UPDATE()
	if rosterTimer then
		return
	end
	rosterTimer = C_Timer.NewTimer(1, function()
		rosterTimer = nil
		ns.Roster.Update()
		if not ns.guild then
			Watch()
		end
	end)
end

function handlers.CHAT_MSG_ADDON(prefix, text, channel, sender)
	ns.Comm.Receive(prefix, text, channel, sender)
end

handlers.GUILDBANKFRAME_OPENED = function() ns.Scan.Opened() end
handlers.GUILDBANKFRAME_CLOSED = function() ns.Scan.Closed() end

function handlers.PLAYER_INTERACTION_MANAGER_FRAME_SHOW(kind)
	if Enum.PlayerInteractionType and kind == Enum.PlayerInteractionType.GuildBanker then
		ns.Scan.Opened()
	end
end

function handlers.PLAYER_INTERACTION_MANAGER_FRAME_HIDE(kind)
	if Enum.PlayerInteractionType and kind == Enum.PlayerInteractionType.GuildBanker then
		ns.Scan.Closed()
	end
end

handlers.GUILDBANKLOG_UPDATE = function() ns.Scan.LogUpdated() end
handlers.GUILDBANKBAGSLOTS_CHANGED = function()
	-- (A tab arriving that Guild Donor asked for isn't a change.)
	if not ns.Bank.SlotsChanged() then
		ns.Scan.Changed()
	end
end
handlers.GUILDBANK_UPDATE_MONEY = function()
	ns.Bank.MoneyChanged()
	ns.Scan.Changed()
end

function handlers.GET_ITEM_INFO_RECEIVED(id)
	ns.Values.Received(id)
end

function handlers.ITEM_DATA_LOAD_RESULT(id)
	ns.Values.Received(id)
end

frame:SetScript("OnEvent", function(_, event, ...)
	handlers[event](...)
end)
for event in pairs(handlers) do
	-- Not every client knows every event.
	pcall(frame.RegisterEvent, frame, event)
end

--------------------------------------------------------------------------------
-- Telling the player about their own points
--------------------------------------------------------------------------------

-- While the guild bank is open, the points of your own deposits and
-- withdrawals add up quietly (taking items out to restack them and putting
-- them back would otherwise be a message each time), and one summary goes
-- out a moment after it closes, once the last reads are in.
local SUMMARY_WAIT = 3
local visit -- { gained, spent }: this visit's points so far
local summaryTimer

local function Summary(g)
	local v = visit
	visit = nil
	if not v or not ns.db.options.notify or not g then
		return
	end
	local net = v.gained - v.spent
	local text
	if U.Points(net) == "0" then
		text = L["Guild bank: your points didn't change (%s in, %s out)."]:format(U.Points(v.gained),
			U.Points(v.spent))
	else
		text = L["Guild bank: you %s %s points (%s in, %s out)."]:format(net > 0 and L["earned"] or L["spent"],
			U.Points(math.abs(net)), U.Points(v.gained), U.Points(v.spent))
	end
	local row = ns.Stats.Mine(g, "season")
	if row then
		text = text .. " " .. L["Season: %s points, #%s, %s."]:format(U.Points(row.points), row.place or "-",
			row.tierName)
	end
	U.Print(text)
end

local function SummarySoon(g)
	if summaryTimer then
		summaryTimer:Cancel()
	end
	summaryTimer = C_Timer.NewTimer(SUMMARY_WAIT, function()
		summaryTimer = nil
		Summary(g)
	end)
end

ns.On("SCANNED", function(g, count, mine, gained, spent)
	if gained == 0 and spent == 0 then
		return
	end
	visit = visit or { gained = 0, spent = 0 }
	visit.gained, visit.spent = visit.gained + gained, visit.spent + spent
	if not ns.Scan.IsOpen() then
		-- A read that ended after the bank closed (or one away from it).
		SummarySoon(g)
	end
end)

ns.On("BANK_CLOSED", function()
	if visit then
		SummarySoon(ns.guild)
	end
end)

-- Open again before the summary went out: the visit goes on.
ns.On("BANK_OPENED", function()
	if summaryTimer then
		summaryTimer:Cancel()
		summaryTimer = nil
	end
end)

-- A new tier, whether from your own deposit or from records a guild mate passed on.
local tierTimer
ns.On("CHANGED", function(g)
	if tierTimer or g ~= ns.guild then
		return
	end
	tierTimer = C_Timer.NewTimer(2, function()
		tierTimer = nil
		local row = ns.Stats.Mine(g, "season")
		local tier = row and not row.excluded and row.tier or 1
		local season = ns.Officer.SeasonAt(ns.Officer.Settings(g), U.Now())
		local seasonID = season and season.id or ""
		if g.myTier and g.myTierSeason == seasonID and tier > g.myTier and ns.db.options.notify then
			U.Print(L["You are now a |cffffd100%s|r of %s!"], row.tierName, g.name or L["the guild"])
			if PlaySound and SOUNDKIT and SOUNDKIT.UI_EPICLOOT_TOAST then
				PlaySound(SOUNDKIT.UI_EPICLOOT_TOAST)
			end
		end
		g.myTier, g.myTierSeason = tier, seasonID
	end)
end)

--------------------------------------------------------------------------------
-- Slash commands
--------------------------------------------------------------------------------

local function Guild()
	local g = ns.guild or ns.Store.Guild()
	if not g then
		U.Print(L["You are not in a guild."])
	end
	return g
end

-- "Vedek Md 50 thanks for the mats" -> "Vedek Md", "50", "thanks for the mats":
-- the name is everything before the first number.
local function NameThen(text)
	local name, rest = text:match("^(.-)%s+([%+%-]?[%d%.]+.*)$")
	if not name then
		return text, ""
	end
	return name, rest
end

local function Member(g, text)
	local key = ns.Roster.Resolve(text, g)
	if not key then
		U.Print(L["No guild member called \"%s\" (give the whole name if two share a first name)."], text or "")
	end
	return key
end

-- Option toggles: command = { option, what it is }.
local OPTIONS = {
	tooltip = { "tooltip", L["item tooltips show points, and who put guild bank items in"] },
	notify = { "notify", L["messages about your own points"] },
	share = { "sync", L["sharing records with guild mates"] },
	minimap = { "minimap", L["the minimap button"] },
	debug = { "debug", L["debug messages"] },
	asks = { "asks", L["messages when someone asks for an item you hold (or, for officers, from the guild bank)"] },
	fill = { "fill", L["messages about requests to the guild you could fill"] },
	updates = { "updates", L["messages about your requests, held items and handovers"] },
	login = { "login", L["the list of what's waiting on you at login"] },
	sound = { "sound", L["the sound with request messages"] },
	results = { "raffle", L["messages when a guild raffle is drawn"] },
}

local commands = {}

commands[""] = function()
	ns.UI.Toggle()
end

function commands.help()
	U.Print(L["/donor (or /guilddonor, /dono) - open the window"])
	U.Print(L["/donor status - what Guild Donor holds and who it shares with"])
	U.Print(L["/donor sync - compare records with guild mates now"])
	U.Print(L["/donor bank - what is in the guild bank"])
	U.Print(L["/donor held - items guild mates hold for the guild, and requests for them"])
	U.Print(L["/donor hold <item> [count] [note] - hold an item from your bags for the guild; /donor unhold <item> stops"])
	U.Print(L["/donor ask <item or enchant> [count] [note] - ask the whole guild for an item nobody holds, or an enchant"])
	U.Print(L["/donor raffle - the guild raffle: who's in the next one, and the ones drawn before"])
	U.Print(L["/donor settings - the settings page"])
	U.Print(L["/donor tooltip | share | minimap | debug - turn an option on or off"])
	U.Print(L["/donor notify | asks | fill | updates | login | sound | results - turn a kind of message on or off"])
	U.Print(L["Officers: /donor adjust <name> <points> [reason], credit <name> <gold or count item> [reason], value <item> <points|clear>, wanted <item> <multiplier> [goal] | off, season [name], exclude | include | resetpoints <name>, set gold|withdraw|repair|tiers <value>, prices"])
	U.Print(L["Guild master: /donor officers <highest rank number that counts as officer> (0 is the guild master)"])
end

function commands.status()
	local g = Guild()
	if not g then
		return
	end
	local online, same = ns.Sync.Status()
	local count = 0
	for _ in pairs(g.officer) do
		count = count + 1
	end
	local mates
	if online == 0 then
		mates = L["No guild mates with Guild Donor heard from lately."]
	elseif online == 1 then
		mates = same == 1 and L["1 guild mate with Guild Donor heard from lately, holding the same history."]
			or L["1 guild mate with Guild Donor heard from lately, not holding the same history yet."]
	else
		mates = L["%d guild mates with Guild Donor heard from lately, %d of them holding the same history."]:format(
			online, same)
	end
	U.Print(L["%s: %s, %s. %s"], g.name or "?", U.Plural(ns.Store.Count(g), L["log line"], L["log lines"]),
		U.Plural(count, L["officer record"], L["officer records"]), mates)
	U.Print(L["Officer ranks: 0-%d. You are %s."], ns.Officer.Settings(g).rank,
		ns.Officer.PlayerIsOfficer(g) and L["an officer"] or L["not an officer"])
	local held = ns.Held.State(g)
	local open = 0
	for _, a in ipairs(held.askList) do
		if a.open then
			open = open + 1
		end
	end
	U.Print(L["Held for the guild: %s, %s (%d waiting on you)."], U.Plural(#held.list, L["listing"], L["listings"]),
		U.Plural(open, L["open request"], L["open requests"]), #ns.Held.Waiting(g) + #ns.Held.BankWaiting(g))
	if ns.Comm.Pending() > 0 then
		U.Print(L["%d message parts waiting to go out."], ns.Comm.Pending())
	end
end

function commands.sync()
	if Guild() then
		ns.Sync.Hello()
		U.Print(L["Comparing records with guild mates."])
	end
end

for command, entry in pairs(OPTIONS) do
	local option, what = entry[1], entry[2]
	commands[command] = function()
		ns.UI.SetOption(option, not ns.db.options[option])
		U.Print("%s: %s", what, ns.db.options[option] and L["on"] or L["off"])
	end
end

function commands.settings()
	ns.UI.Show("settings")
end
commands.options = commands.settings

function commands.bank()
	ns.UI.Show("bank")
end

function commands.adjust(args)
	local g = Guild()
	if not g then return end
	local name, rest = NameThen(args)
	local points, reason = rest:match("^([%+%-]?[%d%.]+)%s*(.*)$")
	points = tonumber(points)
	local key = points and Member(g, name)
	if not points then
		U.Print(L["Usage: /donor adjust <name> <points> [reason]"])
	elseif key and ns.Officer.Adjust(key, points, reason) then
		U.Print(L["%s points for %s."], (points >= 0 and "+" or "") .. U.Points(points), ns.Stats.DisplayName(g, key))
	end
end

function commands.credit(args)
	local g = Guild()
	if not g then return end
	local name, rest = NameThen(args)
	local key = Member(g, name)
	if not key then return end
	local count, link, reason = rest:match("^(%d+)%s*x?%s*(|c.-|r)%s*(.*)$")
	if not count then
		count, link, reason = rest:match("^(%d+)%s*x?%s*(item:%d+)%s*(.*)$")
	end
	if count then
		local id = U.ParseItem(link)
		if ns.Officer.CreditItem(key, id, tonumber(count), reason) then
			U.Print(L["Credited %s with %sx %s."], ns.Stats.DisplayName(g, key), count, U.ItemLink(id) or link)
		end
		return
	end
	local money, why = rest:match("^(%S+)%s*(.*)$")
	local copper = U.ParseMoney(money)
	if copper and copper > 0 then
		if ns.Officer.CreditGold(key, copper, why) then
			U.Print(L["Credited %s with %s."], ns.Stats.DisplayName(g, key), U.Money(copper))
		end
	else
		U.Print(L["Usage: /donor credit <name> <gold, like 25g> [reason], or <name> <count> <item link> [reason]"])
	end
end

function commands.value(args)
	local g = Guild()
	if not g then return end
	local id = U.ParseItem(args)
	local rest = args:gsub("|c.-|r", ""):gsub("item:%d+", "")
	local value = rest:match("([%d%.]+)%s*$")
	if not id then
		U.Print(L["Usage: /donor value <item link> <points each | clear>"])
	elseif rest:find("clear") then
		ns.Officer.Set("item:" .. id, "")
	elseif tonumber(value) then
		ns.Officer.Set("item:" .. id, tonumber(value))
	else
		U.Print(L["Usage: /donor value <item link> <points each | clear>"])
	end
end

function commands.wanted(args)
	local g = Guild()
	if not g then return end
	local id = U.ParseItem(args)
	local rest = args:gsub("|c.-|r", ""):gsub("item:%d+", "")
	if not id then
		U.Print(L["Usage: /donor wanted <item link> <multiplier> [goal], or <item link> off"])
		return
	end
	if rest:find("off") then
		ns.Officer.Set("want:" .. id, "")
		return
	end
	if not ns.Values.CheckDepositable(id) then
		return
	end
	local mult, goal = rest:match("([%d%.]+)%s*(%d*)")
	mult = tonumber(mult) or 2
	ns.Officer.Set("want:" .. id, mult .. "," .. (goal or ""))
end

function commands.held()
	ns.UI.Show("held")
end

function commands.raffle()
	ns.UI.Show("raffle")
end

-- "/donor hold [Item] 2 for raid night": the item, then a count and a note.
function commands.hold(args)
	if not Guild() then return end
	local id = U.ParseItem(args)
	if not id then
		U.Print(L["Usage: /donor hold <item link> [count] [note]"])
		return
	end
	local rest = args:gsub("|c.-|r", ""):gsub("item:[%d:%-]+", ""):gsub("^%s+", ""):gsub("%s+$", "")
	local count, note = rest:match("^(%d+)%s*(.*)$")
	ns.Held.List(id, tonumber(count) or 1, count and note or rest)
end

-- "/donor ask [Item] 2 for my alt", or "/donor ask [Enchant] for my sword":
-- asks the whole guild.
function commands.ask(args)
	if not Guild() then return end
	local s = not args:find("item:", 1, true) and ns.Held.ParseEnchant(args)
	if s then
		local note = args:gsub("|c.-|r", ""):gsub("|H.-|h.-|h", ""):gsub("^%s+", ""):gsub("%s+$", "")
		ns.Held.NeedEnchant(s, note ~= "" and note or nil)
		return
	end
	local id = U.ParseItem(args)
	if not id then
		U.Print(L["Usage: /donor ask <item link> [count] [note]"])
		return
	end
	local rest = args:gsub("|c.-|r", ""):gsub("item:[%d:%-]+", ""):gsub("^%s+", ""):gsub("%s+$", "")
	local count, note = rest:match("^(%d+)%s*(.*)$")
	ns.Held.Need(id, tonumber(count) or 1, count and note or rest)
end

function commands.unhold(args)
	if not Guild() then return end
	local id = U.ParseItem(args)
	if not id then
		U.Print(L["Usage: /donor unhold <item link>"])
		return
	end
	ns.Held.List(id, 0)
end

function commands.season(args)
	if Guild() and ns.Officer.NewSeason(args ~= "" and args or nil) then
		U.Print(L["A new season has started. Everyone's season points begin at zero."])
	end
end

function commands.exclude(args)
	local g = Guild()
	local key = g and Member(g, args)
	if key then ns.Officer.Set("excl:" .. key, 1) end
end

function commands.include(args)
	local g = Guild()
	local key = g and Member(g, args)
	if key then ns.Officer.Set("excl:" .. key, 0) end
end

function commands.resetpoints(args)
	local g = Guild()
	local key = g and Member(g, args)
	if key then ns.Officer.Set("mreset:" .. key, U.Now()) end
end

local SETTINGS = { gold = "gold", withdraw = "wfac", repair = "repair", tiers = "tiers" }

function commands.set(args)
	if not Guild() then return end
	local what, value = args:match("^(%S+)%s+(.+)$")
	local key = what and SETTINGS[what:lower()]
	if not key then
		U.Print(L["Usage: /donor set gold|withdraw|repair|tiers <value>"])
	elseif key == "tiers" then
		ns.Officer.Set(key, value)
	elseif tonumber(value) then
		ns.Officer.Set(key, tonumber(value))
	else
		U.Print(L["Usage: /donor set gold|withdraw|repair|tiers <value>"])
	end
end

function commands.officers(args)
	local rank = tonumber(args)
	if Guild() and rank and rank >= 0 then
		ns.Officer.Set("rank", math.floor(rank))
	else
		U.Print(L["Usage: /donor officers <rank number> (0 is the guild master, 1 the rank below...)"])
	end
end

function commands.prices()
	local g = Guild()
	if g then
		local n = ns.Values.ImportPrices(g)
		U.Print(L["%d item values set from Auctionator prices."], n)
	end
end

SLASH_GUILDDONOR1 = "/donor"
SLASH_GUILDDONOR2 = "/guilddonor"
SLASH_GUILDDONOR3 = "/dono"
SlashCmdList.GUILDDONOR = function(text)
	text = (text or ""):gsub("^%s+", ""):gsub("%s+$", "")
	local word, args = text:match("^(%S*)%s*(.*)$")
	local command = commands[(word or ""):lower()]
	if command then
		command(args or "")
	else
		commands.help()
	end
end
