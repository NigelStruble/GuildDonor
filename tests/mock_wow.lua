-- A mock of the World of Warcraft API for testing Guild Donor: one shared world
-- (server clock, guild roster, guild bank with its short logs, the guild's
-- addon message channel) and any number of clients, each running its own
-- copy of the addon with its own saved variables.

local Mock = {}

local floor = math.floor

local unpack = unpack or table.unpack

--------------------------------------------------------------------------------
-- The world
--------------------------------------------------------------------------------

-- Item data the "server" knows: id = { name, quality, itemLevel, classID, subclassID, bindType }
Mock.ITEMS = {
	[2589] = { "Linen Cloth", 1, 5, 7, 5 },
	[14047] = { "Runecloth", 1, 50, 7, 5 },
	[13446] = { "Major Healing Potion", 1, 55, 0, 1 },
	[13510] = { "Flask of the Titans", 1, 60, 0, 3 },
	[7076] = { "Essence of Earth", 2, 55, 7, 10 },
	[2934] = { "Ruined Leather Scraps", 0, 5, 7, 6 },
	[12359] = { "Thorium Bar", 1, 50, 7, 7 },
	[4306] = { "Silk Cloth", 1, 25, 7, 5 },
	[16922] = { "Leggings of Transcendence", 4, 66, 4, 1, 1 }, -- binds when picked up
	[14551] = { "Edgemaster's Handguards", 4, 62, 4, 4, 2 }, -- binds when equipped
}

-- Enchants (spell IDs) and their names.
Mock.SPELLS = {
	[20034] = "Enchant Weapon - Crusader",
	[13890] = "Enchant Boots - Minor Speed",
	[20025] = "Enchant Chest - Greater Stats",
}

local QUALITY_COLORS = { [0] = "ff9d9d9d", [1] = "ffffffff", [2] = "ff1eff00", [3] = "ff0070dd", [4] = "ffa335ee" }

function Mock.Link(id)
	local item = Mock.ITEMS[id]
	return ("|c%s|Hitem:%d::::::::60:::::|h[%s]|h|r"):format(QUALITY_COLORS[item[2]], id, item[1])
end

