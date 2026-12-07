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
--   k = "need": i, c, r: a request to the whole guild, for an item nobody
--               holds; anyone may fill it. Or s (an enchant's spell) for an
--               enchant, which enchanters who know it may fill.
--   k = "bank": i, c, r, b (the tab): a request to officers for an item in
--               a guild bank tab the author's rank may see but take nothing
--               from; any officer may fill it (taking it out and handing it
--               over).
--   k = "give": ref (the ask or need), n (who asked), i or s, c, w (how:
--               "t" trade, "m" mail, "x" marked by hand); for an enchant, m
--               (the materials the enchanter supplied, which its points are)
--   k = "craft": m, the enchants the author knows and what each takes
--               ("<spell>-<materials>/..."); only an author's newest is kept
--   k = "got":  ref (a give marked by hand for a need or a bank request):
--               whoever asked says they got it, and only then does it count
--   k = "drop": ref, r: an ask, need or bank request cancelled by whoever
--               asked, an ask declined by the holder, a bank request declined
--               by an officer, any of them removed by an officer; a give taken
--               back by whoever gave it or an officer, or (a need's or bank
--               request's, marked by hand and not yet confirmed) turned down
--               by whoever asked; a hold taken down by an officer.
--
-- Who counts: a hold is about its author's own bags, an ask, a need, a bank
-- request and a got are their author's, a give counts only from the holder
-- the ask was made to (for a need, from anyone but whoever asked; for a bank
-- request, from an officer other than whoever asked), and a drop only from
-- the people named above. A client takes a record from its author, or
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

H.KINDS = { hold = true, ask = true, need = true, bank = true, give = true, got = true, drop = true, craft = true }
local MAX_CRAFT_TEXT = 12000 -- an enchanter's enchants and their materials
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
	-- An item (i) or an enchant (s, its spell), never both.
	local thing = (type(rec.i) == "number") ~= (type(rec.s) == "number")
	if rec.k == "hold" then
		return type(rec.i) == "number" and Whole(rec.c) and (rec.w == nil or WHY[rec.w] == true)
	elseif rec.k == "ask" then
		return type(rec.h) == "string" and rec.h ~= "" and #rec.h <= 64 and type(rec.i) == "number"
			and Whole(rec.c) and rec.c > 0
	elseif rec.k == "need" then
		return thing and Whole(rec.c) and rec.c > 0
	elseif rec.k == "bank" then
		return type(rec.i) == "number" and Whole(rec.c) and rec.c > 0
			and (rec.b == nil or (Whole(rec.b) and rec.b >= 1 and rec.b <= ns.Store.MAX_TABS))
	elseif rec.k == "give" then
		return type(rec.ref) == "string" and type(rec.n) == "string" and thing and Whole(rec.c) and rec.c > 0
			and (rec.w == nil or HOW[rec.w] == true) and (rec.m == nil or (type(rec.m) == "string" and #rec.m <= 400))
	elseif rec.k == "craft" then
		return type(rec.m) == "string" and #rec.m <= MAX_CRAFT_TEXT
	end
	return type(rec.ref) == "string" -- got, drop
end

-- Materials as text: "<item>*<count>+<item>*<count>" in base 36 (characters
-- messages carry as they are), and back as { { id, n } } by item.
local function EncodeMats(mats)
	local parts = {}
	for _, m in ipairs(mats) do
		parts[#parts + 1] = U.To36(m.id) .. "*" .. U.To36(m.n)
	end
	return table.concat(parts, "+")
end
H.EncodeMats = EncodeMats

local function DecodeMats(text)
	local mats = {}
	for _, part in ipairs(U.Split(text or "", "+")) do
		local id, n = part:match("^(%w+)%*(%w+)$")
		id, n = id and U.From36(id), n and U.From36(n)
		if id and n and n > 0 then
			mats[#mats + 1] = { id = id, n = n }
		end
	end
	return mats
end
H.DecodeMats = DecodeMats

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
-- askList (newest first) = { id, rec, asker, holder (to a holder), guild (to
-- the guild), bank and tab (to officers, from the guild bank), i, c, r, t,
-- given, gives, state ("open", "done", "cancelled", "declined", "removed",
-- "gone"), closedAt, closedBy, why }; gives = { id, rec, holder (whoever
-- gave), asker, i, c, t, w, bank } (the ones that count, for points).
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

	-- A need's or bank request's give marked by hand counts once whoever
	-- asked says they got it.
	local function NeedOf(give)
		local need = give and give.k == "give" and byID[give.ref]
		return need and (need.k == "need" or need.k == "bank") and need or nil
	end
	local confirmed = {} -- [give id] = the got record
	for _, rec in ipairs(records) do
		local need = rec.k == "got" and NeedOf(byID[rec.ref])
		if need and not confirmed[rec.ref] and Canon(g, rec.a) == Canon(g, need.a) then
			confirmed[rec.ref] = rec
		end
	end
	st.confirmed = confirmed

	-- Drops that count: the first by someone allowed to make it.
	local dropped = {}
	for _, rec in ipairs(records) do
		local target = rec.k == "drop" and byID[rec.ref]
		if target and not dropped[rec.ref] then
			local who = Canon(g, rec.a)
			local ok
			if target.k == "ask" then
				ok = who == Canon(g, target.a) or who == ns.Stats.Canon(g, target.h) or IsOfficer(g, who)
			elseif target.k == "need" or target.k == "bank" then
				ok = who == Canon(g, target.a) or IsOfficer(g, who)
			elseif target.k == "give" then
				local need = NeedOf(target)
				ok = who == Canon(g, target.a) or IsOfficer(g, who)
					or (need and target.w == "x" and not confirmed[target.id] and who == Canon(g, need.a))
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

	-- Enchants guild mates know, from each enchanter's newest craft record:
	-- crafts[spell] = { s, mats = { { id, n } }, by = { enchanter keys } }.
	local newestCraft = {}
	for _, rec in ipairs(records) do
		if rec.k == "craft" then
			newestCraft[Canon(g, rec.a)] = rec -- (oldest first, so the newest stays)
		end
	end
	st.crafts = {}
	for who, rec in pairs(newestCraft) do
		for _, part in ipairs(U.Split(rec.m, "/")) do
			local spellText, matsText = part:match("^(%w+)%-(.*)$")
			local s = spellText and U.From36(spellText)
			if s then
				local craft = st.crafts[s] or { s = s, mats = DecodeMats(matsText), by = {} }
				st.crafts[s] = craft
				craft.by[#craft.by + 1] = who
			end
		end
	end

	-- Requests (to a holder; to the guild: guild = true and no holder, and an
	-- enchant has s, not i; to officers, from the guild bank: bank = true) and
	-- what was given for them.
	for _, rec in ipairs(records) do
		if rec.k == "ask" or rec.k == "need" or rec.k == "bank" then
			local a = {
				id = rec.id, rec = rec, asker = Canon(g, rec.a), holder = rec.h and ns.Stats.Canon(g, rec.h),
				guild = rec.k == "need" or nil, bank = rec.k == "bank" or nil, tab = rec.b, i = rec.i, s = rec.s,
				c = rec.c, r = rec.r, t = rec.t, given = 0, gives = {}, unconfirmed = {},
			}
			st.asks[rec.id] = a
			st.askList[#st.askList + 1] = a
		end
	end
	for _, rec in ipairs(records) do
		local a = (rec.k == "give" and not dropped[rec.id]) and st.asks[rec.ref] or nil
		if a then
			local giver = Canon(g, rec.a)
			local same = a.s and rec.s == a.s or (not a.s and rec.i == a.i)
			local fits = same and ns.Stats.Canon(g, rec.n) == a.asker
				and (a.guild and giver ~= a.asker or (a.bank and giver ~= a.asker and IsOfficer(g, giver))
					or giver == a.holder)
			if fits and (a.guild or a.bank) and rec.w == "x" and not confirmed[rec.id] then
				-- Marked by hand: waits for whoever asked to say they got it.
				a.unconfirmed[#a.unconfirmed + 1] = { id = rec.id, rec = rec, giver = giver, c = rec.c, t = rec.t }
			elseif fits then
				local c = min(rec.c, a.c - a.given)
				if c > 0 then
					a.given = a.given + c
					local give = {
						id = rec.id, rec = rec, holder = giver, asker = a.asker, i = a.i, s = a.s, m = rec.m, c = c,
						t = rec.t, w = rec.w, ask = a, bank = a.bank,
					}
					a.gives[#a.gives + 1] = give
					a.lastGive = rec.t
					st.gives[#st.gives + 1] = give
				end
			end
		end
	end
	for _, a in ipairs(st.askList) do
		local drop = dropped[a.id]
		local listing = a.holder and st.listings[a.holder .. "|" .. a.i]
		if drop then
			local who = Canon(g, drop.a)
			a.state = who == a.asker and "cancelled" or (who == a.holder or a.bank) and "declined" or "removed"
			a.closedAt, a.closedBy, a.note = drop.t, drop.a, drop.r
		elseif a.given >= a.c then
			a.state, a.closedAt = "done", a.lastGive
		elseif a.guild then
			a.state = "open"
			a.inBank = a.i and H.DepositedSince(g, a.i, a.t) or 0
		elseif a.bank then
			a.state = "open"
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

-- How many of an item went into the guild bank since a moment (the log
-- gives the hour, so a deposit that may have come after it counts).
function H.DepositedSince(g, id, t)
	local count = 0
	ns.Store.Each(g, function(e, tab)
		if tab ~= ns.Store.MONEY and e.k == "d" and e.i == id and e.hi >= t then
			count = count + e.c
		end
	end)
	return count
end

-- Open requests to the guild for an item, oldest first.
function H.Needs(g, id)
	local list = {}
	for _, a in ipairs(H.State(g).askList) do
		if a.guild and a.open and (not id or a.i == id) then
			list[#list + 1] = a
		end
	end
	table.sort(list, function(a, b) return Before(a.rec, b.rec) end)
	return list
end

-- Open requests to officers for items from the guild bank, oldest first.
function H.BankAsks(g, id)
	local list = {}
	for _, a in ipairs(H.State(g).askList) do
		if a.bank and a.open and (not id or a.i == id) then
			list[#list + 1] = a
		end
	end
	table.sort(list, function(a, b) return Before(a.rec, b.rec) end)
	return list
end

-- Whether the player (name key me) may fill a request: the holder one to
-- them, anyone but whoever asked one to the guild (an enchant, if they know
-- it), an officer but whoever asked one from the guild bank.
function H.CanFill(g, a, me)
	me = me or Me(g)
	if not a or not a.open or a.asker == me then
		return false
	elseif a.holder then
		return a.holder == me
	elseif a.bank then
		return IsOfficer(g, me)
	elseif a.s then
		return H.Knows(g, me, a.s)
	end
	return a.guild == true
end

-- An enchant's name, from its spell.
function H.EnchantName(s)
	local name
	if C_Spell and C_Spell.GetSpellName then
		name = C_Spell.GetSpellName(s)
	elseif GetSpellInfo then
		name = GetSpellInfo(s)
	end
	return Clean(name) or ("enchant " .. tostring(s))
end

function H.EnchantIcon(s)
	if C_Spell and C_Spell.GetSpellTexture then
		return C_Spell.GetSpellTexture(s)
	elseif GetSpellInfo then
		return (select(3, GetSpellInfo(s)))
	end
end

-- What a request, give or record is for: "2x [Flask]" or "[Enchant Weapon - Crusader]".
local function Thing(rec, count)
	if rec.s then
		return "[" .. H.EnchantName(rec.s) .. "]"
	end
	return ItemText(rec.i, count or rec.c)
end
H.Thing = Thing

-- Whether a member (name key) knows an enchant, by their craft record.
function H.Knows(g, key, s)
	local craft = H.State(g).crafts[s]
	if craft then
		for _, who in ipairs(craft.by) do
			if who == key then
				return true
			end
		end
	end
	return false
end

-- "4x Large Brilliant Shard, 2x Righteous Orb"
function H.MatsText(mats)
	local parts = {}
	for _, m in ipairs(mats) do
		parts[#parts + 1] = ItemText(m.id, m.n)
	end
	return table.concat(parts, ", ")
end

-- What a give is worth in points (before the withdrawal share), and
-- whether some item's value is still loading: an enchant's by the
-- materials the enchanter supplied.
function H.GiveValue(g, give)
	if give.s then
		local total, loading = 0, false
		for _, m in ipairs(DecodeMats(give.m)) do
			local per = ns.Values.PerItem(g, m.id, give.t)
			if per then
				total = total + per * m.n
			else
				loading = true
			end
		end
		return total, loading
	end
	local per = ns.Values.PerItem(g, give.i, give.t)
	if not per then
		return 0, true
	end
	return per * give.c, false
end

-- How many items a give counts as: an enchant's materials.
function H.GiveCount(give)
	if give.s then
		local n = 0
		for _, m in ipairs(DecodeMats(give.m)) do
			n = n + m.n
		end
		return n
	end
	return give.c
end

-- What an enchant's materials are worth.
function H.MatsValue(g, mats)
	local total = 0
	for _, m in ipairs(mats) do
		total = total + (ns.Values.PerItem(g, m.id) or 0) * m.n
	end
	return total
end

-- Requests to the guild the player could fill: items from their bags (or
-- bank), enchants they know.
function H.Fillable(g)
	local me, list = Me(g), {}
	for _, a in ipairs(H.Needs(g)) do
		if a.asker ~= me and (a.s and H.Knows(g, me, a.s) or (a.i and H.Owned(a.i) > 0)) then
			list[#list + 1] = a
		end
	end
	return list
end

-- Handovers marked by hand for the player's requests (to the guild, or
-- from the guild bank), waiting for them to say they got them: { a (the
-- request), u (the give) }.
function H.ToConfirm(g)
	local me, list = Me(g), {}
	local asks = H.Needs(g)
	for _, a in ipairs(H.BankAsks(g)) do
		asks[#asks + 1] = a
	end
	for _, a in ipairs(asks) do
		if a.asker == me then
			for _, u in ipairs(a.unconfirmed) do
				list[#list + 1] = { a = a, u = u }
			end
		end
	end
	return list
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

-- Requests from the guild bank the player could fill: an officer's, but
-- their own.
function H.BankWaiting(g)
	local me, list = Me(g), {}
	if not IsOfficer(g, me) then
		return list
	end
	for _, a in ipairs(H.BankAsks(g)) do
		if a.asker ~= me then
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
H.HOW_ENCHANT = L["Open a trade with them, enchant their item in the trade window's bottom slot, and trade: Guild Donor marks it given (/donor held)."]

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
	if (a.guild or a.bank) and a.open then
		if #a.unconfirmed > 0 then
			text = text .. ", " .. L["given by hand, to confirm"]
		end
		if (a.inBank or 0) > 0 then
			text = text .. ", " .. L["in the guild bank"]
		end
	end
	return text
end

--------------------------------------------------------------------------------
-- Records from others
--------------------------------------------------------------------------------

local told = {} -- [ask id] = true: the holder has been told about it this session

-- Whether the player wants a kind of message (Settings, "Messages in
-- chat"): asks, fill, updates, login or sound.
local function Wants(option)
	return not (ns.db and ns.db.options[option] == false)
end
H.Wants = Wants

local function Ping()
	if Wants("sound") and PlaySound and SOUNDKIT and SOUNDKIT.TELL_MESSAGE then
		PlaySound(SOUNDKIT.TELL_MESSAGE)
	end
end

-- "Mage Jones asks for 2x [Flask] (for Saturday)"
local function AskText(g, a)
	return L["%s asks for %s%s"]:format(ns.Stats.DisplayName(g, a.asker), Thing(a, a.c - a.given),
		a.r and (" (" .. a.r .. ")") or "")
end

-- Whether a give counts for its request ("counts"), waits for whoever
-- asked to confirm it ("waits"), or neither.
local function GiveState(a, id)
	for _, give in ipairs(a.gives) do
		if give.id == id then
			return "counts"
		end
	end
	for _, u in ipairs(a.unconfirmed) do
		if u.id == id then
			return "waits"
		end
	end
end

-- "Mage Jones asks for 2x [Flask] (for Saturday), from the guild bank's Consumables"
local function BankAskText(g, a)
	local text = AskText(g, a)
	if a.tab then
		return L["%s, from the guild bank's %s"]:format(text, ns.Bank.TabName(g, a.tab))
	end
	return L["%s, from the guild bank"]:format(text)
end
H.BankAskText = BankAskText

H.HOW_BANK = L["Take it out of the guild bank and trade or mail it to them: Guild Donor marks it given (/donor held)."]

-- "Request to the guild: Mage Jones asks for 2x [Flask] (for Saturday), and you have 5."
local function NeedText(g, a)
	if a.s then
		return L["Request to the guild: %s, and you know it."]:format(AskText(g, a))
	end
	return L["Request to the guild: %s, and you have %d."]:format(AskText(g, a), H.Owned(a.i))
end

-- Tells the player about records that concern them.
local function Tell(g, records)
	local st = H.State(g)
	local me = Me(g)
	local function Name(key)
		return ns.Stats.DisplayName(g, key)
	end
	local news = Wants("updates") -- what happens to the player's own requests and handovers
	for _, rec in ipairs(records) do
		local who = Canon(g, rec.a)
		if who ~= me then
			if rec.k == "ask" then
				local a = st.asks[rec.id]
				if a and a.open and a.holder == me and not told[a.id] and Wants("asks") then
					told[a.id] = true
					U.Print(L["Request: %s. Trade or mail it to them and Guild Donor marks it given (/donor held)."],
						AskText(g, a))
					Ping()
				end
			elseif rec.k == "bank" then
				-- Officers are told: they may take it out.
				local a = st.asks[rec.id]
				if a and a.open and not told[a.id] and IsOfficer(g, me) and Wants("asks") then
					told[a.id] = true
					U.Print(L["Request: %s. %s"], BankAskText(g, a), H.HOW_BANK)
					Ping()
				end
			elseif rec.k == "need" then
				-- Only guild mates who have it, or know the enchant, are told.
				local a = st.asks[rec.id]
				if a and a.open and not told[a.id] and (a.s and H.Knows(g, me, a.s) or (a.i and H.Owned(a.i) > 0))
					and Wants("fill") then
					told[a.id] = true
					U.Print(NeedText(g, a) .. " " .. (a.s and H.HOW_ENCHANT or L["Trade or mail it to them and Guild Donor marks it given (/donor held)."]))
					Ping()
				end
			elseif rec.k == "give" and news then
				local a = st.asks[rec.ref]
				local state = a and a.asker == me and GiveState(a, rec.id)
				if state == "waits" then
					U.Print(L["%s says they gave you %s. If you got it, click Got it on the Held page so it counts (/donor held)."],
						Name(who), Thing(rec))
					Ping()
				elseif state == "counts" then
					U.Print(L["%s gave you %s %s."], Name(who), Thing(rec), HOW_TEXT[rec.w] or "")
				end
			elseif rec.k == "got" and news then
				local give = g.held[rec.ref]
				if give and Canon(g, give.a) == me and st.confirmed[rec.ref] == rec then
					U.Print(L["%s says they got %s from you; it counts now."], Name(who), Thing(give))
				end
			elseif rec.k == "drop" and news then
				local target = g.held[rec.ref]
				local a = st.asks[rec.ref]
				if a and a.asker == me and st.dropped[rec.ref] == rec then
					if a.state == "declined" then
						U.Print(L["%s declined your request for %s."], Name(who), Thing(a))
					else
						U.Print(L["%s (an officer) removed your request for %s."], rec.a, Thing(a))
					end
				elseif target and target.k == "hold" and Canon(g, target.a) == me and st.dropped[rec.ref] == rec then
					U.Print(L["%s (an officer) took %s off the held list."], rec.a, ItemText(target.i))
				elseif target and target.k == "give" and st.dropped[rec.ref] == rec and Canon(g, target.a) == me
					and who == ns.Stats.Canon(g, target.n) then
					U.Print(L["%s says they didn't get %s from you, so it doesn't count."], Name(who), Thing(target))
				elseif target and target.k == "give" and st.dropped[rec.ref] == rec
					and (ns.Stats.Canon(g, target.n) == me or Canon(g, target.a) == me) then
					U.Print(L["%s took back the handover of %s; it no longer counts for points."], rec.a, Thing(target))
				end
			elseif rec.k == "hold" and rec.c == 0 and news then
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

-- Only an enchanter's newest craft record is kept: true when rec is newer
-- than the one kept for its author (which then goes), so it should be kept.
-- Everyone keeping only the newest lets the sets of records agree again.
function H.KeepCraft(g, rec)
	local author = Canon(g, rec.a)
	for id, old in pairs(g.held) do
		if old.k == "craft" and id ~= rec.id and Canon(g, old.a) == author then
			if Before(rec, old) then
				return false
			end
			g.held[id] = nil
		end
	end
	return true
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
				if rec.k ~= "craft" or H.KeepCraft(g, rec) then
					g.held[rec.id] = rec
					added[#added + 1] = rec
				end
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
	if rec.k == "craft" then
		H.KeepCraft(g, rec)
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

-- Asks the officers for count of an item in the guild bank, in a tab the
-- player's rank may see but take nothing from (tab, if given, is the one it
-- was picked in). Any officer may take it out and hand it over.
function H.AskBank(id, count, note, tab)
	local g = ns.guild
	if not g then
		U.Print(L["You are not in a guild."])
		return nil
	end
	id = U.ParseItem(id)
	count = tonumber(count) or 1
	if not id then
		U.Print(L["Click an item in a tab your rank can only ask for, on the Bank page."])
		return nil
	end
	if count ~= floor(count) or count < 1 or count > MAX_COUNT then
		U.Print(L["Give how many you need, like 1."])
		return nil
	end
	local there, tabs = ns.Bank.AskOnlyHolding(g, id)
	if there == 0 then
		U.Print(L["%s isn't in a guild bank tab your rank can only ask for (as last read)."], ItemText(id))
		return nil
	end
	if not (tab and tabs[tab]) then
		tab = nil
		for t, n in pairs(tabs) do
			if not tab or n > tabs[tab] or (n == tabs[tab] and t < tab) then
				tab = t
			end
		end
	end
	local me = Me(g)
	for _, a in ipairs(H.BankAsks(g, id)) do
		if a.asker == me then
			U.Print(L["You already asked for %s from the guild bank."], ItemText(id))
			return nil
		end
	end
	count = min(count, there)
	local rec = Add({ k = "bank", i = id, c = count, r = note, b = tab })
	if rec then
		U.Print(L["You asked the officers for %s from the guild bank's %s. When one of them trades or mails it to you, it's marked given."],
			ItemText(id, count), ns.Bank.TabName(g, tab))
	end
	return rec
end

-- The enchant a link stands for: "|Henchant:20034|h..." (or a spell link).
function H.ParseEnchant(text)
	if type(text) ~= "string" then
		return nil
	end
	return tonumber(text:match("enchant:(%d+)") or text:match("spell:(%d+)") or "")
end

-- Asks the guild for an enchant (by its spell): enchanters who know it are told.
function H.NeedEnchant(s, note)
	local g = ns.guild
	if not g then
		U.Print(L["You are not in a guild."])
		return nil
	end
	if type(s) ~= "number" then
		U.Print(L["Pick an enchant on the Enchants page, or shift-click an enchant's link."])
		return nil
	end
	local me = Me(g)
	for _, a in ipairs(H.Needs(g)) do
		if a.s == s and a.asker == me then
			U.Print(L["You already asked the guild for %s."], Thing({ s = s }))
			return nil
		end
	end
	local rec = Add({ k = "need", s = s, c = 1, r = note })
	if rec then
		local craft = H.State(g).crafts[s]
		if craft then
			U.Print(L["You asked the guild for %s (it takes %s). Enchanters who know it are told."], Thing(rec),
				H.MatsText(craft.mats))
		else
			U.Print(L["You asked the guild for %s. No guild enchanter with Guild Donor has shown they know it yet."],
				Thing(rec))
		end
	end
	return rec
end

-- Asks the whole guild for count of an item that nobody holds: anyone may
-- fill it, and guild mates who have it are told. (An enchant's link asks
-- for that enchant.)
function H.Need(id, count, note)
	local g = ns.guild
	if not g then
		U.Print(L["You are not in a guild."])
		return nil
	end
	if type(id) == "string" and not id:find("item:", 1, true) and H.ParseEnchant(id) then
		return H.NeedEnchant(H.ParseEnchant(id), note)
	end
	id = U.ParseItem(id)
	count = tonumber(count) or 1
	if not id then
		U.Print(L["Shift-click an item, in your bags or in chat, to put it in the Item box."])
		return nil
	end
	if count ~= floor(count) or count < 1 or count > MAX_COUNT then
		U.Print(L["Give how many you need, like 1."])
		return nil
	end
	if not ns.Values.Depositable(id) then
		U.Print(L["%s binds to whoever has it, so it can't be given to a guild mate."], ItemText(id))
		return nil
	end
	local holders = H.ForItem(g, id)
	if #holders > 0 then
		U.Print(L["%s holds %s for the guild: ask them for it on the Held page."],
			ns.Stats.DisplayName(g, holders[1].holder), ItemText(id))
		return nil
	end
	local me = Me(g)
	for _, a in ipairs(H.Needs(g, id)) do
		if a.asker == me then
			U.Print(L["You already asked the guild for %s."], ItemText(id))
			return nil
		end
	end
	local rec = Add({ k = "need", i = id, c = count, r = note })
	if rec then
		U.Print(L["You asked the guild for %s. Guild mates who have it are told."], ItemText(id, count))
		local inBank = ns.Bank.Holding(g, id)
		if ns.Bank.AskOnlyHolding(g, id) > 0 then
			U.Print(L["(It's in a guild bank tab your rank can only ask for: click it on the Bank page to ask an officer.)"])
		elseif inBank > 0 then
			U.Print(L["(The guild bank had %d when last read, if your rank may take it out.)"], inBank)
		end
	end
	return rec
end

-- Hands over count for a request (how: "t", "m" or "x"): the holder for a
-- request to them (their listing goes down by as many), or anyone but
-- whoever asked for a request to the guild (marked by hand, it counts once
-- whoever asked says they got it). An enchant is given by an enchanter who
-- knows it, with mats the materials they supplied (all of them by default).
function H.Give(askID, count, how, mats)
	local g = ns.guild
	if not g then
		return nil
	end
	local st = H.State(g)
	local a = st.asks[askID]
	local me = Me(g)
	if not H.CanFill(g, a, me) then
		U.Print(L["That request isn't waiting on you."])
		return nil
	end
	how = how or "x"
	count = U.Clamp(floor(tonumber(count) or (a.c - a.given)), 1, a.c - a.given)
	local listing = a.holder and st.listings[a.holder .. "|" .. a.i]
	local rec
	if a.s then
		mats = mats or st.crafts[a.s].mats
		rec = Add({ k = "give", ref = a.id, n = a.asker, s = a.s, c = 1, w = how, m = EncodeMats(mats) })
	else
		rec = Add({ k = "give", ref = a.id, n = a.asker, i = a.i, c = count, w = how })
	end
	if rec and listing then
		Add({ k = "hold", i = a.i, c = max(0, listing.c - count), r = listing.r, w = "f" })
		-- What was handed over is expected to leave the bags; anything more
		-- that leaves still counts as a drop.
		if seen[a.i] then
			seen[a.i] = seen[a.i] - count
		end
	end
	if rec and (a.guild or a.bank) and how == "x" then
		U.Print(L["%s marked as given to %s; it counts once they say they got it."], Thing(a, count),
			ns.Stats.DisplayName(g, a.asker))
	elseif rec then
		U.Print(L["%s given to %s %s; their request is marked given."], Thing(a, count),
			ns.Stats.DisplayName(g, a.asker), HOW_TEXT[how])
	end
	return rec
end

-- Whoever asked the guild says they got what someone marked as given by
-- hand (Confirm), or that they didn't (Deny).
local function Unconfirmed(giveID)
	local g = ns.guild
	local give = g and g.held[giveID]
	local a = give and H.State(g).asks[give.ref]
	if not a or a.asker ~= Me(g) or GiveState(a, giveID) ~= "waits" then
		return nil
	end
	return a
end

function H.Confirm(giveID)
	return Unconfirmed(giveID) and Add({ k = "got", ref = giveID }) or nil
end

function H.Deny(giveID)
	return Unconfirmed(giveID) and Add({ k = "drop", ref = giveID }) or nil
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

-- The holder says no (or an officer, to a request from the guild bank).
function H.Decline(askID, reason)
	local g = ns.guild
	local a = g and H.State(g).asks[askID]
	if not a or not a.open or not (a.holder == Me(g) or (a.bank and H.CanFill(g, a))) then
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

-- Items handed to someone (name key): fills their open requests the
-- player may fill, oldest first.
local ORDER = { ask = 1, bank = 2, need = 3 } -- to the player as holder, from the guild bank, to the guild
local function Handed(to, items, how)
	local g = ns.guild
	if not g or not to then
		return
	end
	to = ns.Stats.Canon(g, to)
	local me = Me(g)
	if to == me then
		return
	end
	for id, count in pairs(items) do
		local asks = {}
		for _, a in ipairs(H.State(g).askList) do
			if a.asker == to and a.i == id and H.CanFill(g, a, me) then
				asks[#asks + 1] = a
			end
		end
		table.sort(asks, function(a, b)
			if a.rec.k ~= b.rec.k then
				return ORDER[a.rec.k] < ORDER[b.rec.k]
			end
			return Before(a.rec, b.rec)
		end)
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

-- What the trade partner puts in (slots 1-6), and whether they have an
-- item in the bottom slot, the one an enchant goes on.
local function PartnerItems()
	local items = {}
	for slot = 1, (MAX_TRADABLE_ITEMS or 6) do
		local link = Clean(GetTradeTargetItemLink and GetTradeTargetItemLink(slot))
		local id = link and U.ParseItem(link)
		if id then
			local _, _, count = GetTradeTargetItemInfo(slot)
			items[id] = (items[id] or 0) + max(1, tonumber(Clean(count)) or 1)
		end
	end
	return items
end

local function PartnerEnchantSlot()
	return Clean(GetTradeTargetItemLink and GetTradeTargetItemLink((MAX_TRADABLE_ITEMS or 6) + 1)) ~= nil
end

-- Materials an asker traded to the enchanter count as theirs for this
-- long: they are usually handed over in a trade just before the enchant.
-- g.supplied[name key] = { { id, n, at } }, kept with the saved data.
local SUPPLIED_FOR = 7200

local function Supplied(g, from, items)
	g.supplied = g.supplied or {}
	local now = U.Now()
	local list = {}
	for _, e in ipairs(g.supplied[from] or {}) do
		if e.n > 0 and now - e.at <= SUPPLIED_FOR then
			list[#list + 1] = e
		end
	end
	for id, n in pairs(items or {}) do
		list[#list + 1] = { id = id, n = n, at = now }
	end
	g.supplied[from] = #list > 0 and list or nil
	return list
end

-- The materials left for the enchanter once what the asker supplied is
-- taken off (and used up).
local function EnchanterMats(g, from, mats)
	local list = Supplied(g, from)
	local left = {}
	for _, m in ipairs(mats) do
		local need = m.n
		for _, e in ipairs(list) do
			if need > 0 and e.id == m.id and e.n > 0 then
				local take = min(e.n, need)
				e.n, need = e.n - take, need - take
			end
		end
		if need > 0 then
			left[#left + 1] = { id = m.id, n = need }
		end
	end
	Supplied(g, from) -- (drops what is used up)
	return left
end

-- An enchant the player gave a trade partner (name key): fills their
-- oldest open request to the guild for it.
local function Enchanted(to, s)
	local g = ns.guild
	if not g then
		return
	end
	to = ns.Stats.Canon(g, to)
	for _, a in ipairs(H.Needs(g)) do
		if a.s == s and a.asker == to then
			local craft = H.State(g).crafts[s]
			H.Give(a.id, 1, "t", EnchanterMats(g, to, craft and craft.mats or {}))
			return
		end
	end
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
				if Add({ k = "hold", i = listing.i, c = now, r = listing.r, w = bank }) and Wants("updates") then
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
	trade = { partner = UnitKey("NPC"), items = {}, received = {} }
end

function events.TRADE_PLAYER_ITEM_CHANGED()
	if trade then
		trade.items = TradeItems()
	end
end

function events.TRADE_TARGET_ITEM_CHANGED()
	if trade then
		trade.received = PartnerItems()
		trade.slot = PartnerEnchantSlot()
	end
end

function events.TRADE_ACCEPT_UPDATE()
	if trade then
		trade.items = TradeItems()
		trade.received = PartnerItems()
		trade.slot = PartnerEnchantSlot()
		trade.partner = trade.partner or UnitKey("NPC")
	end
end

-- An enchant the player casts while trading, if it's one they know, goes
-- on the partner's item in the bottom slot.
function events.UNIT_SPELLCAST_SUCCEEDED(unit, _, spellID)
	local s = Clean(spellID)
	local g = ns.guild
	if trade and unit == "player" and type(s) == "number" and g and H.Knows(g, Me(g), s) then
		trade.enchant = s
		trade.slot = PartnerEnchantSlot()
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
			if done and done.partner and ns.guild then
				-- What they handed over first: materials they supplied themselves.
				Supplied(ns.guild, ns.Stats.Canon(ns.guild, done.partner), done.received)
				Handed(done.partner, done.items, "t")
				if done.enchant and done.slot then
					Enchanted(done.partner, done.enchant)
				end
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
-- bags, for the holder (or anyone, for a request to the guild; an officer,
-- for one from the guild bank) to send (sending it marks the request given).
function H.MailTo(askID)
	local g = ns.guild
	local a = g and H.State(g).asks[askID]
	if not a or a.s or not H.CanFill(g, a) then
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
		if not g or not Wants("login") then
			return
		end
		local said = false
		local function Section(header, list, Line)
			if #list == 0 then
				return
			end
			said = true
			U.Print(header)
			for i, entry in ipairs(list) do
				if i > MOST_REMINDED then
					U.Print("  " .. L["and %d more"]:format(#list - MOST_REMINDED))
					break
				end
				U.Print("  " .. Line(entry))
			end
		end
		local function Untold(list)
			local out = {}
			for _, a in ipairs(list) do
				if not told[a.id] then
					out[#out + 1] = a
				end
			end
			table.sort(out, function(a, b) return a.t < b.t end)
			return out
		end
		-- (Each part only if the player wants that kind of message.)
		local waiting = Wants("asks") and Untold(H.Waiting(g)) or {}
		local fromBank = Wants("asks") and Untold(H.BankWaiting(g)) or {}
		local fillable = Wants("fill") and Untold(H.Fillable(g)) or {}
		Section(L["%s for items you hold for the guild:"]:format(U.Plural(#waiting, L["request is waiting"],
			L["requests are waiting"])), waiting, function(a) return AskText(g, a) end)
		if #fromBank > 0 then
			-- (Said after its list: it takes the item out first.)
			Section(L["Requests from the guild bank, for an officer:"], fromBank, function(a) return BankAskText(g, a) end)
			U.Print(H.HOW_BANK)
		end
		Section(L["Requests to the guild you could fill:"], fillable, function(a)
			return AskText(g, a) .. " " .. (a.s and L["(you know it)"] or L["(you have %d)"]:format(H.Owned(a.i)))
		end)
		if said then
			U.Print(L["Trade or mail it to them and Guild Donor marks it given (/donor held)."])
		end
		Section(L["Say whether you got these (Got it on the Held page):"], Wants("updates") and H.ToConfirm(g) or {}, function(e)
			return L["%s says they gave you %s"]:format(ns.Stats.DisplayName(g, e.u.giver), Thing(e.a, e.u.c))
		end)
		if said then
			Ping()
		end
	end)
end
ns.On("CHANGED", Remind)

-- Whoever asked the guild is told when some of it goes into the guild bank
-- (their rank may let them take it out); the request stays open.
local bankTold = {} -- [request id] = how many in the bank they were told of
ns.On("CHANGED", function(g)
	if g ~= ns.guild then
		return
	end
	local me = Me(g)
	for _, a in ipairs(H.Needs(g)) do
		if a.asker == me and (a.inBank or 0) > (bankTold[a.id] or 0) then
			bankTold[a.id] = a.inBank
			if Wants("updates") then
				U.Print(L["%s, which you asked the guild for, is in the guild bank now: %d since you asked."], ItemText(a.i),
					a.inBank)
			end
		end
	end
end)

--------------------------------------------------------------------------------
-- The player's enchants, read from their own Enchanting window
--------------------------------------------------------------------------------

-- Forever (the Retail client): learned recipes that enchant, with the
-- materials they always take.
local function ReadRecipesModern()
	local T = C_TradeSkillUI
	if (T.IsTradeSkillLinked and T.IsTradeSkillLinked()) or (T.IsTradeSkillGuild and T.IsTradeSkillGuild())
		or (T.IsNPCCrafting and T.IsNPCCrafting()) then
		return nil -- someone else's
	end
	local basic = Enum.CraftingReagentType and Enum.CraftingReagentType.Basic
	local found = {}
	for _, recipeID in ipairs(T.GetAllRecipeIDs() or {}) do
		local info = T.GetRecipeInfo(recipeID)
		if info and info.learned and info.isEnchantingRecipe then
			local mats = {}
			local schematic = T.GetRecipeSchematic(recipeID, false)
			for _, slot in ipairs(schematic and schematic.reagentSlotSchematics or {}) do
				local reagent = slot.reagents and slot.reagents[1]
				if slot.required ~= false and (slot.reagentType == nil or slot.reagentType == basic) and reagent
					and reagent.itemID and (slot.quantityRequired or 0) > 0 then
					mats[#mats + 1] = { id = reagent.itemID, n = slot.quantityRequired }
				end
			end
			found[recipeID] = mats
		end
	end
	return found
end

-- Anniversary: the recipes on show whose link is an enchant and that make
-- no item.
local function ReadRecipesClassic()
	if IsTradeSkillLinked and IsTradeSkillLinked() then
		return nil
	end
	local found = {}
	for index = 1, (GetNumTradeSkills() or 0) do
		local _, kind = GetTradeSkillInfo(index)
		local recipe = kind ~= "header" and kind ~= "subheader" and GetTradeSkillRecipeLink(index)
		local s = recipe and tonumber(recipe:match("enchant:(%d+)") or "")
		local made = GetTradeSkillItemLink(index)
		if s and not (made and made:find("item:", 1, true)) then
			local mats = {}
			for r = 1, (GetTradeSkillNumReagents(index) or 0) do
				local _, _, n = GetTradeSkillReagentInfo(index, r)
				local id = U.ParseItem(GetTradeSkillReagentItemLink(index, r))
				if id and (n or 0) > 0 then
					mats[#mats + 1] = { id = id, n = n }
				end
			end
			found[s] = mats
		end
	end
	return found
end

-- What the player's craft record says they know: [spell] = mats.
local function MyEnchants(g)
	local me, mine = Me(g), {}
	for s, craft in pairs(H.State(g).crafts) do
		for _, who in ipairs(craft.by) do
			if who == me then
				mine[s] = craft.mats
			end
		end
	end
	return mine
end

-- Reads the window and shares what is new. Enchants not on show (a filter,
-- a collapsed group) are kept from before.
function H.ScanEnchants()
	local g = ns.guild
	if not g then
		return
	end
	local found
	if C_TradeSkillUI and C_TradeSkillUI.GetAllRecipeIDs then
		found = ReadRecipesModern()
	elseif GetNumTradeSkills then
		found = ReadRecipesClassic()
	end
	if not found or next(found) == nil then
		return
	end
	local mine = MyEnchants(g)
	local changed = false
	for s, mats in pairs(found) do
		if not mine[s] or EncodeMats(mine[s]) ~= EncodeMats(mats) then
			changed = true
			mine[s] = mats
		end
	end
	if not changed then
		return
	end
	local spells = {}
	for s in pairs(mine) do
		spells[#spells + 1] = s
	end
	table.sort(spells)
	local parts = {}
	for i, s in ipairs(spells) do
		parts[i] = U.To36(s) .. "-" .. EncodeMats(mine[s])
	end
	local text = table.concat(parts, "/")
	if #text > MAX_CRAFT_TEXT then
		return
	end
	if Add({ k = "craft", m = text }) and Wants("updates") then
		U.Print(L["Guild Donor knows your %d enchants now: guild mates can ask you for them on the Enchants page."], #spells)
	end
end

local scanTimer
local function ScanSoon()
	if scanTimer then
		scanTimer:Cancel()
	end
	scanTimer = C_Timer.NewTimer(1, function()
		scanTimer = nil
		H.ScanEnchants()
	end)
end
events.TRADE_SKILL_SHOW = ScanSoon
events.TRADE_SKILL_LIST_UPDATE = ScanSoon
events.TRADE_SKILL_UPDATE = ScanSoon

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
