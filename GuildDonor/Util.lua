local ADDON, ns = ...
local L = ns.L

local U = {}
ns.U = U

local floor, abs, min, max = math.floor, math.abs, math.min, math.max
local format, byte, tostring, tonumber, type = string.format, string.byte, tostring, tonumber, type
local concat = table.concat

U.HOUR = 3600
U.DAY = 86400
U.SLACK = 30 -- seconds added on both sides of a log time, for the moment between the server's answer and our read
U.MOD = 4294967296 -- hashes and digests are kept below 2^32

--------------------------------------------------------------------------------
-- Numbers in messages
--------------------------------------------------------------------------------

-- Whole numbers in base 36 keep addon messages short.
local DIGITS = "0123456789abcdefghijklmnopqrstuvwxyz"

function U.To36(n)
	n = floor(n + 0.5)
	if n < 0 then
		return "-" .. U.To36(-n)
	end
	if n == 0 then
		return "0"
	end
	local out = {}
	while n > 0 do
		local d = n % 36
		out[#out + 1] = DIGITS:sub(d + 1, d + 1)
		n = (n - d) / 36
	end
	return string.reverse(concat(out))
end

function U.From36(text)
	if type(text) ~= "string" or text == "" then
		return nil
	end
	if text:sub(1, 1) == "-" then
		local n = tonumber(text:sub(2), 36)
		return n and -n
	end
	return tonumber(text, 36)
end

-- A string hash below 2^32 (every step stays well inside a double's exact range).
function U.Hash(text)
	local h = 5381
	for i = 1, #text do
		h = (h * 33 + byte(text, i)) % 4294967291
	end
	return h
end

-- Text fields in messages: the separators, "%", "#" and control characters
-- become %XX.
function U.Esc(text)
	return (tostring(text or ""):gsub("[%%,;:|=~%.#\1-\31]", function(c)
		return format("%%%02X", byte(c))
	end))
end

function U.Unesc(text)
	return (tostring(text or ""):gsub("%%(%x%x)", function(hex)
		return string.char(tonumber(hex, 16))
	end))
end

-- Splits on a plain one-character separator, keeping empty fields.
function U.Split(text, sep)
	local parts, start = {}, 1
	if text == nil then
		return parts
	end
	while true do
		local i = text:find(sep, start, true)
		if not i then
			parts[#parts + 1] = text:sub(start)
			return parts
		end
		parts[#parts + 1] = text:sub(start, i - 1)
		start = i + 1
	end
end

--------------------------------------------------------------------------------
-- Names
--------------------------------------------------------------------------------

-- Forever characters have surnames: the bank log, the roster and addon
-- messages may give "First", "First Last" or either with "-Realm" added. A
-- name key is the name without the realm, in lower case.
function U.StripRealm(name)
	if type(name) ~= "string" then
		return nil
	end
	name = name:gsub("^%s+", ""):gsub("%s+$", "")
	return (name:gsub("%-[^%s%-]*$", ""))
end

function U.NameKey(name)
	name = U.StripRealm(name)
	if not name or name == "" then
		return "?"
	end
	return name:lower()
end

-- A name from the log for showing: "?" is a line read before the game had
-- the name.
function U.Who(name)
	if not name or name == "?" then
		return L["Unknown"]
	end
	return name
end

function U.FirstName(key)
	return key and key:match("^(%S+)")
end

-- The player's own name as the log would show it ("First Last" on Forever).
function U.PlayerName()
	-- The second value is the surname on Forever; for the player it is nil on
	-- other clients (there it would be a realm, never given for yourself).
	local name, surname = UnitName("player")
	if surname and surname ~= "" then
		return name .. " " .. surname
	end
	return name or "?"
end

--------------------------------------------------------------------------------
-- Time
--------------------------------------------------------------------------------

function U.Now()
	return GetServerTime and GetServerTime() or time()
end

-- The bank log says how long ago something happened in whole years, months,
-- days and hours, rounded down. This gives the earliest and latest moment it
-- can have happened. Months are counted as 28 to 31 days and years as 365 to
-- 366, so entries a month or more old get a wide window.
function U.LogInterval(now, years, months, days, hours)
	years, months, days, hours = years or 0, months or 0, days or 0, hours or 0
	local DAY, HOUR = U.DAY, U.HOUR
	local minAgo = years * 365 * DAY + months * 28 * DAY + days * DAY + hours * HOUR
	local maxAgo = years * 366 * DAY + months * 31 * DAY + days * DAY + (hours + 1) * HOUR
	return now - maxAgo - U.SLACK, now - minAgo + U.SLACK
end

function U.Day(t)
	return floor(t / U.DAY)
end

-- "Today 14:00", "Yesterday 09:00", "Nov 12 18:00"; times are the middle of
-- what the log allows, so they are shown to the hour.
function U.When(t)
	local now = U.Now()
	local today = date("*t", now)
	local d = date("*t", t)
	local clock = format("%02d:00", d.hour)
	if d.year == today.year and d.yday == today.yday then
		return L["Today"] .. " " .. clock
	end
	local yesterday = date("*t", now - U.DAY)
	if d.year == yesterday.year and d.yday == yesterday.yday then
		return L["Yesterday"] .. " " .. clock
	end
	if d.year == today.year then
		return date("%b %d", t) .. " " .. clock
	end
	return date("%b %d %Y", t)
end

-- "just now", "25 minutes ago", "5 hours ago", "3 days ago".
function U.Ago(t)
	local s = U.Now() - (t or 0)
	if s < 120 then
		return L["just now"]
	elseif s < 2 * U.HOUR then
		return L["%d minutes ago"]:format(floor(s / 60))
	elseif s < 2 * U.DAY then
		return L["%d hours ago"]:format(floor(s / U.HOUR))
	end
	return L["%d days ago"]:format(floor(s / U.DAY))
end

function U.Date(t)
	return date("%b %d %Y", t)
end

--------------------------------------------------------------------------------
-- Display
--------------------------------------------------------------------------------

-- "1,234" (or the client's own separator). The game's BreakUpLargeNumbers
-- drops the minus sign, so the sign is put back here.
local function Group(n)
	local sign = ""
	if n < 0 then
		sign, n = "-", -n
	end
	if BreakUpLargeNumbers then
		return sign .. BreakUpLargeNumbers(n)
	end
	local text = tostring(n)
	local out
	repeat
		text, out = text:gsub("^(%d+)(%d%d%d)", "%1,%2")
	until out == 0
	return sign .. text
end
U.Group = Group

-- "1 log line", "8 log lines".
function U.Plural(n, one, many)
	return format("%d %s", n, n == 1 and one or many)
end

-- Points: one decimal below 10, whole numbers above (halves away from zero,
-- so -61.5 and 61.5 show as -62 and 62).
function U.Points(p)
	p = p or 0
	if abs(p) < 9.95 then
		local text = format("%.1f", p)
		text = text:gsub("%.0$", "")
		if text == "-0" then
			text = "0"
		end
		return text
	end
	local whole = floor(abs(p) + 0.5)
	return Group(p < 0 and -whole or whole)
end

-- Points with a plus sign when above zero: "+12", "-3.5", "0".
function U.SignedPoints(p)
	local text = U.Points(p)
	if text ~= "0" and not text:find("^%-") then
		text = "+" .. text
	end
	return text
end

-- Money as "12g 5s 20c"; short = gold only once there is any gold.
function U.Money(copper, short)
	copper = floor((copper or 0) + 0.5)
	local sign = copper < 0 and "-" or ""
	copper = abs(copper)
	local g = floor(copper / 10000)
	local s = floor(copper / 100) % 100
	local c = copper % 100
	if short and g > 0 then
		return sign .. Group(g) .. "g"
	end
	local parts = {}
	if g > 0 then parts[#parts + 1] = Group(g) .. "g" end
	if s > 0 then parts[#parts + 1] = s .. "s" end
	if c > 0 or #parts == 0 then parts[#parts + 1] = c .. "c" end
	return sign .. concat(parts, " ")
end

-- Parses "12g 5s 20c", "12.5g", "12" (gold) into copper.
function U.ParseMoney(text)
	text = tostring(text or ""):lower():gsub("%s", "")
	if text == "" then
		return nil
	end
	local plain = tonumber(text)
	if plain then
		return floor(plain * 10000 + 0.5)
	end
	local total, found = 0, false
	for digits, unit in text:gmatch("([%d%.]+)([gsc])") do
		local amount = tonumber(digits)
		if not amount then
			return nil
		end
		total = total + amount * (unit == "g" and 10000 or unit == "s" and 100 or 1)
		found = true
	end
	return found and floor(total + 0.5) or nil
end

function U.ClassColor(class)
	local colors = CUSTOM_CLASS_COLORS or RAID_CLASS_COLORS
	local c = class and colors and colors[class]
	if c then
		return format("ff%02x%02x%02x", c.r * 255, c.g * 255, c.b * 255)
	end
end

function U.Color(hex, text)
	if not hex then
		return text
	end
	return "|c" .. hex .. text .. "|r"
end

--------------------------------------------------------------------------------
-- Items
--------------------------------------------------------------------------------

local QUALITY_BY_COLOR = {
	ff9d9d9d = 0, ffffffff = 1, ff1eff00 = 2, ff0070dd = 3, ffa335ee = 4, ffff8000 = 5, ffe6cc80 = 6,
}

-- Item ID and quality from a link, an "item:" string or a plain number.
function U.ParseItem(text)
	if type(text) == "number" then
		return text
	end
	if type(text) ~= "string" then
		return nil
	end
	local id = tonumber(text:match("item:(%d+)") or text:match("^%s*(%d+)%s*$"))
	if not id then
		return nil
	end
	local q = tonumber(text:match("|cnIQ(%d):") or "")
	if not q then
		local hex = text:match("|c(%x%x%x%x%x%x%x%x)")
		q = hex and QUALITY_BY_COLOR[hex:lower()]
	end
	return id, q
end

function U.ItemLink(id)
	if not id then
		return nil
	end
	local GetInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
	local _, link = GetInfo(id)
	return link
end

function U.ItemIcon(id)
	local Instant = C_Item and C_Item.GetItemInfoInstant or GetItemInfoInstant
	if id and Instant then
		local _, _, _, _, icon = Instant(id)
		return icon
	end
end

function U.Print(text, ...)
	if select("#", ...) > 0 then
		text = format(text, ...)
	end
	DEFAULT_CHAT_FRAME:AddMessage("|cffe0b050Guild Donor:|r " .. text)
end

-- The version in the .toc ("1.0.0"), nil if the game won't say.
function U.Version()
	local GetMeta = C_AddOns and C_AddOns.GetAddOnMetadata or GetAddOnMetadata
	if not GetMeta then
		return nil
	end
	local ok, version = pcall(GetMeta, ADDON, "Version")
	if ok and type(version) == "string" and version ~= "" then
		return version
	end
end

function U.Clamp(v, lo, hi)
	return max(lo, min(hi, v))
end

--------------------------------------------------------------------------------
-- Callbacks between the files
--------------------------------------------------------------------------------

local listeners = {}

function ns.On(event, func)
	listeners[event] = listeners[event] or {}
	table.insert(listeners[event], func)
end

function ns.Fire(event, ...)
	local list = listeners[event]
	if list then
		for i = 1, #list do
			list[i](...)
		end
	end
end

function ns.Debug(text, ...)
	if ns.db and ns.db.options.debug then
		U.Print("|cff808080" .. format(text, ...) .. "|r")
	end
end
