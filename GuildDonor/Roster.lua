local _, ns = ...
local U = ns.U

-- The guild roster, read by name key, for ranks (who is an officer) and
-- class colours. Names may come with or without a surname: a key without one
-- is matched to the only member with that first name.

local R = {}
ns.Roster = R

local members = {} -- [name key] = { name, rank, class, online }
local byFirst = {} -- [first name key] = name key, or false when two members share it
R.members = members
R.loaded = false

function R.Request()
	if C_GuildInfo and C_GuildInfo.GuildRoster then
		C_GuildInfo.GuildRoster()
	elseif GuildRoster then
		GuildRoster()
	end
end

function R.Update()
	if not IsInGuild() then
		wipe(members)
		wipe(byFirst)
		R.loaded = false
		return
	end
	local total = GetNumGuildMembers() or 0
	if total == 0 then
		return
	end
	wipe(members)
	wipe(byFirst)
	for i = 1, total do
		local name, _, rankIndex, _, _, _, _, _, online, _, class = GetGuildRosterInfo(i)
		if type(name) == "string" and name ~= "" then
			local key = U.NameKey(name)
			members[key] = { name = U.StripRealm(name), rank = rankIndex, class = class, online = online }
			local first = U.FirstName(key)
			if first and first ~= key then
				if byFirst[first] == nil then
					byFirst[first] = key
				elseif byFirst[first] ~= key then
					byFirst[first] = false
				end
			end
		end
	end
	R.loaded = true
	ns.Fire("ROSTER")
end

-- The member a name key stands for: the same key, or the one member whose
-- first name it is, or (for a key with a surname the roster lacks) the
-- member with that first name and no surname.
function R.Find(key)
	if not key then
		return nil
	end
	local m = members[key]
	if m then
		return m, key
	end
	local full = byFirst[key]
	if full then
		return members[full], full
	end
	local first = U.FirstName(key)
	if first and first ~= key and members[first] then
		return members[first], first
	end
end

function R.Rank(key)
	local m = R.Find(key)
	return m and m.rank
end

function R.Class(key)
	local m = R.Find(key)
	return m and m.class
end

-- True when a name key stands for the player (with or without surname).
function R.IsMe(key)
	local me = U.NameKey(U.PlayerName())
	if key == me then
		return true
	end
	local first = U.FirstName(me)
	return key == first and byFirst[first] ~= false
end

-- The player's rank: from the roster, else GetGuildInfo (0 is the guild master).
function R.MyRank()
	local _, _, rankIndex = GetGuildInfo("player")
	return rankIndex
end

-- A name as typed by an officer, resolved to a member's name key: the whole
-- name, a unique first name, or a name seen in the bank log.
function R.Resolve(text, g)
	if type(text) ~= "string" or text == "" then
		return nil
	end
	local key = U.NameKey(text)
	local m, found = R.Find(key)
	if m then
		return found
	end
	if g then
		local seen, only = {}, nil
		ns.Store.Each(g, function(e)
			local k = U.NameKey(e.n)
			if k == key then
				only = k
			elseif not only and U.FirstName(k) == key then
				seen[k] = true
			end
		end)
		if only then
			return only
		end
		local single
		for k in pairs(seen) do
			if single then
				return nil -- two people with that first name
			end
			single = k
		end
		return single
	end
end
