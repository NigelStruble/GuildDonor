local _, ns = ...
local L, U = ns.L, ns.U

-- What things are worth in points. Gold is worth a set number of points
-- per gold (1 unless officers change it). An item is worth, in order:
--   1. the value officers set for that item (by hand or from Auctionator), else
--   2. a base for its kind of item (below), times the officers' multiplier for
--      that kind, times its item level / 60, times a factor for its quality;
-- then times the bounty multiplier while the item is on the wanted list.
-- The base values aim at roughly one point per gold of worth at level 60,
-- so a flask is worth far more than a stack of linen.
--
-- Everything here comes from game data every client has, or from officer
-- records every client shares, so all clients add up the same points.

local V = {}
ns.Values = V

local tonumber, tostring = tonumber, tostring

-- Points for one item of a kind, at item level 60 and common quality.
V.CLASS_BASE = {
	[0] = 0.5, -- Consumable
	[1] = 2, -- Container
	[2] = 2, -- Weapon
	[3] = 1, -- Gem
	[4] = 2, -- Armor
	[5] = 0.1, -- Reagent
	[6] = 0.002, -- Projectile
	[7] = 0.3, -- Trade Goods
	[8] = 2, -- Item Enhancement
	[9] = 1, -- Recipe
	[11] = 2, -- Quiver
	[12] = 0, -- Quest
	[13] = 0, -- Key
	[15] = 0.2, -- Miscellaneous
}

V.SUB_BASE = {
	["0.1"] = 1.5, -- Potion
	["0.2"] = 3, -- Elixir
	["0.3"] = 25, -- Flask
	["0.4"] = 0.5, -- Scroll
	["0.5"] = 0.4, -- Food & Drink
	["0.6"] = 2, -- Item Enhancement (oils, sharpening stones)
	["0.7"] = 0.4, -- Bandage
	["0.8"] = 0.5, -- Other
	["7.1"] = 0.3, -- Parts
	["7.2"] = 0.5, -- Explosives
	["7.3"] = 1, -- Devices
	["7.5"] = 0.25, -- Cloth
	["7.6"] = 0.25, -- Leather
	["7.7"] = 0.25, -- Metal & Stone
	["7.8"] = 0.15, -- Cooking
	["7.9"] = 0.3, -- Herb
	["7.10"] = 2, -- Elemental
	["7.12"] = 1.5, -- Enchanting
}

-- Junk counts for nothing; better quality counts for a lot more.
V.QUALITY = { [0] = 0, [1] = 1, [2] = 2, [3] = 4, [4] = 10, [5] = 30, [6] = 30, [7] = 1 }

V.CLASS_NAMES = {
	[0] = L["Consumable"], [1] = L["Container"], [2] = L["Weapon"], [3] = L["Gem"], [4] = L["Armor"],
	[5] = L["Reagent"], [6] = L["Projectile"], [7] = L["Trade Goods"], [8] = L["Item Enhancement"],
	[9] = L["Recipe"], [11] = L["Quiver"], [12] = L["Quest"], [13] = L["Key"], [15] = L["Miscellaneous"],
}

--------------------------------------------------------------------------------
-- Item data
--------------------------------------------------------------------------------

local requested = {}

local function GetInfo(id)
	if C_Item and C_Item.GetItemInfo then
		return C_Item.GetItemInfo(id)
	end
	return GetItemInfo(id)
end

-- Class, subclass, item level, quality and name, kept in the saved data
-- once known. Nil while the game still has to fetch the item.
function V.Info(id)
	if type(id) ~= "number" then
		return nil
	end
	local cache = ns.db.items[id]
	if cache and cache.l and cache.c then
		return cache
	end
	local name, _, quality, itemLevel, _, _, _, _, _, _, _, classID, subclassID = GetInfo(id)
	if name and itemLevel and classID then
		cache = { n = name, q = quality, l = itemLevel, c = classID, s = subclassID }
		ns.db.items[id] = cache
		return cache
	end
	if not requested[id] then
		requested[id] = true
		if C_Item and C_Item.RequestLoadItemDataByID then
			pcall(C_Item.RequestLoadItemDataByID, id)
		end
	end
	return nil
