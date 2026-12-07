local _, ns = ...
local L, U = ns.L, ns.U

-- The Guild Donor window (leaderboard, activity, wanted items, the bank's
-- contents, items held for the guild, officer page, settings), the settings
-- in the game's options, the
-- item tooltip line, the buttons on the guild bank and the minimap, and the
-- data broker.

local UI = {}
ns.UI = UI

local floor, max, min = math.floor, math.max, math.min
local pairs, ipairs, tonumber, tostring, format = pairs, ipairs, tonumber, tostring, string.format

local WIDTH, HEIGHT = 780, 520
local ROW = 18
local GOLD_TEXT = "ffe0b050"
local GREY = "ff808080"
local VALUE_TEXT = "ffbfbfbf" -- what items are worth, beside their counts

local main
local pages = {}
UI.pages = pages
local current = "board"
local refreshTimer

--------------------------------------------------------------------------------
-- Small widgets
--------------------------------------------------------------------------------

local function Text(parent, font, justify)
	local fs = parent:CreateFontString(nil, "OVERLAY", font or "GameFontHighlightSmall")
	fs:SetJustifyH(justify or "LEFT")
	return fs
end

local function Button(parent, label, width)
	local b = CreateFrame("Button", nil, parent, "UIPanelButtonTemplate")
	b:SetSize(width or 90, 22)
	b:SetText(label)
	return b
end

-- item makes it a box for items: shift-clicking an item while the box has
-- the cursor fills it in, and hovering it says so (item can be the text to
-- show instead).
local function Edit(parent, width, item)
	local e = CreateFrame("EditBox", nil, parent, "InputBoxTemplate")
	e:SetSize(width, 20)
	e:SetAutoFocus(false)
	e:SetFontObject("ChatFontNormal")
	e:SetScript("OnEscapePressed", e.ClearFocus)
	e:SetScript("OnEnterPressed", e.ClearFocus)
	if item then
		e.donorItem = true
		local hint = type(item) == "string" and item
			or L["Click in the box, then shift-click an item in your bags or in chat."]
		e:SetScript("OnEnter", function(self)
			GameTooltip:SetOwner(self, "ANCHOR_TOP")
			GameTooltip:AddLine(hint, 1, 1, 1, true)
			GameTooltip:Show()
		end)
		e:SetScript("OnLeave", function()
			GameTooltip:Hide()
		end)
	end
	return e
end

-- A search box with an X that clears it, shown while there is text.
-- onChange gets the text in lower case.
local function SearchBox(parent, width, onChange)
	local e = Edit(parent, width)
	e:SetTextInsets(0, 16, 0, 0)
	local clear = CreateFrame("Button", nil, e)
	clear:SetSize(14, 14)
	clear:SetPoint("RIGHT", -3, 0)
	local icon = clear:CreateTexture(nil, "ARTWORK")
	icon:SetAllPoints()
	icon:SetTexture("Interface\\FriendsFrame\\ClearBroadcastIcon")
	icon:SetAlpha(0.5)
	clear:SetScript("OnEnter", function()
		icon:SetAlpha(1)
		GameTooltip:SetOwner(clear, "ANCHOR_RIGHT")
		GameTooltip:AddLine(L["Clear the search"], 1, 1, 1)
		GameTooltip:Show()
	end)
	clear:SetScript("OnLeave", function()
		icon:SetAlpha(0.5)
		GameTooltip:Hide()
	end)
	clear:SetScript("OnClick", function()
		e:SetText("")
		e:ClearFocus()
	end)
	clear:Hide()
	e.clear = clear
	e:SetScript("OnTextChanged", function(self)
		local text = self:GetText() or ""
		clear:SetShown(text ~= "")
		onChange(text:lower())
	end)
	return e
end

local function Label(parent, text, anchor, x, y)
	local fs = Text(parent, "GameFontNormalSmall")
	fs:SetText(text)
	fs:SetPoint("TOPLEFT", anchor, "TOPLEFT", x, y)
	return fs
end

-- A toggle row of buttons: only the chosen one stays lit.
local function Choices(parent, list, onPick)
	local group = { buttons = {} }
	local prev
	for _, choice in ipairs(list) do
		local b = Button(parent, choice.text, choice.width or 86)
		if prev then
			b:SetPoint("LEFT", prev, "RIGHT", 2, 0)
		end
		b:SetScript("OnClick", function()
			group:Pick(choice.value)
			onPick(choice.value)
		end)
		group.buttons[choice.value] = b
		prev = b
	end
	group.first = group.buttons[list[1].value]
	function group:Pick(value)
		self.value = value
		for v, b in pairs(self.buttons) do
			if v == value then
				b:LockHighlight()
			else
				b:UnlockHighlight()
			end
		end
	end
	return group
end

-- "Guild Donor 1.0.0", the version in grey, from the .toc.
local function Title()
	local version = U.Version()
	return version and ("Guild Donor |cff9d9d9d" .. version .. "|r") or "Guild Donor"
end

local function InsertLink(link)
	if not link then
		return
	end
	if ChatFrameUtil and ChatFrameUtil.InsertLink then
		ChatFrameUtil.InsertLink(link)
	elseif ChatEdit_InsertLink then
		ChatEdit_InsertLink(link)
	end
end

-- A checkbox with its label; clicking the label ticks it too.
local function Check(parent, text, onClick)
	local box = CreateFrame("CheckButton", nil, parent, "UICheckButtonTemplate")
	box:SetSize(24, 24)
	box.label = Text(box, "GameFontHighlight")
	box.label:SetPoint("LEFT", box, "RIGHT", 4, 1)
	box.label:SetText(text)
	box:SetHitRectInsets(0, -(box.label:GetStringWidth() or 200) - 8, 0, 0)
	box:SetScript("OnClick", function(self)
		onClick(self:GetChecked() and true or false)
	end)
	return box
end

local function Confirm(text, onAccept)
	StaticPopupDialogs.GUILDDONOR_CONFIRM = StaticPopupDialogs.GUILDDONOR_CONFIRM or {
		text = "%s", button1 = YES, button2 = NO, timeout = 0, whileDead = true, hideOnEscape = true,
		OnAccept = function(_, data)
			if data then data() end
		end,
	}
	StaticPopup_Show("GUILDDONOR_CONFIRM", text, nil, onAccept)
end

--------------------------------------------------------------------------------
-- A scrolling list with sortable columns
--------------------------------------------------------------------------------

