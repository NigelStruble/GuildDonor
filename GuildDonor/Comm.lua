local _, ns = ...

-- Addon messages to the guild: long messages are cut into parts, and sending
-- is paced so the game's per-addon allowance (about ten messages, then one a
-- second) is never overrun. Short control messages go before bulk history.
--
-- A part starts with "1" (whole message), or "2" (first), "3" (middle), "4"
-- (last) and a one-character message ID.

local C = {}
ns.Comm = C

C.PREFIX = "GuildDonor"
local PART = 250 -- characters of a message per part (the game allows 255)
local BURST = 8 -- parts that may go out at once
local REFILL = 1.1 -- seconds to earn another part
local TICK = 0.2
local WAIT_THROTTLED = 2 -- after the game says "throttled"
local WAIT_LOCKDOWN = 5 -- addon messages are blocked in instance combat

local queues = { {}, {} } -- [1] control, [2] bulk
local tokens = BURST
local lastRefill = 0
local holdUntil = 0
local ticker
local nextID = 0
local IDS = "0123456789abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ"

C.sent, C.received = 0, 0 -- parts, for /donor status

function C.Register()
	if C_ChatInfo and C_ChatInfo.RegisterAddonMessagePrefix then
		C_ChatInfo.RegisterAddonMessagePrefix(C.PREFIX)
	end
end

local function Pending()
	return #queues[1] + #queues[2]
end
C.Pending = Pending

local function Locked()
	return C_ChatInfo and C_ChatInfo.InChatMessagingLockdown and C_ChatInfo.InChatMessagingLockdown()
end

-- "sent", "retry" (keep it and wait) or "drop".
local function SendPart(part)
	if Locked() then
		return "retry", WAIT_LOCKDOWN
	end
	local ok, result = pcall(C_ChatInfo.SendAddonMessage, C.PREFIX, part, "GUILD")
	if not ok or result == false then
		return "drop"
	end
	if result == nil or result == true or result == 0 then
		return "sent"
	end
	if result == 3 or result == 8 then -- AddonMessageThrottle, ChannelThrottle
		return "retry", WAIT_THROTTLED
	end
	if result == 11 then -- AddOnMessageLockdown
		return "retry", WAIT_LOCKDOWN
	end
	return "drop"
end

local function Pump()
	local now = GetTime()
	tokens = math.min(BURST, tokens + (now - lastRefill) / REFILL)
	lastRefill = now
	while now >= holdUntil and tokens >= 1 do
		local queue = #queues[1] > 0 and queues[1] or queues[2]
		local part = queue[1]
		if not part then
			break
		end
		local outcome, wait = SendPart(part)
		if outcome == "retry" then
			holdUntil = now + wait
			tokens = 0
			break
		end
		table.remove(queue, 1)
		if outcome == "sent" then
			tokens = tokens - 1
			C.sent = C.sent + 1
		end
	end
	if Pending() == 0 and ticker then
		ticker:Cancel()
		ticker = nil
	end
end

local function Start()
	if not ticker then
		ticker = C_Timer.NewTicker(TICK, Pump)
	end
end

-- Queues a message for the guild. bulk = history, sent after control messages.
function C.Send(text, bulk)
	if not IsInGuild() then
		return
	end
	local queue = queues[bulk and 2 or 1]
	if #text <= PART then
		queue[#queue + 1] = "1" .. text
	else
		nextID = nextID % #IDS + 1
		local id = IDS:sub(nextID, nextID)
		local size = PART - 1
		local count = math.ceil(#text / size)
		for i = 1, count do
			local chunk = text:sub((i - 1) * size + 1, i * size)
			local mark = i == 1 and "2" or i == count and "4" or "3"
			queue[#queue + 1] = mark .. id .. chunk
		end
	end
	Start()
	Pump()
end

-- Drops what hasn't gone out (leaving a guild).
function C.Clear()
	queues[1], queues[2] = {}, {}
end

--------------------------------------------------------------------------------
-- Receiving
--------------------------------------------------------------------------------

local partial = {} -- [sender .. id] = { parts }

function C.Receive(prefix, text, channel, sender)
	if prefix ~= C.PREFIX or channel ~= "GUILD" or type(text) ~= "string" or text == "" then
		return
	end
	-- The guild channel hands our own messages back too.
	if ns.U.NameKey(sender) == ns.U.NameKey(ns.U.PlayerName()) then
		return
	end
	C.received = C.received + 1
	local mark = text:sub(1, 1)
	if mark == "1" then
		ns.Sync.Handle(text:sub(2), sender)
		return
	end
	local key = sender .. "\0" .. text:sub(2, 2)
	local body = text:sub(3)
	if mark == "2" then
		partial[key] = { body }
	elseif mark == "3" then
		local parts = partial[key]
		if parts then
			parts[#parts + 1] = body
			if #parts > 400 then
				partial[key] = nil -- runaway
			end
		end
	elseif mark == "4" then
		local parts = partial[key]
		if parts then
			partial[key] = nil
			parts[#parts + 1] = body
			ns.Sync.Handle(table.concat(parts), sender)
		end
	end
end