end

-- GET_ITEM_INFO_RECEIVED / ITEM_DATA_LOAD_RESULT: an item we asked for came in.
function V.Received(id)
	if requested[id] then
		requested[id] = nil
		if V.Info(id) then
			ns.Fire("ITEMS")
		end
	end
end

function V.Name(id)
	local info = V.Info(id)
	return info and info.n
end

-- Items that bind when picked up, quest items and account-bound items can
-- never go in a guild bank (Enum.ItemBind OnAcquire 1, Quest 4,
-- ToWoWAccount 7, ToBnetAccount 8, ToBnetAccountUntilEquipped 9). Bind on
-- equip and bind on use items can, until they are bound; the tooltip tells
-- that for a single item (UI.lua). True while the item is still loading.
V.ALWAYS_BOUND = { [1] = true, [4] = true, [7] = true, [8] = true, [9] = true }

function V.Depositable(id)
	if type(id) ~= "number" then
		return false
	end
	local bindType = select(14, GetInfo(id))
	return not V.ALWAYS_BOUND[bindType]
end

-- For the wanted list: says so and returns false for an item that can't be
-- deposited.
function V.CheckDepositable(id)
	if V.Depositable(id) then
		return true
	end
	U.Print(L["%s can't go in a guild bank, it binds to whoever has it."], U.ItemLink(id) or ("item:" .. tostring(id)))
	return false
end

--------------------------------------------------------------------------------
-- Points
--------------------------------------------------------------------------------

function V.Formula(info, st)
	local c, s = info.c or -1, info.s or -1
	local sub = c .. "." .. s
	local base = V.SUB_BASE[sub] or V.CLASS_BASE[c] or 0.2
	local mult = 1
	if st then
		mult = st.cats[sub] or st.cats[tostring(c)] or 1
	end
	local level = U.Clamp(info.l or 1, 1, 90)
	return base * mult * (level / 60) * (V.QUALITY[info.q or 1] or 1)
end

-- Points for one of an item; with a time, the bounty running then counts
-- too. Nil while the item's data is still loading.
function V.PerItem(g, id, t)
	local st = ns.Officer.Settings(g)
	local per = st.items[id]
	if not per then
		local info = V.Info(id)
		if not info then
			return nil
		end
		per = V.Formula(info, st)
	end
	if t then
		per = per * ns.Officer.WantedAt(st, id, t)
	end
	return per
end

function V.Gold(g, copper)
	return (copper or 0) / 10000 * ns.Officer.Settings(g).gold
end

--------------------------------------------------------------------------------
-- Prices from Auctionator (officers only)
--------------------------------------------------------------------------------

function V.HasAuctionator()
	return Auctionator and Auctionator.API and Auctionator.API.v1 and Auctionator.API.v1.GetAuctionPriceByItemID and true
		or false
end

-- Sets every item seen in the bank log to its Auctionator price (in
-- points, at the current points per gold). Items whose value is within 10%
-- of the price already are left alone, so a second import adds little.
function V.ImportPrices(g)
	if not V.HasAuctionator() then
		U.Print(L["Auctionator isn't loaded."])
		return 0
	end
	if not ns.Officer.PlayerIsOfficer(g) then
		U.Print(L["Only officers can do that."])
		return 0
	end
	local st = ns.Officer.Settings(g)
	local seen = {}
	ns.Store.Each(g, function(e, tab)
		if tab ~= ns.Store.MONEY and e.i then
			seen[e.i] = true
		end
	end)
	local changed = 0
	for id in pairs(seen) do
		local ok, price = pcall(Auctionator.API.v1.GetAuctionPriceByItemID, "Guild Donor", id)
		if ok and type(price) == "number" and price > 0 then
			local value = math.floor(price / 10000 * st.gold * 100 + 0.5) / 100
			local current = st.items[id]
			if value > 0 and (not current or math.abs(current - value) > current * 0.1) then
				ns.Officer.Set("item:" .. id, value)
				changed = changed + 1
			end
		end
	end
	return changed
end