-- columns = { { title, width, justify, sort = key } }. list:SetData(items,
-- render) shows items; render(row, item) fills row.cells[i] (and row.icon).
local function List(parent, columns, numRows, withIcon)
	local list = CreateFrame("Frame", nil, parent)
	list.offset, list.data = 0, {}
	local width = 0
	for _, col in ipairs(columns) do
		width = width + col.width
	end
	list:SetSize(width + 16, 20 + numRows * ROW)

	list.headers = {}
	local x = 0
	for i, col in ipairs(columns) do
		local h = CreateFrame("Button", nil, list)
		h:SetPoint("TOPLEFT", x, 0)
		h:SetSize(col.width, 18)
		local fs = Text(h, "GameFontNormalSmall", col.justify)
		fs:SetPoint("LEFT", 3, 0)
		fs:SetPoint("RIGHT", -3, 0)
		fs:SetText(col.title)
		h.text = fs
		if col.sort then
			h:SetScript("OnClick", function()
				if list.onSort then
					list.onSort(col.sort)
				end
			end)
			h:SetHighlightTexture("Interface\\Buttons\\UI-Listbox-Highlight2", "ADD")
		end
		list.headers[i] = h
		x = x + col.width
	end
	local line = list:CreateTexture(nil, "ARTWORK")
	line:SetColorTexture(1, 0.82, 0, 0.25)
	line:SetPoint("TOPLEFT", 0, -18)
	line:SetSize(width, 1)

	list.rows = {}
	for r = 1, numRows do
		local row = CreateFrame("Button", nil, list)
		row:SetPoint("TOPLEFT", 0, -20 - (r - 1) * ROW)
		row:SetSize(width, ROW)
		row:RegisterForClicks("LeftButtonUp", "RightButtonUp")
		local stripe = row:CreateTexture(nil, "BACKGROUND")
		stripe:SetAllPoints()
		stripe:SetColorTexture(1, 1, 1, r % 2 == 0 and 0.04 or 0)
		row:SetHighlightTexture("Interface\\QuestFrame\\UI-QuestTitleHighlight", "ADD")
		row.cells = {}
		local cx = 0
		for i, col in ipairs(columns) do
			local pad = 3
			if withIcon and i == withIcon then
				row.icon = row:CreateTexture(nil, "ARTWORK")
				row.icon:SetSize(ROW - 2, ROW - 2)
				row.icon:SetPoint("LEFT", cx + 2, 0)
				pad = ROW + 2
			end
			local fs = Text(row, "GameFontHighlightSmall", col.justify)
			fs:SetPoint("LEFT", cx + pad, 0)
			fs:SetWidth(col.width - pad - 3)
			fs:SetHeight(ROW)
			fs:SetWordWrap(false)
			row.cells[i] = fs
			cx = cx + col.width
		end
		row:SetScript("OnClick", function(self, button)
			if list.onClick and self.item then
				list.onClick(self.item, button, self)
			end
		end)
		row:SetScript("OnEnter", function(self)
			if list.onEnter and self.item then
				list.onEnter(self, self.item)
			end
		end)
		row:SetScript("OnLeave", function()
			GameTooltip:Hide()
		end)
		list.rows[r] = row
	end

	local slider = CreateFrame("Slider", nil, list)
	slider:SetOrientation("VERTICAL")
	slider:SetPoint("TOPRIGHT", 0, -20)
	slider:SetSize(12, numRows * ROW)
	slider:SetThumbTexture("Interface\\Buttons\\UI-ScrollBar-Knob")
	local thumb = slider:GetThumbTexture()
	if thumb then
		thumb:SetSize(16, 24)
	end
	local track = slider:CreateTexture(nil, "BACKGROUND")
	track:SetAllPoints()
	track:SetColorTexture(0, 0, 0, 0.3)
	slider:SetMinMaxValues(0, 0)
	slider:SetValueStep(1)
	slider:SetValue(0)
	slider:SetScript("OnValueChanged", function(_, value)
		value = floor(value + 0.5)
		if value ~= list.offset then
			list.offset = value
			list:Update()
		end
	end)
	list.slider = slider

	list:EnableMouseWheel(true)
	list:SetScript("OnMouseWheel", function(_, delta)
		list:ScrollTo(list.offset - delta * 3)
	end)

	list.empty = Text(list, "GameFontDisable", "CENTER")
	list.empty:SetPoint("TOP", 0, -60)

	function list:ScrollTo(offset)
		local most = max(0, #self.data - #self.rows)
		offset = U.Clamp(floor(offset), 0, most)
		self.offset = offset
		self.slider:SetValue(offset)
		self:Update()
	end

	function list:SetData(data, render, emptyText)
		self.data, self.render = data, render
		local most = max(0, #data - #self.rows)
		self.slider:SetMinMaxValues(0, most)
		if most == 0 then
			self.slider:Hide()
		else
			self.slider:Show()
		end
		self.empty:SetText(#data == 0 and (emptyText or "") or "")
		self:ScrollTo(self.offset)
	end

	function list:Update()
		for r, row in ipairs(self.rows) do
			local item = self.data[self.offset + r]
			row.item = item
			if item then
				if row.icon then
					row.icon:SetTexture(nil)
				end
				self.render(row, item)
				row:Show()
			else
				row:Hide()
			end
		end
	end

	return list
end

--------------------------------------------------------------------------------
-- The window
--------------------------------------------------------------------------------

local function Guild()
	return ns.guild
end

local function CreateMain()
	main = CreateFrame("Frame", "GuildDonorFrame", UIParent, "BackdropTemplate")
	main:SetSize(WIDTH, HEIGHT)
	main:SetFrameStrata("HIGH")
	main:SetToplevel(true)
	main:SetClampedToScreen(true)
	main:SetMovable(true)
	main:EnableMouse(true)
	main:RegisterForDrag("LeftButton")
	main:SetScript("OnDragStart", main.StartMoving)
	main:SetScript("OnDragStop", function(self)
		self:StopMovingOrSizing()
		local point, _, relativePoint, x, y = self:GetPoint()
		ns.db.ui.point = { point, relativePoint, x, y }
	end)
	main:SetBackdrop({
		bgFile = "Interface\\Buttons\\WHITE8x8",
		edgeFile = "Interface\\Tooltips\\UI-Tooltip-Border",
		edgeSize = 14,
		insets = { left = 3, right = 3, top = 3, bottom = 3 },
	})
	main:SetBackdropColor(0.05, 0.05, 0.07, 0.95)
	main:SetBackdropBorderColor(0.6, 0.5, 0.3, 1)
	local point = ns.db.ui.point
	if point then
		main:SetPoint(point[1], UIParent, point[2], point[3], point[4])
	else
		main:SetPoint("CENTER")
	end
	main:Hide()
	tinsert(UISpecialFrames, "GuildDonorFrame")

	-- The template's own click goes through HideUIPanel, which refuses addon
	-- frames in combat, so the button hides the window itself.
	local close = CreateFrame("Button", nil, main, "UIPanelCloseButton")
	close:SetPoint("TOPRIGHT", -2, -2)
	close:SetScript("OnClick", function() main:Hide() end)
	main.close = close

	main.title = Text(main, "GameFontNormalLarge")
	main.title:SetPoint("TOPLEFT", 16, -12)
	main.status = Text(main, "GameFontDisableSmall", "RIGHT")
	main.status:SetPoint("TOPRIGHT", -36, -16)

	local tabs = {
		{ value = "board", text = L["Leaderboard"], width = 100 },
		{ value = "activity", text = L["Activity"], width = 80 },
		{ value = "wanted", text = L["Wanted"], width = 76 },
		{ value = "bank", text = L["Bank"], width = 64 },
		{ value = "held", text = L["Held"], width = 64 },
		{ value = "enchants", text = L["Enchants"], width = 84 },
		{ value = "raffle", text = L["Raffle"], width = 70 },
		{ value = "officer", text = L["Officer"], width = 76 },
	}
	main.tabs = Choices(main, tabs, function(value) UI.Show(value) end)
	main.tabs.first:SetPoint("TOPLEFT", 14, -36)
	main.settings = Button(main, L["Settings"], 80)
	main.settings:SetPoint("TOPRIGHT", -14, -36)
	main.settings:SetScript("OnClick", function() UI.Show("settings") end)

	main:SetScript("OnShow", function()
		ns.Roster.Request()
		UI.Refresh()
	end)
	return main
end

local function Page(name)
	local page = CreateFrame("Frame", nil, main)
	page:SetPoint("TOPLEFT", 14, -64)
	page:SetPoint("BOTTOMRIGHT", -14, 12)
	page:Hide()
	pages[name] = page
	return page
end

--------------------------------------------------------------------------------
-- Leaderboard
--------------------------------------------------------------------------------

local board = { period = "season", sort = "points" }

local function MemberName(r)
	local name = r.name or r.key
	local color = U.ClassColor(r.class)
	if r.excluded then
		return U.Color(GREY, name)
	end
	return U.Color(color, name)
end

local BOARD_SORTS = {
	points = function(a, b) return a.points > b.points end,
	name = function(a, b) return (a.name or a.key):lower() < (b.name or b.key):lower() end,
	goldIn = function(a, b) return a.goldIn > b.goldIn end,
	goldOut = function(a, b) return a.goldOut > b.goldOut end,
	itemsIn = function(a, b) return a.itemsIn > b.itemsIn end,
	valueIn = function(a, b) return a.valueIn > b.valueIn end,
	itemsOut = function(a, b) return a.itemsOut > b.itemsOut end,
	valueOut = function(a, b) return a.valueOut > b.valueOut end,
}

local function CreateBoard()
	local page = Page("board")
	local periods = {}
	for _, period in ipairs(ns.Stats.PERIODS) do
		periods[#periods + 1] = { value = period, text = ns.Stats.PERIOD_NAMES[period], width = 90 }
	end
	page.periods = Choices(page, periods, function(value)
		board.period = value
		ns.db.ui.period = value
		UI.Refresh()
	end)
	page.periods.first:SetPoint("TOPLEFT", 0, 0)
	page.summary = Text(page, "GameFontHighlightSmall", "RIGHT")
	page.summary:SetPoint("TOPRIGHT", -4, -6)
	page.summary:SetWidth(360)

	-- Each item count is followed by what those items are worth in points.
	page.list = List(page, {
		{ title = "#", width = 28, justify = "RIGHT" },
		{ title = L["Name"], width = 140, sort = "name" },
		{ title = L["Tier"], width = 112 },
		{ title = L["Points"], width = 62, justify = "RIGHT", sort = "points" },
		{ title = L["Gold in"], width = 70, justify = "RIGHT", sort = "goldIn" },
		{ title = L["Gold out"], width = 70, justify = "RIGHT", sort = "goldOut" },
		{ title = L["Items in"], width = 58, justify = "RIGHT", sort = "itemsIn" },
		{ title = L["Value"], width = 62, justify = "RIGHT", sort = "valueIn" },
		{ title = L["Items out"], width = 62, justify = "RIGHT", sort = "itemsOut" },
		{ title = L["Value"], width = 62, justify = "RIGHT", sort = "valueOut" },
	}, 19)
	page.list:SetPoint("TOPLEFT", 0, -30)
	page.list.onSort = function(key)
		board.sort = key
		UI.Refresh()
	end
	page.list.onClick = function(r)
		UI.ShowMember(r.key)
	end
	page.list.onEnter = function(row, r)
		local g = Guild()
		local st = ns.Officer.Settings(g)
		GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
		GameTooltip:AddLine(MemberName(r))
		local _, tierName, nextAt = ns.Officer.Tier(st, r.points)
		GameTooltip:AddLine(tierName, 1, 0.82, 0)
		GameTooltip:AddDoubleLine(L["Points"], U.Points(r.points), 1, 1, 1, 1, 1, 1)
		if nextAt then
			GameTooltip:AddDoubleLine(L["To the next tier"], U.Points(nextAt - r.points), 0.7, 0.7, 0.7, 0.7, 0.7, 0.7)
		end
		-- Where the points come from: gold, items and officers add up to them.
		GameTooltip:AddLine(" ")
		GameTooltip:AddDoubleLine(L["Gold in / out"], U.Money(r.goldIn, true) .. " / " .. U.Money(r.goldOut, true),
			1, 1, 1, 1, 1, 1)
		GameTooltip:AddDoubleLine(L["Net gold"], U.Money(r.net, true), 1, 1, 1, 1, 1, 1)
		if r.repairs > 0 then
			GameTooltip:AddDoubleLine(L["Guild repairs"], U.Money(r.repairs, true), 1, 1, 1, 1, 1, 1)
		end
		GameTooltip:AddDoubleLine(L["Points from gold"], U.SignedPoints(r.goldPoints), 1, 0.82, 0, 1, 0.82, 0)
		GameTooltip:AddLine(" ")
		GameTooltip:AddDoubleLine(L["Items in / out"], r.itemsIn .. " / " .. r.itemsOut, 1, 1, 1, 1, 1, 1)
		GameTooltip:AddDoubleLine(L["Worth in / out"], U.Points(r.valueIn) .. " / " .. U.Points(r.valueOut),
			1, 1, 1, 1, 1, 1)
		if r.heldIn > 0 or r.heldOut > 0 then
			GameTooltip:AddDoubleLine(L["Of those, held items given / received"], r.heldIn .. " / " .. r.heldOut,
				0.7, 0.7, 0.7, 0.7, 0.7, 0.7)
		end
		if r.fromBank > 0 then
			GameTooltip:AddDoubleLine(L["Of those out, asked for from the guild bank"], r.fromBank, 0.7, 0.7, 0.7, 0.7, 0.7, 0.7)
		end
		if r.handed > 0 then
			GameTooltip:AddDoubleLine(L["Taken out for others who asked (not counted)"], r.handed, 0.7, 0.7, 0.7, 0.7, 0.7, 0.7)
		end
		GameTooltip:AddDoubleLine(L["Points from items"], U.SignedPoints(r.itemPoints), 1, 0.82, 0, 1, 0.82, 0)
		if r.officerPoints ~= 0 then
			GameTooltip:AddLine(" ")
			GameTooltip:AddDoubleLine(L["Points from officers"], U.SignedPoints(r.officerPoints), 1, 0.82, 0, 1, 0.82, 0)
		end
		if r.last > 0 then
			GameTooltip:AddDoubleLine(L["Last seen at the bank"], U.When(r.last), 1, 1, 1, 1, 1, 1)
		end
		if r.excluded then
			GameTooltip:AddLine(L["Left off the leaderboard by an officer."], 0.6, 0.6, 0.6)
		end
		GameTooltip:AddLine(L["Click to see their history."], 0.5, 0.5, 0.5)
		GameTooltip:Show()
	end

	page.you = Text(page, "GameFontNormal")
	page.you:SetPoint("BOTTOMLEFT", 2, 4)
	page.you:SetWidth(WIDTH - 40)
	return page
end

local function RefreshBoard(page)
	local g = Guild()
	page.periods:Pick(board.period)
	local result = ns.Stats.Board(g, board.period)
	local rows = {}
	for _, r in ipairs(result.rows) do
		rows[#rows + 1] = r
	end
	local by = BOARD_SORTS[board.sort] or BOARD_SORTS.points
	table.sort(rows, function(a, b)
		if a.excluded ~= b.excluded then
			return not a.excluded
		end
		if by(a, b) then return true end
		if by(b, a) then return false end
		return a.key < b.key
	end)
	page.list:SetData(rows, function(row, r)
		local c = row.cells
		c[1]:SetText(r.place or "-")
		c[2]:SetText(MemberName(r))
		c[3]:SetText(r.excluded and U.Color(GREY, L["(left off)"]) or U.Color(GOLD_TEXT, r.tierName))
		c[4]:SetText(U.Points(r.points))
		c[5]:SetText(U.Money(r.goldIn, true))
		c[6]:SetText(U.Money(r.goldOut, true))
		c[7]:SetText(U.Group(r.itemsIn))
		c[8]:SetText(U.Color(VALUE_TEXT, U.Points(r.valueIn)))
		c[9]:SetText(U.Group(r.itemsOut))
		c[10]:SetText(U.Color(VALUE_TEXT, U.Points(r.valueOut)))
	end, L["Nothing yet. Open the guild bank to read its log, or wait for guild mates with Guild Donor to share theirs."])

	local summary
	if board.period == "season" then
		local season = result.season
		if season and season.v and season.v ~= "" then
			summary = L["Season %s, since %s"]:format(season.v, U.Date(season.s))
		elseif season then
			summary = L["This season, since %s"]:format(U.Date(season.s))
		else
			summary = L["No season started yet: counting from the start of the records"]
		end
	elseif board.period == "week" or board.period == "month" then
		summary = L["Since %s"]:format(U.Date(result.from))
	else
		summary = L["Everything Guild Donor has seen"]
	end
	summary = summary .. " · " .. L["%d members, %s points"]:format(result.members, U.Points(result.total))
	if result.pending then
		summary = summary .. " · " .. L["loading items..."]
	end
	page.summary:SetText(summary)

	local mine = ns.Stats.Mine(g, board.period)
	if mine and not mine.excluded then
		local st = ns.Officer.Settings(g)
		local _, _, nextAt = ns.Officer.Tier(st, mine.points)
		local text = L["You: #%d, %s points, %s"]:format(mine.place or 0, U.Points(mine.points), mine.tierName)
		if nextAt then
			text = text .. " · " .. L["%s more to %s"]:format(U.Points(nextAt - mine.points),
				ns.Officer.TIER_NAMES[mine.tier + 1])
		end
		page.you:SetText(text)
	else
		page.you:SetText(L["Deposit gold or useful items in the guild bank to earn points."])
	end
end

--------------------------------------------------------------------------------
-- Activity
--------------------------------------------------------------------------------

local activity = { kind = "all", member = nil, search = "" }

local function ActionText(e, tab)
	local verb = ns.Stats.VERBS[e.k] or e.k
	return verb
end

local function CreateActivity()
	local page = Page("activity")
	page.kinds = Choices(page, {
		{ value = "all", text = L["All"], width = 70 },
		{ value = "gold", text = L["Gold"], width = 70 },
		{ value = "items", text = L["Items"], width = 70 },
	}, function(value)
		activity.kind = value
		UI.Refresh()
	end)
	page.kinds.first:SetPoint("TOPLEFT", 0, 0)

	local searchLabel = Text(page, "GameFontNormalSmall")
	searchLabel:SetText(L["Search"])
	searchLabel:SetPoint("LEFT", page.kinds.buttons.items, "RIGHT", 16, 0)
	page.search = SearchBox(page, 160, function(text)
		activity.search = text
		UI.Refresh()
	end)
	page.search:SetPoint("LEFT", searchLabel, "RIGHT", 8, 0)

	page.member = Text(page, "GameFontHighlightSmall")
	page.member:SetPoint("LEFT", page.search, "RIGHT", 16, 0)
	page.clear = Button(page, L["Everyone"], 80)
	page.clear:SetPoint("LEFT", page.member, "RIGHT", 8, 0)
	page.clear:SetScript("OnClick", function()
		activity.member = nil
		UI.Refresh()
	end)

	page.list = List(page, {
		{ title = L["When"], width = 104 },
		{ title = L["Who"], width = 140 },
		{ title = L["Did"], width = 112 },
		{ title = L["What"], width = 240 },
		{ title = L["Tab"], width = 66 },
		{ title = L["Points"], width = 60, justify = "RIGHT" },
	}, 19, 4)
	page.list:SetPoint("TOPLEFT", 0, -30)
	page.list.onEnter = function(row, a)
		local g = Guild()
		GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
		if a.held and a.held.s then
			-- An enchant: what it took from the enchanter.
			if GameTooltip.SetSpellByID then
				GameTooltip:SetSpellByID(a.held.s)
			end
			GameTooltip:AddLine(" ")
			GameTooltip:AddLine(L["%s enchanted for %s, %s."]:format(ns.Stats.DisplayName(g, a.held.holder),
				ns.Stats.DisplayName(g, a.held.asker), ns.Held.HOW_TEXT[a.held.w] or ""), 1, 1, 1, true)
			local mats = ns.Held.DecodeMats(a.held.m)
			GameTooltip:AddLine(#mats > 0 and L["The enchanter's materials: %s"]:format(ns.Held.MatsText(mats))
				or L["The materials were all supplied by whoever asked."], 0.7, 0.7, 0.7, true)
			GameTooltip:AddLine(tostring(date("%b %d %H:%M", a.t)), 0.7, 0.7, 0.7)
			if ns.Officer.PlayerIsOfficer(g) then
				GameTooltip:AddLine(L["Right-click to take it back."], 0.5, 0.5, 0.5)
			end
			GameTooltip:Show()
			return
		elseif a.held and a.held.bank then
			GameTooltip:SetHyperlink("item:" .. a.e.i)
			GameTooltip:AddLine(" ")
			GameTooltip:AddLine(L["%s took %s out of the guild bank for %s, who asked for it, and handed it over %s."]:format(
				ns.Stats.DisplayName(g, a.held.holder), ns.Held.ItemText(a.held.i, a.held.c),
				ns.Stats.DisplayName(g, a.held.asker), ns.Held.HOW_TEXT[a.held.w] or ""), 1, 1, 1, true)
			GameTooltip:AddLine(L["Taking it out costs %s nothing; %s pays for it."]:format(
				ns.Stats.DisplayName(g, a.held.holder), ns.Stats.DisplayName(g, a.held.asker)), 0.7, 0.7, 0.7, true)
			GameTooltip:AddLine(tostring(date("%b %d %H:%M", a.t)), 0.7, 0.7, 0.7)
			if ns.Officer.PlayerIsOfficer(g) then
				GameTooltip:AddLine(L["Right-click to take it back."], 0.5, 0.5, 0.5)
			end
			GameTooltip:Show()
			return
		elseif a.held then
			GameTooltip:SetHyperlink("item:" .. a.e.i)
			GameTooltip:AddLine(" ")
			GameTooltip:AddLine(L["%s gave %s to %s from their bags, %s."]:format(ns.Stats.DisplayName(g, a.held.holder),
				ns.Held.ItemText(a.held.i, a.held.c), ns.Stats.DisplayName(g, a.held.asker),
				ns.Held.HOW_TEXT[a.held.w] or ""), 1, 1, 1, true)
			GameTooltip:AddLine(tostring(date("%b %d %H:%M", a.t)), 0.7, 0.7, 0.7)
			if ns.Officer.PlayerIsOfficer(g) then
				GameTooltip:AddLine(L["Right-click to take it back."], 0.5, 0.5, 0.5)
			end
			GameTooltip:Show()
			return
		end
		if a.e.i then
			GameTooltip:SetHyperlink("item:" .. a.e.i)
		else
			GameTooltip:AddLine(U.Money(a.e.c))
		end
		GameTooltip:AddLine(" ")
		GameTooltip:AddLine(L["Between %s and %s"]:format(date("%b %d %H:%M", a.e.lo + U.SLACK),
			date("%b %d %H:%M", a.e.hi - U.SLACK)), 0.7, 0.7, 0.7)
		local voided = ns.Stats.Voided(g)[a.e]
		if voided then
			GameTooltip:AddLine(L["Voided by %s%s"]:format(voided.a, voided.r and voided.r ~= ""
				and (": " .. voided.r) or ""), 1, 0.4, 0.4)
		end
		if ns.Officer.PlayerIsOfficer(g) then
			GameTooltip:AddLine(voided and L["Right-click to count it again."] or L["Right-click to void it."],
				0.5, 0.5, 0.5)
		end
		GameTooltip:Show()
	end
	page.list.onClick = function(a, button)
		local g = Guild()
		if button == "RightButton" and a.held then
			if ns.Officer.PlayerIsOfficer(g) then
				Confirm(L["Take this back? It will count for no points.\n%s"]:format(ns.Stats.DescribeEvent(a.e, a.tab, g)),
					function() ns.Held.Remove(a.held.id) end)
			end
		elseif button == "RightButton" and ns.Officer.PlayerIsOfficer(g) then
			local voided = ns.Stats.Voided(g)[a.e]
			local what = ns.Stats.DescribeEvent(a.e, a.tab, g)
			if voided then
				Confirm(L["Count this again?\n%s"]:format(what), function() ns.Officer.Undo(voided.id) end)
			elseif ns.Stats.EventPoints(g, a.e, a.tab) ~= nil or a.e.k == "d" or a.e.k == "w" then
				Confirm(L["Void this? It will count for nothing.\n%s"]:format(what), function() ns.Officer.Void(a.e, a.tab) end)
			end
		elseif button == "LeftButton" and IsModifiedClick and IsModifiedClick("CHATLINK") and a.e.i then
			InsertLink(U.ItemLink(a.e.i))
		elseif button == "LeftButton" then
			activity.member = a.member
			UI.Refresh()
		end
	end
	page.count = Text(page, "GameFontDisableSmall")
	page.count:SetPoint("BOTTOMLEFT", 2, 4)
	page.count:SetWidth(WIDTH - 40)
	return page
end

-- Item lines from a bank tab the player's rank may not see are left out (the
-- player's own lines stay); they still count for points.
local function Visible(a, g)
	return a.held ~= nil or a.tab == ns.Store.MONEY or ns.Bank.CanView(g, a.tab) or ns.Roster.IsMe(a.member)
end

local function Matches(a, g)
	local e = a.e
	if activity.member and a.member ~= activity.member then
		return false
	end
	if activity.kind == "gold" and a.tab ~= ns.Store.MONEY then
		return false
	end
	if activity.kind == "items" and a.tab == ns.Store.MONEY then
		return false
	end
	local search = activity.search
	if search ~= "" then
		if e.n:lower():find(search, 1, true) then
			return true
		end
		local name = e.i and ns.Values.Name(e.i)
		return name and name:lower():find(search, 1, true) and true or false
	end
	return true
end

local function RefreshActivity(page)
	local g = Guild()
	page.kinds:Pick(activity.kind)
	if activity.member then
		page.member:SetText(L["Only %s"]:format(ns.Stats.DisplayName(g, activity.member)))
		page.clear:Show()
	else
		page.member:SetText("")
		page.clear:Hide()
	end
	local shown, visible, hidden = {}, 0, 0
	for _, a in ipairs(ns.Stats.Activity(g)) do
		if not Visible(a, g) then
			hidden = hidden + 1
		else
			visible = visible + 1
			if Matches(a, g) then
				shown[#shown + 1] = a
			end
		end
	end
	local voided = ns.Stats.Voided(g)
	local st = ns.Officer.Settings(g)
	page.list:SetData(shown, function(row, a)
		local e, c = a.e, row.cells
		local void = voided[e]
		local dim = void and GREY
		c[1]:SetText(U.Color(dim, U.When(a.t)))
		c[2]:SetText(U.Color(dim or U.ClassColor(ns.Roster.Class(a.member)), U.Who(e.n)))
		if a.held and a.held.bank then
			-- Taken out of the guild bank by an officer for someone who asked.
			c[3]:SetText(e.k == "d" and L["handed over"] or L["received"])
			c[4]:SetText((e.k == "d" and L["%s to %s"] or L["%s from %s"]):format(ns.Stats.WhatText(e, a.tab),
				ns.Stats.DisplayName(g, a.other)))
		elseif a.held then
			c[3]:SetText(e.k == "d" and L["gave"] or L["received"])
			c[4]:SetText((e.k == "d" and L["%s to %s"] or L["%s from %s"]):format(
				a.held.s and ns.Held.Thing(a.held) or ns.Stats.WhatText(e, a.tab), ns.Stats.DisplayName(g, a.other)))
		else
			c[3]:SetText(U.Color(dim, ActionText(e, a.tab)))
			c[4]:SetText(void and U.Color(GREY, ns.Stats.WhatText(e, a.tab):gsub("|c%x%x%x%x%x%x%x%x", ""):gsub("|r", ""))
				or ns.Stats.WhatText(e, a.tab))
		end
		if (e.i or e.s) and row.icon then
			row.icon:SetTexture(e.s and ns.Held.EnchantIcon(e.s) or U.ItemIcon(e.i))
			row.icon:SetDesaturated(void and true or false)
		end
		local bankTab = a.held and a.held.bank and a.held.ask.tab
		c[5]:SetText(U.Color(dim, bankTab and ns.Bank.TabName(g, bankTab) or ns.Stats.TabName(a.tab)))
		local points, loading
		if a.held then
			-- What it is worth, taken off in part (the withdrawal share) for whoever received it
			-- (and, from the guild bank, given back to the officer who took it out).
			points, loading = ns.Held.GiveValue(g, a.held)
			if e.k == "w" then
				points = -points * st.wfac
			elseif a.held.bank then
				points = points * st.wfac
			end
		else
			points, loading = ns.Stats.EventPoints(g, e, a.tab, st)
		end
		if void then
			c[6]:SetText(U.Color(GREY, L["void"]))
		elseif loading then
			c[6]:SetText("…")
		elseif points then
			c[6]:SetText(U.Color(points < 0 and "ffff6060" or "ff60ff60", (points > 0 and "+" or "") .. U.Points(points)))
		else
			c[6]:SetText("")
		end
	end, L["No log lines match."])
	local count = L["%d of %d log lines. Click a line to see only that member; shift-click links the item."]:format(
		#shown, visible)
	if hidden > 0 then
		count = count .. " " .. (ns.Bank.MyMask(g) and L["Lines from bank tabs your rank can't see are left out."]
			or L["Item lines are left out until Guild Donor knows which bank tabs your rank may see (open the guild bank once)."])
	end
	page.count:SetText(count)
end

--------------------------------------------------------------------------------
-- Wanted
--------------------------------------------------------------------------------

local function Progress(g, id, since)
	local count = 0
	ns.Store.Each(g, function(e, tab)
		if tab ~= ns.Store.MONEY and e.i == id and e.k == "d" and e.hi >= since then
			count = count + e.c
		end
	end)
	for _, rec in ipairs(ns.Officer.Settings(g).adjustments) do
		if rec.i == id and rec.t >= since then
			count = count + (rec.c or 0)
		end
	end
	return count
end

local function CreateWanted()
	local page = Page("wanted")
	page.intro = Text(page, "GameFontHighlightSmall")
	page.intro:SetPoint("TOPLEFT", 2, -4)
	page.intro:SetWidth(WIDTH - 40)
	page.intro:SetText(L["The guild's wish list. Deposits of these items earn bonus points while they are wanted."])

	page.list = List(page, {
		{ title = L["Item"], width = 290 },
		{ title = L["Bonus"], width = 70, justify = "RIGHT" },
		{ title = L["Donated / goal"], width = 120, justify = "RIGHT" },
		{ title = L["Points each"], width = 90, justify = "RIGHT" },
		{ title = L["Since"], width = 120, justify = "RIGHT" },
	}, 16, 1)
	page.list:SetPoint("TOPLEFT", 0, -24)
	page.list.onEnter = function(row, w)
		GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
		GameTooltip:SetHyperlink("item:" .. w.id)
		GameTooltip:Show()
	end
	page.list.onClick = function(w)
		if page.item then
			page.item:SetText(U.ItemLink(w.id) or ("item:" .. w.id))
			page.mult:SetText(tostring(w.m))
			page.goal:SetText(w.goal and tostring(w.goal) or "")
		end
	end

	-- Officer controls.
	local bar = CreateFrame("Frame", nil, page)
	bar:SetPoint("BOTTOMLEFT", 0, 0)
	bar:SetSize(WIDTH - 30, 30)
	page.bar = bar
	page.help = Text(bar, "GameFontHighlightSmall")
	page.help:SetPoint("BOTTOMLEFT", bar, "TOPLEFT", 2, 6)
	page.help:SetWidth(WIDTH - 40)
	page.help:SetText(L["To add an item, shift-click it in your bags or in chat while this page is open, and it goes in the Item box. Give it a bonus (and a goal if you like), then click Add / update. Click a row to change or remove an item."])
	local itemLabel = Label(bar, L["Item"], bar, 2, -8)
	page.item = Edit(bar, 220, L["Shift-click an item in your bags or in chat to put it here."])
	page.item:SetPoint("LEFT", itemLabel, "RIGHT", 8, 0)
	local multLabel = Text(bar, "GameFontNormalSmall")
	multLabel:SetText(L["Bonus x"])
	multLabel:SetPoint("LEFT", page.item, "RIGHT", 12, 0)
	page.mult = Edit(bar, 40)
	page.mult:SetPoint("LEFT", multLabel, "RIGHT", 8, 0)
	page.mult:SetText("2")
	local goalLabel = Text(bar, "GameFontNormalSmall")
	goalLabel:SetText(L["Goal"])
	goalLabel:SetPoint("LEFT", page.mult, "RIGHT", 12, 0)
	page.goal = Edit(bar, 50)
	page.goal:SetPoint("LEFT", goalLabel, "RIGHT", 8, 0)
	local add = Button(bar, L["Add / update"], 100)
	add:SetPoint("LEFT", page.goal, "RIGHT", 10, 0)
	add:SetScript("OnClick", function()
		local id = U.ParseItem(page.item:GetText())
		local mult = tonumber(page.mult:GetText())
		if not id or not mult or mult <= 0 then
			U.Print(L["Shift-click an item in your bags or in chat to put it in the Item box, and give a bonus, like 2 for double points."])
			return
		end
		if not ns.Values.CheckDepositable(id) then
			return
		end
		local goal = tonumber(page.goal:GetText())
		ns.Officer.Set("want:" .. id, mult .. "," .. (goal and floor(goal) or ""))
	end)
	local remove = Button(bar, L["Remove"], 80)
	remove:SetPoint("LEFT", add, "RIGHT", 4, 0)
	remove:SetScript("OnClick", function()
		local id = U.ParseItem(page.item:GetText())
		if id and ns.Officer.Settings(Guild()).wantNow[id] then
			ns.Officer.Set("want:" .. id, "")
		end
	end)
	page.note = Text(page, "GameFontDisableSmall")
	page.note:SetPoint("BOTTOMLEFT", 2, 8)
	page.note:SetText(L["Officers choose the wanted items."])
	page.buttons = { add = add, remove = remove }
	return page
end

local function RefreshWanted(page)
	local g = Guild()
	local st = ns.Officer.Settings(g)
	local list = {}
	for id, w in pairs(st.wantNow) do
		local donated = Progress(g, id, w.t)
		list[#list + 1] = { id = id, m = w.m, goal = w.goal, t = w.t, donated = donated }
	end
	table.sort(list, function(a, b)
		if a.t ~= b.t then return a.t > b.t end
		return a.id < b.id
	end)
	page.list:SetData(list, function(row, w)
		local c = row.cells
		row.icon:SetTexture(U.ItemIcon(w.id))
		c[1]:SetText(U.ItemLink(w.id) or ns.Values.Name(w.id) or ("item " .. w.id))
		c[2]:SetText("x" .. U.Points(w.m))
		local done = w.goal and w.donated >= w.goal
		c[3]:SetText(U.Color(done and "ff60ff60" or nil, w.goal and (w.donated .. " / " .. w.goal) or tostring(w.donated)))
		local per = ns.Values.PerItem(g, w.id)
		c[4]:SetText(per and U.Points(per * w.m) or "…")
		c[5]:SetText(U.Date(w.t))
	end, L["Nothing on the wish list right now."])
	local officer = ns.Officer.PlayerIsOfficer(g)
	if officer then
		page.bar:Show()
		page.note:Hide()
	else
		page.bar:Hide()
		page.note:Show()
	end
end

--------------------------------------------------------------------------------
-- Bank
--------------------------------------------------------------------------------

-- pick: { i, tab } an item from a tab the player's rank can only ask for, to ask an officer for.
local bankView = { mode = "tabs", tab = nil, search = "", multi = false, sort = "name", pick = nil }

local SLOT, SLOT_GAP, GROUP_GAP = 36, 4, 10
local ORANGE = "ffff9933"

-- Slots as the guild bank shows them: seven columns of fourteen, each two
-- slots wide, numbered down the left half and then down the right.
local function SlotPosition(slot)
	local column = floor((slot - 1) / 14)
	local index = (slot - 1) % 14
	local x = column * (2 * (SLOT + SLOT_GAP) + GROUP_GAP) + floor(index / 7) * (SLOT + SLOT_GAP)
	local y = (index % 7) * (SLOT + SLOT_GAP)
	return x, -y
end

local function KeyLink(key)
	local GetInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
	local _, link = GetInfo(key)
	return link
end

local function KeyName(key)
	local GetInfo = C_Item and C_Item.GetItemInfo or GetItemInfo
	local name = GetInfo(key)
	return name or ns.Values.Name(ns.Bank.KeyID(key)) or ("item:" .. tostring(ns.Bank.KeyID(key)))
end

-- True while the Bank page shows an item's tooltip: that page adds its own
-- list of who put it in, so the one other item tooltips get is left off.
local ownItemTooltip = false

local function ItemTooltip(owner, key, extra)
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	ownItemTooltip = true
	pcall(GameTooltip.SetHyperlink, GameTooltip, ns.Bank.Hyperlink(key))
	ownItemTooltip = false
	if extra then
		extra(GameTooltip)
	end
	GameTooltip:Show()
end

-- Items held for the guild (Held.lua) show on the Bank page and the Held page.
local heldView = { selected = nil, ask = nil, all = false }
local HELD_COLOR = "ff66ccff"

local function HeldName(g, key)
	return U.Color(U.ClassColor(ns.Roster.Class(key)), ns.Stats.DisplayName(g, key))
end

local function ItemIDTooltip(owner, id, extra)
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	ownItemTooltip = true
	pcall(GameTooltip.SetHyperlink, GameTooltip, "item:" .. id)
	ownItemTooltip = false
	if extra then
		extra(GameTooltip)
	end
	GameTooltip:Show()
end

-- Who holds it, their note, and who asks for it.
local function AddHeldLines(tooltip, g, listing)
	tooltip:AddLine(" ")
	tooltip:AddLine(L["Held for the guild by %s: %d"]:format(HeldName(g, listing.holder), listing.c), 1, 0.82, 0)
	if listing.r then
		tooltip:AddLine(listing.r, 1, 1, 1, true)
	end
	for _, a in ipairs(ns.Held.State(g).askList) do
		if a.open and a.holder == listing.holder and a.i == listing.i then
			tooltip:AddDoubleLine(HeldName(g, a.asker), L["asks for %d"]:format(a.c - a.given), 1, 1, 1, 1, 1, 1)
		end
	end
end

-- An enchant's tooltip: its spell, then what extra adds.
local function EnchantTooltip(owner, s, extra)
	GameTooltip:SetOwner(owner, "ANCHOR_RIGHT")
	if not (GameTooltip.SetSpellByID and pcall(GameTooltip.SetSpellByID, GameTooltip, s)) then
		GameTooltip:AddLine(ns.Held.EnchantName(s), 1, 1, 1)
	end
	if extra then
		extra(GameTooltip)
	end
	GameTooltip:Show()
end

-- What an enchant takes, what that is worth, and who knows it.
local function AddEnchantLines(tooltip, g, s)
	local craft = ns.Held.State(g).crafts[s]
	tooltip:AddLine(" ")
	if not craft then
		tooltip:AddLine(L["No guild enchanter with Guild Donor has shown they know it yet."], 0.7, 0.7, 0.7, true)
		return
	end
	tooltip:AddLine(L["Materials"], 1, 0.82, 0)
	for _, m in ipairs(craft.mats) do
		tooltip:AddDoubleLine(ns.Held.ItemText(m.id), tostring(m.n), 1, 1, 1, 1, 1, 1)
	end
	tooltip:AddDoubleLine(L["Worth"], L["%s points"]:format(U.Points(ns.Held.MatsValue(g, craft.mats))),
		0.7, 0.7, 0.7, 1, 1, 1)
	local names = {}
	for i, who in ipairs(craft.by) do
		names[i] = HeldName(g, who)
	end
	tooltip:AddLine(L["Known by %s"]:format(table.concat(names, ", ")), 0.7, 0.7, 0.7, true)
end

-- Who put an item in (ns.Stats.Depositors): names in class colours.
local function WhoName(who)
	return U.Color(U.ClassColor(who.class), who.name)
end

-- "Kishk, Aelida +2" for the Combined list.
local function DepositorsText(list)
	if #list == 0 then
		return U.Color(GREY, L["not in the log"])
	end
	local names = {}
	for i = 1, math.min(2, #list) do
		names[i] = WhoName(list[i])
	end
	local text = table.concat(names, ", ")
	if #list > 2 then
		text = text .. U.Color(GREY, " +" .. (#list - 2))
	end
	return text
end

local MAX_DEPOSITOR_LINES = 8

local function AddDepositors(tooltip, header, list, left, most)
	most = most or MAX_DEPOSITOR_LINES
	tooltip:AddLine(" ")
	tooltip:AddLine(header, 1, 0.82, 0)
	for i, who in ipairs(list) do
		if i > most then
			local rest = 0
			for j = i, #list do
				rest = rest + list[j].count
			end
			tooltip:AddDoubleLine(L["%d more members"]:format(#list - i + 1), U.Group(rest), 0.7, 0.7, 0.7, 1, 1, 1)
			break
		end
		tooltip:AddDoubleLine(WhoName(who), ("%s  (%s)"):format(U.Group(who.count), U.When(who.last)),
			1, 1, 1, 1, 1, 1)
	end
	if left > 0 then
		tooltip:AddLine(L["%s put in before the log starts, or moved between tabs."]:format(U.Group(left)),
			0.6, 0.6, 0.6, true)
	end
end

-- Who asked for an item from the guild bank, and how many.
local function AddBankAsks(tooltip, g, id)
	local asks = id and ns.Held.BankAsks(g, id) or {}
	if #asks == 0 then
		return
	end
	tooltip:AddLine(" ")
	tooltip:AddLine(L["Asked for from the guild bank by"], 1, 0.82, 0)
	for _, a in ipairs(asks) do
		tooltip:AddDoubleLine(HeldName(g, a.asker), U.Group(a.c - a.given), 1, 1, 1, 1, 1, 1)
	end
end

local function SlotButton(parent)
	local b = CreateFrame("Button", nil, parent)
	b:SetSize(SLOT, SLOT)
	local bg = b:CreateTexture(nil, "BACKGROUND")
	bg:SetAllPoints()
	bg:SetTexture("Interface\\Buttons\\UI-Slot-Background")
	bg:SetTexCoord(0, 0.640625, 0, 0.640625)
	b.icon = b:CreateTexture(nil, "ARTWORK")
	b.icon:SetPoint("TOPLEFT", 1, -1)
	b.icon:SetPoint("BOTTOMRIGHT", -1, 1)
	b.count = b:CreateFontString(nil, "OVERLAY", "NumberFontNormal")
	b.count:SetPoint("BOTTOMRIGHT", -2, 2)
	-- A gold border: someone asked for this item from the guild bank.
	b.asked = b:CreateTexture(nil, "OVERLAY")
	b.asked:SetTexture("Interface\\Buttons\\UI-ActionButton-Border")
	b.asked:SetBlendMode("ADD")
	b.asked:SetVertexColor(1, 0.82, 0)
	b.asked:SetSize(SLOT * 1.8, SLOT * 1.8)
	b.asked:SetPoint("CENTER")
	b.asked:Hide()
	b:SetHighlightTexture("Interface\\Buttons\\ButtonHilight-Square", "ADD")
	b:SetScript("OnEnter", function(self)
		local listing = self.held
		if listing then
			ItemIDTooltip(self, listing.i, function(tooltip)
				AddHeldLines(tooltip, Guild(), listing)
				tooltip:AddLine(L["Click to see it on the Held page; shift-click links it."], 0.5, 0.5, 0.5, true)
			end)
			return
		end
		if not self.key then
			return
		end
		ItemTooltip(self, self.key, function(tooltip)
			local g = Guild()
			local tab = bankView.tab
			local snap = tab and ns.Bank.Data(g).tabs[tab]
			if not snap then
				return
			end
			-- Every stack of it in this tab, not just this one: they're alike.
			local count = 0
			for _, s in pairs(snap.s) do
				if s.k == self.key then
					count = count + s.c
				end
			end
			local list, left = ns.Stats.Depositors(g, ns.Bank.KeyID(self.key), { [tab] = snap.t }, count)
			AddDepositors(tooltip, L["Deposited by (all %s in this tab)"]:format(U.Group(count)), list, left)
			AddBankAsks(tooltip, g, ns.Bank.KeyID(self.key))
			if ns.Bank.AskOnly(g, tab) then
				tooltip:AddLine(L["Your rank can't take items out of this tab: click to ask an officer for it."],
					0.5, 0.5, 0.5, true)
			end
		end)
	end)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	b:SetScript("OnClick", function(self)
		local link = self.held and U.ItemLink(self.held.i) or (self.key and KeyLink(self.key))
		if link and IsModifiedClick and IsModifiedClick("CHATLINK") then
			InsertLink(link)
		elseif self.held then
			UI.ShowHeld(self.held)
		elseif self.key and bankView.tab and ns.Bank.AskOnly(Guild(), bankView.tab) then
			bankView.pick = { i = ns.Bank.KeyID(self.key), tab = bankView.tab }
			UI.Refresh()
		elseif bankView.pick then
			bankView.pick = nil
			UI.Refresh()
		end
	end)
	return b
end

local BANK_SORTS = {
	name = function(a, b) return a.name < b.name end,
	count = function(a, b) return a.total > b.total end,
	stacks = function(a, b) return a.stacks > b.stacks end,
	tabs = function(a, b) return a.tabCount > b.tabCount end,
	by = function(a, b) return a.byFirst < b.byFirst end,
}

local function TabList(g, r)
	local tabs = {}
	for tab in pairs(r.tabs) do
		tabs[#tabs + 1] = tab
	end
	table.sort(tabs)
	local names = {}
	for i, tab in ipairs(tabs) do
		names[i] = ns.Bank.TabName(g, tab)
	end
	return tabs, table.concat(names, ", ")
end

local function CreateBank()
	local page = Page("bank")
	page.modes = Choices(page, {
		{ value = "tabs", text = L["By tab"], width = 90 },
		{ value = "combined", text = L["Combined"], width = 90 },
	}, function(value)
		bankView.mode = value
		ns.db.ui.bankMode = value
		UI.Refresh()
	end)
	page.modes.first:SetPoint("TOPLEFT", 0, 0)
	page.gold = Text(page, "GameFontHighlight", "RIGHT")
	page.gold:SetPoint("TOPRIGHT", -4, -5)
	page.gold:SetWidth(460)

	-- By tab, laid out as in the bank.
	local byTab = CreateFrame("Frame", nil, page)
	byTab:SetPoint("TOPLEFT", 0, -30)
	byTab:SetPoint("BOTTOMRIGHT")
	page.byTab = byTab
	page.tabButtons = {}
	for tab = 1, ns.Store.MAX_TABS do
		local b = Button(byTab, "", 88)
		b:SetScript("OnClick", function()
			bankView.tab = tab
			bankView.held = false
			bankView.pick = nil
			UI.Refresh()
		end)
		page.tabButtons[tab] = b
	end
	-- After the tabs: what members hold for the guild in their own bags.
	page.heldButton = Button(byTab, L["Held"], 88)
	page.heldButton:SetScript("OnClick", function()
		bankView.held = true
		bankView.pick = nil
		UI.Refresh()
	end)
	local grid = CreateFrame("Frame", nil, byTab)
	grid:SetSize(7 * (2 * (SLOT + SLOT_GAP) + GROUP_GAP) - GROUP_GAP - SLOT_GAP, 7 * (SLOT + SLOT_GAP) - SLOT_GAP)
	grid:SetPoint("TOP", 0, -32)
	page.grid = grid
	page.slots = {}
	for slot = 1, ns.Bank.SLOTS do
		local b = SlotButton(grid)
		local x, y = SlotPosition(slot)
		b:SetPoint("TOPLEFT", x, y)
		page.slots[slot] = b
	end
	-- As wide as the grid it sits under, so it stays inside the window.
	page.tabNote = Text(byTab, "GameFontDisableSmall")
	page.tabNote:SetPoint("TOPLEFT", grid, "BOTTOMLEFT", 0, -8)
	page.tabNote:SetWidth(grid:GetWidth())

	-- Combined: stacks merged, one line per item.
	local combined = CreateFrame("Frame", nil, page)
	combined:SetPoint("TOPLEFT", 0, -30)
	combined:SetPoint("BOTTOMRIGHT")
	page.combined = combined
	local searchLabel = Label(combined, L["Search"], combined, 2, -6)
	page.search = SearchBox(combined, 160, function(text)
		bankView.search = text
		UI.Refresh()
	end)
	page.search:SetPoint("LEFT", searchLabel, "RIGHT", 8, 0)
	page.multi = Check(combined, L["Only items in more than one tab"], function(checked)
		bankView.multi = checked
		UI.Refresh()
	end)
	page.multi:SetPoint("LEFT", page.search, "RIGHT", 16, 0)
	page.list = List(combined, {
		{ title = L["Item"], width = 250, sort = "name" },
		{ title = L["Count"], width = 60, justify = "RIGHT", sort = "count" },
		{ title = L["Stacks"], width = 56, justify = "RIGHT", sort = "stacks" },
		{ title = L["Tabs"], width = 190, sort = "tabs" },
		{ title = L["Deposited by"], width = 174, sort = "by" },
	}, 17, 1)
	page.list:SetPoint("TOPLEFT", 0, -30)
	page.list.onSort = function(key)
		bankView.sort = key
		UI.Refresh()
	end
	page.list.onEnter = function(row, r)
		local g = Guild()
		ItemTooltip(row, r.key, function(tooltip)
			tooltip:AddLine(" ")
			local tabs = TabList(g, r)
			for _, tab in ipairs(tabs) do
				local inTab = r.tabs[tab]
				tooltip:AddDoubleLine(ns.Bank.TabName(g, tab), L["%d in %d stacks"]:format(inTab.c, inTab.n),
					1, 0.82, 0, 1, 1, 1)
			end
			for _, listing in ipairs(r.held) do
				tooltip:AddDoubleLine(L["Held by %s"]:format(HeldName(g, listing.holder)), U.Group(listing.c),
					0.4, 0.8, 1, 1, 1, 1)
			end
			if r.count > 0 then
				AddDepositors(tooltip, L["Deposited by"], r.by, r.byLeft)
			end
			local id = ns.Bank.KeyID(r.key)
			AddBankAsks(tooltip, g, id)
			if id and ns.Bank.AskOnlyHolding(g, id) > 0 then
				tooltip:AddLine(L["Some is in a tab your rank can't take items out of: click to ask an officer for it."],
					0.5, 0.5, 0.5, true)
			end
		end)
	end
	page.list.onClick = function(r, button)
		if button == "LeftButton" and IsModifiedClick and IsModifiedClick("CHATLINK") then
			InsertLink(KeyLink(r.key))
			return
		end
		local id = ns.Bank.KeyID(r.key)
		if id and ns.Bank.AskOnlyHolding(Guild(), id) > 0 then
			bankView.pick = { i = id }
			UI.Refresh()
		elseif bankView.pick then
			bankView.pick = nil
			UI.Refresh()
		end
	end

	page.note = Text(page, "GameFontDisableSmall")
	page.note:SetPoint("BOTTOMLEFT", 2, 4)
	page.note:SetWidth(WIDTH - 40)
	page.message = Text(page, "GameFontDisable", "CENTER")
	page.message:SetPoint("TOP", 0, -120)
	page.message:SetWidth(WIDTH - 80)

	-- Asking an officer for the item picked, from a tab the player's rank
	-- can only ask for (in place of the note while it shows).
	local ask = CreateFrame("Frame", nil, page)
	ask:SetPoint("BOTTOMLEFT", 0, 0)
	ask:SetSize(WIDTH - 30, 26)
	ask:Hide()
	page.askBar = ask
	page.askText = Text(ask, "GameFontHighlightSmall")
	page.askText:SetPoint("LEFT", 2, 0)
	page.askText:SetWidth(290)
	page.askText:SetWordWrap(false)
	local countLabel = Text(ask, "GameFontNormalSmall")
	countLabel:SetText(L["Count"])
	countLabel:SetPoint("LEFT", page.askText, "RIGHT", 8, 0)
	page.askCount = Edit(ask, 36)
	page.askCount:SetPoint("LEFT", countLabel, "RIGHT", 8, 0)
	page.askCount:SetText("1")
	local noteLabel = Text(ask, "GameFontNormalSmall")
	noteLabel:SetText(L["Note"])
	noteLabel:SetPoint("LEFT", page.askCount, "RIGHT", 10, 0)
	page.askNote = Edit(ask, 150)
	page.askNote:SetPoint("LEFT", noteLabel, "RIGHT", 8, 0)
	page.askButton = Button(ask, L["Ask an officer"], 120)
	page.askButton:SetPoint("LEFT", page.askNote, "RIGHT", 8, 0)
	page.askButton:SetScript("OnClick", function()
		local pick = bankView.pick
		if pick and ns.Held.AskBank(pick.i, tonumber(page.askCount:GetText()) or 1, page.askNote:GetText(), pick.tab) then
			bankView.pick = nil
			page.askCount:SetText("1")
			page.askNote:SetText("")
			UI.Refresh()
		end
	end)
	page.askButton:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:AddLine(L["Ask an officer"], 1, 1, 1)
		GameTooltip:AddLine(L["Your rank can't take this out of the guild bank. Officers are told; one of them takes it out and trades or mails it to you, and it's marked given. You pay for it in points, as if you'd taken it out."],
			nil, nil, nil, true)
		GameTooltip:Show()
	end)
	page.askButton:SetScript("OnLeave", function()
		GameTooltip:Hide()
	end)
	return page
end

local NO_MASK = L["Open the guild bank once so Guild Donor knows which tabs your rank may see; until then only held items show."]

local function RefreshByTab(page, g, mask)
	local b = ns.Bank.Data(g)
	local visible = {}
	for tab = 1, ns.Store.MAX_TABS do
		page.tabButtons[tab]:Hide()
		if ns.Bank.Has(mask, tab) then
			visible[#visible + 1] = tab
		end
	end
	if not ns.Bank.Has(mask, bankView.tab) then
		bankView.tab = visible[1]
	end
	local held = ns.Held.State(g).list
	local showHeld = bankView.held or not bankView.tab
	-- The tab buttons, then Held; narrower when all eight tabs are there.
	local step = min(90, floor((WIDTH - 28) / (#visible + 1)))
	for i, tab in ipairs(visible) do
		local button = page.tabButtons[tab]
		button:ClearAllPoints()
		button:SetPoint("TOPLEFT", (i - 1) * step, 0)
		button:SetWidth(step - 2)
		-- Grey until someone has read what is in it.
		button:SetText(b.tabs[tab] and ns.Bank.TabName(g, tab) or U.Color(GREY, ns.Bank.TabName(g, tab)))
		button:Show()
		if tab == bankView.tab and not showHeld then
			button:LockHighlight()
		else
			button:UnlockHighlight()
		end
	end
	page.heldButton:ClearAllPoints()
	page.heldButton:SetPoint("TOPLEFT", #visible * step, 0)
	page.heldButton:SetWidth(step - 2)
	page.heldButton:SetText(#held > 0 and L["Held (%d)"]:format(#held) or L["Held"])
	if showHeld then
		page.heldButton:LockHighlight()
	else
		page.heldButton:UnlockHighlight()
	end
	if showHeld then
		local list = {}
		for _, listing in ipairs(held) do
			listing.sortName = (ns.Values.Name(listing.i) or ""):lower()
			list[#list + 1] = listing
		end
		table.sort(list, function(x, y)
			if x.sortName ~= y.sortName then return x.sortName < y.sortName end
			return x.holder < y.holder
		end)
		for slot, button in ipairs(page.slots) do
			local listing = list[slot]
			button.asked:Hide()
			button.key, button.held = nil, listing
			button.icon:SetTexture(listing and U.ItemIcon(listing.i) or nil)
			button.count:SetText(listing and listing.c > 1 and tostring(listing.c) or "")
		end
		if #list == 0 then
			page.tabNote:SetText(L["Nobody holds anything for the guild in their own bags. Members can hold items on the Held page."])
		else
			local text = L["Items members keep in their own bags for the guild. Click one to ask for it on the Held page; shift-click links it."]
			if #list > #page.slots then
				text = text .. " " .. L["%d more on the Held page."]:format(#list - #page.slots)
			end
			page.tabNote:SetText(text)
		end
		if not mask then
			page.tabNote:SetText(NO_MASK .. " " .. (page.tabNote:GetText() or ""))
		elseif #visible == 0 then
			page.tabNote:SetText(L["Your rank can't see any tab of the guild bank."] .. " " .. (page.tabNote:GetText() or ""))
		end
		return
	end
	local snap = bankView.tab and b.tabs[bankView.tab]
	local asked = {} -- [item] = true: asked for from the guild bank
	for _, a in ipairs(ns.Held.BankAsks(g)) do
		asked[a.i] = true
	end
	for slot, button in ipairs(page.slots) do
		local s = snap and snap.s[slot]
		button.key, button.held = s and s.k, nil
		button.icon:SetTexture(s and U.ItemIcon(ns.Bank.KeyID(s.k)) or nil)
		button.count:SetText(s and s.c > 1 and tostring(s.c) or "")
		button.asked:SetShown(s and asked[ns.Bank.KeyID(s.k)] or false)
	end
	if #visible == 0 then
		page.tabNote:SetText(L["Your rank can't see any tab of the guild bank."])
	elseif snap and ns.Bank.AskOnly(g, bankView.tab) then
		page.tabNote:SetText(L["Read %s by %s. Your rank can't take items out of this tab: click one to ask an officer for it. Hover an item to see who put it in; shift-click links it."]:format(
			U.Ago(snap.t), snap.r ~= "" and snap.r or L["a guild mate"]))
	elseif snap then
		page.tabNote:SetText(L["Read %s by %s. Hover an item to see who put it in; shift-click links it."]:format(U.Ago(snap.t),
			snap.r ~= "" and snap.r or L["a guild mate"]))
	else
		page.tabNote:SetText(L["Nothing read from this tab yet (tabs not read yet are grey). Open the guild bank, or wait for a guild mate with Guild Donor to share it."])
	end
end

-- Held items join the bank's own rows (by item ID), or get rows of their
-- own: r.held = the listings, r.heldCount, and r.total with the bank's count.
local function AddHeldRows(g, all)
	local byID = {}
	for _, r in ipairs(all) do
		local id = ns.Bank.KeyID(r.key)
		-- (The plain item before a variant of it, say one with a suffix.)
		if id and (not byID[id] or r.key == id) then
			byID[id] = r
		end
		r.held, r.heldCount = {}, 0
	end
	local count = 0
	for _, listing in ipairs(ns.Held.State(g).list) do
		local r = byID[listing.i]
		if not r then
			r = { key = listing.i, count = 0, stacks = 0, tabs = {}, tabCount = 0, held = {}, heldCount = 0 }
			byID[listing.i] = r
			all[#all + 1] = r
		end
		r.held[#r.held + 1] = listing
		r.heldCount = r.heldCount + listing.c
		count = count + 1
	end
	for _, r in ipairs(all) do
		r.total = r.count + r.heldCount
		table.sort(r.held, function(a, b)
			if a.c ~= b.c then return a.c > b.c end
			return a.holder < b.holder
		end)
	end
	return count
end

-- "Mats, Consumables" for the Tabs column, with "Held" after in blue.
local function PlacesText(r)
	local text = r.tabCount > 1 and U.Color(ORANGE, r.tabNames) or r.tabNames
	if #r.held > 0 then
		text = text .. (text ~= "" and ", " or "") .. U.Color(HELD_COLOR, L["Held"])
	end
	return text
end

local function RefreshCombined(page, g, mask)
	local rows, multi, stacks, oldest = {}, 0, 0, nil
	local search = bankView.search
	local all = ns.Bank.Combined(g)
	local heldCount = AddHeldRows(g, all)
	local snaps = ns.Bank.Data(g).tabs
	for _, r in ipairs(all) do
		r.name = KeyName(r.key)
		local _, names = TabList(g, r)
		r.tabNames = names
		local readAt = {}
		for tab in pairs(r.tabs) do
			readAt[tab] = snaps[tab] and snaps[tab].t
		end
		if r.count > 0 then
			r.by, r.byLeft = ns.Stats.Depositors(g, ns.Bank.KeyID(r.key), readAt, r.count)
		else
			r.by, r.byLeft = {}, 0
		end
		local who = {}
		for i, d in ipairs(r.by) do
			who[i] = d.name
		end
		r.byNames = table.concat(who, ", ")
		local holders = {}
		for i, listing in ipairs(r.held) do
			holders[i] = ns.Stats.DisplayName(g, listing.holder)
		end
		r.heldNames = table.concat(holders, ", ")
		local first = who[1] or holders[1]
		r.byFirst = first and first:lower() or "~" -- nobody known sorts last
		if r.tabCount > 1 then
			multi = multi + 1
		end
		stacks = stacks + r.stacks
		local keep = (not bankView.multi or r.tabCount > 1)
			and (search == "" or r.name:lower():find(search, 1, true) or names:lower():find(search, 1, true)
				or r.byNames:lower():find(search, 1, true) or r.heldNames:lower():find(search, 1, true)
				or (#r.held > 0 and L["Held"]:lower():find(search, 1, true)))
		if keep then
			rows[#rows + 1] = r
		end
	end
	for tab, snap in pairs(ns.Bank.Data(g).tabs) do
		if ns.Bank.CanView(g, tab) and (not oldest or snap.t < oldest) then
			oldest = snap.t
		end
	end
	local by = BANK_SORTS[bankView.sort] or BANK_SORTS.name
	table.sort(rows, function(a, b)
		if by(a, b) then return true end
		if by(b, a) then return false end
		return a.name < b.name
	end)
	page.multi:SetChecked(bankView.multi)
	page.list:SetData(rows, function(row, r)
		local c = row.cells
		c[1]:SetText(KeyLink(r.key) or r.name)
		if row.icon then
			row.icon:SetTexture(U.ItemIcon(ns.Bank.KeyID(r.key)))
		end
		c[2]:SetText(U.Group(r.total))
		c[3]:SetText(r.stacks > 0 and r.stacks or "")
		c[4]:SetText(PlacesText(r))
		if r.count == 0 then
			-- Only held: who holds it.
			local names = {}
			for i = 1, min(2, #r.held) do
				names[i] = HeldName(g, r.held[i].holder)
			end
			local text = table.concat(names, ", ")
			if #r.held > 2 then
				text = text .. U.Color(GREY, " +" .. (#r.held - 2))
			end
			c[5]:SetText(text)
		else
			c[5]:SetText(DepositorsText(r.by))
		end
	end, bankView.multi and L["No item is in more than one tab."] or L["Nothing to show."])
	local bankItems = 0
	for _, r in ipairs(all) do
		if r.count > 0 then
			bankItems = bankItems + 1
		end
	end
	local text = mask and L["%d different items in %d stacks; %d of them in more than one tab (orange)."]:format(
		bankItems, stacks, multi) or NO_MASK
	if heldCount > 0 then
		text = text .. " " .. L["Members hold %s for the guild in their own bags (blue)."]:format(
			U.Plural(heldCount, L["listing"], L["listings"]))
	end
	if oldest and mask then
		text = text .. " " .. L["Oldest tab read %s."]:format(U.Ago(oldest))
	end
	page.note:SetText(text)
end

local function RefreshBank(page)
	local g = Guild()
	local b = ns.Bank.Data(g)
	page.modes:Pick(bankView.mode)
	if b.money then
		page.gold:SetText(L["Gold: %s"]:format(U.Money(b.money.c)) .. "  "
			.. U.Color(GREY, L["(%s)"]:format(U.Ago(b.money.t))))
	else
		page.gold:SetText("")
	end
	-- Until the rank's tabs are known no tab shows, but held items do.
	local mask = ns.Bank.MyMask(g)
	page.note:SetText("")
	page.message:SetText("")
	if bankView.mode == "combined" then
		page.byTab:Hide()
		page.combined:Show()
		RefreshCombined(page, g, mask)
	else
		page.combined:Hide()
		page.byTab:Show()
		RefreshByTab(page, g, mask)
	end
	-- The item picked to ask an officer for, while it's still in such a tab.
	local pick = bankView.pick
	local there, tabs = 0, {}
	if pick then
		there, tabs = ns.Bank.AskOnlyHolding(g, pick.i)
	end
	if there == 0 then
		bankView.pick, pick = nil, nil
	end
	page.askBar:SetShown(pick ~= nil)
	page.note:SetShown(pick == nil)
	if pick then
		local tab = pick.tab and tabs[pick.tab] and pick.tab
		page.askText:SetText(L["Ask for %s (%s)"]:format(U.ItemLink(pick.i) or ns.Held.ItemText(pick.i),
			tab and L["%d in %s"]:format(tabs[tab], ns.Bank.TabName(g, tab)) or L["%d in the bank"]:format(there)))
	end
end

--------------------------------------------------------------------------------
-- Settings: a page of the window, and the same boxes in the game's AddOns
-- options
--------------------------------------------------------------------------------

-- Sections of { option, label }.
local SETTINGS = {
	{
		title = L["General"],
		{ "tooltip", L["Show points on item tooltips, and who put guild bank items in"] },
		{ "sync", L["Share records and the bank's contents with guild mates who use Guild Donor"] },
		{ "minimap", L["Show the minimap button"] },
		{ "debug", L["Debug messages in chat"] },
	},
	{
		title = L["Messages in chat"],
		{ "notify", L["Tell me the points my deposits earn and when I reach a new tier"] },
		{ "asks", L["Tell me about requests for items I hold, or (officers) from the guild bank"] },
		{ "fill", L["Tell me about requests to the guild I could fill (items I have, enchants I know)"] },
		{ "updates", L["Tell me what happens to my requests, held items and handovers"] },
		{ "login", L["When I log in, list what's waiting on me"] },
		{ "sound", L["Play a sound with request messages"] },
		{ "raffle", L["Tell me when a guild raffle is drawn, and what I won"] },
	},
}
local SETTING_ROW, SETTING_TITLE = 28, 24

-- Turns an option on or off, with what goes with it.
function UI.SetOption(option, value)
	ns.db.options[option] = value and true or false
	if option == "sync" and value then
		ns.Sync.Start()
	elseif option == "minimap" then
		UI.UpdateMinimap()
	end
	ns.Fire("OPTIONS")
end

-- The checkboxes, section by section from (x, y); returns them, a refresh,
-- and how tall they are.
local function SettingsBoxes(parent, x, y)
	local boxes = {}
	local top = y
	for _, section in ipairs(SETTINGS) do
		local title = Text(parent, "GameFontNormal")
		title:SetPoint("TOPLEFT", x + 2, top)
		title:SetText(section.title)
		top = top - SETTING_TITLE
		for _, entry in ipairs(section) do
			local option = entry[1]
			local box = Check(parent, entry[2], function(checked)
				UI.SetOption(option, checked)
			end)
			box:SetPoint("TOPLEFT", x, top)
			box.option = option
			boxes[#boxes + 1] = box
			top = top - SETTING_ROW
		end
		top = top - 8
	end
	local function Refresh()
		for _, box in ipairs(boxes) do
			box:SetChecked(ns.db.options[box.option] and true or false)
		end
	end
	return boxes, Refresh, y - top
end

local function CreateSettings()
	local page = Page("settings")
	local heading = Text(page, "GameFontNormalLarge")
	heading:SetPoint("TOPLEFT", 2, -4)
	heading:SetText(L["Settings"])
	local height
	page.boxes, page.refresh, height = SettingsBoxes(page, 0, -32)
	local note = Text(page, "GameFontDisableSmall")
	note:SetPoint("TOPLEFT", 4, -32 - height - 2)
	note:SetWidth(WIDTH - 40)
	note:SetText(L["These are also in the game's options, under AddOns, and as /donor tooltip, share, minimap, debug, notify, asks, fill, updates, login and sound. Replies to what you do yourself always show."])
	return page
end

local function RefreshSettings(page)
	page.refresh()
end

-- The page in the game's AddOns options.
local optionsPanel
local function RegisterOptions()
	if optionsPanel then
		return
	end
	local panel = CreateFrame("Frame")
	optionsPanel = panel
	UI.optionsPanel = panel
	local heading = Text(panel, "GameFontNormalLarge")
	heading:SetPoint("TOPLEFT", 16, -16)
	heading:SetText(Title())
	local boxes, refresh, height = SettingsBoxes(panel, 14, -50)
	panel.boxes = boxes
	panel:SetScript("OnShow", refresh)
	ns.On("OPTIONS", refresh)
	local open = Button(panel, L["Open Guild Donor"], 140)
	open:SetPoint("TOPLEFT", 16, -50 - height - 4)
	open:SetScript("OnClick", function() UI.Show() end)
	if Settings and Settings.RegisterCanvasLayoutCategory and Settings.RegisterAddOnCategory then
		local category = Settings.RegisterCanvasLayoutCategory(panel, "Guild Donor")
		Settings.RegisterAddOnCategory(category)
	elseif InterfaceOptions_AddCategory then
		panel.name = "Guild Donor"
		InterfaceOptions_AddCategory(panel)
	end
end

--------------------------------------------------------------------------------
-- Held for the guild
--------------------------------------------------------------------------------

-- Lays buttons out left to right from a point, skipping hidden ones.
local function InRow(anchor, buttons)
	local prev
	for _, b in ipairs(buttons) do
		if b:IsShown() then
			b:ClearAllPoints()
			if prev then
				b:SetPoint("LEFT", prev, "RIGHT", 4, 0)
			else
				b:SetPoint("LEFT", anchor, "LEFT", 0, 0)
			end
			prev = b
		end
	end
end

local function SelectedListing(g)
	local listing = heldView.selected and ns.Held.State(g).listings[heldView.selected]
	return listing and listing.c > 0 and listing or nil
end

local function SelectedAsk(g)
	return heldView.ask and ns.Held.State(g).asks[heldView.ask] or nil
end

-- Picks a listing on the Held page; your own fills the boxes below, to change it.
local function SelectListing(page, listing)
	heldView.selected = listing.key
	if listing.holder == ns.Held.Me(Guild()) then
		page.item:SetText(U.ItemLink(listing.i) or ("item:" .. listing.i))
		page.count:SetText(tostring(listing.c))
		page.note:SetText(listing.r or "")
	end
end

local function CreateHeld()
	local page = Page("held")
	page.intro = Text(page, "GameFontHighlightSmall")
	page.intro:SetPoint("TOPLEFT", 2, -4)
	page.intro:SetWidth(WIDTH - 40)
	page.intro:SetText(L["Items guild mates keep in their own bags for the guild: click one to ask for it. For anything else, ask the whole guild below. A trade or mail marks a request given."])

	page.list = List(page, {
		{ title = L["Item"], width = 250 },
		{ title = L["Count"], width = 50, justify = "RIGHT" },
		{ title = L["Held by"], width = 150 },
		{ title = L["Note"], width = 170 },
		{ title = L["Asked"], width = 50, justify = "RIGHT" },
		{ title = L["Since"], width = 70, justify = "RIGHT" },
	}, 7, 1)
	page.list:SetPoint("TOPLEFT", 0, -22)
	page.list.onEnter = function(row, listing)
		local g = Guild()
		ItemIDTooltip(row, listing.i, function(tooltip)
			AddHeldLines(tooltip, g, listing)
		end)
	end
	page.list.onClick = function(listing, button)
		if button == "LeftButton" and IsModifiedClick and IsModifiedClick("CHATLINK") then
			InsertLink(U.ItemLink(listing.i))
			return
		end
		SelectListing(page, listing)
		UI.Refresh()
	end

	-- Asking for the item picked above.
	local ask = CreateFrame("Frame", nil, page)
	ask:SetPoint("TOPLEFT", 0, -174)
	ask:SetSize(WIDTH - 30, 24)
	page.askBar = ask
	page.askText = Text(ask, "GameFontHighlightSmall")
	page.askText:SetPoint("LEFT", 2, 0)
	page.askText:SetWidth(220)
	page.askText:SetWordWrap(false)
	page.askCountLabel = Text(ask, "GameFontNormalSmall")
	page.askCountLabel:SetText(L["Count"])
	page.askCountLabel:SetPoint("LEFT", page.askText, "RIGHT", 8, 0)
	page.askCount = Edit(ask, 36)
	page.askCount:SetPoint("LEFT", page.askCountLabel, "RIGHT", 8, 0)
	page.askNoteLabel = Text(ask, "GameFontNormalSmall")
	page.askNoteLabel:SetText(L["Note"])
	page.askNoteLabel:SetPoint("LEFT", page.askCount, "RIGHT", 10, 0)
	page.askNote = Edit(ask, 150)
	page.askNote:SetPoint("LEFT", page.askNoteLabel, "RIGHT", 8, 0)
	page.askButton = Button(ask, L["Ask for it"], 90)
	page.askButton:SetPoint("LEFT", page.askNote, "RIGHT", 8, 0)
	page.askButton:SetScript("OnClick", function()
		local g = Guild()
		local listing = SelectedListing(g)
		if listing and ns.Held.Ask(listing.holder, listing.i, tonumber(page.askCount:GetText()) or 1, page.askNote:GetText()) then
			page.askNote:SetText("")
			page.askCount:SetText("1")
		end
	end)
	page.stop = Button(ask, L["Stop holding it"], 120)
	page.stop:SetPoint("RIGHT", 0, 0)
	page.stop:SetScript("OnClick", function()
		local listing = SelectedListing(Guild())
		if listing then
			Confirm(L["Stop holding %s for the guild? Requests for it will close."]:format(ns.Held.ItemText(listing.i)),
				function() ns.Held.List(listing.i, 0) end)
		end
	end)
	page.takeDown = Button(ask, L["Take down"], 100)
	page.takeDown:SetPoint("RIGHT", 0, 0)
	page.takeDown:SetScript("OnClick", function()
		local g = Guild()
		local listing = SelectedListing(g)
		if listing then
			Confirm(L["Take %s held by %s off the list?"]:format(ns.Held.ItemText(listing.i),
				ns.Stats.DisplayName(g, listing.holder)), function() ns.Held.Remove(listing.rec.id) end)
		end
	end)

	-- Requests.
	page.requests = List(page, {
		{ title = L["When"], width = 90 },
		{ title = L["Item"], width = 220 },
		{ title = L["Asked by"], width = 130 },
		{ title = L["Held by"], width = 130 },
		{ title = L["State"], width = 170 },
	}, 7, 2)
	page.requests:SetPoint("TOPLEFT", 0, -204)
	page.requests.onEnter = function(row, a)
		local g = Guild()
		local Show = a.s and EnchantTooltip or ItemIDTooltip
		Show(row, a.s or a.i, function(tooltip)
			tooltip:AddLine(" ")
			if a.guild then
				tooltip:AddLine(L["%s asked the guild for %s"]:format(HeldName(g, a.asker), ns.Held.Thing(a)),
					1, 0.82, 0, true)
			elseif a.bank then
				tooltip:AddLine(L["%s asked the officers for %s from the guild bank's %s"]:format(HeldName(g, a.asker),
					ns.Held.ItemText(a.i, a.c), a.tab and ns.Bank.TabName(g, a.tab) or "?"), 1, 0.82, 0, true)
			else
				tooltip:AddLine(L["%s asked %s for %s"]:format(HeldName(g, a.asker), HeldName(g, a.holder),
					ns.Held.ItemText(a.i, a.c)), 1, 0.82, 0, true)
			end
			if a.r then
				tooltip:AddLine(a.r, 1, 1, 1, true)
			end
			tooltip:AddDoubleLine(L["Asked"], date("%b %d %H:%M", a.t), 0.7, 0.7, 0.7, 1, 1, 1)
			for _, give in ipairs(a.gives) do
				tooltip:AddDoubleLine(L["Given: %d %s"]:format(give.c, ns.Held.HOW_TEXT[give.w] or "")
					.. ((a.guild or a.bank) and (" " .. L["by %s"]:format(HeldName(g, give.holder))) or ""),
					date("%b %d %H:%M", give.t), 0.4, 1, 0.4, 1, 1, 1)
			end
			for _, u in ipairs(a.unconfirmed or {}) do
				tooltip:AddDoubleLine(L["%s says they gave %d by hand, to confirm"]:format(HeldName(g, u.giver), u.c),
					date("%b %d %H:%M", u.t), 1, 0.82, 0, 1, 1, 1)
			end
			if (a.inBank or 0) > 0 then
				tooltip:AddLine(L["%d put in the guild bank since it was asked for."]:format(a.inBank), 0.7, 0.7, 0.7, true)
			end
			if a.bank and a.open then
				-- Where it is, as the player's own last read of the tabs they may see says.
				local count, tabs = ns.Bank.Holding(g, a.i)
				local names = {}
				for tab in pairs(tabs) do
					names[#names + 1] = ns.Bank.TabName(g, tab)
				end
				table.sort(names)
				tooltip:AddLine(count > 0 and L["In the guild bank when last read: %d (%s)"]:format(count, table.concat(names, ", "))
					or L["Not in the guild bank tabs you can see, as last read."], 0.7, 0.7, 0.7, true)
			end
			tooltip:AddDoubleLine(L["State"], ns.Held.StateText(a), 0.7, 0.7, 0.7, 1, 1, 1)
			if a.closedBy and a.state ~= "done" then
				tooltip:AddLine(L["By %s%s"]:format(a.closedBy, a.note and (": " .. a.note) or ""), 0.7, 0.7, 0.7, true)
			end
			if a.s then
				AddEnchantLines(tooltip, g, a.s)
			end
		end)
	end
	page.requests.onClick = function(a, button)
		if button == "LeftButton" and IsModifiedClick and IsModifiedClick("CHATLINK") then
			InsertLink(U.ItemLink(a.i))
			return
		end
		heldView.ask = a.id
		UI.Refresh()
	end

	-- What can be done with the request picked.
	local act = CreateFrame("Frame", nil, page)
	act:SetPoint("TOPLEFT", 0, -356)
	act:SetSize(WIDTH - 30, 24)
	page.actBar = act
	page.actText = Text(act, "GameFontDisableSmall")
	page.actText:SetPoint("LEFT", 2, 0)
	page.mail = Button(act, L["Mail it"], 80)
	page.mail:SetScript("OnClick", function()
		local a = SelectedAsk(Guild())
		if a then
			ns.Held.MailTo(a.id)
		end
	end)
	page.mail:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:AddLine(L["Mail it"], 1, 1, 1)
		GameTooltip:AddLine(L["At a mailbox: writes the mail to them and attaches the item from your bags. Click Send, and the request is marked given."],
			nil, nil, nil, true)
		GameTooltip:Show()
	end)
	page.mail:SetScript("OnLeave", function()
		GameTooltip:Hide()
	end)
	page.give = Button(act, L["Mark given"], 100)
	page.give:SetScript("OnClick", function()
		local g = Guild()
		local a = SelectedAsk(g)
		if a then
			local text = (a.guild or a.bank)
				and L["Mark %s as given to %s? Trades and mail are noticed by themselves; this one counts once they say they got it."]
				or L["Mark %s as given to %s? Trades and mail are noticed by themselves, so this is for handing it over some other way."]
			Confirm(text:format(ns.Held.ItemText(a.i, a.c - a.given), ns.Stats.DisplayName(g, a.asker)),
				function() ns.Held.Give(a.id, nil, "x") end)
		end
	end)
	-- Whoever asked the guild says whether they got what was marked as given.
	local function FirstUnconfirmed()
		local a = SelectedAsk(Guild())
		return a and a.unconfirmed and a.unconfirmed[1]
	end
	page.gotIt = Button(act, L["Got it"], 70)
	page.gotIt:SetScript("OnClick", function()
		local u = FirstUnconfirmed()
		if u then
			ns.Held.Confirm(u.id)
		end
	end)
	page.notGot = Button(act, L["Didn't get it"], 110)
	page.notGot:SetScript("OnClick", function()
		local u = FirstUnconfirmed()
		if u then
			Confirm(L["Say you didn't get %s from %s? It won't count."]:format(ns.Held.ItemText(u.rec.i, u.c),
				ns.Stats.DisplayName(Guild(), u.giver)), function() ns.Held.Deny(u.id) end)
		end
	end)
	page.decline = Button(act, L["Decline"], 80)
	page.decline:SetScript("OnClick", function()
		local g = Guild()
		local a = SelectedAsk(g)
		if a then
			Confirm(L["Decline %s's request for %s?"]:format(ns.Stats.DisplayName(g, a.asker), ns.Held.ItemText(a.i, a.c)),
				function() ns.Held.Decline(a.id) end)
		end
	end)
	page.cancel = Button(act, L["Cancel request"], 120)
	page.cancel:SetScript("OnClick", function()
		local a = SelectedAsk(Guild())
		if a then
			ns.Held.Cancel(a.id)
		end
	end)
	page.remove = Button(act, L["Remove"], 80)
	page.remove:SetScript("OnClick", function()
		local g = Guild()
		local a = SelectedAsk(g)
		if a then
			Confirm(L["Remove %s's request for %s?"]:format(ns.Stats.DisplayName(g, a.asker), ns.Held.ItemText(a.i, a.c)),
				function() ns.Held.Remove(a.id) end)
		end
	end)
	page.takeBack = Button(act, L["Take back"], 90)
	page.takeBack:SetScript("OnClick", function()
		local g = Guild()
		local a = SelectedAsk(g)
		if a then
			local text = (a.guild or a.bank)
				and L["Take back what was given to %s for this request? It will count for no points."]:format(
					ns.Stats.DisplayName(g, a.asker))
				or L["Take back what %s gave %s for this request? It will count for no points."]:format(
					ns.Stats.DisplayName(g, a.holder), ns.Stats.DisplayName(g, a.asker))
			Confirm(text, function() ns.Held.TakeBack(a.id) end)
		end
	end)
	page.all = Check(act, L["Show finished requests"], function(on)
		heldView.all = on
		UI.Refresh()
	end)
	page.all:SetPoint("RIGHT", -170, 0)

	-- Holding something from your bags, or asking the guild for something.
	local bar = CreateFrame("Frame", nil, page)
	bar:SetPoint("BOTTOMLEFT", 0, 0)
	bar:SetSize(WIDTH - 30, 30)
	page.bar = bar
	local holdLabel = Label(bar, L["Item"], bar, 2, -8)
	page.item = Edit(bar, 190, L["Shift-click an item, in your bags or in chat, to put it here."])
	page.item:SetPoint("LEFT", holdLabel, "RIGHT", 8, 0)
	local countLabel = Text(bar, "GameFontNormalSmall")
	countLabel:SetText(L["Count"])
	countLabel:SetPoint("LEFT", page.item, "RIGHT", 10, 0)
	page.count = Edit(bar, 36)
	page.count:SetPoint("LEFT", countLabel, "RIGHT", 8, 0)
	page.count:SetText("1")
	local noteLabel = Text(bar, "GameFontNormalSmall")
	noteLabel:SetText(L["Note"])
	noteLabel:SetPoint("LEFT", page.count, "RIGHT", 10, 0)
	page.note = Edit(bar, 160)
	page.note:SetPoint("LEFT", noteLabel, "RIGHT", 8, 0)
	page.holdButton = Button(bar, L["Hold it"], 80)
	page.holdButton:SetPoint("LEFT", page.note, "RIGHT", 8, 0)
	local function Clear()
		page.item:SetText("")
		page.count:SetText("1")
		page.note:SetText("")
	end
	page.holdButton:SetScript("OnClick", function()
		if ns.Held.List(page.item:GetText(), tonumber(page.count:GetText()) or 1, page.note:GetText()) then
			Clear()
		end
	end)
	page.needButton = Button(bar, L["Ask the guild"], 110)
	page.needButton:SetPoint("LEFT", page.holdButton, "RIGHT", 4, 0)
	page.needButton:SetScript("OnClick", function()
		if ns.Held.Need(page.item:GetText(), tonumber(page.count:GetText()) or 1, page.note:GetText()) then
			Clear()
		end
	end)
	page.needButton:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		GameTooltip:AddLine(L["Ask the guild"], 1, 1, 1)
		GameTooltip:AddLine(L["For an item nobody holds for the guild: anyone who has it can trade or mail it to you, and guild mates who have it are told."],
			nil, nil, nil, true)
		GameTooltip:Show()
	end)
	page.needButton:SetScript("OnLeave", function()
		GameTooltip:Hide()
	end)
	page.buttons = {
		ask = page.askButton, stop = page.stop, takeDown = page.takeDown, give = page.give, decline = page.decline,
		cancel = page.cancel, remove = page.remove, takeBack = page.takeBack, hold = page.holdButton, mail = page.mail,
		need = page.needButton, gotIt = page.gotIt, notGot = page.notGot,
	}
	return page
end

-- Opens the Held page on a listing (from the Bank page).
function UI.ShowHeld(listing)
	UI.Show("held")
	if listing then
		SelectListing(pages.held, listing)
		UI.Refresh()
	end
end

local STATE_COLOR = { open = "ffffd100", done = "ff60ff60" }

local function RefreshHeld(page)
	local g = Guild()
	local st = ns.Held.State(g)
	local me = ns.Held.Me(g)
	local officer = ns.Officer.PlayerIsOfficer(g)

	local list = {}
	for _, listing in ipairs(st.list) do
		listing.sortName = (ns.Values.Name(listing.i) or ""):lower()
		list[#list + 1] = listing
	end
	table.sort(list, function(a, b)
		if a.sortName ~= b.sortName then return a.sortName < b.sortName end
		return a.holder < b.holder
	end)
	local selected = SelectedListing(g)
	page.list:SetData(list, function(row, listing)
		local c = row.cells
		row.icon:SetTexture(U.ItemIcon(listing.i))
		c[1]:SetText(U.ItemLink(listing.i) or ns.Values.Name(listing.i) or ("item " .. listing.i))
		c[2]:SetText(U.Group(listing.c))
		c[3]:SetText(HeldName(g, listing.holder))
		c[4]:SetText(listing.r or "")
		c[5]:SetText(listing.open > 0 and U.Color("ffffd100", tostring(listing.open)) or "")
		c[6]:SetText(U.Date(listing.since))
		if listing == selected then
			row:LockHighlight()
		else
			row:UnlockHighlight()
		end
	end, L["Nobody holds anything for the guild yet. Hold an item from your bags below."])

	-- Asking.
	local mine = selected and selected.holder == me
	local canAsk = selected and not mine
	for _, w in ipairs({ page.askCountLabel, page.askCount, page.askNoteLabel, page.askNote, page.askButton }) do
		w:SetShown(canAsk and true or false)
	end
	page.stop:SetShown(mine and true or false)
	page.takeDown:SetShown(canAsk and officer and true or false)
	if not selected then
		page.askText:SetText(U.Color(GREY, L["Click an item above to ask for it."]))
	elseif mine then
		page.askText:SetText(L["You hold %s for the guild."]:format(ns.Held.ItemText(selected.i, selected.c)))
	else
		page.askText:SetText(L["Ask %s for %s"]:format(HeldName(g, selected.holder), ns.Held.ItemText(selected.i)))
		if (page.askCount:GetText() or "") == "" then
			page.askCount:SetText("1")
		end
	end

	-- Requests.
	local asks = {}
	for _, a in ipairs(st.askList) do
		if heldView.all or a.open then
			asks[#asks + 1] = a
		end
	end
	local picked = SelectedAsk(g)
	page.requests:SetData(asks, function(row, a)
		local c = row.cells
		row.icon:SetTexture(a.s and ns.Held.EnchantIcon(a.s) or U.ItemIcon(a.i))
		c[1]:SetText(U.When(a.t))
		c[2]:SetText(ns.Held.Thing(a))
		c[3]:SetText(HeldName(g, a.asker))
		c[4]:SetText(a.guild and U.Color(HELD_COLOR, L["The guild"]) or a.bank and U.Color(GOLD_TEXT, L["Guild bank"])
			or HeldName(g, a.holder))
		c[5]:SetText(U.Color(STATE_COLOR[a.state] or GREY, ns.Held.StateText(a)))
		if a == picked then
			row:LockHighlight()
		else
			row:UnlockHighlight()
		end
	end, heldView.all and L["No requests yet."] or L["No requests waiting. Tick the box to see finished ones."])

	local a = picked
	-- The holder fills a request to them; anyone but whoever asked fills one
	-- to the guild (an enchant, if they know it; it can't be mailed); an
	-- officer, one from the guild bank.
	local canGive = a and ns.Held.CanFill(g, a, me) or false
	page.mail:SetShown(canGive and a ~= nil and not a.s)
	page.give:SetShown(canGive)
	page.decline:SetShown(a and a.open and (a.holder == me or (a.bank and canGive)) or false)
	page.cancel:SetShown(a and a.open and a.asker == me or false)
	local toConfirm = a and a.asker == me and a.unconfirmed and #a.unconfirmed > 0 or false
	page.gotIt:SetShown(toConfirm)
	page.notGot:SetShown(toConfirm)
	page.remove:SetShown(a and a.open and officer and a.holder ~= me and a.asker ~= me and not a.bank or false)
	page.takeBack:SetShown(a and #a.gives > 0 and (officer or (a.holder ~= nil and a.holder == me)) or false)
	InRow(page.actBar, { page.mail, page.give, page.decline, page.gotIt, page.notGot, page.cancel, page.remove,
		page.takeBack })
	local any = page.give:IsShown() or page.cancel:IsShown() or page.remove:IsShown() or page.takeBack:IsShown()
		or page.gotIt:IsShown()
	if not a then
		page.actText:SetText(L["Click a request to act on it."])
	elseif not any then
		page.actText:SetText(ns.Held.StateText(a))
	else
		page.actText:SetText("")
	end
	page.all:SetChecked(heldView.all)
end

--------------------------------------------------------------------------------
-- Enchants guild enchanters know, to ask for
--------------------------------------------------------------------------------

local enchantView = { search = "", selected = nil }

local function CreateEnchants()
	local page = Page("enchants")
	page.intro = Text(page, "GameFontHighlightSmall")
	page.intro:SetPoint("TOPLEFT", 2, -4)
	page.intro:SetWidth(WIDTH - 40)
	page.intro:SetText(L["Enchants the guild's enchanters know (Guild Donor learns them when they open their Enchanting window). Ask for one: enchanters who know it are told, and enchanting it in a trade marks it given."])

	local searchLabel = Label(page, L["Search"], page, 2, -30)
	page.search = SearchBox(page, 180, function(text)
		enchantView.search = text
		UI.Refresh()
	end)
	page.search:SetPoint("LEFT", searchLabel, "RIGHT", 8, 0)

	page.list = List(page, {
		{ title = L["Enchant"], width = 240 },
		{ title = L["Materials"], width = 280 },
		{ title = L["Known by"], width = 150 },
		{ title = L["Worth"], width = 60, justify = "RIGHT" },
	}, 15, 1)
	page.list:SetPoint("TOPLEFT", 0, -50)
	page.list.onEnter = function(row, craft)
		local g = Guild()
		EnchantTooltip(row, craft.s, function(tooltip)
			AddEnchantLines(tooltip, g, craft.s)
		end)
	end
	page.list.onClick = function(craft)
		enchantView.selected = craft.s
		UI.Refresh()
	end

	-- Asking for the one picked.
	local bar = CreateFrame("Frame", nil, page)
	bar:SetPoint("BOTTOMLEFT", 0, 0)
	bar:SetSize(WIDTH - 30, 30)
	page.bar = bar
	page.askText = Text(bar, "GameFontHighlightSmall")
	page.askText:SetPoint("LEFT", 2, 0)
	page.askText:SetWidth(330)
	page.askText:SetWordWrap(false)
	page.noteLabel = Text(bar, "GameFontNormalSmall")
	page.noteLabel:SetText(L["Note"])
	page.noteLabel:SetPoint("LEFT", page.askText, "RIGHT", 8, 0)
	page.note = Edit(bar, 200)
	page.note:SetPoint("LEFT", page.noteLabel, "RIGHT", 8, 0)
	page.ask = Button(bar, L["Ask for it"], 100)
	page.ask:SetPoint("LEFT", page.note, "RIGHT", 8, 0)
	page.ask:SetScript("OnClick", function()
		if enchantView.selected and ns.Held.NeedEnchant(enchantView.selected, page.note:GetText()) then
			page.note:SetText("")
		end
	end)
	return page
end

local function RefreshEnchants(page)
	local g = Guild()
	local search = enchantView.search
	local rows = {}
	for s, craft in pairs(ns.Held.State(g).crafts) do
		craft.name = ns.Held.EnchantName(s)
		local names = {}
		for i, who in ipairs(craft.by) do
			names[i] = ns.Stats.DisplayName(g, who)
		end
		craft.byNames = table.concat(names, ", ")
		craft.matsText = ns.Held.MatsText(craft.mats)
		local keep = search == "" or craft.name:lower():find(search, 1, true)
			or craft.byNames:lower():find(search, 1, true)
		if not keep then
			for _, m in ipairs(craft.mats) do
				local name = ns.Values.Name(m.id)
				keep = keep or (name and name:lower():find(search, 1, true))
			end
		end
		if keep then
			rows[#rows + 1] = craft
		end
	end
	table.sort(rows, function(a, b)
		if a.name ~= b.name then return a.name < b.name end
		return a.s < b.s
	end)
	page.list:SetData(rows, function(row, craft)
		local c = row.cells
		row.icon:SetTexture(ns.Held.EnchantIcon(craft.s))
		c[1]:SetText(craft.name)
		c[2]:SetText(craft.matsText)
		local names = {}
		for i = 1, math.min(2, #craft.by) do
			names[i] = HeldName(g, craft.by[i])
		end
		c[3]:SetText(table.concat(names, ", ") .. (#craft.by > 2 and U.Color(GREY, " +" .. (#craft.by - 2)) or ""))
		c[4]:SetText(U.Points(ns.Held.MatsValue(g, craft.mats)))
		if craft.s == enchantView.selected then
			row:LockHighlight()
		else
			row:UnlockHighlight()
		end
	end, search ~= "" and L["No enchant matches."]
		or L["No guild enchanter with Guild Donor has opened their Enchanting window yet."])
	local picked = enchantView.selected and ns.Held.State(g).crafts[enchantView.selected]
	for _, w in ipairs({ page.noteLabel, page.note, page.ask }) do
		w:SetShown(picked and true or false)
	end
	page.askText:SetText(picked and L["Ask the guild for %s"]:format(ns.Held.Thing({ s = picked.s }))
		or U.Color(GREY, L["Click an enchant to ask for it."]))
end

--------------------------------------------------------------------------------
-- Officer page
--------------------------------------------------------------------------------

local function Section(parent, text, x, y)
	local fs = Text(parent, "GameFontNormal")
	fs:SetText(text)
	fs:SetPoint("TOPLEFT", x, y)
	return fs
end

local function Field(parent, label, width, x, y, item)
	local fs = Text(parent, "GameFontHighlightSmall")
	fs:SetText(label)
	fs:SetPoint("TOPLEFT", x, y - 4)
	local e = Edit(parent, width, item)
	e:SetPoint("LEFT", fs, "RIGHT", 8, 0)
	return e, fs
end

local function CreateOfficer()
	local page = Page("officer")
	local form = CreateFrame("Frame", nil, page)
	form:SetPoint("TOPLEFT")
	form:SetSize(WIDTH - 28, 236)
	page.form = form

	-- Points.
	Section(form, L["Points"], 0, 0)
	page.gold = Field(form, L["Points per gold"], 50, 0, -20)
	page.wfac = Field(form, L["Withdrawals take off (1 = all, 0 = none)"], 40, 0, -44)
	page.repair = Field(form, L["Guild repairs take off"], 40, 0, -68)
	page.tiers = Field(form, L["Tiers at"], 180, 0, -92)
	local save = Button(form, L["Save"], 80)
	save:SetPoint("TOPLEFT", 0, -114)
	save:SetScript("OnClick", function()
		local g = Guild()
		local st = ns.Officer.Settings(g)
		local gold, wfac, repair = tonumber(page.gold:GetText()), tonumber(page.wfac:GetText()), tonumber(page.repair:GetText())
		if gold and gold >= 0 and gold ~= st.gold then ns.Officer.Set("gold", gold) end
		if wfac and wfac >= 0 and wfac ~= st.wfac then ns.Officer.Set("wfac", wfac) end
		if repair and repair >= 0 and repair ~= st.repair then ns.Officer.Set("repair", repair) end
		local tiers = page.tiers:GetText()
		if tiers ~= st.tiersText and tiers:find("%d") then ns.Officer.Set("tiers", tiers) end
	end)

	-- Item value.
	Section(form, L["Item value"], 0, -146)
	page.valueItem = Field(form, L["Item"], 190, 0, -166, true)
	page.value = Field(form, L["Points each"], 50, 0, -190)
	local setValue = Button(form, L["Set"], 60)
	setValue:SetPoint("LEFT", page.value, "RIGHT", 8, 0)
	setValue:SetScript("OnClick", function()
		local id, value = U.ParseItem(page.valueItem:GetText()), tonumber(page.value:GetText())
		if id and value and value >= 0 then
			ns.Officer.Set("item:" .. id, value)
		else
			U.Print(L["Shift-click an item into the box and give its points."])
		end
	end)
	local clearValue = Button(form, L["Normal value"], 100)
	clearValue:SetPoint("LEFT", setValue, "RIGHT", 4, 0)
	clearValue:SetScript("OnClick", function()
		local id = U.ParseItem(page.valueItem:GetText())
		if id then ns.Officer.Set("item:" .. id, "") end
	end)
	page.import = Button(form, L["Use Auctionator prices for every item"], 250)
	page.import:SetPoint("TOPLEFT", 0, -214)
	page.import:SetScript("OnClick", function()
		Confirm(L["Set every item seen in the bank log to its Auctionator price (1 gold = %s points)?"]:format(
			U.Points(ns.Officer.Settings(Guild()).gold)), function()
			U.Print(L["%d item values set from Auctionator prices."], ns.Values.ImportPrices(Guild()))
		end)
	end)

	-- Members.
	local x = 370
	Section(form, L["Member"], x, 0)
	page.who = Field(form, L["Name"], 170, x, -20)
	page.points = Field(form, L["Points"], 50, x, -44)
	page.reason = Field(form, L["Reason"], 140, x + 110, -44)
	local adjust = Button(form, L["Add points"], 100)
	adjust:SetPoint("TOPLEFT", x, -66)
	adjust:SetScript("OnClick", function()
		local g = Guild()
		local key = ns.Roster.Resolve(page.who:GetText(), g)
		local points = tonumber(page.points:GetText())
		if not key or not points then
			U.Print(L["Give a guild member's name and the points (negative to take some off)."])
			return
		end
		ns.Officer.Adjust(key, points, page.reason:GetText())
	end)
	page.credit = Field(form, L["Credit gold or item"], 100, x, -96, true)
	page.creditCount = Field(form, L["Count"], 36, x + 216, -96)
	local credit = Button(form, L["Credit"], 70)
	credit:SetPoint("LEFT", page.creditCount, "RIGHT", 6, 0)
	credit:SetScript("OnClick", function()
		local g = Guild()
		local key = ns.Roster.Resolve(page.who:GetText(), g)
		if not key then
			U.Print(L["Give a guild member's name first."])
			return
		end
		local text = page.credit:GetText()
		local id = text:find("item:") and U.ParseItem(text)
		if id then
			ns.Officer.CreditItem(key, id, tonumber(page.creditCount:GetText()) or 1, page.reason:GetText())
		else
			local copper = U.ParseMoney(text)
			if copper and copper > 0 then
				ns.Officer.CreditGold(key, copper, page.reason:GetText())
			else
				U.Print(L["Shift-click an item or give gold, like 25g."])
			end
		end
	end)
	local exclude = Button(form, L["Leave off board"], 120)
	exclude:SetPoint("TOPLEFT", x, -122)
	local include = Button(form, L["Put back"], 80)
	include:SetPoint("LEFT", exclude, "RIGHT", 4, 0)
	local reset = Button(form, L["Reset points"], 100)
	reset:SetPoint("LEFT", include, "RIGHT", 4, 0)
	local function WithMember(func)
		local g = Guild()
		local key = ns.Roster.Resolve(page.who:GetText(), g)
		if key then
			func(key, ns.Stats.DisplayName(g, key))
		else
			U.Print(L["Give a guild member's name first."])
		end
	end
	exclude:SetScript("OnClick", function() WithMember(function(key) ns.Officer.Set("excl:" .. key, 1) end) end)
	include:SetScript("OnClick", function() WithMember(function(key) ns.Officer.Set("excl:" .. key, 0) end) end)
	reset:SetScript("OnClick", function()
		WithMember(function(key, name)
			Confirm(L["Reset %s's points? Their points will count from now on (all-time totals stay)."]:format(name),
				function() ns.Officer.Set("mreset:" .. key, U.Now()) end)
		end)
	end)

	Section(form, L["Season"], x, -146)
	page.seasonName = Field(form, L["Name"], 150, x, -166)
	local season = Button(form, L["Start new season"], 130)
	season:SetPoint("LEFT", page.seasonName, "RIGHT", 8, 0)
	season:SetScript("OnClick", function()
		Confirm(L["Start a new season? Everyone's season points begin at zero (all-time totals stay)."], function()
			ns.Officer.NewSeason(page.seasonName:GetText())
		end)
	end)
	page.rank = Field(form, L["Officer ranks 0 to"], 30, x, -196)
	page.rankSave = Button(form, L["Save"], 60)
	page.rankSave:SetPoint("LEFT", page.rank, "RIGHT", 8, 0)
	page.rankSave:SetScript("OnClick", function()
		local rank = tonumber(page.rank:GetText())
		if rank and rank >= 0 then
			ns.Officer.Set("rank", floor(rank))
		end
	end)
	page.rankNote = Text(form, "GameFontDisableSmall")
	page.rankNote:SetPoint("LEFT", page.rankSave, "RIGHT", 8, 0)
	page.rankNote:SetText(L["(guild master only)"])

	-- History.
	page.history = List(page, {
		{ title = L["When"], width = 110 },
		{ title = L["Officer"], width = 130 },
		{ title = L["What"], width = 486 },
	}, 9)
	page.history:SetPoint("BOTTOMLEFT", 0, 0)
	page.history.onEnter = function(row, rec)
		local g = Guild()
		GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
		GameTooltip:AddLine(ns.Officer.Describe(rec, g), 1, 1, 1, true)
		local st = ns.Officer.Settings(g)
		if st.undone[rec.id] then
			GameTooltip:AddLine(L["Taken back."], 1, 0.4, 0.4)
		elseif rec.k ~= "undo" and ns.Officer.PlayerIsOfficer(g) then
			GameTooltip:AddLine(L["Right-click to take this back."], 0.5, 0.5, 0.5)
		end
		GameTooltip:Show()
	end
	page.history.onClick = function(rec, button)
		local g = Guild()
		local st = ns.Officer.Settings(g)
		if button == "RightButton" and rec.k ~= "undo" and not st.undone[rec.id] and ns.Officer.PlayerIsOfficer(g) then
			Confirm(L["Take this back?\n%s"]:format(ns.Officer.Describe(rec, g)), function() ns.Officer.Undo(rec.id) end)
		end
	end
	page.readOnly = Text(page, "GameFontHighlight")
	page.readOnly:SetPoint("TOPLEFT", 2, -4)
	page.readOnly:SetWidth(WIDTH - 40)
	page.buttons = {
		save = save, setValue = setValue, clearValue = clearValue, adjust = adjust, credit = credit,
		exclude = exclude, include = include, reset = reset, season = season,
	}
	return page
end

local function RefreshOfficer(page)
	local g = Guild()
	local st = ns.Officer.Settings(g)
	local officer = ns.Officer.PlayerIsOfficer(g)
	if officer then
		page.form:Show()
		page.readOnly:Hide()
		if not page.gold:HasFocus() then page.gold:SetText(U.Points(st.gold)) end
		if not page.wfac:HasFocus() then page.wfac:SetText(tostring(st.wfac)) end
		if not page.repair:HasFocus() then page.repair:SetText(tostring(st.repair)) end
		if not page.tiers:HasFocus() then page.tiers:SetText(st.tiersText) end
		if not page.rank:HasFocus() then page.rank:SetText(tostring(st.rank)) end
		if ns.Officer.PlayerIsGM() then page.rankSave:Enable() else page.rankSave:Disable() end
		if ns.Values.HasAuctionator() then page.import:Enable() else page.import:Disable() end
	else
		page.form:Hide()
		page.readOnly:Show()
		page.readOnly:SetText(L["Only officers (ranks 0 to %d) can change these.\n\n%s points per gold. Withdrawals take off %s, guild repairs %s.\nTiers: %s.\n\nWhat officers have done:"]:format(
			st.rank, U.Points(st.gold), ns.Officer.Share(st.wfac), ns.Officer.Share(st.repair), st.tiersText))
	end
	local records = {}
	for i = #st.records, 1, -1 do
		records[#records + 1] = st.records[i]
	end
	page.history:ClearAllPoints()
	if officer then
		page.history:SetPoint("BOTTOMLEFT", 0, 0)
	else
		page.history:SetPoint("TOPLEFT", 0, -110)
	end
	page.history:SetData(records, function(row, rec)
		local c = row.cells
		local dim = st.undone[rec.id] and GREY
		c[1]:SetText(U.Color(dim, U.When(rec.t)))
		c[2]:SetText(U.Color(dim, rec.a))
		c[3]:SetText(U.Color(dim, ns.Officer.Describe(rec, g)))
	end, L["Officers haven't changed anything yet."])
end

--------------------------------------------------------------------------------
-- The guild raffle
--------------------------------------------------------------------------------

local raffleView = { mode = "next", selected = nil, winner = nil, basis = "gold", filled = nil }

local function Gave(basis, amount)
	return basis == "gold" and U.Money(amount, true) or U.Points(amount)
end

local function CreateRaffle()
	local page = Page("raffle")
	page.modes = Choices(page, {
		{ value = "next", text = L["Next raffle"], width = 110 },
		{ value = "past", text = L["Past raffles"], width = 110 },
	}, function(value)
		raffleView.mode = value
		UI.Refresh()
	end)
	page.modes.first:SetPoint("TOPLEFT", 0, 0)

	-- The next raffle, as it stands.
	local nxt = CreateFrame("Frame", nil, page)
	nxt:SetPoint("TOPLEFT", 0, -30)
	nxt:SetPoint("BOTTOMRIGHT")
	page.next = nxt
	page.rules = Text(nxt, "GameFontHighlightSmall")
	page.rules:SetPoint("TOPLEFT", 2, -2)
	page.rules:SetWidth(WIDTH - 40)
	page.window = Text(nxt, "GameFontNormalSmall")
	page.window:SetPoint("TOPLEFT", 2, -34)
	page.window:SetWidth(WIDTH - 40)
	page.entrants = List(nxt, {
		{ title = L["Entrant"], width = 170 },
		{ title = L["Gave"], width = 100, justify = "RIGHT" },
		{ title = L["Chance"], width = 80, justify = "RIGHT" },
	}, 14)
	page.entrants:SetPoint("TOPLEFT", 0, -56)
	page.entrants.onEnter = function(row, e)
		GameTooltip:SetOwner(row, "ANCHOR_RIGHT")
		GameTooltip:AddLine(HeldName(Guild(), e.key))
		GameTooltip:AddLine(L["%.1f%% chance of the grand prize."]:format(e.chance * 100), 1, 1, 1)
		GameTooltip:Show()
	end

	-- Officers set it up.
	local form = CreateFrame("Frame", nil, nxt)
	form:SetPoint("TOPLEFT", 380, -56)
	form:SetSize(360, 300)
	page.form = form
	local basisLabel = Text(form, "GameFontNormalSmall")
	basisLabel:SetText(L["What counts"])
	basisLabel:SetPoint("TOPLEFT", 0, -4)
	page.basis = Choices(form, {
		{ value = "gold", text = L["Gold"], width = 70 },
		{ value = "points", text = L["Points"], width = 70 },
	}, function(value)
		raffleView.basis = value
		page.basis:Pick(value)
		page.minLabel:SetText(value == "gold" and L["Least to enter (gold)"] or L["Least to enter (points)"])
	end)
	page.basis.first:SetPoint("LEFT", basisLabel, "RIGHT", 10, 0)
	page.days = Field(form, L["Days (0: since the last raffle)"], 40, 0, -30)
	page.pool = Field(form, L["Prize pool, % of the gold donated"], 40, 0, -56)
	page.winners = Field(form, L["Winners"], 40, 0, -82)
	page.grand = Field(form, L["Grand prize, % of the pool"], 40, 0, -108)
	local minLabel
	page.min, minLabel = Field(form, L["Least to enter (gold)"], 60, 0, -134)
	page.minLabel = minLabel
	page.weighted = Check(form, L["Chances go by what each gave"], function() end)
	page.weighted:SetPoint("TOPLEFT", 0, -156)
	page.officers = Check(form, L["Leave out officers"], function() end)
	page.officers:SetPoint("TOPLEFT", 0, -180)
	page.save = Button(form, L["Save settings"], 110)
	page.save:SetPoint("TOPLEFT", 0, -208)
	page.save:SetScript("OnClick", function()
		local s = {
			basis = raffleView.basis,
			days = tonumber(page.days:GetText()),
			pool = tonumber(page.pool:GetText()),
			winners = tonumber(page.winners:GetText()),
			grand = tonumber(page.grand:GetText()),
			weighted = page.weighted:GetChecked() and true or false,
			min = tonumber(page.min:GetText()) or 0,
			officers = page.officers:GetChecked() and true or false,
		}
		if not s.days or s.days < 0 or not s.pool or s.pool < 0 or s.pool > 100 or not s.winners or s.winners < 1
			or s.winners > 10 or not s.grand or s.grand < 0 or s.grand > 100 or s.min < 0 then
			U.Print(L["Give days (0 or more), a pool and a grand prize of 0 to 100%, and 1 to 10 winners."])
			return
		end
		s.days, s.winners = math.floor(s.days), math.floor(s.winners)
		if s.basis == "gold" then
			s.min = math.floor(s.min * 10000)
		end
		ns.Officer.Set("raffle", ns.Raffle.Encode(s))
	end)
	page.who = Field(form, L["Member"], 120, 0, -240)
	local function LeaveOut(value)
		local g = Guild()
		local key = ns.Roster.Resolve(page.who:GetText(), g)
		if not key then
			U.Print(L["Give a guild member's name first."])
			return
		end
		ns.Officer.Set("rx:" .. key, value)
		page.who:SetText("")
	end
	page.leaveOut = Button(form, L["Leave out"], 80)
	page.leaveOut:SetPoint("LEFT", page.who, "RIGHT", 6, 0)
	page.leaveOut:SetScript("OnClick", function() LeaveOut(1) end)
	page.letIn = Button(form, L["Let in"], 70)
	page.letIn:SetPoint("LEFT", page.leaveOut, "RIGHT", 4, 0)
	page.letIn:SetScript("OnClick", function() LeaveOut(0) end)
	page.out = Text(form, "GameFontDisableSmall")
	page.out:SetPoint("TOPLEFT", 0, -266)
	page.out:SetWidth(350)
	page.draw = Button(nxt, L["Draw now"], 120)
	page.draw:SetPoint("BOTTOMRIGHT", 0, 4)
	page.draw:SetScript("OnClick", function()
		local n = ns.Raffle.Next(Guild())
		Confirm(L["Draw the raffle now? %s, a prize pool of %s."]:format(U.Plural(#n.entrants, L["entrant"], L["entrants"]),
			U.Money(n.pool)), function()
			local rec = ns.Raffle.Draw()
			if rec then
				raffleView.mode, raffleView.selected = "past", rec.id
				UI.Refresh()
			end
		end)
	end)
	page.nextNote = Text(nxt, "GameFontDisableSmall")
	page.nextNote:SetPoint("BOTTOMLEFT", 2, 8)
	page.nextNote:SetWidth(WIDTH - 180)

	-- Raffles drawn before.
	local past = CreateFrame("Frame", nil, page)
	past:SetPoint("TOPLEFT", 0, -30)
	past:SetPoint("BOTTOMRIGHT")
	page.past = past
	page.raffles = List(past, {
		{ title = L["Drawn"], width = 100 },
		{ title = L["Donations from"], width = 160 },
		{ title = L["Pool"], width = 90, justify = "RIGHT" },
		{ title = L["Entrants"], width = 70, justify = "RIGHT" },
		{ title = L["Grand prize"], width = 210 },
		{ title = L["Paid"], width = 70, justify = "RIGHT" },
	}, 7)
	page.raffles:SetPoint("TOPLEFT", 0, 0)
	page.raffles.onClick = function(r)
		raffleView.selected, raffleView.winner = r.id, nil
		UI.Refresh()
	end
	page.detail = Text(past, "GameFontHighlightSmall")
	page.detail:SetPoint("TOPLEFT", 2, -156)
	page.detail:SetWidth(WIDTH - 40)
	page.prizes = List(past, {
		{ title = L["Place"], width = 100 },
		{ title = L["Winner"], width = 200 },
		{ title = L["Prize"], width = 110, justify = "RIGHT" },
		{ title = L["Paid"], width = 280 },
	}, 6)
	page.prizes:SetPoint("TOPLEFT", 0, -176)
	page.prizes.onClick = function(w)
		raffleView.winner = w.key
		UI.Refresh()
	end
	page.markPaid = Button(past, L["Mark paid"], 100)
	page.markPaid:SetPoint("TOPLEFT", 0, -312)
	page.markPaid:SetScript("OnClick", function()
		if raffleView.selected and raffleView.winner then
			ns.Raffle.MarkPaid(raffleView.selected, raffleView.winner)
		end
	end)
	page.announce = Button(past, L["Announce"], 100)
	page.announce:SetPoint("LEFT", page.markPaid, "RIGHT", 4, 0)
	page.announce:SetScript("OnClick", function()
		if raffleView.selected then
			ns.Raffle.Announce(raffleView.selected)
		end
	end)
	page.takeBack = Button(past, L["Take back"], 100)
	page.takeBack:SetPoint("LEFT", page.announce, "RIGHT", 4, 0)
	page.takeBack:SetScript("OnClick", function()
		local id = raffleView.selected
		if id then
			Confirm(L["Take this raffle back? It goes from the log, as if it was never drawn."], function()
				ns.Officer.Undo(id)
			end)
		end
	end)
	page.pastNote = Text(past, "GameFontDisableSmall")
	page.pastNote:SetPoint("TOPLEFT", 2, -342)
	page.pastNote:SetWidth(WIDTH - 40)
	page.buttons = {
		save = page.save, leaveOut = page.leaveOut, letIn = page.letIn, draw = page.draw, markPaid = page.markPaid,
		announce = page.announce, takeBack = page.takeBack,
	}
	return page
end

local PLACES = { L["Grand prize"] }

local function RefreshNextRaffle(page, g, officer)
	local n = ns.Raffle.Next(g)
	local s = n.settings
	page.rules:SetText(ns.Raffle.Describe(s))
	local prizes = {}
	for i, p in ipairs(n.prizes) do
		prizes[i] = U.Money(p)
	end
	page.window:SetText(L["%s to now: %s donated, so a prize pool of %s. Prizes: %s."]:format(date("%b %d %H:%M", n.from),
		U.Money(n.gold), U.Money(n.pool), #prizes > 0 and table.concat(prizes, ", ") or L["none yet"]))
	page.entrants:SetData(n.entrants, function(row, e)
		local c = row.cells
		c[1]:SetText(HeldName(g, e.key))
		c[2]:SetText(Gave(s.basis, e.amount))
		c[3]:SetText(("%.1f%%"):format(e.chance * 100))
	end, L["Nobody has given anything in this raffle's time yet."])
	page.form:SetShown(officer)
	page.draw:SetShown(officer)
	-- The form shows the settings, filled again only when they change (not
	-- while an officer is typing).
	local code = ns.Raffle.Encode(s)
	if raffleView.filled ~= code then
		raffleView.filled = code
		raffleView.basis = s.basis
		page.basis:Pick(s.basis)
		page.minLabel:SetText(s.basis == "gold" and L["Least to enter (gold)"] or L["Least to enter (points)"])
		page.days:SetText(tostring(s.days))
		page.pool:SetText(tostring(s.pool))
		page.winners:SetText(tostring(s.winners))
		page.grand:SetText(tostring(s.grand))
		page.min:SetText(tostring(s.basis == "gold" and s.min / 10000 or s.min))
		page.weighted:SetChecked(s.weighted)
		page.officers:SetChecked(s.officers)
	end
	local out = {}
	for key in pairs(s.out) do
		out[#out + 1] = ns.Stats.DisplayName(g, key)
	end
	table.sort(out)
	page.out:SetText(#out > 0 and L["Left out: %s"]:format(table.concat(out, ", ")) or L["Nobody is left out by name."])
	page.nextNote:SetText(officer and L["The draw goes to every guild mate with Guild Donor, who can check it gives the same winners."]
		or L["Officers set up and draw the raffle."])
end

local function RefreshPastRaffles(page, g, officer)
	local past = ns.Raffle.Past(g)
	local picked
	for _, r in ipairs(past) do
		if r.id == raffleView.selected then
			picked = r
		end
	end
	picked = picked or past[1]
	local function Paid(r)
		local n = 0
		for _, w in ipairs(r.winners) do
			if w.paid then n = n + 1 end
		end
		return n
	end
	page.raffles:SetData(past, function(row, r)
		local c = row.cells
		local first = r.winners[1]
		c[1]:SetText(U.Date(r.t))
		c[2]:SetText(date("%b %d", r.from) .. " - " .. date("%b %d", r.t))
		c[3]:SetText(U.Money(r.pool, true))
		c[4]:SetText(tostring(#r.entrants))
		c[5]:SetText(first and (HeldName(g, first.key) .. "  " .. U.Money(first.prize)) or "")
		c[6]:SetText(("%d / %d"):format(Paid(r), #r.winners))
		if r == picked then
			row:LockHighlight()
		else
			row:UnlockHighlight()
		end
	end, L["No raffle has been drawn yet."])
	local winner
	if picked then
		for _, w in ipairs(picked.winners) do
			if w.key == raffleView.winner then
				winner = w
			end
		end
		page.detail:SetText(L["Drawn %s by %s, %s. %s"]:format(date("%b %d %H:%M", picked.t), picked.rec.a,
			picked.basis == "gold" and L["by gold donated"] or L["by points earned"],
			ns.Raffle.Verify(picked) and L["Checked: drawing again from its entrants gives the same winners."]
				or U.Color("ffff6060", L["Drawing again from its entrants gives different winners!"])))
	else
		page.detail:SetText("")
	end
	page.prizes:SetData(picked and picked.winners or {}, function(row, w)
		local c = row.cells
		c[1]:SetText(PLACES[w.place] or ("#" .. w.place))
		c[2]:SetText(HeldName(g, w.key))
		c[3]:SetText(U.Money(w.prize))
		c[4]:SetText(w.paid and U.Color("ff60ff60", L["Paid by %s, %s"]:format(w.paid.a, U.Date(w.paid.t)))
			or U.Color(GREY, L["Not paid yet"]))
		if w == winner then
			row:LockHighlight()
		else
			row:UnlockHighlight()
		end
	end, "")
	page.markPaid:SetShown(officer and winner ~= nil and not winner.paid)
	page.announce:SetShown(officer and picked ~= nil)
	page.takeBack:SetShown(officer and picked ~= nil)
	page.pastNote:SetText(officer and L["Withdraw a prize from the guild bank, then pick its winner and click Mark paid: your withdrawal then counts for nothing."]
		or "")
end

local function RefreshRaffle(page)
	local g = Guild()
	local officer = ns.Officer.PlayerIsOfficer(g)
	page.modes:Pick(raffleView.mode)
	if raffleView.mode == "past" then
		page.next:Hide()
		page.past:Show()
		RefreshPastRaffles(page, g, officer)
	else
		page.past:Hide()
		page.next:Show()
		RefreshNextRaffle(page, g, officer)
	end
end

--------------------------------------------------------------------------------
-- Showing and refreshing
--------------------------------------------------------------------------------

local REFRESH = {
	board = RefreshBoard, activity = RefreshActivity, wanted = RefreshWanted, bank = RefreshBank,
	held = RefreshHeld, enchants = RefreshEnchants, raffle = RefreshRaffle, officer = RefreshOfficer,
	settings = RefreshSettings,
}

function UI.Refresh()
	if not main or not main:IsShown() then
		return
	end
	local g = Guild()
	if not g then
		main.title:SetText(Title())
		main.status:SetText(L["Not in a guild"])
		for _, page in pairs(pages) do
			page:Hide()
		end
		return
	end
	main.title:SetText(Title() .. " · " .. (g.name or ""))
	local online, same = ns.Sync.Status()
	local text
	if online == 0 then
		text = L["No guild mates with Guild Donor heard from yet"]
	elseif online == 1 then
		text = same == 1 and L["1 guild mate with Guild Donor online, in sync"]
			or L["1 guild mate with Guild Donor online, not in sync yet"]
	else
		text = L["%d guild mates with Guild Donor online, %d in sync"]:format(online, same)
	end
	main.status:SetText(text)
	for name, page in pairs(pages) do
		if name == current then
			page:Show()
		else
			page:Hide()
		end
	end
	main.tabs:Pick(current)
	REFRESH[current](pages[current])
end

-- Refreshes soon (many changes can arrive at once while syncing).
function UI.Soon()
	if not main or not main:IsShown() or refreshTimer then
		return
	end
	refreshTimer = C_Timer.NewTimer(0.3, function()
		refreshTimer = nil
		UI.Refresh()
	end)
end

local function Build()
	if main then
		return
	end
	CreateMain()
	CreateBoard()
	CreateActivity()
	CreateWanted()
	CreateBank()
	CreateHeld()
	CreateEnchants()
	CreateRaffle()
	CreateOfficer()
	CreateSettings()
	board.period = ns.db.ui.period or "season"
	bankView.mode = ns.db.ui.bankMode == "combined" and "combined" or "tabs"
end

function UI.Show(page)
	Build()
	current = page or current
	main:Show()
	UI.Refresh()
end

function UI.Toggle()
	Build()
	if main:IsShown() then
		main:Hide()
	else
		UI.Show()
	end
end

function UI.ShowMember(key)
	activity.member = key
	activity.kind = "all"
	UI.Show("activity")
end

ns.On("CHANGED", function() UI.Soon(); UI.UpdateBroker() end)
ns.On("ROSTER", function() UI.Soon() end)
ns.On("ITEMS", function() UI.Soon() end)
ns.On("PEERS", function() UI.Soon() end)
ns.On("BANK", function() UI.Soon() end)
ns.On("OPTIONS", function() UI.Soon() end)

--------------------------------------------------------------------------------
-- Tooltips, links, the bank button and the broker
--------------------------------------------------------------------------------

-- Whether the item a tooltip shows is bound, so it can't be deposited.
-- Forever's tooltip data names the binding of that very item (a bind on
-- equip item once worn says Soulbound); TBC Anniversary's tooltips only
-- have the text, so its lines are compared with the game's own strings.
local BOUND_TEXT
local function Bound(tooltip, data)
	local lines = data and data.lines
	local types = Enum and Enum.TooltipDataLineType
	if type(lines) == "table" and types and types.ItemBinding then
		local bindings = Enum.TooltipDataItemBinding or {}
		for _, line in ipairs(lines) do
			if line.type == types.ItemBinding and line.bonding ~= nil then
				return line.bonding ~= (bindings.BindOnEquip or 7) and line.bonding ~= (bindings.BindOnUse or 8)
			end
		end
		return false
	end
	if not BOUND_TEXT then
		BOUND_TEXT = {}
		for _, key in ipairs({ "ITEM_SOULBOUND", "ITEM_BIND_ON_PICKUP", "ITEM_BIND_QUEST", "ITEM_ACCOUNTBOUND",
			"ITEM_BNETACCOUNTBOUND", "ITEM_BIND_TO_ACCOUNT", "ITEM_BIND_TO_BNETACCOUNT", "ITEM_ACCOUNTBOUND_UNTIL_EQUIP",
			"ITEM_BIND_TO_ACCOUNT_UNTIL_EQUIP" }) do
			if type(_G[key]) == "string" then
				BOUND_TEXT[_G[key]] = true
			end
		end
	end
	local name = tooltip.GetName and tooltip:GetName()
	for i = 2, (name and tooltip.NumLines and tooltip:NumLines()) or 0 do
		local region = _G[name .. "TextLeft" .. i]
		local text = region and region:GetText()
		if text and not (issecretvalue and issecretvalue(text)) and BOUND_TEXT[text] then
			return true
		end
	end
	return false
end

local function AddTooltipLine(tooltip, id, data)
	if not id or not ns.db or not ns.db.options.tooltip or not ns.guild then
		return
	end
	if not ns.Values.Depositable(id) then
		return
	end
	local ok, bound = pcall(Bound, tooltip, data)
	if ok and bound then
		return
	end
	local g = ns.guild
	local per = ns.Values.PerItem(g, id)
	if not per or per <= 0 then
		return
	end
	local st = ns.Officer.Settings(g)
	local want = st.wantNow[id]
	local text = L["Guild Donor: %s points each"]:format(U.Points(per * (want and want.m or 1)))
	if want then
		text = text .. "  |cff40ff40" .. L["(wanted, x%s)"]:format(U.Points(want.m)) .. "|r"
	end
	tooltip:AddLine(text, 0.88, 0.69, 0.31)
end

-- Hovering an item in the game's guild bank says who put it in, as the
-- Bank page does: every stack of it in that tab, read from the bank as it
-- is now.
local function AddBankDepositors(tooltip, tab, slot)
	if not ns.db or not ns.db.options.tooltip or not ns.guild or not tab or not slot
		or not GetGuildBankItemLink or not GetGuildBankItemInfo then
		return
	end
	local link = GetGuildBankItemLink(tab, slot)
	local key = link and ns.Bank.ItemKey(link)
	if not key then
		return
	end
	local count = 0
	for s = 1, ns.Bank.SLOTS do
		local other = GetGuildBankItemLink(tab, s)
		if other and ns.Bank.ItemKey(other) == key then
			local _, n = GetGuildBankItemInfo(tab, s)
			count = count + (n or 1)
		end
	end
	if count == 0 then
		return
	end
	local list, left = ns.Stats.Depositors(ns.guild, ns.Bank.KeyID(key), { [tab] = U.Now() }, count)
	AddDepositors(tooltip, L["Deposited by (all %s in this tab)"]:format(U.Group(count)), list, left)
	tooltip:Show() -- fit the new lines
end

-- Whether a tooltip is the game's guild bank showing one of its slots,
-- which gets that tab's own list (AddBankDepositors). Forever's tooltips
-- say which getter made them; on TBC the tooltip's owner is a slot button
-- inside the guild bank window.
local function IsGuildBankSlot(tooltip)
	if C_TooltipInfo and tooltip.GetPrimaryTooltipInfo then
		local info = tooltip:GetPrimaryTooltipInfo()
		if type(info) == "table" and info.getterName then
			return info.getterName == "GetGuildBankItem"
		end
	end
	local bank = _G.GuildBankFrame
	local frame = bank and bank:IsShown() and tooltip.GetOwner and tooltip:GetOwner()
	for _ = 1, 8 do
		if not frame then
			return false
		end
		if frame == bank then
			return true
		end
		frame = frame.GetParent and frame:GetParent()
	end
	return false
end

-- Any other item tooltip (bags, links, the Activity page) says how many the
-- guild bank held when last read, and who put them in.
local MAX_STOCK_LINES = 5
local function AddBankStock(tooltip, id)
	if ownItemTooltip or not id or not ns.db or not ns.db.options.tooltip or not ns.guild
		or IsGuildBankSlot(tooltip) then
		return
	end
	local g = ns.guild
	local count, tabs, oldest = ns.Bank.Holding(g, id)
	if count == 0 then
		return
	end
	local list, left = ns.Stats.Depositors(g, id, tabs, count)
	local header = L["Guild bank: %s, deposited by"]:format(U.Group(count)) .. "  "
		.. U.Color(GREY, L["(%s)"]:format(U.Ago(oldest)))
	AddDepositors(tooltip, header, list, left, MAX_STOCK_LINES)
end

-- And who holds it for the guild in their bags.
local function AddHeldStock(tooltip, id)
	if ownItemTooltip or not id or not ns.db or not ns.db.options.tooltip or not ns.guild then
		return
	end
	local g = ns.guild
	-- Lines of { member, count }, at most MAX_STOCK_LINES, then the rest summed.
	local function Block(header, list, Who, Count)
		if #list == 0 then
			return
		end
		tooltip:AddLine(" ")
		tooltip:AddLine(header, 1, 0.82, 0)
		for i, entry in ipairs(list) do
			if i > MAX_STOCK_LINES then
				local rest = 0
				for j = i, #list do
					rest = rest + Count(list[j])
				end
				tooltip:AddDoubleLine(L["%d more members"]:format(#list - i + 1), U.Group(rest), 0.7, 0.7, 0.7, 1, 1, 1)
				break
			end
			local who = Who(entry)
			tooltip:AddDoubleLine(U.Color(U.ClassColor(ns.Roster.Class(who)), ns.Stats.DisplayName(g, who)),
				U.Group(Count(entry)), 1, 1, 1, 1, 1, 1)
		end
	end
	Block(L["Held for the guild by"], ns.Held.ForItem(g, id), function(l) return l.holder end, function(l) return l.c end)
	Block(L["Asked of the guild by"], ns.Held.Needs(g, id), function(a) return a.asker end,
		function(a) return a.c - a.given end)
	Block(L["Asked for from the guild bank by"], ns.Held.BankAsks(g, id), function(a) return a.asker end,
		function(a) return a.c - a.given end)
end

local function OnItemTooltip(tooltip, id, data)
	AddTooltipLine(tooltip, id, data)
	local ok, err = pcall(AddBankStock, tooltip, id)
	if not ok then
		ns.Debug("bank stock tooltip: %s", tostring(err))
	end
	ok, err = pcall(AddHeldStock, tooltip, id)
	if not ok then
		ns.Debug("held tooltip: %s", tostring(err))
	end
end

local function HookTooltips()
	if GameTooltip.SetGuildBankItem then
		hooksecurefunc(GameTooltip, "SetGuildBankItem", function(tooltip, tab, slot)
			local ok, err = pcall(AddBankDepositors, tooltip, tab, slot)
			if not ok then
				ns.Debug("bank tooltip: %s", tostring(err))
			end
		end)
	end
	-- TBC Anniversary has TooltipDataProcessor but no C_TooltipInfo, and its
	-- item tooltips don't go through it.
	if C_TooltipInfo and TooltipDataProcessor and TooltipDataProcessor.AddTooltipPostCall and Enum.TooltipDataType then
		TooltipDataProcessor.AddTooltipPostCall(Enum.TooltipDataType.Item, function(tooltip, data)
			if tooltip == GameTooltip or tooltip == ItemRefTooltip then
				local ok, id = pcall(function() return data and data.id end)
				if ok and not (issecretvalue and issecretvalue(id)) and type(id) == "number" then
					OnItemTooltip(tooltip, id, data)
				end
			end
		end)
	else
		local function OnItem(tooltip)
			local _, link = tooltip:GetItem()
			OnItemTooltip(tooltip, (U.ParseItem(link)))
		end
		GameTooltip:HookScript("OnTooltipSetItem", OnItem)
		if ItemRefTooltip then
			ItemRefTooltip:HookScript("OnTooltipSetItem", OnItem)
		end
	end
end

local function ChatOpen()
	local Active = ChatFrameUtil and ChatFrameUtil.GetActiveWindow or ChatEdit_GetActiveWindow
	return Active and Active() and true or false
end

-- Shift also splits stacks, so shift-clicking a stack in the bags or the
-- guild bank opens the game's split box as well, after the link reaches us
-- (or EllesmereUI's own, which takes its place and the cursor). Once the
-- click is done, close a split box that this click opened, and give the
-- cursor back to the box that had it. Not while a key is held down in the
-- game's (its OnHide replays key releases, which addon code mustn't do).
local SPLIT_BOXES = { "StackSplitFrame", "EUI_BagsStackSplitFrame" }

local function CloseSplitBoxes(box, hadFocus)
	local before = {}
	for i, name in ipairs(SPLIT_BOXES) do
		local f = _G[name]
		before[i] = f and f:IsShown() and (f.owner or true) or false
	end
	C_Timer.After(0, function()
		for i, name in ipairs(SPLIT_BOXES) do
			local f = _G[name]
			if f and f:IsShown() and before[i] ~= (f.owner or true) and not (f.down and next(f.down)) then
				f:Hide()
			end
		end
		local focus = GetCurrentKeyBoardFocus and GetCurrentKeyBoardFocus()
		if hadFocus and box:IsVisible() and focus ~= box and not (focus and focus:IsVisible()) then
			box:SetFocus()
		end
	end)
end

-- The item box a shift-click fills when no box has the cursor: the Wanted
-- page's (for officers) or the Held page's.
local function DefaultItemBox()
	local wanted = pages.wanted
	if wanted and wanted.bar:IsVisible() then
		return wanted.item
	end
	local held = pages.held
	if held and held.item:IsVisible() then
		return held.item
	end
end

-- Shift-clicking an item while one of our item boxes has the cursor puts
-- the item in the box. On the Wanted and Held pages there's no need to
-- click the box first: with no box or chat being typed in, the item goes in
-- the page's Item box.
local function HookLinks()
	local function Insert(link)
		if type(link) ~= "string" then
			return
		end
		-- An enchant's link only goes in the Held page's box (to ask for it).
		local item = link:find("item:", 1, true) ~= nil
		local held = pages.held and pages.held.item
		if not item and not ns.Held.ParseEnchant(link) then
			return
		end
		local focus = GetCurrentKeyBoardFocus and GetCurrentKeyBoardFocus()
		if focus then
			if focus.donorItem and (item or focus == held) then
				focus:SetText(link)
				CloseSplitBoxes(focus, true)
			end
			return
		end
		local box = DefaultItemBox()
		if box and (item or box == held) and not ChatOpen() then
			box:SetText(link)
			CloseSplitBoxes(box, false)
		end
	end
	if ChatFrameUtil and ChatFrameUtil.InsertLink then
		hooksecurefunc(ChatFrameUtil, "InsertLink", Insert)
	end
	if ChatEdit_InsertLink then
		hooksecurefunc("ChatEdit_InsertLink", Insert)
	end
end

local bankButton
function UI.BankButton()
	local bank = _G.GuildBankFrame
	if not bank or bankButton then
		return
	end
	bankButton = CreateFrame("Button", nil, bank, "UIPanelButtonTemplate")
	bankButton:SetSize(96, 20)
	bankButton:SetText("Guild Donor")
	bankButton:SetPoint("BOTTOMRIGHT", bank, "TOPRIGHT", -4, 2)
	bankButton:SetScript("OnClick", function() UI.Toggle() end)
	bankButton:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_TOP")
		UI.BrokerTooltip(GameTooltip)
		GameTooltip:Show()
	end)
	bankButton:SetScript("OnLeave", function() GameTooltip:Hide() end)
end

ns.On("BANK_OPENED", function()
	C_Timer.After(0.5, UI.BankButton)
end)

function UI.BrokerTooltip(tooltip)
	tooltip:AddLine("Guild Donor")
	local g = ns.guild
	if not g then
		tooltip:AddLine(L["Not in a guild"], 0.7, 0.7, 0.7)
		return
	end
	for _, period in ipairs(ns.Stats.PERIODS) do
		local row = ns.Stats.Mine(g, period)
		if row and not row.excluded then
			tooltip:AddDoubleLine(ns.Stats.PERIOD_NAMES[period], L["#%d · %s points"]:format(row.place or 0, U.Points(row.points)),
				1, 0.82, 0, 1, 1, 1)
		end
	end
	local row = ns.Stats.Mine(g, "season")
	if row and not row.excluded then
		tooltip:AddLine(row.tierName, 0.88, 0.69, 0.31)
	end
	tooltip:AddLine(L["Click to open Guild Donor."], 0.5, 0.5, 0.5)
end

local brokerTimer
function UI.UpdateBroker()
	if not ns.broker or brokerTimer then
		return
	end
	brokerTimer = C_Timer.NewTimer(2, function()
		brokerTimer = nil
		local g = ns.guild
		local row = g and ns.Stats.Mine(g, "season")
		if row and not row.excluded then
			ns.broker.text = L["#%d · %s pts"]:format(row.place or 0, U.Points(row.points))
		else
			ns.broker.text = "Guild Donor"
		end
	end)
end

--------------------------------------------------------------------------------
-- The minimap button
--------------------------------------------------------------------------------

-- A click opens or closes the window, and it can be dragged around the
-- minimap's edge; /donor minimap hides it. Minimap addons that gather
-- buttons (such as EllesmereUI's) take it like any other. Built the same
-- way as Almanac's.

local ICON = "Interface\\Icons\\INV_Misc_Coin_02" -- the .toc's IconTexture
local OUTSIDE = 5 -- how far past the minimap's edge the button's middle sits
local ANGLE = 200 -- degrees, 0 is to the right, counterclockwise

-- Which quarters of the minimap are round, for the shapes minimap addons give
-- through GetMinimapShape (without one the minimap is round). Quarters:
-- 1 bottom right, 2 bottom left, 3 top right, 4 top left.
local SHAPES = {
	ROUND = { true, true, true, true },
	SQUARE = { false, false, false, false },
	["CORNER-TOPLEFT"] = { false, false, false, true },
	["CORNER-TOPRIGHT"] = { false, false, true, false },
	["CORNER-BOTTOMLEFT"] = { false, true, false, false },
	["CORNER-BOTTOMRIGHT"] = { true, false, false, false },
	["SIDE-LEFT"] = { false, true, false, true },
	["SIDE-RIGHT"] = { true, false, true, false },
	["SIDE-TOP"] = { false, false, true, true },
	["SIDE-BOTTOM"] = { true, true, false, false },
	["TRICORNER-TOPLEFT"] = { false, true, true, true },
	["TRICORNER-TOPRIGHT"] = { true, false, true, true },
	["TRICORNER-BOTTOMLEFT"] = { true, true, false, true },
	["TRICORNER-BOTTOMRIGHT"] = { true, true, true, false },
}

local minimapButton

local function PlaceMinimapButton(angle)
	local minimap = _G.Minimap
	local x, y = math.cos(math.rad(angle)), math.sin(math.rad(angle))
	local quarter = 1
	if x < 0 then
		quarter = quarter + 1
	end
	if y > 0 then
		quarter = quarter + 2
	end
	local shape = GetMinimapShape and GetMinimapShape() or "ROUND"
	local round = (SHAPES[shape] or SHAPES.ROUND)[quarter]
	local w = minimap:GetWidth() / 2 + OUTSIDE
	local h = minimap:GetHeight() / 2 + OUTSIDE
	if round then
		x, y = x * w, y * h
	else
		-- Out along the diagonal, then held to the square's edge.
		local dw, dh = math.sqrt(2 * w * w) - 10, math.sqrt(2 * h * h) - 10
		x = U.Clamp(x * dw, -w, w)
		y = U.Clamp(y * dh, -h, h)
	end
	minimapButton:ClearAllPoints()
	minimapButton:SetPoint("CENTER", minimap, "CENTER", x, y)
end

-- The angle from the minimap's middle to the mouse.
local function CursorAngle()
	local minimap = _G.Minimap
	local mx, my = minimap:GetCenter()
	local scale = minimap:GetEffectiveScale()
	local px, py = GetCursorPosition()
	local atan2 = math.atan2 or math.atan
	return math.deg(atan2(py / scale - my, px / scale - mx)) % 360
end

local function CreateMinimapButton()
	local b = CreateFrame("Button", "GuildDonorMinimapButton", _G.Minimap)
	minimapButton = b
	b:SetSize(31, 31)
	b:SetFrameStrata("MEDIUM")
	b:SetFrameLevel(8)
	b:RegisterForClicks("AnyUp")
	b:RegisterForDrag("LeftButton")
	b:SetHighlightTexture("Interface\\Minimap\\UI-Minimap-ZoomButton-Highlight")
	local background = b:CreateTexture(nil, "BACKGROUND")
	background:SetSize(24, 24)
	background:SetTexture("Interface\\Minimap\\UI-Minimap-Background")
	background:SetPoint("CENTER")
	local icon = b:CreateTexture(nil, "ARTWORK")
	icon:SetSize(18, 18)
	icon:SetTexture(ICON)
	icon:SetTexCoord(0.05, 0.95, 0.05, 0.95)
	icon:SetPoint("CENTER")
	local border = b:CreateTexture(nil, "OVERLAY")
	border:SetSize(50, 50)
	border:SetTexture("Interface\\Minimap\\MiniMap-TrackingBorder")
	border:SetPoint("TOPLEFT")
	b:SetScript("OnClick", function(_, button)
		if button == "RightButton" then
			UI.Show("settings")
		else
			UI.Toggle()
		end
	end)
	b:SetScript("OnEnter", function(self)
		GameTooltip:SetOwner(self, "ANCHOR_LEFT")
		UI.BrokerTooltip(GameTooltip)
		GameTooltip:AddLine(L["Right-click for settings. Drag to move it around the minimap."], 0.5, 0.5, 0.5)
		GameTooltip:Show()
	end)
	b:SetScript("OnLeave", function() GameTooltip:Hide() end)
	-- Dragging moves it around the edge, unless a minimap addon has taken it
	-- somewhere else (its parent is no longer the minimap).
	b:SetScript("OnDragStart", function(self)
		if self:GetParent() ~= _G.Minimap then
			return
		end
		GameTooltip:Hide()
		self:SetScript("OnUpdate", function()
			self.angle = CursorAngle()
			PlaceMinimapButton(self.angle)
		end)
	end)
	b:SetScript("OnDragStop", function(self)
		self:SetScript("OnUpdate", nil)
		if self.angle then
			ns.db.ui.minimapAngle = self.angle
		end
	end)
	PlaceMinimapButton(tonumber(ns.db.ui.minimapAngle) or ANGLE)
end

-- Shows or hides the button as the option says; made the first time it shows.
function UI.UpdateMinimap()
	if not ns.db or not _G.Minimap then
		return
	end
	local shown = ns.db.options.minimap and true or false
	if shown and not minimapButton then
		CreateMinimapButton()
	end
	if minimapButton then
		minimapButton:SetShown(shown)
	end
end

local function Broker()
	local LDB = LibStub and LibStub("LibDataBroker-1.1", true)
	if not LDB then
		return
	end
	ns.broker = LDB:NewDataObject("Guild Donor", {
		type = "data source",
		text = "Guild Donor",
		label = "Guild Donor",
		icon = "Interface\\Icons\\INV_Misc_Coin_02",
		OnClick = function() UI.Toggle() end,
		OnTooltipShow = function(tooltip) UI.BrokerTooltip(tooltip) end,
	})
	UI.UpdateBroker()
end

function UI.Setup()
	HookTooltips()
	HookLinks()
	Broker()
	UI.UpdateMinimap()
	RegisterOptions()
end
