--[[
	MainMenu: the game's front-end menu (RoChess-style layout).
	Location: StarterPlayer.StarterPlayerScripts.MainMenu (LocalScript)

	Layout
	  Top bar    : logo + title, nav tabs (Play, Watch, Tournament, ...)
	  Left panel : New / Players tabs, VARIANT buttons, Bullet/Blitz/Rapid
	               tabs, time presets, Ranked/Casual, Find a Match,
	               level card, rating, Tasks / Bots / Friends, live stats
	  Center     : board preview
	  Right      : opponent card (top) and your card (bottom)

	Matchmaking is unchanged: Find a Match fires FindGame with
	{ mode, category, presetIndex, ranked }. The menu hides when the
	GameState remote reports a match, shows the searching panel on
	"waiting", and returns on "menu".

	To enable a variant, set Available = true in the VARIANTS table
	(the server must also support that mode key).
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local chessFolder = ReplicatedStorage:WaitForChild("Chess")
local SkinConfig = require(chessFolder:WaitForChild("SkinConfig"))
local TimeControls = require(chessFolder:WaitForChild("TimeControls"))

local remotes = chessFolder:WaitForChild("Remotes")
local gameStateEvent = remotes:WaitForChild("GameState")
local findGameEvent = remotes:WaitForChild("FindGame")
local cancelSearchEvent = remotes:WaitForChild("CancelSearch")
local setSkinEvent = remotes:WaitForChild("SetSkin")
local setBoardEvent = remotes:WaitForChild("SetBoard")
local buyItemEvent = remotes:WaitForChild("BuyItem")
local promptPurchaseEvent = remotes:WaitForChild("PromptPurchase")

local palette = SkinConfig.Palette
local lockedColor = palette.Locked or Color3.fromRGB(217, 180, 91)
-- Square colours follow the equipped board skin, the same one the game
-- uses (falls back to the base board config until the attribute loads).
local function boardColors()
	local skin = SkinConfig.Boards[player:GetAttribute("ChessEquippedBoard")]
		or SkinConfig.Boards[SkinConfig.ActiveBoard]
	local light = skin and skin.LightSquare or SkinConfig.Board.LightSquare
	local dark = skin and skin.DarkSquare or SkinConfig.Board.DarkSquare
	local border = skin and skin.BorderColor or SkinConfig.Board.BorderColor
	return light, dark, border
end
local menuSquares = {} -- { frame, light = bool }

-- Selection state
local selectedMode = "Classic"
local selectedCategory = TimeControls.DefaultCategory
local selectedPresetIndex = TimeControls.DefaultPresetIndex
local ranked = true

local VARIANTS = {
	{ Key = "Classic", Title = "Classic", Available = true },
	{ Key = "Bughouse", Title = "Bughouse", Available = true },
	{ Key = "Duck", Title = "Duck", Available = true },
	{ Key = "Atomic", Title = "Atomic", Available = true },
	{ Key = "Crazyhouse", Title = "Crazyhouse", Available = true },
	{ Key = "FogOfWar", Title = "Fog of War", Available = true },
	{ Key = "SecretQueen", Title = "Secret Queen", Available = true },
	{ Key = "DiceChess", Title = "Dice Chess", Available = true },
}

local NAV_TABS = {
	"Play", "Watch", "Tournament", "Shop", "Inventory", "Puzzles",
	"Learn", "Analysis", "Clubs", "Rankings", "Profile",
}

----------------------------------------------------------------
-- UI helpers
----------------------------------------------------------------

local function round(parent, radius)
	local c = Instance.new("UICorner")
	c.CornerRadius = UDim.new(0, radius)
	c.Parent = parent
	return c
end

local function pad(parent, all)
	local p = Instance.new("UIPadding")
	p.PaddingTop = UDim.new(0, all)
	p.PaddingBottom = UDim.new(0, all)
	p.PaddingLeft = UDim.new(0, all)
	p.PaddingRight = UDim.new(0, all)
	p.Parent = parent
	return p
end

local function stroke(parent, color, thickness, transparency)
	local s = Instance.new("UIStroke")
	s.Color = color
	s.Thickness = thickness
	s.Transparency = transparency or 0
	s.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
	s.Parent = parent
	return s
end

local function makeLabel(parent, name, text, size, font, color)
	local l = Instance.new("TextLabel")
	l.Name = name
	l.BackgroundTransparency = 1
	l.Size = UDim2.new(1, 0, 0, size + 8)
	l.Font = font
	l.TextSize = size
	l.TextColor3 = color
	l.Text = text
	l.Parent = parent
	return l
end

local function makeButton(parent, name, text, textSize, font)
	local b = Instance.new("TextButton")
	b.Name = name
	b.Font = font or Enum.Font.GothamMedium
	b.TextSize = textSize
	b.AutoButtonColor = true
	b.BorderSizePixel = 0
	b.Text = text
	b.Parent = parent
	return b
end

local function vlist(parent, padding)
	local l = Instance.new("UIListLayout")
	l.FillDirection = Enum.FillDirection.Vertical
	l.Padding = UDim.new(0, padding)
	l.SortOrder = Enum.SortOrder.LayoutOrder
	l.Parent = parent
	return l
end

local function hlist(parent, padding)
	local l = Instance.new("UIListLayout")
	l.FillDirection = Enum.FillDirection.Horizontal
	l.Padding = UDim.new(0, padding)
	l.SortOrder = Enum.SortOrder.LayoutOrder
	l.Parent = parent
	return l
end

----------------------------------------------------------------
-- Screen
----------------------------------------------------------------

local gui = Instance.new("ScreenGui")
gui.Name = "ChessMenu"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.ZIndexBehavior = Enum.ZIndexBehavior.Sibling
gui.DisplayOrder = 5
gui.Parent = playerGui

local root = Instance.new("Frame")
root.Name = "Root"
root.Size = UDim2.fromScale(1, 1)
root.BackgroundColor3 = palette.Background
root.BorderSizePixel = 0
root.Parent = gui

-- Toast for not-yet-implemented features
local toast = Instance.new("TextLabel")
toast.Name = "Toast"
toast.AnchorPoint = Vector2.new(0.5, 0)
toast.Position = UDim2.new(0.5, 0, 0, 66)
toast.Size = UDim2.fromOffset(300, 34)
toast.BackgroundColor3 = palette.Panel
toast.Font = Enum.Font.GothamMedium
toast.TextSize = 14
toast.TextColor3 = palette.Text
toast.Visible = false
toast.ZIndex = 40
round(toast, 8)
stroke(toast, palette.Accent, 1, 0.5)
toast.Parent = root

local toastThread = nil
local function showToast(text)
	toast.Text = text
	toast.Visible = true
	if toastThread then
		task.cancel(toastThread)
	end
	toastThread = task.delay(2, function()
		toast.Visible = false
	end)
end

----------------------------------------------------------------
-- Top bar: logo, title, nav tabs
----------------------------------------------------------------

local topBar = Instance.new("Frame")
topBar.Name = "TopBar"
topBar.Size = UDim2.new(1, 0, 0, 56)
topBar.BackgroundColor3 = palette.Background
topBar.BorderSizePixel = 0
topBar.ZIndex = 2
topBar.Parent = root

-- Thin separator line so the top bar reads as its own section
local topBarLine = Instance.new("Frame")
topBarLine.Name = "Separator"
topBarLine.AnchorPoint = Vector2.new(0, 1)
topBarLine.Position = UDim2.new(0, 0, 1, 0)
topBarLine.Size = UDim2.new(1, 0, 0, 1)
topBarLine.BackgroundColor3 = palette.Accent
topBarLine.BackgroundTransparency = 0.8
topBarLine.BorderSizePixel = 0
topBarLine.ZIndex = 2
topBarLine.Parent = topBar

local logo = Instance.new("TextLabel")
logo.Name = "Logo"
logo.AnchorPoint = Vector2.new(0, 0.5)
logo.Position = UDim2.new(0, 14, 0.5, 0)
logo.Size = UDim2.fromOffset(38, 38)
logo.BackgroundColor3 = palette.Panel
logo.Font = Enum.Font.GothamBold
logo.TextSize = 24
logo.TextColor3 = palette.Accent
logo.Text = "\u{265E}"
round(logo, 10)
stroke(logo, palette.Accent, 1.5, 0.4)
logo.Parent = topBar

local title = Instance.new("TextLabel")
title.Name = "Title"
title.AnchorPoint = Vector2.new(0, 0.5)
title.Position = UDim2.new(0, 60, 0.5, 0)
title.Size = UDim2.fromOffset(170, 30)
title.BackgroundTransparency = 1
title.Font = Enum.Font.GothamBlack
title.TextSize = 22
title.TextXAlignment = Enum.TextXAlignment.Left
title.TextColor3 = palette.Text
title.Text = "Chess Variant"
title.Parent = topBar

local navPill = Instance.new("ScrollingFrame")
navPill.Name = "Nav"
navPill.AnchorPoint = Vector2.new(0.5, 0.5)
navPill.Position = UDim2.new(0.5, 0, 0.5, 0)
navPill.Size = UDim2.new(0, 720, 0, 40)
navPill.BackgroundColor3 = Color3.fromRGB(20, 20, 24)
navPill.BorderSizePixel = 0
navPill.ScrollBarThickness = 0
navPill.ScrollingDirection = Enum.ScrollingDirection.X
navPill.AutomaticCanvasSize = Enum.AutomaticSize.X
navPill.CanvasSize = UDim2.new()
round(navPill, 12)
stroke(navPill, palette.Accent, 1, 0.8)
local navCap = Instance.new("UISizeConstraint")
navCap.MaxSize = Vector2.new(720, 40)
navCap.Parent = navPill
navPill.Parent = topBar
local navPad = Instance.new("UIPadding")
navPad.PaddingLeft = UDim.new(0, 6)
navPad.PaddingRight = UDim.new(0, 6)
navPad.Parent = navPill
local navList = hlist(navPill, 4)
navList.VerticalAlignment = Enum.VerticalAlignment.Center

-- Shop page (built at the bottom of this script)
local openShop, closeShop

for order, name in NAV_TABS do
	local b = makeButton(navPill, "Nav_" .. name, name, 13, Enum.Font.GothamMedium)
	b.Size = UDim2.fromOffset(0, 30)
	b.AutomaticSize = Enum.AutomaticSize.X
	b.LayoutOrder = order
	b.BackgroundTransparency = if name == "Play" then 0 else 1
	b.BackgroundColor3 = palette.Accent
	b.TextColor3 = if name == "Play" then palette.Background else palette.Text
	round(b, 9)
	pad(b, 0).PaddingLeft = UDim.new(0, 13)
	b.UIPadding.PaddingRight = UDim.new(0, 13)
	if name == "Play" then
		b.Activated:Connect(function()
			closeShop()
		end)
	elseif name == "Shop" then
		b.Activated:Connect(function()
			openShop()
		end)
	else
		b.Activated:Connect(function()
			showToast(name .. " is coming soon")
		end)
	end
end

----------------------------------------------------------------
-- Body: left panel / board / right panel
----------------------------------------------------------------

local body = Instance.new("Frame")
body.Name = "Body"
body.Position = UDim2.new(0, 0, 0, 56)
body.Size = UDim2.new(1, 0, 1, -56)
body.BackgroundTransparency = 1
body.Parent = root

local LEFT_W = 340
local RIGHT_W = 250

local leftPanel = Instance.new("Frame")
leftPanel.Name = "LeftPanel"
leftPanel.Position = UDim2.new(0, 16, 0, 12)
leftPanel.Size = UDim2.new(0, LEFT_W, 1, -24)
leftPanel.BackgroundColor3 = palette.Panel
leftPanel.BorderSizePixel = 0
round(leftPanel, 16)
stroke(leftPanel, palette.Accent, 1, 0.8)
leftPanel.Parent = body

local left = Instance.new("ScrollingFrame")
left.Name = "Scroll"
left.Size = UDim2.fromScale(1, 1)
left.BackgroundTransparency = 1
left.BorderSizePixel = 0
left.ScrollBarThickness = 3
left.ScrollingDirection = Enum.ScrollingDirection.Y
left.CanvasSize = UDim2.new()
left.AutomaticCanvasSize = Enum.AutomaticSize.Y
left.Parent = leftPanel
pad(left, 10)
vlist(left, 10)

local boardArea = Instance.new("Frame")
boardArea.Name = "BoardArea"
boardArea.Position = UDim2.new(0, 16 + LEFT_W + 16, 0, 12)
boardArea.Size = UDim2.new(1, -(16 + LEFT_W + 16 + RIGHT_W + 32), 1, -24)
boardArea.BackgroundTransparency = 1
boardArea.Parent = body

local rightPanel = Instance.new("Frame")
rightPanel.Name = "RightPanel"
rightPanel.AnchorPoint = Vector2.new(1, 0)
rightPanel.Position = UDim2.new(1, -16, 0, 12)
rightPanel.Size = UDim2.new(0, RIGHT_W, 1, -24)
rightPanel.BackgroundColor3 = palette.Panel
rightPanel.BorderSizePixel = 0
round(rightPanel, 16)
stroke(rightPanel, palette.Accent, 1, 0.8)
rightPanel.Parent = body

-- Narrow screens: only the left panel is shown
local function applyLayout()

	----------------------------------------------------------------
	-- Shop page: piece sets and boards with previews, Buy / Equip
	----------------------------------------------------------------

	local function splitList(str)
		local out = {}
		if type(str) == "string" and str ~= "" then
			for part in string.gmatch(str, "[^,]+") do
				out[part] = true
			end
		end
		return out
	end

	local shopPage = Instance.new("Frame")
	shopPage.Name = "ShopPage"
	shopPage.Position = UDim2.new(0, 0, 0, 56)
	shopPage.Size = UDim2.new(1, 0, 1, -56)
	shopPage.BackgroundColor3 = palette.Background
	shopPage.BorderSizePixel = 0
	shopPage.Visible = false
	shopPage.ZIndex = 3
	shopPage.Parent = root

	local shopHeader = Instance.new("Frame")
	shopHeader.Name = "Header"
	shopHeader.Size = UDim2.new(1, 0, 0, 54)
	shopHeader.BackgroundColor3 = palette.Background
	shopHeader.BorderSizePixel = 0
	shopHeader.ZIndex = 4
	shopHeader.Parent = shopPage

	local shopTitle = Instance.new("TextLabel")
	shopTitle.Name = "Title"
	shopTitle.Position = UDim2.new(0, 16, 0.5, 0)
	shopTitle.AnchorPoint = Vector2.new(0, 0.5)
	shopTitle.Size = UDim2.fromOffset(200, 30)
	shopTitle.BackgroundTransparency = 1
	shopTitle.Font = Enum.Font.GothamBlack
	shopTitle.TextSize = 22
	shopTitle.TextXAlignment = Enum.TextXAlignment.Left
	shopTitle.TextColor3 = palette.Text
	shopTitle.Text = "Shop"
	shopTitle.Parent = shopHeader

	local tokenLabel = Instance.new("TextLabel")
	tokenLabel.Name = "Tokens"
	tokenLabel.AnchorPoint = Vector2.new(1, 0.5)
	tokenLabel.Position = UDim2.new(1, -16, 0.5, 0)
	tokenLabel.Size = UDim2.fromOffset(180, 32)
	tokenLabel.BackgroundColor3 = palette.Panel
	tokenLabel.Font = Enum.Font.GothamBold
	tokenLabel.TextSize = 15
	tokenLabel.TextColor3 = palette.Accent
	round(tokenLabel, 10)
	stroke(tokenLabel, palette.Accent, 1, 0.5)
	tokenLabel.Parent = shopHeader

	local shopScroll = Instance.new("ScrollingFrame")
	shopScroll.Name = "Scroll"
	shopScroll.Position = UDim2.new(0, 0, 0, 54)
	shopScroll.Size = UDim2.new(1, 0, 1, -54)
	shopScroll.BackgroundTransparency = 1
	shopScroll.BorderSizePixel = 0
	shopScroll.ScrollBarThickness = 4
	shopScroll.ScrollingDirection = Enum.ScrollingDirection.Y
	shopScroll.CanvasSize = UDim2.new()
	shopScroll.AutomaticCanvasSize = Enum.AutomaticSize.Y
	shopScroll.ZIndex = 3
	shopScroll.Parent = shopPage
	pad(shopScroll, 14)
	vlist(shopScroll, 18)

	local shopCards = {}

	local PIECE_GLYPHS = { K = "\u{2654}", Q = "\u{2655}", R = "\u{2656}", B = "\u{2657}", N = "\u{2658}", P = "\u{2659}" }

	local function makeSectionLabel(parent, text)
		local l = Instance.new("TextLabel")
		l.Name = "Section"
		l.Size = UDim2.new(1, 0, 0, 24)
		l.BackgroundTransparency = 1
		l.Font = Enum.Font.GothamBold
		l.TextSize = 16
		l.TextXAlignment = Enum.TextXAlignment.Left
		l.TextColor3 = palette.Text
		l.Text = text
		l.Parent = parent
		return l
	end

	local function makeCardRow(parent)
		local row = Instance.new("Frame")
		row.Name = "Row"
		row.Size = UDim2.new(1, 0, 0, 268)
		row.BackgroundTransparency = 1
		row.Parent = parent
		local l = hlist(row, 12)
		l.VerticalAlignment = Enum.VerticalAlignment.Top
		return row
	end

	-- Builds a piece-set preview: up to four piece images (or glyphs).
	local function buildPiecePreview(parent, config)
		local preview = Instance.new("Frame")
		preview.Name = "Preview"
		preview.Size = UDim2.new(1, 0, 0, 120)
		preview.BackgroundColor3 = palette.Panel
		preview.BorderSizePixel = 0
		preview.ZIndex = 4
		round(preview, 10)
		preview.Parent = parent
		local l = hlist(preview, 6)
		l.VerticalAlignment = Enum.VerticalAlignment.Center
		l.HorizontalAlignment = Enum.HorizontalAlignment.Center
		local fb = SkinConfig.Fallback
		for _, ptype in { "K", "Q", "N", "P" } do
			local image = config.Pieces.White[ptype]
			local holder = Instance.new("Frame")
			holder.Name = ptype
			holder.Size = UDim2.fromOffset(34, 100)
			holder.BackgroundTransparency = 1
			holder.ZIndex = 5
			holder.Parent = preview
			if image and image ~= "" then
				local img = Instance.new("ImageLabel")
				img.Size = UDim2.fromScale(1, 1)
				img.BackgroundTransparency = 1
				img.Image = image
				img.ScaleType = Enum.ScaleType.Fit
				img.ZIndex = 6
				img.Parent = holder
			else
				local g = Instance.new("TextLabel")
				g.Size = UDim2.fromScale(1, 1)
				g.BackgroundTransparency = 1
				g.Font = Enum.Font.GothamBold
				g.TextScaled = true
				g.TextColor3 = fb.WhitePieceColor
				g.TextStrokeColor3 = fb.WhitePieceStroke
				g.TextStrokeTransparency = 0.6
				g.Text = PIECE_GLYPHS[ptype] or ""
				g.ZIndex = 6
				g.Parent = holder
			end
		end
		return preview
	end

	-- Builds a board preview: a small 8x8 checkerboard.
	local function buildBoardPreview(parent, config)
		local preview = Instance.new("Frame")
		preview.Name = "Preview"
		preview.Size = UDim2.new(1, 0, 0, 120)
		preview.BackgroundColor3 = config.BorderColor
		preview.BorderSizePixel = 0
		preview.ZIndex = 4
		round(preview, 10)
		preview.Parent = parent
		local holder = Instance.new("Frame")
		holder.Name = "Grid"
		holder.AnchorPoint = Vector2.new(0.5, 0.5)
		holder.Position = UDim2.fromScale(0.5, 0.5)
		holder.Size = UDim2.fromOffset(96, 96)
		holder.BackgroundTransparency = 1
		holder.ZIndex = 5
		holder.Parent = preview
		for rank = 1, 8 do
			for file = 1, 8 do
				local isLight = (file + rank) % 2 == 1
				local cell = Instance.new("Frame")
				cell.Name = "_" .. file .. rank
				cell.Position = UDim2.fromOffset((file - 1) * 12, (8 - rank) * 12)
				cell.Size = UDim2.fromOffset(12, 12)
				cell.BorderSizePixel = 0
				cell.BackgroundColor3 = if isLight then config.LightSquare else config.DarkSquare
				cell.ZIndex = 6
				cell.Parent = holder
			end
		end
		return preview
	end

	local function priceText(config)
		if config.Price <= 0 then
			return "Free"
		elseif config.GamePassId then
			return "Game Pass"
		else
			return tostring(config.Price) .. " Tokens"
		end
	end

	-- Creates one shop card and registers it for refreshes.
	local function makeShopCard(parent, kind, name, config)
		local card = Instance.new("Frame")
		card.Name = "Card_" .. kind .. "_" .. name
		card.Size = UDim2.fromOffset(180, 262)
		card.BackgroundColor3 = palette.Panel
		card.BorderSizePixel = 0
		card.ZIndex = 4
		round(card, 12)
		stroke(card, palette.Accent, 1, 0.8)
		card.Parent = parent
		pad(card, 8)
		local l = vlist(card, 6)

		if kind == "Skin" then
			buildPiecePreview(card, config)
		else
			buildBoardPreview(card, config)
		end

		local nameLabel = Instance.new("TextLabel")
		nameLabel.Name = "Name"
		nameLabel.Size = UDim2.new(1, 0, 0, 20)
		nameLabel.BackgroundTransparency = 1
		nameLabel.Font = Enum.Font.GothamBold
		nameLabel.TextSize = 15
		nameLabel.TextColor3 = palette.Text
		nameLabel.Text = name
		nameLabel.ZIndex = 5
		nameLabel.Parent = card

		local priceLabel = Instance.new("TextLabel")
		priceLabel.Name = "Price"
		priceLabel.Size = UDim2.new(1, 0, 0, 16)
		priceLabel.BackgroundTransparency = 1
		priceLabel.Font = Enum.Font.GothamMedium
		priceLabel.TextSize = 13
		priceLabel.TextColor3 = palette.Accent
		priceLabel.Text = priceText(config)
		priceLabel.ZIndex = 5
		priceLabel.Parent = card

		local action = makeButton(card, "Action", "", 14, Enum.Font.GothamBold)
		action.Size = UDim2.new(1, 0, 0, 38)
		action.BackgroundColor3 = palette.Background
		action.TextColor3 = palette.Text
		action.ZIndex = 5
		round(action, 10)
		action.LayoutOrder = 10

		local entry = {
			kind = kind,
			name = name,
			config = config,
			button = action,
		}
		table.insert(shopCards, entry)

		action.Activated:Connect(function()
			local ownedSkins = splitList(player:GetAttribute("ChessOwnedSkins"))
			local ownedBoards = splitList(player:GetAttribute("ChessOwnedBoards"))
			local owned = kind == "Skin" and ownedSkins[name] or ownedBoards[name]
			if owned then
				if kind == "Skin" then
					setSkinEvent:FireServer(name)
				else
					setBoardEvent:FireServer(name)
				end
			elseif config.GamePassId then
				promptPurchaseEvent:FireServer(kind, name)
			else
				buyItemEvent:FireServer(kind, name)
			end
		end)
		return card
	end

	-- Refreshes every card's action button from the player's attributes.
	local function refreshShop()
		local tokens = player:GetAttribute("ChessTokens") or 0
		tokenLabel.Text = "\u{25C9} " .. tostring(tokens) .. " Chess Tokens"
		local ownedSkins = splitList(player:GetAttribute("ChessOwnedSkins"))
		local ownedBoards = splitList(player:GetAttribute("ChessOwnedBoards"))
		local equippedSkin = player:GetAttribute("ChessEquippedSkin")
		local equippedBoard = player:GetAttribute("ChessEquippedBoard")
		for _, entry in shopCards do
			local owned = entry.kind == "Skin" and ownedSkins[entry.name] or ownedBoards[entry.name]
			local equipped = entry.kind == "Skin"
				and equippedSkin == entry.name
				or equippedBoard == entry.name
			if equipped then
				entry.button.Text = "Equipped"
				entry.button.BackgroundColor3 = palette.Accent
				entry.button.TextColor3 = palette.Background
			elseif owned then
				entry.button.Text = "Equip"
				entry.button.BackgroundColor3 = palette.Background
				entry.button.TextColor3 = palette.Text
			elseif entry.config.GamePassId then
				entry.button.Text = "Buy Game Pass"
				entry.button.BackgroundColor3 = lockedColor
				entry.button.TextColor3 = palette.Background
			elseif entry.config.Price > 0 then
				entry.button.Text = "Buy \u{2022} " .. tostring(entry.config.Price)
				entry.button.BackgroundColor3 = palette.Background
				entry.button.TextColor3 = palette.Text
			else
				entry.button.Text = "Unlock"
				entry.button.BackgroundColor3 = palette.Background
				entry.button.TextColor3 = palette.Text
			end
		end
	end

	-- Build the sections from SkinConfig.Shop.
	makeSectionLabel(shopScroll, "Piece Sets")
	local skinRow = makeCardRow(shopScroll)
	for _, name in SkinConfig.Shop.PieceSkins do
		local config = SkinConfig.Skins[name]
		if config then
			makeShopCard(skinRow, "Skin", name, config)
		end
	end
	makeSectionLabel(shopScroll, "Boards")
	local boardRow = makeCardRow(shopScroll)
	for _, name in SkinConfig.Shop.Boards do
		local config = SkinConfig.Boards[name]
		if config then
			makeShopCard(boardRow, "Board", name, config)
		end
	end

	openShop = function()
		shopPage.Visible = true
		body.Visible = false
		refreshShop()
	end
	closeShop = function()
		shopPage.Visible = false
		body.Visible = true
	end

	-- Purchase replies: toast the result and refresh.
	buyItemEvent.OnClientEvent:Connect(function(ok, message)
		if type(message) == "string" then
			showToast(message)
		end
		refreshShop()
	end)

	-- Keep the shop in sync with server-side attribute updates.
	for _, attr in { "ChessTokens", "ChessOwnedSkins", "ChessOwnedBoards", "ChessEquippedSkin", "ChessEquippedBoard" } do
		player:GetAttributeChangedSignal(attr):Connect(function()
			if shopPage.Visible then
				refreshShop()
			end
		end)
	end
	refreshShop()
	local w = root.AbsoluteSize.X
	local wide = w >= 900
	boardArea.Visible = wide
	rightPanel.Visible = wide
	if wide then
		leftPanel.Position = UDim2.new(0, 16, 0, 12)
		leftPanel.Size = UDim2.new(0, LEFT_W, 1, -24)
	else
		leftPanel.AnchorPoint = Vector2.new(0.5, 0)
		leftPanel.Position = UDim2.new(0.5, 0, 0, 12)
		leftPanel.Size = UDim2.new(1, -24, 1, -24)
	end
	if wide then
		leftPanel.AnchorPoint = Vector2.new(0, 0)
	end
end
root:GetPropertyChangedSignal("AbsoluteSize"):Connect(applyLayout)

----------------------------------------------------------------
-- Left panel: New / Players tabs
----------------------------------------------------------------

local tabsRow = Instance.new("Frame")
tabsRow.Name = "Tabs"
tabsRow.BackgroundTransparency = 1
tabsRow.Size = UDim2.new(1, 0, 0, 40)
tabsRow.LayoutOrder = 1
tabsRow.Parent = left
hlist(tabsRow, 6)

local newTab = makeButton(tabsRow, "New", "+  New", 13, Enum.Font.GothamBold)
newTab.Size = UDim2.new(0.5, -3, 1, 0)
newTab.BackgroundColor3 = palette.Background
newTab.TextColor3 = palette.Text
newTab.LayoutOrder = 1
round(newTab, 20)

local playersTab = makeButton(tabsRow, "PlayersTab", "Players", 13, Enum.Font.GothamBold)
playersTab.Size = UDim2.new(0.5, -3, 1, 0)
playersTab.BackgroundTransparency = 1
playersTab.TextColor3 = palette.Accent
playersTab.LayoutOrder = 2
round(playersTab, 20)
playersTab.Activated:Connect(function()
	showToast("Players list is coming soon")
end)

----------------------------------------------------------------
-- Variant buttons (horizontal scroll row)
----------------------------------------------------------------

local variantSection = Instance.new("Frame")
variantSection.Name = "Variants"
variantSection.BackgroundTransparency = 1
variantSection.Size = UDim2.new(1, 0, 0, 0)
variantSection.AutomaticSize = Enum.AutomaticSize.Y
variantSection.LayoutOrder = 2
variantSection.Parent = left
vlist(variantSection, 6)

local variantHeader = makeLabel(variantSection, "Header", "VARIANT", 12, Enum.Font.GothamBold, palette.Accent)
variantHeader.TextXAlignment = Enum.TextXAlignment.Left
variantHeader.LayoutOrder = 1

local variantRow = Instance.new("ScrollingFrame")
variantRow.Name = "Row"
variantRow.BackgroundTransparency = 1
variantRow.BorderSizePixel = 0
variantRow.Size = UDim2.new(1, 0, 0, 38)
variantRow.ScrollBarThickness = 0
variantRow.ScrollingDirection = Enum.ScrollingDirection.X
variantRow.CanvasSize = UDim2.new()
variantRow.AutomaticCanvasSize = Enum.AutomaticSize.X
variantRow.LayoutOrder = 2
variantRow.Parent = variantSection
local variantList = hlist(variantRow, 6)
variantList.VerticalAlignment = Enum.VerticalAlignment.Center

local variantButtons = {}

local function refreshVariants()
	for _, entry in variantButtons do
		local data = entry.data
		local selected = data.Available and data.Key == selectedMode
		entry.button.BackgroundColor3 = if selected then palette.Accent else palette.Background
		entry.button.TextColor3 = if selected
			then palette.Background
			elseif data.Available then palette.Text
			else lockedColor
		entry.stroke.Enabled = not selected
	end
end

for order, data in VARIANTS do
	local b = makeButton(variantRow, "Variant_" .. data.Key, data.Title, 13, Enum.Font.GothamBold)
	b.Size = UDim2.fromOffset(0, 34)
	b.AutomaticSize = Enum.AutomaticSize.X
	b.LayoutOrder = order
	b.AutoButtonColor = data.Available
	round(b, 17)
	local p = pad(b, 0)
	p.PaddingLeft = UDim.new(0, 16)
	p.PaddingRight = UDim.new(0, 16)
	local s = stroke(b, palette.Accent, 1, 0.55)
	table.insert(variantButtons, { button = b, stroke = s, data = data })

	b.Activated:Connect(function()
		if data.Available then
			selectedMode = data.Key
			refreshVariants()
		else
			showToast(data.Title .. " is coming soon")
		end
	end)
end
refreshVariants()

----------------------------------------------------------------
-- Category tabs and time presets
----------------------------------------------------------------

local categoryRow = Instance.new("Frame")
categoryRow.Name = "Categories"
categoryRow.BackgroundColor3 = palette.Background
categoryRow.Size = UDim2.new(1, 0, 0, 46)
categoryRow.LayoutOrder = 3
round(categoryRow, 23)
categoryRow.Parent = left
pad(categoryRow, 4)
hlist(categoryRow, 4)

local presetRow = Instance.new("Frame")
presetRow.Name = "Presets"
presetRow.BackgroundTransparency = 1
presetRow.Size = UDim2.new(1, 0, 0, 56)
presetRow.LayoutOrder = 4
presetRow.Parent = left
hlist(presetRow, 8)

local categoryButtons = {}
local presetButtons = {}
local presetCount = #TimeControls.Categories

local ratingLabel -- forward declaration, built below
local updateMyCard -- forward declaration, defined below

local function currentCategory()
	for _, category in TimeControls.Categories do
		if category.Name == selectedCategory then
			return category
		end
	end
	return TimeControls.Categories[1]
end

local function updateRatingLabel()
	if ratingLabel then
		local rating = math.floor(player:GetAttribute("ChessRating_" .. selectedCategory) or 1200)
		ratingLabel.Text = "Your " .. selectedCategory .. " rating: " .. tostring(rating)
	end
end

local function refreshPresets()
	for _, b in presetButtons do
		b:Destroy()
	end
	presetButtons = {}
	local category = currentCategory()
	for presetIndex, preset in category.Presets do
		local btn = makeButton(presetRow, "Time_" .. presetIndex, preset.Label, 15, Enum.Font.GothamBold)
		btn.Size = UDim2.new(1 / #category.Presets, -6, 1, 0)
		btn.LayoutOrder = presetIndex
		local selected = presetIndex == selectedPresetIndex
		btn.BackgroundColor3 = if selected then palette.Accent else palette.Background
		btn.TextColor3 = if selected then palette.Background else palette.Text
		round(btn, 12)
		table.insert(presetButtons, btn)
		btn.Activated:Connect(function()
			selectedPresetIndex = presetIndex
			refreshPresets()
		end)
	end
end

local function refreshCategories()
	for name, b in categoryButtons do
		local selected = name == selectedCategory
		b.BackgroundTransparency = if selected then 0 else 1
		b.BackgroundColor3 = palette.Panel
		b.TextColor3 = if selected then palette.Accent else palette.Text
	end
	updateRatingLabel()
	if updateMyCard then
		updateMyCard()
	end
end

for order, category in TimeControls.Categories do
	local b = makeButton(categoryRow, "Cat_" .. category.Name, category.Name, 13, Enum.Font.GothamBold)
	b.Size = UDim2.new(1 / presetCount, -3, 1, 0)
	b.LayoutOrder = order
	round(b, 19)
	categoryButtons[category.Name] = b
	b.Activated:Connect(function()
		if selectedCategory ~= category.Name then
			selectedCategory = category.Name
			selectedPresetIndex = 1
			refreshCategories()
			refreshPresets()
		end
	end)
end

----------------------------------------------------------------
-- Ranked / Casual, Find a Match
----------------------------------------------------------------

local toggleHolder = Instance.new("Frame")
toggleHolder.Name = "RankedToggle"
toggleHolder.BackgroundColor3 = palette.Background
toggleHolder.Size = UDim2.new(1, 0, 0, 38)
toggleHolder.LayoutOrder = 5
round(toggleHolder, 19)
toggleHolder.Parent = left
pad(toggleHolder, 4)
hlist(toggleHolder, 4)

local rankedButton = makeButton(toggleHolder, "Ranked", "Ranked", 13, Enum.Font.GothamBold)
rankedButton.Size = UDim2.new(0.5, -2, 1, 0)
rankedButton.LayoutOrder = 1
round(rankedButton, 15)

local casualButton = makeButton(toggleHolder, "Casual", "Casual", 13, Enum.Font.GothamBold)
casualButton.Size = UDim2.new(0.5, -2, 1, 0)
casualButton.LayoutOrder = 2
round(casualButton, 15)

local function refreshRankedToggle()
	local active = if ranked then rankedButton else casualButton
	local inactive = if ranked then casualButton else rankedButton
	active.BackgroundColor3 = palette.Accent
	active.TextColor3 = palette.Background
	inactive.BackgroundColor3 = palette.Background
	inactive.TextColor3 = palette.Text
end
rankedButton.Activated:Connect(function()
	ranked = true
	refreshRankedToggle()
end)
casualButton.Activated:Connect(function()
	ranked = false
	refreshRankedToggle()
end)
refreshRankedToggle()

local playButton = makeButton(left, "Play", "Find a Match", 20, Enum.Font.GothamBold)
playButton.BackgroundColor3 = palette.Accent
playButton.TextColor3 = palette.Background
playButton.Size = UDim2.new(1, 0, 0, 58)
playButton.LayoutOrder = 6
round(playButton, 16)
local playGradient = Instance.new("UIGradient")
playGradient.Rotation = 90
playGradient.Color = ColorSequence.new(Color3.new(1, 1, 1), Color3.fromRGB(205, 205, 205))
playGradient.Parent = playButton

----------------------------------------------------------------
-- Level card, rating, Tasks / Bots / Friends, stats
----------------------------------------------------------------

local levelCard = Instance.new("Frame")
levelCard.Name = "LevelCard"
levelCard.BackgroundColor3 = palette.Background
levelCard.Size = UDim2.new(1, 0, 0, 84)
levelCard.LayoutOrder = 7
round(levelCard, 14)
stroke(levelCard, palette.Accent, 1, 0.75)
levelCard.Parent = left

local levelTitle = Instance.new("TextLabel")
levelTitle.BackgroundTransparency = 1
levelTitle.Position = UDim2.new(0, 14, 0, 12)
levelTitle.Size = UDim2.new(0.5, 0, 0, 18)
levelTitle.TextXAlignment = Enum.TextXAlignment.Left
levelTitle.Font = Enum.Font.GothamBold
levelTitle.TextSize = 14
levelTitle.TextColor3 = palette.Text
levelTitle.Parent = levelCard

local xpLabel = Instance.new("TextLabel")
xpLabel.BackgroundTransparency = 1
xpLabel.AnchorPoint = Vector2.new(1, 0)
xpLabel.Position = UDim2.new(1, -14, 0, 12)
xpLabel.Size = UDim2.new(0.5, 0, 0, 18)
xpLabel.TextXAlignment = Enum.TextXAlignment.Right
xpLabel.Font = Enum.Font.GothamMedium
xpLabel.TextSize = 12
xpLabel.TextColor3 = palette.Text
xpLabel.Parent = levelCard

local xpTrack = Instance.new("Frame")
xpTrack.Position = UDim2.new(0, 14, 0, 38)
xpTrack.Size = UDim2.new(1, -28, 0, 8)
xpTrack.BackgroundColor3 = palette.Panel
xpTrack.BorderSizePixel = 0
round(xpTrack, 4)
xpTrack.Parent = levelCard

local xpFill = Instance.new("Frame")
xpFill.Size = UDim2.fromScale(0, 1)
xpFill.BackgroundColor3 = palette.Accent
xpFill.BorderSizePixel = 0
round(xpFill, 4)
xpFill.Parent = xpTrack

local levelReward = Instance.new("TextLabel")
levelReward.BackgroundTransparency = 1
levelReward.Position = UDim2.new(0, 14, 0, 54)
levelReward.Size = UDim2.new(1, -28, 0, 18)
levelReward.TextXAlignment = Enum.TextXAlignment.Left
levelReward.Font = Enum.Font.GothamMedium
levelReward.TextSize = 12
levelReward.TextColor3 = palette.Text
levelReward.Parent = levelCard

local XP_PER_LEVEL = 50
local function updateLevel()
	local level = player:GetAttribute("ChessLevel") or 1
	local xp = player:GetAttribute("ChessXP") or 0
	levelTitle.Text = "Level " .. level
	xpLabel.Text = xp .. " / " .. XP_PER_LEVEL .. " XP"
	xpFill.Size = UDim2.fromScale(math.clamp(xp / XP_PER_LEVEL, 0, 1), 1)
	levelReward.Text = "Level " .. (level + 1) .. ": +1 token"
end
player:GetAttributeChangedSignal("ChessLevel"):Connect(updateLevel)
player:GetAttributeChangedSignal("ChessXP"):Connect(updateLevel)
updateLevel()

ratingLabel = Instance.new("TextLabel")
ratingLabel.Name = "Rating"
ratingLabel.BackgroundTransparency = 1
ratingLabel.Size = UDim2.new(1, 0, 0, 22)
ratingLabel.Font = Enum.Font.GothamMedium
ratingLabel.TextSize = 13
ratingLabel.TextColor3 = palette.Text
ratingLabel.LayoutOrder = 8
ratingLabel.Parent = left
for _, category in TimeControls.Categories do
	player:GetAttributeChangedSignal("ChessRating_" .. category.Name):Connect(updateRatingLabel)
end

-- Tasks / Bots / Friends tiles
local tilesRow = Instance.new("Frame")
tilesRow.Name = "Tiles"
tilesRow.BackgroundTransparency = 1
tilesRow.Size = UDim2.new(1, 0, 0, 92)
tilesRow.LayoutOrder = 9
tilesRow.Parent = left
hlist(tilesRow, 8)

local function makeTile(order, glyph, text)
	local tile = makeButton(tilesRow, text, "", 13, Enum.Font.GothamMedium)
	tile.Size = UDim2.new(1 / 3, -6, 1, 0)
	tile.LayoutOrder = order
	tile.BackgroundColor3 = palette.Background
	round(tile, 14)

	local icon = Instance.new("TextLabel")
	icon.BackgroundTransparency = 1
	icon.Position = UDim2.new(0, 0, 0, 12)
	icon.Size = UDim2.new(1, 0, 0, 34)
	icon.Font = Enum.Font.GothamBold
	icon.TextSize = 26
	icon.TextColor3 = palette.Accent
	icon.Text = glyph
	icon.Parent = tile

	local label = Instance.new("TextLabel")
	label.BackgroundTransparency = 1
	label.Position = UDim2.new(0, 0, 1, -34)
	label.Size = UDim2.new(1, 0, 0, 22)
	label.Font = Enum.Font.GothamBold
	label.TextSize = 13
	label.TextColor3 = palette.Text
	label.Text = text
	label.Parent = tile

	tile.Activated:Connect(function()
		showToast(text .. " are coming soon")
	end)
end
makeTile(1, "\u{2611}", "Tasks")
makeTile(2, "\u{2699}", "Bots")
makeTile(3, "\u{2603}", "Friends")

local statsLabel = Instance.new("TextLabel")
statsLabel.Name = "Stats"
statsLabel.BackgroundTransparency = 1
statsLabel.Size = UDim2.new(1, 0, 0, 24)
statsLabel.Font = Enum.Font.GothamMedium
statsLabel.TextSize = 12
statsLabel.TextColor3 = palette.Text
statsLabel.TextTransparency = 0.15
statsLabel.LayoutOrder = 10
statsLabel.Parent = left

local function updateStats()
	statsLabel.Text = "\u{25CF} " .. #Players:GetPlayers() .. " online"
end
Players.PlayerAdded:Connect(updateStats)
Players.PlayerRemoving:Connect(function()
	task.defer(updateStats)
end)
updateStats()

refreshCategories()
refreshPresets()

----------------------------------------------------------------
-- Board preview (center)
----------------------------------------------------------------

local boardHolder = Instance.new("Frame")
boardHolder.Name = "BoardHolder"
boardHolder.AnchorPoint = Vector2.new(0.5, 0.5)
boardHolder.Position = UDim2.fromScale(0.5, 0.5)
boardHolder.Size = UDim2.fromScale(1, 1)
boardHolder.BackgroundColor3 = palette.Panel
boardHolder.BorderSizePixel = 0
round(boardHolder, 16)
stroke(boardHolder, palette.Accent, 2, 0.4)
boardHolder.Parent = boardArea

local boardRatio = Instance.new("UIAspectRatioConstraint")
boardRatio.AspectRatio = 1
boardRatio.Parent = boardHolder

local boardInner = Instance.new("Frame")
boardInner.Name = "Squares"
boardInner.AnchorPoint = Vector2.new(0.5, 0.5)
boardInner.Position = UDim2.fromScale(0.5, 0.5)
boardInner.Size = UDim2.new(1, -12, 1, -12)
boardInner.BackgroundTransparency = 1
round(boardInner, 8)
boardInner.ClipsDescendants = true
boardInner.Parent = boardHolder

local grid = Instance.new("UIGridLayout")
grid.CellSize = UDim2.fromScale(1 / 8, 1 / 8)
grid.CellPadding = UDim2.new()
grid.SortOrder = Enum.SortOrder.LayoutOrder
grid.FillDirection = Enum.FillDirection.Horizontal
grid.Parent = boardInner

local BACK_RANK = { "\u{265C}", "\u{265E}", "\u{265D}", "\u{265B}", "\u{265A}", "\u{265D}", "\u{265E}", "\u{265C}" }
local BACK_TYPES = { "R", "N", "B", "Q", "K", "B", "N", "R" } -- a..h
local PAWN = "\u{265F}"
local WHITE_PIECE = Color3.fromRGB(250, 250, 250)
local BLACK_PIECE = Color3.fromRGB(28, 28, 32)

-- Same skin the match board uses (SkinConfig.ActiveSkin), so the preview matches
local equippedSkinName = player:GetAttribute("ChessEquippedSkin") or SkinConfig.ActiveSkin
local activeSkin = SkinConfig.Skins[equippedSkinName]
if not activeSkin then
	_, activeSkin = next(SkinConfig.Skins)
end
local skinSheet = activeSkin and activeSkin.SpriteSheet

local function skinImage(color: string, ptype: string): string?
	local set = activeSkin and activeSkin.Pieces and activeSkin.Pieces[if color == "w" then "White" else "Black"]
	local id = set and set[ptype]
	if id and id ~= "" then
		return id
	end
	return nil
end

local function addGlyphPiece(sq: Frame, glyph: string, color: Color3)
	local piece = Instance.new("TextLabel")
	piece.Name = "Glyph"
	piece.BackgroundTransparency = 1
	piece.Size = UDim2.fromScale(1, 1)
	piece.Font = Enum.Font.GothamBold
	piece.TextScaled = true
	piece.TextColor3 = color
	piece.TextStrokeColor3 = if color == WHITE_PIECE then Color3.new(0, 0, 0) else Color3.new(1, 1, 1)
	piece.TextStrokeTransparency = if color == WHITE_PIECE then 0.5 else 0.85
	piece.Text = glyph
	piece.Parent = sq
	local pp = Instance.new("UIPadding")
	pp.PaddingTop = UDim.new(0.08, 0)
	pp.PaddingBottom = UDim.new(0.08, 0)
	pp.Parent = piece
end

local function addImagePiece(sq: Frame, image: string, fallbackGlyph: string, fallbackColor: Color3, name: string)
	local piece = Instance.new("ImageLabel")
	piece.Name = "Piece_" .. name
	piece.BackgroundTransparency = 1
	piece.Size = UDim2.fromScale(1, 1)
	piece.ScaleType = Enum.ScaleType.Fit
	piece.Image = image
	if skinSheet and skinSheet.FrameCount > 1 then
		-- Preview shows the first frame of an animated sheet
		piece.ImageRectSize = Vector2.new(skinSheet.SheetSize.X / skinSheet.Columns, skinSheet.SheetSize.Y / skinSheet.Rows)
	end
	piece.Parent = sq
	-- If the image never loads, swap in the text glyph so the square isn't empty
	task.spawn(function()
		local t0 = os.clock()
		while piece.Parent and not piece.IsLoaded and os.clock() - t0 < 6 do
			task.wait(0.1)
		end
		if piece.Parent and not piece.IsLoaded then
			warn(("[Skin] Menu preview image not loaded: %s (%s)"):format(name, image))
			piece:Destroy()
			addGlyphPiece(sq, fallbackGlyph, fallbackColor)
		end
	end)
end

for row = 1, 8 do
	for col = 1, 8 do
		local sq = Instance.new("Frame")
		sq.Name = "Sq_" .. row .. "_" .. col
		sq.LayoutOrder = (row - 1) * 8 + col
		sq.BorderSizePixel = 0
		local isLight = (row + col) % 2 == 0
		local lightColor, darkColor = boardColors()
		sq.BackgroundColor3 = if isLight then lightColor else darkColor
		table.insert(menuSquares, { frame = sq, light = isLight })
		sq.Parent = boardInner

		local glyph, tint, pieceColor, pieceType
		if row == 1 then
			glyph, tint, pieceColor, pieceType = BACK_RANK[col], BLACK_PIECE, "b", BACK_TYPES[col]
		elseif row == 2 then
			glyph, tint, pieceColor, pieceType = PAWN, BLACK_PIECE, "b", "P"
		elseif row == 7 then
			glyph, tint, pieceColor, pieceType = PAWN, WHITE_PIECE, "w", "P"
		elseif row == 8 then
			glyph, tint, pieceColor, pieceType = BACK_RANK[col], WHITE_PIECE, "w", BACK_TYPES[col]
		end

		if glyph then
			local image = skinImage(pieceColor, pieceType)
			if image then
				addImagePiece(sq, image, glyph, tint, pieceColor .. pieceType)
			else
				addGlyphPiece(sq, glyph, tint)
			end
		end
	end
end

local function applyMenuBoardSkin()
	local lightColor, darkColor, borderColor = boardColors()
	boardHolder.BackgroundColor3 = borderColor
	for _, entry in menuSquares do
		entry.frame.BackgroundColor3 = if entry.light then lightColor else darkColor
	end
end
applyMenuBoardSkin()
player:GetAttributeChangedSignal("ChessEquippedBoard"):Connect(applyMenuBoardSkin)

----------------------------------------------------------------
-- Right panel: opponent (top) and you (bottom)
----------------------------------------------------------------

local function playerCard(anchorBottom)
	local card = Instance.new("Frame")
	card.BackgroundTransparency = 1
	card.AnchorPoint = Vector2.new(0, if anchorBottom then 1 else 0)
	card.Position = UDim2.new(0, 12, if anchorBottom then 1 else 0, if anchorBottom then -12 else 12)
	card.Size = UDim2.new(1, -24, 0, 56)
	card.Parent = rightPanel

	local img = Instance.new("ImageLabel")
	img.Name = "Avatar"
	img.Size = UDim2.fromOffset(52, 52)
	img.BackgroundColor3 = palette.Background
	img.Image = ""
	round(img, 10)
	img.Parent = card

	local name = Instance.new("TextLabel")
	name.Name = "Name"
	name.BackgroundTransparency = 1
	name.Position = UDim2.new(0, 62, 0, 4)
	name.Size = UDim2.new(1, -62, 0, 20)
	name.TextXAlignment = Enum.TextXAlignment.Left
	name.Font = Enum.Font.GothamBold
	name.TextSize = 14
	name.TextColor3 = palette.Text
	name.TextTruncate = Enum.TextTruncate.AtEnd
	name.Parent = card

	local sub = Instance.new("TextLabel")
	sub.Name = "Sub"
	sub.BackgroundTransparency = 1
	sub.Position = UDim2.new(0, 62, 0, 28)
	sub.Size = UDim2.new(1, -62, 0, 18)
	sub.TextXAlignment = Enum.TextXAlignment.Left
	sub.Font = Enum.Font.GothamMedium
	sub.TextSize = 12
	sub.TextColor3 = palette.Accent
	sub.Parent = card

	return card, img, name, sub
end

local _, _, oppName, oppSub = playerCard(false)
oppName.Text = "Opponent"
oppSub.Text = ""

local _, myAvatar, myName, mySub = playerCard(true)
myName.Text = player.DisplayName

updateMyCard = function()
	local rating = math.floor(player:GetAttribute("ChessRating_" .. selectedCategory) or 1200)
	myName.Text = player.DisplayName .. "  " .. rating
	mySub.Text = "Level " .. (player:GetAttribute("ChessLevel") or 1)
end
for _, category in TimeControls.Categories do
	player:GetAttributeChangedSignal("ChessRating_" .. category.Name):Connect(updateMyCard)
end
player:GetAttributeChangedSignal("ChessLevel"):Connect(updateMyCard)
updateMyCard()

task.spawn(function()
	local ok, content = pcall(
		Players.GetUserThumbnailAsync,
		Players,
		player.UserId,
		Enum.ThumbnailType.HeadShot,
		Enum.ThumbnailSize.Size100x100
	)
	if ok and content and content ~= "" then
		myAvatar.Image = content
	end
end)

----------------------------------------------------------------
-- Searching panel
----------------------------------------------------------------

local searchPanel = Instance.new("Frame")
searchPanel.Name = "Searching"
searchPanel.AnchorPoint = Vector2.new(0.5, 0.5)
searchPanel.Position = UDim2.fromScale(0.5, 0.5)
searchPanel.Size = UDim2.fromScale(0.8, 0.26)
searchPanel.BackgroundColor3 = palette.Panel
searchPanel.BorderSizePixel = 0
searchPanel.Visible = false
searchPanel.ZIndex = 20
round(searchPanel, 14)
stroke(searchPanel, palette.Accent, 2, 0.3)
searchPanel.Parent = root

local searchCap = Instance.new("UISizeConstraint")
searchCap.MaxSize = Vector2.new(420, 240)
searchCap.MinSize = Vector2.new(280, 180)
searchCap.Parent = searchPanel

local searchTitle = makeLabel(searchPanel, "Title", "Searching for a game", 20, Enum.Font.GothamBold, palette.Text)
searchTitle.Position = UDim2.new(0, 16, 0, 18)
searchTitle.Size = UDim2.new(1, -32, 0, 26)
searchTitle.ZIndex = 21

local searchInfo = makeLabel(searchPanel, "Info", "", 14, Enum.Font.GothamMedium, palette.Accent)
searchInfo.Position = UDim2.new(0, 16, 0, 48)
searchInfo.Size = UDim2.new(1, -32, 0, 20)
searchInfo.ZIndex = 21

local cancelButton = makeButton(searchPanel, "Cancel", "Cancel", 15)
cancelButton.AnchorPoint = Vector2.new(0.5, 1)
cancelButton.Position = UDim2.new(0.5, 0, 1, -16)
cancelButton.Size = UDim2.new(0.6, 0, 0, 44)
cancelButton.BackgroundColor3 = palette.Background
cancelButton.TextColor3 = palette.Accent
cancelButton.ZIndex = 21
round(cancelButton, 10)

cancelButton.Activated:Connect(function()
	cancelSearchEvent:FireServer()
end)

task.spawn(function()
	local dots = 0
	while true do
		task.wait(0.5)
		if searchPanel.Visible then
			dots = (dots % 3) + 1
			searchTitle.Text = "Searching for a game" .. string.rep(".", dots)
		end
	end
end)

----------------------------------------------------------------
-- Play button and server state
----------------------------------------------------------------

playButton.Activated:Connect(function()
	if searchPanel.Visible then
		return
	end
	findGameEvent:FireServer({
		mode = selectedMode,
		category = selectedCategory,
		presetIndex = selectedPresetIndex,
		ranked = ranked,
	})
end)

local function setSearching(info)
	searchPanel.Visible = true
	local parts = {}
	if info then
		if info.mode and info.mode ~= "Classic" then
			table.insert(parts, info.mode)
		end
		table.insert(parts, info.category .. " \u{2022} " .. (info.presetLabel or ""))
		table.insert(parts, if info.ranked then "Ranked" else "Casual")
		if info.mode == "Bughouse" and info.queued then
			table.insert(parts, string.format("%d/4 players", info.queued))
		end
	end
	searchInfo.Text = table.concat(parts, " \u{2022} ")
end

gameStateEvent.OnClientEvent:Connect(function(state)
	local phase = state and state.phase
	if phase == "waiting" then
		gui.Enabled = true
		setSearching(state.searching)
	elseif phase == "menu" then
		gui.Enabled = true
		searchPanel.Visible = false
	else
		-- A match is running; the board UI owns the screen.
		gui.Enabled = false
		searchPanel.Visible = false
	end
end)

applyLayout()