function Mock.World(options)
	options = options or {}
	local world = {
		time = options.time or 1763900000, -- server time
		clock = 1000, -- GetTime
		clients = {},
		timers = {}, -- { at, func, client, seq }
		seq = 0,
		guild = "Vexed",
		realmID = "6796",
		roster = {
			{ name = "Vedek Md", rank = 0, class = "PRIEST" },
			{ name = "Armor Gurd", rank = 1, class = "WARRIOR" },
			{ name = "Tank Smith", rank = 3, class = "PALADIN" },
			{ name = "Mage Jones", rank = 4, class = "MAGE" },
			{ name = "Sleepy Oak", rank = 2, class = "DRUID" },
		},
		logMax = options.logMax or 25,
		-- A tab: name, viewable (false: nobody), maxRank (only ranks 0 to this
		-- may see it), takeRank (only ranks 0 to this may take items out; the
		-- rest 0 a day), takeUnknown (the game gives no number), slots = {
		-- [slot] = { itemID, count } }.
		tabs = options.tabs or { { name = "Mats", viewable = true }, { name = "Consumables", viewable = true },
			{ name = "Officers", viewable = true } },
		money = options.money or 0,
		log = {}, -- [tab] = { entries }, newest last; [0] money
		history = {}, -- [tab] = every entry ever, for checking
		sent = 0, -- addon message parts sent
		throttled = 0, -- parts the "server" refused for going over the allowance
		messages = {}, -- { client, text } every part sent
		latency = 0.05,
		logDelay = 0.2,
		uncached = {}, -- [id] = true: the client must ask the server for this item
	}
	for tab = 0, #world.tabs do
		world.log[tab] = {}
		world.history[tab] = {}
	end

	local function Schedule(at, func, client)
		world.seq = world.seq + 1
		world.timers[#world.timers + 1] = { at = at, func = func, client = client, seq = world.seq }
	end
	world.Schedule = Schedule

	-- Moves the clocks forward, running timers and deliveries in order.
	function world.Advance(seconds)
		local target = world.clock + seconds
		while true do
			local best, index
			for i, t in ipairs(world.timers) do
				if t.at <= target and (not best or t.at < best.at or (t.at == best.at and t.seq < best.seq)) then
					best, index = t, i
				end
			end
			if not best then
				break
			end
			table.remove(world.timers, index)
			local step = best.at - world.clock
			if step > 0 then
				world.clock = world.clock + step
				world.time = world.time + step
			end
			if not best.client or best.client.online then
				best.func()
			end
		end
		local step = target - world.clock
		world.clock = target
		world.time = world.time + step
	end

	-- A bank log line now. kind: deposit, withdraw, move (items); deposit,
	-- withdraw, repair... (money, tab 0).
	function world.Log(tab, kind, name, itemID, count, tab1, tab2)
		local entry = { kind = kind, name = name, item = itemID, count = count, time = world.time, tab1 = tab1, tab2 = tab2 }
		local log = world.log[tab]
		log[#log + 1] = entry
		while #log > world.logMax do
			table.remove(log, 1)
		end
		local history = world.history[tab]
		history[#history + 1] = entry
		for _, client in pairs(world.clients) do
			if client.online and client.bankOpen then
				client.Fire(tab == 0 and "GUILDBANK_UPDATE_MONEY" or "GUILDBANKBAGSLOTS_CHANGED")
			end
		end
		return entry
	end

	function world.Deposit(name, tab, itemID, count)
		return world.Log(tab, "deposit", name, itemID, count)
	end

	function world.Withdraw(name, tab, itemID, count)
		return world.Log(tab, "withdraw", name, itemID, count)
	end

	function world.Gold(name, kind, copper)
		return world.Log(0, kind, name, nil, copper)
	end

	-- What is in the bank (no log line; Deposit and Withdraw are the log).
	local function Changed(event)
		for _, client in pairs(world.clients) do
			if client.online and client.bankOpen then
				client.Fire(event)
			end
		end
	end
	function world.Put(tab, slot, itemID, count)
		local t = world.tabs[tab]
		t.slots = t.slots or {}
		t.slots[slot] = itemID and { itemID, count or 1 } or nil
		Changed("GUILDBANKBAGSLOTS_CHANGED")
	end
	function world.SetMoney(copper)
		world.money = copper
		Changed("GUILDBANK_UPDATE_MONEY")
	end

	-- How long ago, the way the log says it.
	function world.Ago(entry, at)
		local hoursTotal = floor((at - entry.time) / 3600)
		local daysTotal = floor(hoursTotal / 24)
		local years = floor(daysTotal / 365)
		local months = floor((daysTotal % 365) / 30)
		local days = (daysTotal % 365) % 30
		return years, months, days, hoursTotal % 24
	end

	function world.Send(client, prefix, text, channel)
		world.sent = world.sent + 1
		world.messages[#world.messages + 1] = { client = client, text = text }
		local sender = client.senderName
		Schedule(world.clock + world.latency, function()
			for _, other in pairs(world.clients) do
				if other.online and other.prefixes[prefix] and other.inGuild then
					other.Fire("CHAT_MSG_ADDON", prefix, text, channel, sender, "", 0, 0, "", 0)
				end
			end
		end)
	end

	return world
end

--------------------------------------------------------------------------------
-- Widgets
--------------------------------------------------------------------------------

local function Noop() end

-- Methods (capitalised, like the game's) that a test doesn't care about do
-- nothing; lower-case keys are the addon's own fields.
local function Object(methods)
	return {
		__index = function(_, key)
			local m = methods[key]
			if m then
				return m
			end
			if type(key) == "string" and key:match("^%u") then
				return Noop
			end
		end,
	}
end

local function NewWidgets(client)
	local W = {}
	local regionMethods = {}
	local meta = Object(regionMethods)

	local function New(kind, parent, name)
		local obj = setmetatable({ kind = kind, parent = parent, scripts = {}, events = {}, shown = true, points = {},
			name = name }, meta)
		return obj
	end
	W.New = New

	function regionMethods.Show(self)
		local was = self.shown
		self.shown = true
		if not was and self.scripts.OnShow then
			self.scripts.OnShow(self)
		end
	end
	function regionMethods.Hide(self)
		local was = self.shown
		self.shown = false
		if was and self.scripts.OnHide then
			self.scripts.OnHide(self)
		end
	end
	function regionMethods.IsShown(self) return self.shown end
	function regionMethods.IsVisible(self)
		local f = self
		while f do
			if not f.shown then return false end
			f = f.parent
		end
		return true
	end
	function regionMethods.SetShown(self, shown) if shown then self:Show() else self:Hide() end end
	function regionMethods.GetParent(self) return self.parent end
	function regionMethods.SetPoint(self, ...) self.points[#self.points + 1] = { ... } end
	function regionMethods.ClearAllPoints(self) self.points = {} end
	function regionMethods.GetPoint(self)
		local p = self.points[1]
		if p then return "CENTER", nil, "CENTER", 0, 0 end
	end
	function regionMethods.SetSize(self, w, h) self.width, self.height = w, h end
	function regionMethods.SetWidth(self, w) self.width = w end
	function regionMethods.SetHeight(self, h) self.height = h end
	function regionMethods.GetWidth(self) return self.width or 0 end
	function regionMethods.GetHeight(self) return self.height or 0 end
	function regionMethods.SetText(self, text)
		self.text = text ~= nil and tostring(text) or nil
		if self.kind == "EditBox" and self.scripts.OnTextChanged then
			self.scripts.OnTextChanged(self, false)
		end
	end
	function regionMethods.GetText(self) return self.text end
	function regionMethods.SetScript(self, script, func) self.scripts[script] = func end
	function regionMethods.GetScript(self, script) return self.scripts[script] end
	function regionMethods.HookScript(self, script, func)
		local old = self.scripts[script]
		self.scripts[script] = function(...)
			if old then old(...) end
			func(...)
		end
	end
	function regionMethods.RegisterEvent(self, event)
		self.events[event] = true
		client.eventFrames[self] = true
	end
	function regionMethods.UnregisterEvent(self, event) self.events[event] = nil end
	function regionMethods.CreateFontString(self) return New("FontString", self) end
	function regionMethods.CreateTexture(self) return New("Texture", self) end
	function regionMethods.SetTexture(self, texture) self.texture = texture end
	function regionMethods.HasFocus(self) return client.focus == self end
	function regionMethods.SetFocus(self) client.focus = self end
	function regionMethods.ClearFocus(self) if client.focus == self then client.focus = nil end end
	function regionMethods.Enable(self) self.disabled = false end
	function regionMethods.Disable(self) self.disabled = true end
	function regionMethods.IsEnabled(self) return not self.disabled end
	function regionMethods.SetMinMaxValues(self, lo, hi) self.min, self.max = lo, hi end
	function regionMethods.GetMinMaxValues(self) return self.min or 0, self.max or 0 end
	function regionMethods.SetValue(self, value)
		local old = self.value
		self.value = value
		if old ~= value and self.scripts.OnValueChanged then
			self.scripts.OnValueChanged(self, value)
		end
	end
	function regionMethods.GetValue(self) return self.value or 0 end
	function regionMethods.LockHighlight(self) self.lit = true end
	function regionMethods.UnlockHighlight(self) self.lit = false end
	function regionMethods.StartMoving() end
	function regionMethods.StopMovingOrSizing() end
	-- Clicking a button as the player would.
	function regionMethods.SetChecked(self, checked) self.checked = checked and true or false end
	function regionMethods.GetChecked(self) return self.checked or false end
	function regionMethods.Click(self, button)
		if self.kind == "CheckButton" and not self.disabled then
			self.checked = not self.checked -- the game ticks it before OnClick
		end
		if self.scripts.OnClick and not self.disabled then
			self.scripts.OnClick(self, button or "LeftButton")
		end
	end

	-- The tooltip remembers its lines.
	-- Its left texts are also the globals NameTextLeftN, as in the game.
	function W.Tooltip(name)
		local tt = New("GameTooltip", nil, name)
		tt.lines = {}
		function tt.SetOwner(self, owner)
			self.lines, self.owner, self.infoList, self.itemLink = {}, owner, nil, nil
		end
		function tt.GetOwner(self) return self.owner end
		function tt.GetPrimaryTooltipInfo(self) return self.infoList and self.infoList[1] end
		function tt.AddLine(self, text)
			self.lines[#self.lines + 1] = text
			local key = name .. "TextLeft" .. #self.lines
			client.env[key] = client.env[key] or New("FontString", self)
			client.env[key]:SetText(text)
		end
		function tt.NumLines(self) return #self.lines end
		function tt.GetName() return name end
		function tt.AddDoubleLine(self, a, b) self.lines[#self.lines + 1] = tostring(a) .. " " .. tostring(b) end
		function tt.GetItem(self) return self.itemName, self.itemLink end
		-- As the game does: the item's own lines, then the tooltip processor
		-- (Forever, which also records the getter) or OnTooltipSetItem (TBC).
		local function ShowItem(self, link, getter)
			self.lines[#self.lines + 1] = link
			local id = tonumber(link:match("item:(%d+)"))
			if not id then return end
			self.itemLink = link
			if client.env.C_TooltipInfo then
				self.infoList = { { getterName = getter } }
				for _, func in ipairs(client.tooltipCalls) do
					func(self, { id = id })
				end
			elseif self.scripts.OnTooltipSetItem then
				self.scripts.OnTooltipSetItem(self)
			end
		end
		function tt.SetHyperlink(self, link) ShowItem(self, link, "GetHyperlink") end
		function tt.SetGuildBankItem(self, tab, slot)
			local link = client.env.GetGuildBankItemLink(tab, slot)
			if link then ShowItem(self, link, "GetGuildBankItem") end
		end
		return tt
	end
	return W
end

--------------------------------------------------------------------------------
-- A client
--------------------------------------------------------------------------------

-- options: name ("Vedek Md"), guid, savedVariables, online (default true),
-- strict (Sync errors are raised), toc.
function Mock.Client(world, options)
	options = options or {}
	local client = {
		world = world,
		online = false,
		inGuild = options.inGuild ~= false,
		eventFrames = {},
		printed = {},
		prefixes = {},
		bankOpen = false,
		snapshots = {}, -- [tab] = { at, entries }: the logs the client was last sent
		tokens = 10,
		lastToken = world.clock,
		popups = {},
	}
	local first, surname = options.name:match("^(%S+)%s*(.*)$")
	client.first, client.surname = first, surname ~= "" and surname or nil
	client.fullName = options.name
	client.senderName = options.sender or (options.name .. "-CAMWOWUS2Realm7PvE")
	client.guid = options.guid or ("Player-" .. world.realmID .. "-" .. string.format("%08X", #world.clients + 1))

	local env = setmetatable({}, { __index = _G })
	env._G = env
	client.env = env
	local W = NewWidgets(client)

	function client.Fire(event, ...)
		local frames = {}
		for frame in pairs(client.eventFrames) do
			if frame.events[event] then
				frames[#frames + 1] = frame
			end
		end
		for _, frame in ipairs(frames) do
			local script = frame.scripts.OnEvent
			if script then
				script(frame, event, ...)
			end
		end
	end

	local function After(delay, func)
		world.Schedule(world.clock + delay, func, client)
	end

	-- Timers.
	env.C_Timer = {
		After = After,
		NewTimer = function(delay, func)
			local handle = { cancelled = false }
			function handle.Cancel(self) self.cancelled = true end
			function handle.IsCancelled(self) return self.cancelled end
			After(delay, function()
				if not handle.cancelled then func(handle) end
			end)
			return handle
		end,
		NewTicker = function(delay, func)
			local handle = { cancelled = false }
			function handle.Cancel(self) self.cancelled = true end
			local function Tick()
				if handle.cancelled then return end
				func(handle)
				if not handle.cancelled then After(delay, Tick) end
			end
			After(delay, Tick)
			return handle
		end,
	}
	env.GetTime = function() return world.clock end
	env.GetServerTime = function() return floor(world.time) end
	env.time = function(t) if t then return os.time(t) end return floor(world.time) end
	env.date = function(fmt, t) return os.date(fmt, t or floor(world.time)) end
	env.C_DateAndTime = {
		GetSecondsUntilWeeklyReset = function()
			-- Weekly reset on Tuesdays 15:00 UTC (1763478000 is a Tuesday 15:00).
			local base = 1763478000
			local week = 7 * 86400
			local since = (floor(world.time) - base) % week
			return week - since
		end,
	}

	-- Frames.
	env.CreateFrame = function(kind, name, parent, template)
		local f = W.New(kind, parent, name)
		if name then env[name] = f end
		if template == "UIPanelCloseButton" then
			f.scripts.OnClick = function(self) env.HideUIPanel(self:GetParent()) end
		end
		return f
	end
	-- Like the game's: refuses addon code in combat.
	client.combat = false
	env.InCombatLockdown = function() return client.combat end
	env.HideUIPanel = function(frame)
		if frame and frame:IsShown() and not client.combat then
			frame:Hide()
		end
	end
	env.UIParent = W.New("Frame")
	-- The game's options: the panels added under AddOns.
	client.optionPanels = {}
	env.Settings = {
		RegisterCanvasLayoutCategory = function(panel, name)
			client.optionPanels[name] = panel
			return { GetID = function() return name end }
		end,
		RegisterAddOnCategory = function() end,
	}
	-- A 140 x 140 minimap centred at (700, 400); the cursor is client.cursor.
	env.Minimap = W.New("Frame", env.UIParent, "Minimap")
	env.Minimap:SetSize(140, 140)
	function env.Minimap.GetCenter() return 700, 400 end
	function env.Minimap.GetEffectiveScale() return 1 end
	client.cursor = { 0, 0 }
	env.GetCursorPosition = function() return client.cursor[1], client.cursor[2] end
	-- The .toc's "## Field: value" lines, read when the addon loads.
	client.meta = {}
	env.C_AddOns = { GetAddOnMetadata = function(_, field) return client.meta[field] end }
	env.GameTooltip = W.Tooltip("GameTooltip")
	env.ItemRefTooltip = W.Tooltip("ItemRefTooltip")
	env.ITEM_SOULBOUND, env.ITEM_BIND_ON_PICKUP, env.ITEM_BIND_ON_EQUIP = "Soulbound", "Binds when picked up",
		"Binds when equipped"
	env.DEFAULT_CHAT_FRAME = { AddMessage = function(_, text) client.printed[#client.printed + 1] = text end }
	env.UISpecialFrames = {}
	env.StaticPopupDialogs = {}
	env.StaticPopup_Show = function(which, text, _, data)
		client.popups[#client.popups + 1] = { which = which, text = text, data = data }
	end
	env.YES, env.NO = "Yes", "No"
	env.SlashCmdList = {}
	env.hooksecurefunc = function(a, b, c)
		local tbl, name, func = a, b, c
		if type(a) == "string" then
			tbl, name, func = env, a, b
		end
		local old = tbl[name]
		tbl[name] = function(...)
			local r = { old(...) }
			func(...)
			return unpack(r)
		end
	end
	env.GetCurrentKeyBoardFocus = function() return client.focus end
	-- client.chatOpen: a chat box is open (the game's active chat window).
	-- Forever has ChatFrameUtil; TBC's old names are ChatEdit_*.
	local function InsertLink() return false end
	local function ActiveChat() return client.chatOpen end
	if options.classic then
		env.ChatEdit_InsertLink, env.ChatEdit_GetActiveWindow = InsertLink, ActiveChat
	else
		env.ChatFrameUtil = { InsertLink = InsertLink, GetActiveWindow = ActiveChat }
	end
	env.IsModifiedClick = function() return client.shift or false end
	env.wipe = function(t) for k in pairs(t) do t[k] = nil end return t end
	env.tinsert = table.insert
	-- The game's own drops the minus sign (seen on TBC Anniversary, 2026-11-24:
	-- -62 points showed as "62").
	env.BreakUpLargeNumbers = function(n)
		local text, out = tostring(math.abs(n))
		repeat
			text, out = text:gsub("^(%d+)(%d%d%d)", "%1,%2")
		until out == 0
		return text
	end
	env.RAID_CLASS_COLORS = {
		PRIEST = { r = 1, g = 1, b = 1 }, WARRIOR = { r = 0.78, g = 0.61, b = 0.43 },
		PALADIN = { r = 0.96, g = 0.55, b = 0.73 }, MAGE = { r = 0.25, g = 0.78, b = 0.92 },
		DRUID = { r = 1, g = 0.49, b = 0.04 },
	}
	env.Enum = {
		PlayerInteractionType = { GuildBanker = 10 }, TooltipDataType = { Item = 0 },
		TooltipDataLineType = { None = 0, ItemBinding = 20, ItemName = 22 },
		TooltipDataItemBinding = { Quest = 0, Soulbound = 3, BindOnPickup = 6, BindOnEquip = 7, BindOnUse = 8 },
	}
	client.tooltipCalls = {}
	-- classic: TBC Anniversary's tooltips, hooked through OnTooltipSetItem.
	env.C_TooltipInfo = not options.classic and {} or nil
	env.TooltipDataProcessor = {
		AddTooltipPostCall = function(kind, func) client.tooltipCalls[#client.tooltipCalls + 1] = func end,
	}
	client.pings = 0 -- request sounds played
	env.PlaySound = function(sound) if sound == 3081 then client.pings = client.pings + 1 end end
	env.SOUNDKIT = { TELL_MESSAGE = 3081 }
	env.MAX_GUILDBANK_TABS = 8

	-- The player and the guild.
	-- "NPC" is whoever the player is trading with; client.npcFirstOnly leaves
	-- out their surname (Forever's may or may not give it).
	env.UnitName = function(unit)
		if unit == "player" then return client.first, client.surname end
		local other = unit == "NPC" and client.tradeWith
		if other then
			if client.npcFirstOnly then return other.first end
			return other.first, other.surname
		end
	end
	env.UnitGUID = function(unit)
		if unit == "player" then return client.guid end
	end
	env.GetNormalizedRealmName = function() return "" end
	env.IsInGuild = function() return client.inGuild end
	local function MyRank()
		for _, m in ipairs(world.roster) do
			if m.name == client.fullName then return m.rank end
		end
		return 4
	end
	-- client.guildLate: as on Forever, the guild isn't known until the roster
	-- has come.
	env.GetGuildInfo = function(unit)
		if unit == "player" and client.inGuild and not (client.guildLate and not client.rosterLoaded) then
			return world.guild, "Rank", MyRank()
		end
	end
	client.rosterLoaded = false
	env.C_GuildInfo = {
		GuildRoster = function()
			After(client.rosterDelay or 0.3, function() -- (rosterDelay: a slow roster)
				client.rosterLoaded = true
				client.Fire("GUILD_ROSTER_UPDATE", false)
			end)
		end,
	}
	env.GetNumGuildMembers = function()
		if not client.rosterLoaded then return 0, 0 end
		return #world.roster, #world.roster
	end
	env.GetGuildRosterInfo = function(i)
		local m = world.roster[i]
		if not m or not client.rosterLoaded then return nil end
		local online = false
		for _, c in pairs(world.clients) do
			if c.fullName == m.name and c.online then online = true end
		end
		return m.name .. "-CAMWOWUS2Realm7PvE", "Rank", m.rank, 60, m.class, "Orgrimmar", "", "", online, 0, m.class
	end

	-- Addon messages, with the game's allowance of about ten, then one a second.
	-- Chat sent by the player: client.chat = { { text, kind } }; messages over
	-- 255 characters or with colour codes are refused, as the game does.
	client.chat = {}
	local function SendChat(text, kind)
		assert(type(text) == "string" and #text <= 255, "chat message too long")
		assert(not text:find("|c", 1, true), "chat message with colour codes")
		client.chat[#client.chat + 1] = { text = text, kind = kind }
	end
	env.SendChatMessage = SendChat
	env.C_ChatInfo = {
		SendChatMessage = SendChat,
		RegisterAddonMessagePrefix = function(prefix) client.prefixes[prefix] = true return true end,
		InChatMessagingLockdown = function() return client.lockdown or false end,
		SendAddonMessage = function(prefix, text, channel)
			assert(type(text) == "string" and #text <= 255, "addon message too long: " .. #text)
			assert(channel == "GUILD", "unexpected channel " .. tostring(channel))
			if client.lockdown then return 11 end
			if not client.inGuild then return 10 end
			client.tokens = math.min(10, client.tokens + (world.clock - client.lastToken))
			client.lastToken = world.clock
			if client.tokens < 1 then
				world.throttled = world.throttled + 1
				return 3
			end
			client.tokens = client.tokens - 1
			world.Send(client, prefix, text, channel)
			return 0
		end,
	}

	-- Items.
	client.itemRequests = 0
	local known = {}
	local function ItemInfo(id)
		local item = Mock.ITEMS[id]
		if not item then return nil end
		if world.uncached[id] and not known[id] then
			client.itemRequests = client.itemRequests + 1
			After(0.1, function()
				known[id] = true
				client.Fire("GET_ITEM_INFO_RECEIVED", id, true)
			end)
			return nil
		end
		return item[1], Mock.Link(id), item[2], item[3], 1, "Type", "Sub", 20, "", 134400, 10, item[4], item[5], item[6] or 0
	end
	env.C_Item = {
		GetItemInfo = ItemInfo,
		GetItemInfoInstant = function(id)
			local item = Mock.ITEMS[id]
			if item then return id, "Type", "Sub", "", 134400 + id, item[4], item[5] end
		end,
		RequestLoadItemDataByID = function(id) ItemInfo(id) end,
	}

	-- Bags (with the bank): client.bags[item] = count.
	client.bags = {}
	local function ItemCount(item)
		local id = type(item) == "number" and item or tonumber(tostring(item):match("item:(%d+)"))
		return client.bags[id] or 0
	end
	env.GetItemCount = ItemCount
	env.C_Item.GetItemCount = ItemCount
	function client.SetBag(id, count)
		client.bags[id] = count
		client.Fire("BAG_UPDATE_DELAYED")
	end

	-- Trades: client.Trade(other, { { item, count }, ... }, options) puts the
	-- items in the trade window, both accept, and the items move from these
	-- bags to the other's. options.cancel: nobody accepts; options.closeFirst:
	-- the window closes before the game says the trade went through.
	env.ERR_TRADE_COMPLETE = "Trade complete."
	client.tradeItems = {}
	env.GetTradePlayerItemLink = function(slot)
		local t = client.tradeItems[slot]
		return t and Mock.Link(t[1])
	end
	env.GetTradePlayerItemInfo = function(slot)
		local t = client.tradeItems[slot]
		if t then return Mock.ITEMS[t[1]][1], 134400, t[2], 1, true end
	end
	-- options.receive = { { item, count }, ... }: what the partner puts in;
	-- options.enchant = spell: the player casts it on the partner's item in
	-- the bottom slot (options.noItem: there is no item there).
	client.tradeTargetItems = {}
	env.GetTradeTargetItemLink = function(slot)
		local t = client.tradeTargetItems[slot]
		return t and Mock.Link(t[1])
	end
	env.GetTradeTargetItemInfo = function(slot)
		local t = client.tradeTargetItems[slot]
		if t then return Mock.ITEMS[t[1]][1], 134400, t[2], 1, true end
	end
	function client.Trade(other, items, opts)
		opts = opts or {}
		client.tradeWith = other
		client.Fire("TRADE_SHOW")
		for i, item in ipairs(items) do
			client.tradeItems[i] = item
			client.Fire("TRADE_PLAYER_ITEM_CHANGED", i)
		end
		for i, item in ipairs(opts.receive or {}) do
			client.tradeTargetItems[i] = item
			client.Fire("TRADE_TARGET_ITEM_CHANGED", i)
		end
		if opts.enchant then
			if not opts.noItem then
				client.tradeTargetItems[7] = { 14551, 1 }
				client.Fire("TRADE_TARGET_ITEM_CHANGED", 7)
			end
			client.Fire("UNIT_SPELLCAST_SUCCEEDED", "player", "Cast-1", opts.enchant)
		end
		client.Fire("TRADE_ACCEPT_UPDATE", 1, 0)
		if opts.cancel then
			client.tradeItems, client.tradeTargetItems = {}, {}
			client.Fire("TRADE_CLOSED")
			client.tradeWith = nil
			return
		end
		client.Fire("TRADE_ACCEPT_UPDATE", 1, 1)
		for _, item in ipairs(items) do
			client.bags[item[1]] = (client.bags[item[1]] or 0) - item[2]
			other.bags[item[1]] = (other.bags[item[1]] or 0) + item[2]
		end
		for _, item in ipairs(opts.receive or {}) do
			client.bags[item[1]] = (client.bags[item[1]] or 0) + item[2]
			other.bags[item[1]] = (other.bags[item[1]] or 0) - item[2]
		end
		client.tradeItems, client.tradeTargetItems = {}, {}
		client.Fire("BAG_UPDATE_DELAYED")
		if opts.closeFirst then
			client.Fire("TRADE_CLOSED")
		end
		client.Fire("UI_INFO_MESSAGE", 0, env.ERR_TRADE_COMPLETE)
		if not opts.closeFirst then
			client.Fire("TRADE_CLOSED")
		end
		client.tradeWith = nil
	end

	-- The Enchanting window: client.recipes = { { spell, mats = { { item, n } } },
	-- { spell, item } (makes an item), { header = name } (Anniversary) };
	-- client.OpenProfession() shows it.
	client.recipes = {}
	if options.classic then
		local function R(i) return client.recipes[i] end
		env.GetNumTradeSkills = function() return #client.recipes end
		env.GetTradeSkillInfo = function(i)
			local r = R(i)
			if r then return r.header or Mock.SPELLS[r.spell] or "Recipe", r.header and "header" or "optimal" end
		end
		env.GetTradeSkillRecipeLink = function(i)
			local r = R(i)
			if r and r.spell then return ("|cffffd000|Henchant:%d|h[Enchanting: %s]|h|r"):format(r.spell, Mock.SPELLS[r.spell] or "?") end
		end
		env.GetTradeSkillItemLink = function(i)
			local r = R(i)
			if r and r.item then return Mock.Link(r.item) end
			if r and r.spell then return ("|cffffd000|Henchant:%d|h[%s]|h|r"):format(r.spell, Mock.SPELLS[r.spell] or "?") end
		end
		env.GetTradeSkillNumReagents = function(i)
			local r = R(i)
			return r and r.mats and #r.mats or 0
		end
		env.GetTradeSkillReagentInfo = function(i, k)
			local m = R(i).mats[k]
			return Mock.ITEMS[m[1]][1], 134400, m[2], 0
		end
		env.GetTradeSkillReagentItemLink = function(i, k) return Mock.Link(R(i).mats[k][1]) end
		env.IsTradeSkillLinked = function() return false end
		env.GetSpellInfo = function(s)
			if Mock.SPELLS[s] then return Mock.SPELLS[s], nil, 135000 + s end
		end
	else
		local function Recipe(id)
			for _, r in ipairs(client.recipes) do
				if r.spell == id then return r end
			end
		end
		env.C_TradeSkillUI = {
			GetAllRecipeIDs = function()
				local ids = {}
				for _, r in ipairs(client.recipes) do
					if r.spell then ids[#ids + 1] = r.spell end
				end
				return ids
			end,
			GetRecipeInfo = function(id)
				local r = Recipe(id)
				if r then return { recipeID = id, learned = true, isEnchantingRecipe = not r.item } end
			end,
			GetRecipeSchematic = function(id)
				local slots = {}
				for _, m in ipairs(Recipe(id).mats or {}) do
					slots[#slots + 1] = { reagents = { { itemID = m[1] } }, reagentType = 1, quantityRequired = m[2], required = true }
				end
				-- An optional reagent, which doesn't count.
				slots[#slots + 1] = { reagents = { { itemID = 2589 } }, reagentType = 0, quantityRequired = 1, required = false }
				return { reagentSlotSchematics = slots }
			end,
			IsTradeSkillLinked = function() return false end,
			IsTradeSkillGuild = function() return false end,
			IsNPCCrafting = function() return false end,
		}
		env.Enum.CraftingReagentType = { Modifying = 0, Basic = 1, Finishing = 2 }
		env.C_Spell = {
			GetSpellName = function(s) return Mock.SPELLS[s] end,
			GetSpellTexture = function(s) return 135000 + s end,
		}
	end
	function client.OpenProfession()
		client.Fire("TRADE_SKILL_SHOW")
		client.Fire(options.classic and "TRADE_SKILL_UPDATE" or "TRADE_SKILL_LIST_UPDATE")
	end

	-- Mail: client.Mail(to, { { item, count }, ... }, options) opens the
	-- mailbox, attaches the items (they leave the bags), sends, and the game
	-- says it went (options.fail: it didn't, and the items come back).
	client.mailItems = {}
	env.ATTACHMENTS_MAX_SEND = 12
	env.GetSendMailItem = function(slot)
		local t = client.mailItems[slot]
		if t then return Mock.ITEMS[t[1]][1], t[1], 134400, t[2], 1 end
	end
	env.SendMail = function(to)
		client.mailTo = to
	end
	-- options.clearedFirst: the send slots are empty by the time SendMail's
	-- hook looks (only MAIL_SEND_INFO_UPDATE saw them).
	function client.Mail(to, items, opts)
		opts = opts or {}
		client.Fire("MAIL_SHOW")
		client.mailItems = items
		for _, item in ipairs(items) do
			client.bags[item[1]] = (client.bags[item[1]] or 0) - item[2]
		end
		client.Fire("MAIL_SEND_INFO_UPDATE")
		client.Fire("BAG_UPDATE_DELAYED")
		if opts.clearedFirst then
			client.mailItems = {}
		end
		env.SendMail(to, "Here you go", "")
		client.mailItems = {}
		client.Fire("MAIL_SEND_INFO_UPDATE")
		if opts.fail then
			for _, item in ipairs(items) do
				client.bags[item[1]] = (client.bags[item[1]] or 0) + item[2]
			end
			client.Fire("MAIL_FAILED")
		else
			client.Fire("MAIL_SEND_SUCCESS")
		end
		client.Fire("BAG_UPDATE_DELAYED")
		client.Fire("MAIL_CLOSED")
	end

	-- The bags as slots (bag 0 only: one stack per item, in item order), the
	-- cursor, and the mailbox's Send tab.
	local function Stacks()
		local ids = {}
		for id, count in pairs(client.bags) do
			if count > 0 then ids[#ids + 1] = id end
		end
		table.sort(ids)
		return ids
	end
	env.NUM_BAG_SLOTS = 4
	env.C_Container = {
		GetContainerNumSlots = function(bag) return bag == 0 and 16 or 0 end,
		GetContainerItemID = function(bag, slot) return bag == 0 and Stacks()[slot] or nil end,
		GetContainerItemInfo = function(bag, slot)
			local id = bag == 0 and Stacks()[slot]
			if id then return { stackCount = client.bags[id], isLocked = false, itemID = id } end
		end,
		PickupContainerItem = function(bag, slot)
			local id = Stacks()[slot]
			client.cursorItem = id and { id, client.bags[id] }
		end,
		SplitContainerItem = function(bag, slot, count)
			local id = Stacks()[slot]
			client.cursorItem = id and { id, count }
		end,
	}
	env.CursorHasItem = function() return client.cursorItem ~= nil end
	env.ClickSendMailItemButton = function(slot)
		local item = client.cursorItem
		if not item or client.mailItems[slot] then return end
		client.mailItems[slot] = item
		client.bags[item[1]] = client.bags[item[1]] - item[2]
		client.cursorItem = nil
		client.Fire("MAIL_SEND_INFO_UPDATE")
		client.Fire("BAG_UPDATE_DELAYED")
	end
	env.SendMailFrame = W.New("Frame", nil, "SendMailFrame")
	env.SendMailFrame:Hide()
	env.MailFrameTab2 = W.New("Button", nil, "MailFrameTab2")
	env.MailFrameTab2:SetScript("OnClick", function() env.SendMailFrame:Show() end)
	env.SendMailNameEditBox = W.New("EditBox", nil, "SendMailNameEditBox")
	env.SendMailSubjectEditBox = W.New("EditBox", nil, "SendMailSubjectEditBox")
	function client.OpenMailbox()
		client.Fire("MAIL_SHOW")
	end
	-- The Send button: what the boxes and slots hold goes.
	function client.SendMailNow()
		local sent = client.mailItems
		env.SendMail(env.SendMailNameEditBox:GetText(), env.SendMailSubjectEditBox:GetText(), "")
		client.mailItems = {}
		client.lastMail = { to = env.SendMailNameEditBox:GetText(), items = sent }
		client.Fire("MAIL_SEND_SUCCESS")
		client.Fire("MAIL_SEND_INFO_UPDATE")
	end
	function client.CloseMailbox()
		env.SendMailFrame:Hide()
		client.Fire("MAIL_CLOSED")
	end

	-- The guild bank.
	env.GetNumGuildBankTabs = function() return #world.tabs end
	local function CanView(tab)
		local t = world.tabs[tab]
		return t and t.viewable ~= false and (not t.maxRank or MyRank() <= t.maxRank) or false
	end
	env.GetGuildBankTabInfo = function(tab)
		local t = world.tabs[tab]
		if t then
			local take = (not t.takeRank or MyRank() <= t.takeRank) and 10 or 0
			if t.takeUnknown then
				take = nil
			end
			return t.name, t.icon or 133784, CanView(tab), true, take, take, false
		end
	end
	-- A tab's items come after QueryGuildBankTab (and then stay current).
	-- client.answerOnce: as seen on Forever, the bank window asks for the tab
	-- it shows when it opens, and asking again for a tab already sent since
	-- then gets no answer.
	client.tabQueries = {}
	client.tabData = {}
	client.tabsSent = {}
	env.QueryGuildBankTab = function(tab)
		client.tabQueries[#client.tabQueries + 1] = tab
		if client.bankSilent or (client.silentTabs and client.silentTabs[tab]) then return end
		if client.answerOnce then
			if client.tabsSent[tab] then return end
			client.tabsSent[tab] = true
		end
		After(world.logDelay, function()
			if not client.bankOpen or not CanView(tab) then return end
			client.tabData[tab] = true
			client.Fire("GUILDBANKBAGSLOTS_CHANGED")
		end)
	end
	local function Slot(tab, slot)
		local t = world.tabs[tab]
		if not t or not client.tabData[tab] or not CanView(tab) then return nil end
		return t.slots and t.slots[slot]
	end
	env.GetGuildBankItemLink = function(tab, slot)
		local item = Slot(tab, slot)
		return item and Mock.Link(item[1])
	end
	env.GetGuildBankItemInfo = function(tab, slot)
		local item = Slot(tab, slot)
		if item then return 134400 + item[1], item[2], false, false, Mock.ITEMS[item[1]][2] end
	end
	env.GetGuildBankMoney = function() return client.bankOpen and world.money or 0 end
	env.GetCurrentGuildBankTab = function() return client.currentTab or 1 end
	client.queries = {}
	env.QueryGuildBankLog = function(tab)
		client.queries[#client.queries + 1] = tab
		if client.bankSilent then return end
		After(world.logDelay, function()
			if not client.bankOpen then return end
			local stored = tab == env.MAX_GUILDBANK_TABS + 1 and 0 or tab
			local entries = {}
			for i, e in ipairs(world.log[stored] or {}) do entries[i] = e end
			client.snapshots[stored] = { at = world.time, entries = entries }
			client.Fire("GUILDBANKLOG_UPDATE")
			-- The game looks up the names it didn't have; they come a little
			-- later (never, without client.nameDelay).
			if client.unknownNames and client.nameDelay then
				After(client.nameDelay, function() client.unknownNames = nil end)
			end
		end)
	end
	-- A name the client doesn't know yet comes back as nil, as on a fresh login.
	local function Name(name)
		if client.unknownNames and client.unknownNames[name] then return nil end
		return name
	end
	local function Snapshot(tab)
		return client.snapshots[tab] or { at = world.time, entries = {} }
	end
	env.GetNumGuildBankTransactions = function(tab) return #Snapshot(tab).entries end
	env.GetGuildBankTransaction = function(tab, i)
		local snap = Snapshot(tab)
		local e = snap.entries[i]
		if not e then return nil end
		local y, m, d, h = world.Ago(e, snap.at)
		return e.kind, Name(e.name), Mock.Link(e.item), e.count, e.tab1, e.tab2, y, m, d, h
	end
	env.GetNumGuildBankMoneyTransactions = function() return #Snapshot(0).entries end
	env.GetGuildBankMoneyTransaction = function(i)
		local snap = Snapshot(0)
		local e = snap.entries[i]
		if not e then return nil end
		local y, m, d, h = world.Ago(e, snap.at)
		return e.kind, Name(e.name), e.count, y, m, d, h
	end

	function client.OpenBank()
		client.bankOpen = true
		client.tabsSent = {}
		env.GuildBankFrame = env.GuildBankFrame or W.New("Frame", nil, "GuildBankFrame")
		client.Fire("PLAYER_INTERACTION_MANAGER_FRAME_SHOW", 10)
		if client.answerOnce then
			-- The bank window's own request for the tab on show.
			env.QueryGuildBankTab(env.GetCurrentGuildBankTab())
		end
	end
	function client.CloseBank()
		client.bankOpen = false
		client.Fire("PLAYER_INTERACTION_MANAGER_FRAME_HIDE", 10)
	end

	function client.Slash(text)
		env.SlashCmdList.GUILDDONOR(text)
	end

	function client.Printed(text)
		for _, line in ipairs(client.printed) do
			if line:find(text, 1, true) then return line end
		end
	end

	-- Loads the addon's files in .toc order.
	function client.Load(dir)
		env.GuildDonorDB = options.savedVariables
		local ns = {}
		local toc = assert(io.open(dir .. "/GuildDonor.toc", "r"))
		for line in toc:lines() do
			local field, value = line:match("^##%s*([%w%-]+):%s*(.-)%s*$")
			if field then
				client.meta[field] = value
			end
			local file = line:match("^([%w_]+%.lua)%s*$")
			if file then
				local chunk = assert(loadfile(dir .. "/" .. file))
				setfenv(chunk, env)
				chunk("GuildDonor", ns)
			end
		end
		toc:close()
		ns.strict = options.strict ~= false
		client.ns = ns
		return ns
	end

	-- Logs in: loads the addon and fires the login events.
	function client.Login(dir)
		client.online = true
		world.clients[#world.clients + 1] = client
		local ns = client.Load(dir or "GuildDonor")
		client.Fire("ADDON_LOADED", "GuildDonor")
		client.Fire("PLAYER_LOGIN")
		client.Fire("PLAYER_ENTERING_WORLD", true, false)
		return ns
	end

	-- Logs out: the saved variables are what the addon left in GuildDonorDB.
	function client.Logout()
		client.online = false
		client.bankOpen = false
		for i, c in ipairs(world.clients) do
			if c == client then table.remove(world.clients, i) break end
		end
		return env.GuildDonorDB
	end

	return client
end

return Mock
