local _, ns = ...
local L, U = ns.L, ns.U

-- What is in the guild bank: each tab's items and the gold. Read while the
-- bank is open and shared with guild mates, so the Bank page shows it
-- anywhere.
--
-- The guild's settings can close tabs to some ranks, and Guild Donor keeps
-- to that: a tab is shown, kept and handed on only where the rank may see
-- it. Which tabs a rank may see is learned at the bank (the game says it for
-- the player's own rank) and from guild mates, each telling only about the
-- rank the roster gives them. Until that is known for the player's rank, no
-- tab is shown or kept. Learned the same way: which of those tabs the rank
-- may take items from. A tab it may see but take nothing from is one its
-- members ask officers for items from (Held.lua).
--
-- Messages (to the guild channel, like the rest of the sync):
--   V  with every hello and after a read: the sender's rank and the tabs it
--      may see, the gold, the tabs it may take from, and for each tab it
--      holds the read time and a hash.
--   B  one tab: when and by whom it was read, its name and its slots. Sent
--      after a read for tabs that changed, and to guild mates who hold an
--      older read and whose rank may see the tab.
--   Q  tabs the sender may see and wants a newer read of.

local Bank = {}
ns.Bank = Bank

Bank.SLOTS = 98 -- per tab
local WAIT = 2.5 -- seconds for a tab to arrive before moving on
local GAP = 0.3 -- between two requests
local CHANGE_DELAY = 2 -- after a deposit or withdrawal, before reading again
local FUTURE = 300 -- times further ahead than this are refused

local floor, random = math.floor, math.random
local pairs, ipairs, type, tonumber = pairs, ipairs, type, tonumber
local concat, sort = table.concat, table.sort
local To36, From36 = U.To36, U.From36

local function Bit(tab)
	return 2 ^ (tab - 1)
end

-- Whether a mask of tabs has a tab.
function Bank.Has(mask, tab)
	return type(mask) == "number" and type(tab) == "number" and floor(mask / Bit(tab)) % 2 == 1
end
local Has = Bank.Has

local function MaxTabs()
	return ns.Store.MAX_TABS
end

function Bank.Data(g)
	local b = g.bank
	if type(b) ~= "table" then
		b = {}
		g.bank = b
	end
	b.tabs = type(b.tabs) == "table" and b.tabs or {}
	b.view = type(b.view) == "table" and b.view or {}
	return b
end

--------------------------------------------------------------------------------
-- Who may see what
--------------------------------------------------------------------------------

-- The tabs a rank may see, as a mask, or nil while nobody has said.
function Bank.ViewMask(g, rank)
	local v = g and type(rank) == "number" and Bank.Data(g).view[rank]
	return v and v.m
end

-- The tabs a rank may take items from (at least one a day), as a mask, or
-- nil while nobody has said.
function Bank.TakeMask(g, rank)
	local v = g and type(rank) == "number" and Bank.Data(g).view[rank]
	return v and v.w
end

-- Whether the player's rank may see a tab but take nothing from it: its
-- items are asked of officers.
function Bank.AskOnly(g, tab)
	local rank = ns.Roster.MyRank()
	local take = Bank.TakeMask(g, rank)
	return take ~= nil and Has(Bank.ViewMask(g, rank), tab) and not Has(take, tab)
end

function Bank.MyMask(g)
	return Bank.ViewMask(g, ns.Roster.MyRank())
end

function Bank.CanView(g, tab)
	return Has(Bank.MyMask(g), tab)
end

-- Lets go of every tab the player may not see (all of them while that isn't
-- known for the player's rank).
function Bank.Forget(g)
	local rank = ns.Roster.MyRank()
	if not g or type(rank) ~= "number" then
		return
	end
	local b = Bank.Data(g)
	local dropped = false
	for tab in pairs(b.tabs) do
		if not Bank.CanView(g, tab) then
			b.tabs[tab] = nil
			dropped = true
		end
	end
	if dropped then
		ns.Fire("BANK")
	end
end

-- own: what the game said at the bank, which beats anything heard. take:
-- the tabs the rank may take from (nil when not said).
local function Learn(g, rank, mask, t, own, take)
	local view = Bank.Data(g).view
	local old = view[rank]
	if old and old.t >= t and not own then
		-- What we have, from someone who also says which tabs it may take from.
		if take and old.w == nil and old.m == mask then
			old.w = take
			return true
		end
		return false
	end
	if take == nil and old and old.m == mask then
		take = old.w -- (an older Guild Donor doesn't say)
	end
	view[rank] = { m = mask, t = t, w = take }
	if rank == ns.Roster.MyRank() then
		Bank.Forget(g)
	end
	return true
end

ns.On("ROSTER", function()
	Bank.Forget(ns.guild)
end)

--------------------------------------------------------------------------------
-- Items and encoding
--------------------------------------------------------------------------------

-- An item as kept: the item ID, or for items with more to them (an
-- enchantment, a suffix...) the item string. The level and specialization
-- of whoever looked (fields 9 and 10) are left out, so the same item is the
-- same everywhere.
function Bank.ItemKey(link)
	local text = type(link) == "string" and link:match("item:[%-%d:]+")
	if not text then
		return (U.ParseItem(link))
	end
	local f = U.Split(text:sub(6), ":")
	local id = tonumber(f[1])
	if not id then
		return nil
	end
	f[9], f[10] = "", ""
	local last = #f
	while last > 1 and (f[last] == "" or f[last] == "0") do
		last = last - 1
	end
	if last == 1 then
		return id
	end
	return "item:" .. concat(f, ":", 1, last)
end

function Bank.KeyID(key)
	if type(key) == "number" then
		return key
	end
	return type(key) == "string" and tonumber(key:match("^item:(%d+)")) or nil
end

-- What a tooltip or a link takes.
function Bank.Hyperlink(key)
	return type(key) == "number" and ("item:" .. key) or key
end

local function ItemCode(key)
	if type(key) == "number" then
		return To36(key)
	end
	return "!" .. U.Esc(key)
end

local function DecodeItem(code)
	if code:sub(1, 1) == "!" then
		local text = U.Unesc(code:sub(2))
		return text:match("^item:%d+[%-%d:]*$") and text or nil
	end
	local id = From36(code)
	return id and id > 0 and id or nil
end

local function IconCode(icon)
	if type(icon) == "number" then
		return To36(icon)
	elseif type(icon) == "string" and icon ~= "" then
		return "!" .. U.Esc(icon)
	end
	return ""
end

local function DecodeIcon(code)
	if not code or code == "" then
		return nil
	elseif code:sub(1, 1) == "!" then
		return U.Unesc(code:sub(2))
	end
	return From36(code)
end

-- Slots as "<slot>.<item>.<count>,..." in slot order (also what the hash is
-- of, so two clients holding the same tab have the same hash).
function Bank.EncodeSlots(slots)
	local parts = {}
	for slot = 1, Bank.SLOTS do
		local s = slots[slot]
		if s then
			parts[#parts + 1] = To36(slot) .. "." .. ItemCode(s.k) .. "." .. To36(s.c)
		end
	end
	return concat(parts, ",")
end

function Bank.DecodeSlots(text)
	local slots = {}
	if text == "" then
		return slots
	end
	for _, part in ipairs(U.Split(text, ",")) do
		local f = U.Split(part, ".")
		local slot, key, count = From36(f[1]), f[2] and DecodeItem(f[2]), From36(f[3])
		if #f ~= 3 or not slot or slot < 1 or slot > Bank.SLOTS or not key or not count or count < 1 or count > 100000 then
			return nil
		end
		slots[slot] = { k = key, c = count }
	end
	return slots
end

local function Snapshot(t, name, reader, icon, slots)
	return { t = t, n = name or "", r = reader or "", i = icon, s = slots, h = U.Hash(Bank.EncodeSlots(slots)) }
end

function Bank.EncodeTab(tab, snap)
	return "B" .. To36(tab) .. "," .. To36(snap.t) .. "," .. U.Esc(snap.n or "") .. "," .. U.Esc(snap.r or "") .. ","
		.. IconCode(snap.i) .. "|" .. Bank.EncodeSlots(snap.s)
end

--------------------------------------------------------------------------------
-- Sending
--------------------------------------------------------------------------------

local function Sharing()
	return ns.Sync.Enabled() and ns.guild ~= nil
end

local pending = {} -- [tab] = { timer, t }: a tab we mean to send

function Bank.SendTab(tab)
	local snap = ns.guild and Bank.Data(ns.guild).tabs[tab]
	if snap and Sharing() then
		ns.Comm.Send(Bank.EncodeTab(tab, snap), true)
	end
end

-- Sends a tab a little later, unless someone sends a read at least as new
-- first.
local function SendSoon(tab)
	local snap = Bank.Data(ns.guild).tabs[tab]
	if pending[tab] or not snap then
		return
	end
	local entry = { t = snap.t }
	entry.timer = C_Timer.NewTimer(1 + random() * 3, function()
		pending[tab] = nil
		Bank.SendTab(tab)
	end)
	pending[tab] = entry
end

function Bank.SendStamps()
	if not Sharing() then
		return
	end
	local g = ns.guild
	local b = Bank.Data(g)
	local rank = ns.Roster.MyRank()
	local v = type(rank) == "number" and b.view[rank]
	local head = v and (To36(rank) .. "," .. To36(v.m) .. "," .. To36(v.t)) or ",,"
	local money = b.money and (To36(b.money.c) .. "," .. To36(b.money.t)) or ","
	local take = v and v.w and To36(v.w) or ""
	local parts = { "V" .. head .. "," .. money .. "," .. take }
	local tabs = {}
	for tab in pairs(b.tabs) do
		tabs[#tabs + 1] = tab
	end
	sort(tabs)
	for _, tab in ipairs(tabs) do
		local snap = b.tabs[tab]
		parts[#parts + 1] = To36(tab) .. "." .. To36(snap.t) .. "." .. To36(snap.h)
	end
	ns.Comm.Send(concat(parts, ";"))
end

--------------------------------------------------------------------------------
-- Receiving
--------------------------------------------------------------------------------

local handlers = ns.Sync.handlers

local function SenderRank(sender)
	return ns.Roster.Rank(U.NameKey(sender))
end

function handlers.V(body, sender)
	local g = ns.guild
	if not g then
		return
	end
	local b = Bank.Data(g)
	local now = U.Now()
	local entries = U.Split(body, ";")
	local f = U.Split(entries[1], ",")
	local changed = false
	local senderRank = SenderRank(sender)
	local rank, mask, t = From36(f[1]), From36(f[2]), From36(f[3])
	-- Only what the sender says about its own rank counts.
	if rank and mask and t and t <= now + FUTURE and senderRank == rank then
		changed = Learn(g, rank, mask, t, false, From36(f[6])) or changed
	end
	local c, mt = From36(f[4]), From36(f[5])
	if c and mt and c >= 0 and mt <= now + FUTURE and (not b.money or mt > b.money.t) then
		b.money = { c = c, t = mt }
		changed = true
	end
	local theirs = {}
	for i = 2, #entries do
		local p = U.Split(entries[i], ".")
		local tab, st, sh = From36(p[1]), From36(p[2]), From36(p[3])
		if tab and st and sh and tab >= 1 and tab <= MaxTabs() then
			theirs[tab] = { t = st, h = sh }
		end
	end
	-- Tabs go to a sender that knows what its rank may see (it said so above).
	local senderMask = rank and senderRank == rank and Bank.ViewMask(g, senderRank) or nil
	local want = {}
	for tab = 1, MaxTabs() do
		local mine, other = b.tabs[tab], theirs[tab]
		if other and Bank.CanView(g, tab) then
			if mine and mine.h == other.h then
				if other.t > mine.t and other.t <= now + FUTURE then
					mine.t = other.t -- the same contents, seen later
					changed = true
				end
			elseif not mine or other.t > mine.t then
				want[#want + 1] = To36(tab) .. "." .. To36(mine and mine.t or 0)
			end
		end
		if mine and Has(senderMask, tab) and (not other or (mine.h ~= other.h and mine.t > other.t)) then
			SendSoon(tab)
		end
	end
	if #want > 0 then
		ns.Comm.Send("Q" .. concat(want, ";"))
	end
	if changed then
		ns.Fire("BANK")
	end
end

function handlers.Q(body, sender)
	local g = ns.guild
	if not g then
		return
	end
	local b = Bank.Data(g)
	local mask = Bank.ViewMask(g, SenderRank(sender))
	for _, entry in ipairs(U.Split(body, ";")) do
		local p = U.Split(entry, ".")
		local tab, t = From36(p[1]), From36(p[2])
		local mine = tab and b.tabs[tab]
		if mine and t and mine.t > t and Has(mask, tab) then
			SendSoon(tab)
		end
	end
end

function handlers.B(body)
	local g = ns.guild
	if not g then
		return
	end
	local head, content = body:match("^([^|]*)|(.*)$")
	if not head then
		return
	end
	local f = U.Split(head, ",")
	local tab, t = From36(f[1]), From36(f[2])
	if not tab or tab < 1 or tab > MaxTabs() or not t or t > U.Now() + FUTURE then
		return
	end
	local p = pending[tab]
	if p and t >= p.t then
		p.timer:Cancel()
		pending[tab] = nil
	end
	-- A tab this player's rank may not see isn't kept.
	if not Bank.CanView(g, tab) then
		return
	end
	local b = Bank.Data(g)
	local mine = b.tabs[tab]
	if mine and mine.t >= t then
		return
	end
	local slots = Bank.DecodeSlots(content)
	if not slots then
		return
	end
	b.tabs[tab] = Snapshot(t, U.Unesc(f[3] or ""), U.Unesc(f[4] or ""), DecodeIcon(f[5]), slots)
	ns.Fire("BANK")
end

--------------------------------------------------------------------------------
-- Reading at the bank
--------------------------------------------------------------------------------

local open = false
local queue = {}
local waiting -- the tab we asked for
local waitTimer, changeTimer
local changed = {} -- [tab] = true: read with new contents, to send
-- The game has sent tab contents since the bank opened: the tab the bank
-- window shows, which the window asks for itself. (On Forever, asking
-- again for that tab gets no answer.)
local slotsSent = false

local function ReadMoney(g)
	local copper = GetGuildBankMoney and GetGuildBankMoney()
	if type(copper) ~= "number" then
		return
	end
	local b = Bank.Data(g)
	local was = b.money and b.money.c
	b.money = { c = copper, t = U.Now() }
	return was ~= copper
end

local function ReadTab(g, tab)
	local slots = {}
	for slot = 1, Bank.SLOTS do
		local link = GetGuildBankItemLink(tab, slot)
		if link then
			local _, count = GetGuildBankItemInfo(tab, slot)
			local key = Bank.ItemKey(link)
			if key then
				slots[slot] = { k = key, c = count or 1 }
			end
		end
	end
	local name, icon = GetGuildBankTabInfo(tab)
	local snap = Snapshot(U.Now(), name, U.PlayerName(), icon, slots)
	local b = Bank.Data(g)
	local old = b.tabs[tab]
	b.tabs[tab] = snap
	if not old or old.h ~= snap.h or old.n ~= snap.n then
		changed[tab] = true
	end
end

-- Sends what changed, and the stamps so everyone can compare.
local function Finish()
	local g = ns.guild
	if not g then
		return
	end
	ReadMoney(g)
	local tabs = {}
	for tab in pairs(changed) do
		tabs[#tabs + 1] = tab
	end
	changed = {}
	sort(tabs)
	for _, tab in ipairs(tabs) do
		Bank.SendTab(tab)
	end
	Bank.SendStamps()
	ns.Fire("BANK")
end

local function Next()
	waiting = table.remove(queue, 1)
	if not waiting then
		Finish()
		return
	end
	QueryGuildBankTab(waiting)
	if waitTimer then
		waitTimer:Cancel()
	end
	waitTimer = C_Timer.NewTimer(WAIT, function()
		waitTimer = nil
		local tab = waiting
		waiting = nil
		local current = GetCurrentGuildBankTab and GetCurrentGuildBankTab()
		if tab == current and slotsSent and ns.guild then
			-- The tab on show, which the game already sent: read as it stands.
			ReadTab(ns.guild, tab)
		else
			-- No answer: leave this tab as it was rather than read it empty.
			ns.Debug("no answer for bank tab %s", tostring(tab))
		end
		Next()
	end)
end

-- Every tab the player may see, after noting which those are.
function Bank.ReadAll()
	local g = ns.guild
	if not g or not open then
		return
	end
	local count = GetNumGuildBankTabs and GetNumGuildBankTabs() or 0
	if count == 0 then
		return -- the bank hasn't loaded its tabs
	end
	local mask, take, known, tabs = 0, 0, true, {}
	for tab = 1, math.min(count, MaxTabs()) do
		local _, _, viewable, _, withdrawals = GetGuildBankTabInfo(tab)
		if viewable then
			mask = mask + Bit(tab)
			tabs[#tabs + 1] = tab
			-- Items a day the rank may take out (0: none, so they're asked for).
			withdrawals = tonumber(withdrawals)
			if not withdrawals then
				known = false
			elseif withdrawals ~= 0 then
				take = take + Bit(tab)
			end
		end
	end
	local rank = ns.Roster.MyRank()
	if type(rank) == "number" then
		Learn(g, rank, mask, U.Now(), true, known and take or nil)
	end
	local busy = waiting ~= nil or #queue > 0
	for _, tab in ipairs(tabs) do
		local already = tab == waiting
		for _, queued in ipairs(queue) do
			already = already or queued == tab
		end
		if not already then
			queue[#queue + 1] = tab
		end
	end
	if not busy then
		Next()
	end
end

function Bank.Opened()
	open = true
	Bank.ReadAll()
end

function Bank.Closed()
	open = false
	slotsSent = false
	if changeTimer then
		changeTimer:Cancel()
		changeTimer = nil
	end
	if waitTimer then
		waitTimer:Cancel()
		waitTimer = nil
	end
	local had = waiting ~= nil or #queue > 0 or next(changed) ~= nil
	waiting, queue = nil, {}
	if had then
		Finish()
	end
end

-- A deposit or withdrawal: the tab on show and the gold are read again.
local function Soon()
	if changeTimer then
		changeTimer:Cancel()
	end
	changeTimer = C_Timer.NewTimer(CHANGE_DELAY, function()
		changeTimer = nil
		local g = ns.guild
		if not open or not g or waiting or #queue > 0 then
			return
		end
		local tab = GetCurrentGuildBankTab and GetCurrentGuildBankTab()
		if tab and Bank.CanView(g, tab) then
			ReadTab(g, tab)
		end
		Finish()
	end)
end

-- GUILDBANKBAGSLOTS_CHANGED: true when it was the answer to our request
-- (then it isn't a deposit or withdrawal).
function Bank.SlotsChanged()
	-- (Before Bank.Opened too: the window's own request is answered first.)
	slotsSent = true
	if not open then
		return false
	end
	if waiting then
		local tab = waiting
		waiting = nil
		if waitTimer then
			waitTimer:Cancel()
			waitTimer = nil
		end
		if ns.guild then
			ReadTab(ns.guild, tab)
		end
		C_Timer.After(GAP, Next)
		return true
	end
	Soon()
	return false
end

-- GUILDBANK_UPDATE_MONEY
function Bank.MoneyChanged()
	if open then
		Soon()
	end
end

--------------------------------------------------------------------------------
-- For the Bank page
--------------------------------------------------------------------------------

-- Every item in the tabs the player may see, stacks merged:
-- { key, count, stacks, tabs = { [tab] = { c, n } }, tabCount }.
function Bank.Combined(g)
	local b = Bank.Data(g)
	local byKey, rows = {}, {}
	for tab, snap in pairs(b.tabs) do
		if Bank.CanView(g, tab) then
			for _, s in pairs(snap.s) do
				local r = byKey[s.k]
				if not r then
					r = { key = s.k, count = 0, stacks = 0, tabs = {}, tabCount = 0 }
					byKey[s.k] = r
					rows[#rows + 1] = r
				end
				r.count = r.count + s.c
				r.stacks = r.stacks + 1
				local inTab = r.tabs[tab]
				if not inTab then
					inTab = { c = 0, n = 0 }
					r.tabs[tab] = inTab
					r.tabCount = r.tabCount + 1
				end
				inTab.c = inTab.c + s.c
				inTab.n = inTab.n + 1
			end
		end
	end
	return rows
end

-- How many of an item (by item ID) the tabs the player may see held when
-- last read: the count, { [tab] = when it was read }, and the oldest read.
function Bank.Holding(g, id)
	local count, tabs, oldest = 0, {}, nil
	for tab, snap in pairs(Bank.Data(g).tabs) do
		if Bank.CanView(g, tab) then
			for _, s in pairs(snap.s) do
				if Bank.KeyID(s.k) == id then
					count = count + s.c
					if not tabs[tab] then
						tabs[tab] = snap.t
						if not oldest or snap.t < oldest then
							oldest = snap.t
						end
					end
				end
			end
		end
	end
	return count, tabs, oldest
end

-- Where an item (by item ID) is in tabs the player's rank may only ask for,
-- when last read: the count, and { [tab] = count }.
function Bank.AskOnlyHolding(g, id)
	local count, tabs = 0, {}
	for tab, snap in pairs(Bank.Data(g).tabs) do
		if Bank.AskOnly(g, tab) then
			for _, s in pairs(snap.s) do
				if Bank.KeyID(s.k) == id then
					count = count + s.c
					tabs[tab] = (tabs[tab] or 0) + s.c
				end
			end
		end
	end
	return count, tabs
end

function Bank.TabName(g, tab)
	local snap = g and Bank.Data(g).tabs[tab]
	if snap and snap.n and snap.n ~= "" then
		return snap.n
	end
	return L["Tab %d"]:format(tab)
end
