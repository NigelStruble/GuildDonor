local _, ns = ...
local L, U = ns.L, ns.U

-- Items held for the guild: kept in a member's own bags (an officer keeping
-- something valuable safe, say) but listed for guild mates to see and ask
-- for. The holder decides who gets them: a trade or mail to someone who
-- asked marks their request given, or the holder marks it by hand. Points
-- move when an item changes hands, as with the bank: the holder earns it as
-- a deposit and the one who asked pays for it as a withdrawal. Putting a
-- held item in the real guild bank takes it off the list (the bank log then
-- counts the deposit as usual).
--
-- Records, kept in g.held and shared like officer records (immutable, an ID,
-- author a and time t on each):
--   k = "hold": i (item), c (how many the author holds for the guild now; 0
--               ends it), r (note), w (why it went down by itself: "b" put
--               in the guild bank, "g" gone from the holder's bags, "f"
--               given to someone who asked)
--   k = "ask":  h (the holder's name key), i, c, r (note)
--   k = "give": ref (the ask), n (who asked), i, c, w (how: "t" trade, "m"
--               mail, "x" marked by hand)
--   k = "drop": ref, r: an ask cancelled by whoever asked, declined by the
--               holder or removed by an officer; a give taken back by its
--               holder or an officer; a hold taken down by an officer.
--
-- Who counts: a hold is about its author's own bags, an ask is its author's,
-- a give counts only from the holder the ask was made to, and a drop only
-- from the people named above. A client takes a record from its author, or
-- passed on by an officer (as officer records are), so nobody can make up
-- records for someone else.

local H = {}
ns.Held = H

local pairs, ipairs, type, tonumber, tostring = pairs, ipairs, type, tonumber, tostring
local floor, min, max = math.floor, math.min, math.max

local MAX_NOTE = 80
local MAX_COUNT = 10000
local BANK_GRACE = 5 -- seconds after the guild bank closes that a drop still counts as put in it
local SETTLE = 2 -- seconds bags are left to settle before held items are counted
local AFTER_HANDOVER = 3 -- seconds after a trade or mail before counting again

H.KINDS = { hold = true, ask = true, give = true, drop = true }
local WHY = { b = true, g = true, f = true }
local HOW = { t = true, m = true, x = true }

local cache = setmetatable({}, { __mode = "k" }) -- [guild] = state
local pending = {} -- records waiting for the roster: { g, records, sender }

ns.On("CHANGED", function(g)
	cache[g] = nil
end)
ns.On("ROSTER", function()
	for g in pairs(cache) do
		cache[g] = nil
	end
end)

local function Clean(value)
	if issecretvalue and issecretvalue(value) then
		return nil
	end
	return value
end

local function Canon(g, name)
	return ns.Stats.Canon(g, U.NameKey(name))
end
H.Canon = Canon

local function Me(g)
	return Canon(g, U.PlayerName())
end
H.Me = Me

local function IsOfficer(g, key)
	return ns.Officer.IsOfficerRank(g, ns.Roster.Rank(key))
end

local function ItemText(id, count)
	local link = U.ItemLink(id) or ns.Values.Name(id) or ("item " .. tostring(id))
	if count and count > 1 then
		return count .. "x " .. link
	end
	return link
end
H.ItemText = ItemText

function H.Owned(id)
	local Count = C_Item and C_Item.GetItemCount or GetItemCount
	if not Count or not id then
		return 0
	end
	local ok, n = pcall(Count, id, true)
	return ok and tonumber(Clean(n)) or 0
end

--------------------------------------------------------------------------------
-- Records
--------------------------------------------------------------------------------

local function Whole(c)
	return type(c) == "number" and c == floor(c) and c >= 0 and c <= MAX_COUNT
end

function H.Valid(rec)
	if type(rec) ~= "table" or type(rec.id) ~= "string" or #rec.id > 24 or not H.KINDS[rec.k] then
		return false
	end
	if type(rec.a) ~= "string" or rec.a == "" or #rec.a > 64 or type(rec.t) ~= "number" then
		return false
	end
	if rec.r ~= nil and (type(rec.r) ~= "string" or #rec.r > MAX_NOTE) then
		return false
	end
	if rec.k == "hold" then
		return type(rec.i) == "number" and Whole(rec.c) and (rec.w == nil or WHY[rec.w] == true)
	elseif rec.k == "ask" then
		return type(rec.h) == "string" and rec.h ~= "" and #rec.h <= 64 and type(rec.i) == "number"
			and Whole(rec.c) and rec.c > 0
	elseif rec.k == "give" then
		return type(rec.ref) == "string" and type(rec.n) == "string" and type(rec.i) == "number"
			and Whole(rec.c) and rec.c > 0 and (rec.w == nil or HOW[rec.w] == true)
	end
	return type(rec.ref) == "string" -- drop
end

-- Records in the order they were made: by time, and by each client's own
-- counter within a second.
local function Seq(rec)
	return U.From36(rec.id:match("%-(%w+)$") or "") or 0
end
local function Before(a, b)
	if a.t ~= b.t then
		return a.t < b.t
	end
	local an, bn = a.id:match("^(.-)%-") or "", b.id:match("^(.-)%-") or ""
	if an ~= bn then
		return an < bn
	end
	return Seq(a) < Seq(b)
end

--------------------------------------------------------------------------------
-- What is held and asked for, worked out from the records
--------------------------------------------------------------------------------

-- The state: listings[holder .. "|" .. item] = { holder, i, c, r, w, t, since,
-- by (an officer who took it down), open (requests waiting), wanted (how many
-- they ask for) }; list (listings with something held); asks[id] and
-- askList (newest first) = { id, rec, asker, holder, i, c, r, t, given,
-- gives, state ("open", "done", "cancelled", "declined", "removed", "gone"),
-- closedAt, closedBy, why }; gives = { id, rec, holder, asker, i, c, t, w }
-- (the ones that count, for points).
function H.State(g)
	local st = cache[g]
	if st then
		return st
	end
	st = { listings = {}, list = {}, asks = {}, askList = {}, gives = {} }
	local byID = g.held or {}
	local records = {}
	for _, rec in pairs(byID) do
		records[#records + 1] = rec
	end
	table.sort(records, Before)

	-- Drops that count: the first by someone allowed to make it.
	local dropped = {}
	for _, rec in ipairs(records) do
		local target = rec.k == "drop" and byID[rec.ref]
		if target and not dropped[rec.ref] then
			local who = Canon(g, rec.a)
			local ok
			if target.k == "ask" then
				ok = who == Canon(g, target.a) or who == ns.Stats.Canon(g, target.h) or IsOfficer(g, who)
			elseif target.k == "give" then
				ok = who == Canon(g, target.a) or IsOfficer(g, who)
			elseif target.k == "hold" then
				ok = IsOfficer(g, who)
			end
			if ok then
				dropped[rec.ref] = rec
			end
		end
	end
	st.dropped = dropped

	-- Listings: each holder's newest word on each item.
	for _, rec in ipairs(records) do
		local entry
		if rec.k == "hold" then
			local holder = Canon(g, rec.a)
			entry = { holder = holder, i = rec.i, c = rec.c, r = rec.r, w = rec.w, t = rec.t, rec = rec }
		elseif rec.k == "drop" and dropped[rec.ref] == rec and byID[rec.ref].k == "hold" then
			local target = byID[rec.ref]
			local holder = Canon(g, target.a)
			local now = st.listings[holder .. "|" .. target.i]
			if now and now.rec == target then
				entry = { holder = holder, i = target.i, c = 0, r = target.r, w = "o", by = rec.a, t = rec.t, rec = rec }
			end
		end
		if entry then
			local key = entry.holder .. "|" .. entry.i
			local before = st.listings[key]
			entry.key = key
			entry.since = (before and before.c > 0) and before.since or entry.t
			entry.open, entry.wanted = 0, 0
			st.listings[key] = entry
		end
	end

	-- Requests and what was given for them.
	for _, rec in ipairs(records) do
		if rec.k == "ask" then
			local a = {
				id = rec.id, rec = rec, asker = Canon(g, rec.a), holder = ns.Stats.Canon(g, rec.h),
				i = rec.i, c = rec.c, r = rec.r, t = rec.t, given = 0, gives = {},
			}
			st.asks[rec.id] = a
			st.askList[#st.askList + 1] = a
		end
	end
	for _, rec in ipairs(records) do
		local a = rec.k == "give" and not dropped[rec.id] and st.asks[rec.ref]
		if a and Canon(g, rec.a) == a.holder and rec.i == a.i and ns.Stats.Canon(g, rec.n) == a.asker then
			local c = min(rec.c, a.c - a.given)
			if c > 0 then
				a.given = a.given + c
				local give = { id = rec.id, rec = rec, holder = a.holder, asker = a.asker, i = a.i, c = c, t = rec.t, w = rec.w, ask = a }
				a.gives[#a.gives + 1] = give
				a.lastGive = rec.t
				st.gives[#st.gives + 1] = give
			end
		end
	end
	for _, a in ipairs(st.askList) do
		local drop = dropped[a.id]
		local listing = st.listings[a.holder .. "|" .. a.i]
		if drop then
			local who = Canon(g, drop.a)
			a.state = who == a.asker and "cancelled" or who == a.holder and "declined" or "removed"
			a.closedAt, a.closedBy, a.note = drop.t, drop.a, drop.r
		elseif a.given >= a.c then
			a.state, a.closedAt = "done", a.lastGive
		elseif not listing or listing.c == 0 then
			a.state = "gone"
			a.why = listing and listing.w
			a.closedAt = listing and listing.t or a.t
		else
			a.state = "open"
			listing.open = listing.open + 1
			listing.wanted = listing.wanted + a.c - a.given
		end
		a.open = a.state == "open"
	end
	table.sort(st.askList, function(a, b) return Before(b.rec, a.rec) end)

	for _, listing in pairs(st.listings) do
		if listing.c > 0 then
			st.list[#st.list + 1] = listing
		end
	end
	cache[g] = st
	return st
end

-- What each member holds of an item, most first.
function H.ForItem(g, id)
	local list = {}
	for _, listing in ipairs(H.State(g).list) do
		if listing.i == id then
			list[#list + 1] = listing
		end
	end
	table.sort(list, function(a, b)
		if a.c ~= b.c then return a.c > b.c end
		return a.holder < b.holder
	end)
	return list
end

-- Requests waiting on the player as holder.
function H.Waiting(g)
	local me, list = Me(g), {}
	for _, a in ipairs(H.State(g).askList) do
		if a.open and a.holder == me then
			list[#list + 1] = a
		end
	end
	return list
end

-- Items given for requests, for points (Stats.lua).
function H.Gives(g)
	return H.State(g).gives
end

local STATES = {
	open = L["Waiting"], done = L["Given"], cancelled = L["Cancelled"], declined = L["Declined"],
	removed = L["Removed by an officer"],
}
local HOW_TEXT = { t = L["by trade"], m = L["by mail"], x = L["by hand"] }
H.HOW_TEXT = HOW_TEXT

-- A request's state in words.
function H.StateText(a)
	if a.state == "gone" then
		return a.why == "b" and L["Put in the guild bank"] or L["No longer held"]
	end
	local text = STATES[a.state] or a.state
	if a.state == "done" then
		local last = a.gives[#a.gives]
		if last and HOW_TEXT[last.w] then
			text = text .. " " .. HOW_TEXT[last.w]
		end
	elseif a.given > 0 then
		text = text .. " " .. L["(%d of %d given)"]:format(a.given, a.c)
	end
	return text
end

--------------------------------------------------------------------------------
-- Records from others
--------------------------------------------------------------------------------

local told = {} -- [ask id] = true: the holder has been told about it this session

local function Ping()
	if PlaySound and SOUNDKIT and SOUNDKIT.TELL_MESSAGE then
		PlaySound(SOUNDKIT.TELL_MESSAGE)
	end
end

-- "Mage Jones asks for 2x [Flask] (for Saturday)"
local function AskText(g, a)
	return L["%s asks for %s%s"]:format(ns.Stats.DisplayName(g, a.asker), ItemText(a.i, a.c - a.given),
		a.r and (" (" .. a.r .. ")") or "")
end

-- Tells the player about records that concern them.
local function Tell(g, records)
	local st = H.State(g)
	local me = Me(g)
	local function Name(key)
		return ns.Stats.DisplayName(g, key)
	end
	for _, rec in ipairs(records) do
		local who = Canon(g, rec.a)
		if who ~= me then
			if rec.k == "ask" then
				local a = st.asks[rec.id]
				if a and a.open and a.holder == me and not told[a.id] then
					told[a.id] = true
					U.Print(L["Request: %s. Trade or mail it to them and Guild Donor marks it given (/donor held)."],
						AskText(g, a))
					Ping()
				end
			elseif rec.k == "give" then
				local a = st.asks[rec.ref]
				if a and a.asker == me and not st.dropped[rec.id] then
					U.Print(L["%s gave you %s %s."], Name(a.holder), ItemText(rec.i, rec.c), HOW_TEXT[rec.w] or "")
				end
			elseif rec.k == "drop" then
				local target = g.held[rec.ref]
				local a = st.asks[rec.ref]
				if a and a.asker == me and st.dropped[rec.ref] == rec then
					if a.state == "declined" then
						U.Print(L["%s declined your request for %s."], Name(a.holder), ItemText(a.i, a.c))
					else
						U.Print(L["%s (an officer) removed your request for %s."], rec.a, ItemText(a.i, a.c))
					end
				elseif target and target.k == "hold" and Canon(g, target.a) == me and st.dropped[rec.ref] == rec then
					U.Print(L["%s (an officer) took %s off the held list."], rec.a, ItemText(target.i))
				elseif target and target.k == "give" and st.dropped[rec.ref] == rec
					and (ns.Stats.Canon(g, target.n) == me or Canon(g, target.a) == me) then
					U.Print(L["%s took back the handover of %s; it no longer counts for points."], rec.a, ItemText(target.i, target.c))
				end
			elseif rec.k == "hold" and rec.c == 0 then
				for _, a in ipairs(st.askList) do
					if a.state == "gone" and a.asker == me and a.holder == who and a.i == rec.i and a.closedAt == rec.t then
						if rec.w == "b" then
							U.Print(L["%s put %s in the guild bank, so your request for it is closed."], Name(who), ItemText(a.i))
						else
							U.Print(L["%s no longer holds %s, so your request for it is closed."], Name(who), ItemText(a.i))
						end
					end
				end
			end
		end
	end
end

-- Takes records that came from a sender (their name as the message gave
-- it): the sender's own, or any from an officer. Returns how many were new.
function H.Receive(g, records, sender)
	if not ns.Roster.loaded then
		pending[#pending + 1] = { g = g, records = records, sender = sender }
		return 0
	end
	local from = Canon(g, sender)
	local officer = IsOfficer(g, from)
	local added = {}
	for _, rec in ipairs(records) do
		if H.Valid(rec) and not g.held[rec.id] then
			if officer or Canon(g, rec.a) == from then
				g.held[rec.id] = rec
				added[#added + 1] = rec
			else
				ns.Debug("held record by %s from %s ignored", tostring(rec.a), tostring(sender))
			end
		end
	end
	if #added > 0 then
		cache[g] = nil
		ns.Store.Changed(g, "held")
		Tell(g, added)
	end
	return #added
end

ns.On("ROSTER", function()
	if #pending == 0 or not ns.Roster.loaded then
		return
	end
	local waiting = pending
	pending = {}
	for _, item in ipairs(waiting) do
		H.Receive(item.g, item.records, item.sender)
	end
end)

--------------------------------------------------------------------------------
-- Records from this player
--------------------------------------------------------------------------------

local function Add(rec)
	local g = ns.guild
	if not g then
		U.Print(L["You are not in a guild."])
		return nil
	end
	g.held = g.held or {}
	g.seq = (g.seq or 0) + 1
	rec.id = ns.Store.Node() .. "-" .. U.To36(g.seq)
	rec.a = U.PlayerName()
	rec.t = U.Now()
	if rec.r then
		rec.r = tostring(rec.r):sub(1, MAX_NOTE)
		if rec.r == "" then
			rec.r = nil
		end
	end
	g.held[rec.id] = rec
	cache[g] = nil
	ns.Store.Changed(g, "held")
	ns.Fire("HELD_ADDED", g, rec)
	return rec
end

local seen = {} -- [item] = how many the player had when last counted this session

-- Lists count of an item from the player's bags (or bank) for the guild, or
-- changes how many; count 0 ends it.
function H.List(id, count, note)
	local g = ns.guild
	if not g then
		U.Print(L["You are not in a guild."])
		return nil
	end
	id = U.ParseItem(id)
	count = tonumber(count)
	if not id then
		U.Print(L["Shift-click an item in your bags to put it in the Item box."])
		return nil
	end
	if not count or count ~= floor(count) or count < 0 or count > MAX_COUNT then
		U.Print(L["Give how many you hold for the guild, like 1."])
		return nil
	end
	local listing = H.State(g).listings[Me(g) .. "|" .. id]
	if count == 0 then
		if not listing or listing.c == 0 then
			U.Print(L["You don't hold %s for the guild."], ItemText(id))
			return nil
		end
		local rec = Add({ k = "hold", i = id, c = 0, r = listing.r })
		if rec then
			U.Print(L["You no longer hold %s for the guild."], ItemText(id))
		end
		return rec
	end
	if not ns.Values.Depositable(id) then
		U.Print(L["%s binds to whoever has it, so it can't be given to a guild mate."], ItemText(id))
		return nil
	end
	local owned = H.Owned(id)
	if owned < count then
		U.Print(L["You only have %d of %s."], owned, ItemText(id))
		return nil
	end
	seen[id] = owned
	if note == nil and listing then
		note = listing.r
	end
	local rec = Add({ k = "hold", i = id, c = count, r = note })
	if rec then
		U.Print(L["You hold %s for the guild. Guild mates can see it and ask for it."], ItemText(id, count))
	end
	return rec
end

-- Asks a holder (name key) for count of an item they hold.
function H.Ask(holder, id, count, note)
	local g = ns.guild
	if not g then
		U.Print(L["You are not in a guild."])
		return nil
	end
	local st = H.State(g)
	holder = ns.Stats.Canon(g, holder)
	local listing = st.listings[tostring(holder) .. "|" .. tostring(id)]
	if not listing or listing.c == 0 then
		U.Print(L["That item isn't held for the guild any more."])
		return nil
	end
	local me = Me(g)
	if holder == me then
		U.Print(L["You hold that one yourself."])
		return nil
	end
	for _, a in ipairs(st.askList) do
		if a.open and a.asker == me and a.holder == holder and a.i == id then
			U.Print(L["You already asked %s for %s."], ns.Stats.DisplayName(g, holder), ItemText(id))
			return nil
		end
	end
	count = floor(tonumber(count) or 1)
	count = U.Clamp(count, 1, listing.c)
	local rec = Add({ k = "ask", h = holder, i = id, c = count, r = note })
	if rec then
		U.Print(L["You asked %s for %s. They'll see it when Guild Donor hears from you both."],
			ns.Stats.DisplayName(g, holder), ItemText(id, count))
	end
	return rec
end

-- The holder hands over count for a request (how: "t", "m" or "x"); the
-- listing goes down by as many.
function H.Give(askID, count, how)
	local g = ns.guild
	if not g then
		return nil
	end
	local st = H.State(g)
	local a = st.asks[askID]
	if not a or not a.open or a.holder ~= Me(g) then
		U.Print(L["That request isn't waiting on you."])
		return nil
	end
	count = U.Clamp(floor(tonumber(count) or (a.c - a.given)), 1, a.c - a.given)
	local listing = st.listings[a.holder .. "|" .. a.i]
	local rec = Add({ k = "give", ref = a.id, n = a.asker, i = a.i, c = count, w = how or "x" })
	if rec and listing then
		Add({ k = "hold", i = a.i, c = max(0, listing.c - count), r = listing.r, w = "f" })
		-- What was handed over is expected to leave the bags; anything more
		-- that leaves still counts as a drop.
		if seen[a.i] then
			seen[a.i] = seen[a.i] - count
		end
	end
	if rec then
		U.Print(L["%s given to %s %s; their request is marked given."], ItemText(a.i, count),
			ns.Stats.DisplayName(g, a.asker), HOW_TEXT[how or "x"])
	end
	return rec
end

local function Drop(ref, reason)
	return Add({ k = "drop", ref = ref, r = reason })
end

-- Whoever asked takes the request back.
function H.Cancel(askID)
	local g = ns.guild
	local a = g and H.State(g).asks[askID]
	if not a or not a.open or a.asker ~= Me(g) then
		return nil
	end
	return Drop(askID)
end

-- The holder says no.
function H.Decline(askID, reason)
	local g = ns.guild
	local a = g and H.State(g).asks[askID]
	if not a or not a.open or a.holder ~= Me(g) then
		return nil
	end
	return Drop(askID, reason)
end

-- An officer removes a request, takes a listing down, or takes back what was
-- given for a request (it then counts for no points). A holder may take back
-- their own handover too (marked by mistake, say).
function H.Remove(id, reason)
	local g = ns.guild
	local rec = g and g.held[id]
	if not rec then
		return nil
	end
	local me = Me(g)
	local officer = ns.Officer.PlayerIsOfficer(g)
	if not officer and not (rec.k == "give" and Canon(g, rec.a) == me) then
		U.Print(L["Only officers can do that."])
		return nil
	end
	if H.State(g).dropped[id] then
		return nil
	end
	return Drop(id, reason)
end

-- Takes back every handover for a request.
function H.TakeBack(askID, reason)
	local g = ns.guild
	local a = g and H.State(g).asks[askID]
	if not a then
		return 0
	end
	local count = 0
	for _, give in ipairs(a.gives) do
		if H.Remove(give.id, reason) then
			count = count + 1
		end
	end
	return count
end

--------------------------------------------------------------------------------
-- Noticing handovers: trades, mail and the guild bank
--------------------------------------------------------------------------------

local trade -- { partner (name key), items = { [item] = count } } while a trade is open
local mail -- { to, items } between sending a mail and the game saying it went
local mailOpen = false
local bankClosedAt = -math.huge
local busyUntil = 0
local checkTimer

-- A unit's name key, with its surname when the roster knows it by one.
local function UnitKey(unit)
	local first, second = UnitName(unit)
	local name, extra = Clean(first), Clean(second)
	if type(name) ~= "string" or name == "" then
		return nil
	end
	local key = U.NameKey(name)
	if type(extra) == "string" and extra ~= "" then
		local full = key .. " " .. extra:lower()
		if ns.Roster.Find(full) then
			return full
		end
	end
	return key
end

-- Items handed to someone (name key): fills their open requests to the
-- player, oldest first.
local function Handed(to, items, how)
	local g = ns.guild
	if not g or not to then
		return
	end
	to = ns.Stats.Canon(g, to)
	local me = Me(g)
	for id, count in pairs(items) do
		local asks = {}
		for _, a in ipairs(H.State(g).askList) do
			if a.open and a.holder == me and a.asker == to and a.i == id then
				asks[#asks + 1] = a
			end
		end
		table.sort(asks, function(a, b) return Before(a.rec, b.rec) end)
		local left = count
		for _, a in ipairs(asks) do
			local c = min(left, a.c - a.given)
			if c > 0 and H.Give(a.id, c, how) then
				left = left - c
			end
		end
	end
end

local function TradeItems()
	local items = {}
	for slot = 1, (MAX_TRADABLE_ITEMS or 6) do
		local link = Clean(GetTradePlayerItemLink and GetTradePlayerItemLink(slot))
		local id = link and U.ParseItem(link)
		if id then
			local _, _, count = GetTradePlayerItemInfo(slot)
			count = tonumber(Clean(count)) or 1
			items[id] = (items[id] or 0) + max(1, count)
		end
	end
	return items
end

local function MailItems()
	local items = {}
	for slot = 1, (ATTACHMENTS_MAX_SEND or 12) do
		local _, itemID, _, count = GetSendMailItem(slot)
		local id = Clean(itemID)
		if type(id) == "number" then
			items[id] = (items[id] or 0) + max(1, tonumber(Clean(count)) or 1)
		end
	end
	return items
end

local MAIL_WAIT = 30 -- a sent mail the game never answered for is forgotten after this

local function Busy()
	return trade ~= nil or (mail ~= nil and GetTime() - mail.at < MAIL_WAIT) or mailOpen or GetTime() < busyUntil
		or (TradeFrame and TradeFrame:IsShown()) or false
end

-- Held items the player no longer has go down to what they have: once
-- bags have settled, and only for a drop seen this session (the bank's
-- contents can be unknown right after logging in).
function H.Check()
	local g = ns.guild
	if not g or Busy() then
		return
	end
	local me = Me(g)
	local bank = (ns.Scan.IsOpen() or GetTime() - bankClosedAt < BANK_GRACE) and "b" or "g"
	for _, listing in pairs(H.State(g).listings) do
		if listing.holder == me and listing.c > 0 then
			local now = H.Owned(listing.i)
			local before = seen[listing.i]
			seen[listing.i] = now
			if before and now < before and now < listing.c then
				if Add({ k = "hold", i = listing.i, c = now, r = listing.r, w = bank }) then
					if bank == "b" then
						U.Print(L["You put %s in the guild bank; %d still held for the guild."], ItemText(listing.i), now)
					else
						U.Print(L["You no longer have all of %s; %d still held for the guild."], ItemText(listing.i), now)
					end
				end
			end
		end
	end
end

local function Later(delay)
	if checkTimer then
		checkTimer:Cancel()
	end
	checkTimer = C_Timer.NewTimer(delay or SETTLE, function()
		checkTimer = nil
		H.Check()
	end)
end
H.Later = Later

local events = {}

function events.TRADE_SHOW()
	trade = { partner = UnitKey("NPC"), items = {} }
end

function events.TRADE_PLAYER_ITEM_CHANGED()
	if trade then
		trade.items = TradeItems()
	end
end

function events.TRADE_ACCEPT_UPDATE()
	if trade then
		trade.items = TradeItems()
		trade.partner = trade.partner or UnitKey("NPC")
	end
end

-- The trade window can close before or after the game says the trade went
-- through, so what was in it is kept a moment.
function events.TRADE_CLOSED()
	local closing = trade
	if closing then
		closing.closed = true
		C_Timer.After(AFTER_HANDOVER, function()
			if trade == closing then
				trade = nil
				Later()
			end
		end)
	end
	busyUntil = GetTime() + AFTER_HANDOVER
end

function events.UI_INFO_MESSAGE(...)
	for i = 1, select("#", ...) do
		if select(i, ...) == ERR_TRADE_COMPLETE and ERR_TRADE_COMPLETE then
			local done = trade
			trade = nil
			if done and done.partner then
				Handed(done.partner, done.items, "t")
			end
			busyUntil = GetTime() + AFTER_HANDOVER
			Later(AFTER_HANDOVER + 0.5)
			return
		end
	end
end

-- What the send slots held when they last changed: the game may have
-- cleared them by the time SendMail's hook runs (the event saying so comes
-- later).
local attached = {}

function events.MAIL_SEND_INFO_UPDATE()
	attached = MailItems()
end

local function Sending(recipient)
	local to = Clean(recipient)
	local items = MailItems()
	if next(items) == nil then
		items = attached
	end
	attached = {}
	mail = type(to) == "string" and to ~= "" and { to = U.NameKey(to), items = items, at = GetTime() } or nil
end

function events.MAIL_SEND_SUCCESS()
	local sent = mail
	mail = nil
	if sent then
		Handed(sent.to, sent.items, "m")
	end
	busyUntil = GetTime() + AFTER_HANDOVER
	Later(AFTER_HANDOVER + 0.5)
end

function events.MAIL_FAILED()
	mail = nil
end

-- Bags, by whichever names this client has.
local function Bags()
	local C = C_Container or {}
	return {
		slots = C.GetContainerNumSlots or GetContainerNumSlots,
		id = C.GetContainerItemID or GetContainerItemID,
		info = function(bag, slot)
			if C.GetContainerItemInfo then
				local info = C.GetContainerItemInfo(bag, slot)
				return info and info.stackCount, info and info.isLocked
			end
			local _, count, locked = GetContainerItemInfo(bag, slot)
			return count, locked
		end,
		pickup = C.PickupContainerItem or PickupContainerItem,
		split = C.SplitContainerItem or SplitContainerItem,
	}
end

function H.MailboxOpen()
	return mailOpen
end

-- At a mailbox: a mail to whoever asked, with the item attached from the
-- bags, for the holder to send (sending it marks the request given).
function H.MailTo(askID)
	local g = ns.guild
	local a = g and H.State(g).asks[askID]
	if not a or not a.open or a.holder ~= Me(g) then
		U.Print(L["That request isn't waiting on you."])
		return false
	end
	if not mailOpen then
		U.Print(L["Open a mailbox first, then click Mail it."])
		return false
	end
	if CursorHasItem and CursorHasItem() then
		U.Print(L["Put down what you're holding on the cursor first."])
		return false
	end
	if MailFrameTab2 and SendMailFrame and not SendMailFrame:IsVisible() then
		MailFrameTab2:Click()
	end
	-- Forever's mail wants "First Last": the name as the asker's own game
	-- wrote it (just the name on other clients).
	local name = U.StripRealm(a.rec.a) or ns.Stats.DisplayName(g, a.asker)
	if SendMailNameEditBox then
		SendMailNameEditBox:SetText(name)
	end
	if SendMailSubjectEditBox then
		SendMailSubjectEditBox:SetText(L["Guild Donor: %s"]:format(ns.Values.Name(a.i) or ("item " .. a.i)))
	end
	-- What is already attached counts; the rest comes from the bags.
	local need = a.c - a.given - (MailItems()[a.i] or 0)
	local used = {}
	local function Free()
		for slot = 1, (ATTACHMENTS_MAX_SEND or 12) do
			if not used[slot] and not GetSendMailItem(slot) then
				used[slot] = true
				return slot
			end
		end
	end
	local bags = Bags()
	local last = NUM_TOTAL_EQUIPPED_BAG_SLOTS or NUM_BAG_SLOTS or 4
	for bag = 0, last do
		for slot = 1, (bags.slots(bag) or 0) do
			if need > 0 and bags.id(bag, slot) == a.i then
				local count, locked = bags.info(bag, slot)
				local into = count and not locked and Free()
				if into then
					local take = min(count, need)
					if take < count then
						bags.split(bag, slot, take)
					else
						bags.pickup(bag, slot)
					end
					ClickSendMailItemButton(into)
					need = need - take
				end
			end
		end
	end
	if need > 0 then
		U.Print(L["%d of %s still to attach: not found in your bags (or no room left in the mail)."], need, ItemText(a.i))
	end
	U.Print(L["The mail to %s is ready: click Send, and their request is marked given."], name)
	return true
end

function events.MAIL_SHOW()
	mailOpen = true
end

function events.MAIL_CLOSED()
	mailOpen = false
	Later()
end

local function BankClosed()
	bankClosedAt = GetTime()
	Later()
end
events.GUILDBANKFRAME_CLOSED = BankClosed

function events.PLAYER_INTERACTION_MANAGER_FRAME_SHOW(kind)
	local types = Enum and Enum.PlayerInteractionType
	if types and kind == types.MailInfo then
		mailOpen = true
	end
end

function events.PLAYER_INTERACTION_MANAGER_FRAME_HIDE(kind)
	local types = Enum and Enum.PlayerInteractionType
	if types and kind == types.MailInfo then
		events.MAIL_CLOSED()
	elseif types and kind == types.GuildBanker then
		BankClosed()
	end
end

function events.BAG_UPDATE_DELAYED()
	Later()
end

function events.PLAYER_ENTERING_WORLD()
	Later(5)
end

-- After logging in: the requests waiting on the player that nothing has
-- told them about yet (one made from an alt is already in the saved data,
-- so no message brings it). Counted from when the guild is known (on
-- Forever only once its roster has come), after a moment for guild mates
-- to sync.
local REMIND_AFTER = 15
local MOST_REMINDED = 5
local reminded = false
local function Remind()
	if reminded or not ns.guild then
		return
	end
	reminded = true
	C_Timer.After(REMIND_AFTER, function()
		local g = ns.guild
		if not g then
			return
		end
		local list = {}
		for _, a in ipairs(H.Waiting(g)) do
			if not told[a.id] then
				list[#list + 1] = a
			end
		end
		if #list == 0 then
			return
		end
		table.sort(list, function(a, b) return a.t < b.t end)
		U.Print(L["%s for items you hold for the guild:"], U.Plural(#list, L["request is waiting"], L["requests are waiting"]))
		for i, a in ipairs(list) do
			if i > MOST_REMINDED then
				U.Print("  " .. L["and %d more"], #list - MOST_REMINDED)
				break
			end
			U.Print("  " .. AskText(g, a))
		end
		U.Print(L["Trade or mail it to them and Guild Donor marks it given (/donor held)."])
		Ping()
	end)
end
ns.On("CHANGED", Remind)

-- Bags are counted once the guild is known too (it can come after the
-- first bag events at login), so a drop after that is seen.
local counted = false
ns.On("CHANGED", function()
	if not counted and ns.guild then
		counted = true
		Later(3)
	end
end)

local frame = CreateFrame("Frame")
frame:SetScript("OnEvent", function(_, event, ...)
	events[event](...)
end)
for event in pairs(events) do
	pcall(frame.RegisterEvent, frame, event)
end
if SendMail then
	hooksecurefunc("SendMail", Sending)
end
