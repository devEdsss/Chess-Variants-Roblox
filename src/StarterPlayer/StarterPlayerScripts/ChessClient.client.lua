--[[
	ChessClient: the in-match screen (RoChess-style layout, menu theme).
	Location: StarterPlayer.StarterPlayerScripts.ChessClient (LocalScript)

	Layout
	  Top bar      : logo, title, nav tabs (same look as MainMenu)
	  Left panel   : Game / Players tabs, status, daily tasks, chat / flip /
	                 move-navigation buttons, Offer Draw + Resign
	  Center       : the board (coordinates drawn inside the squares)
	  Right column : Report + opponent clock, opponent card, move list,
	                 your card, your clock

	Narrow screens: the left panel moves into a footer under the right
	column (landscape) or under the board (portrait).

	The client never runs the rules engine. The server sends the full
	visible state (board, turn, last move, legal moves, status) through the
	GameState remote; this script renders it, collects input, and sends move
	requests through RequestMove. The move list is built on the client from
	the sequence of states it receives.

	Colours come from SkinConfig.Palette / SkinConfig.Board, so the match
	screen always matches the main menu.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local UserInputService = game:GetService("UserInputService")
local TweenService = game:GetService("TweenService")
local RunService = game:GetService("RunService")
local ContentProvider = game:GetService("ContentProvider")

local player = Players.LocalPlayer
local playerGui = player:WaitForChild("PlayerGui")

local chessFolder = ReplicatedStorage:WaitForChild("Chess")
local SkinConfig = require(chessFolder:WaitForChild("SkinConfig"))

local remotes = chessFolder:FindFirstChild("Remotes")
local requestMoveEvent = remotes and remotes:WaitForChild("RequestMove", 5)
local rematchEvent = remotes and remotes:FindFirstChild("Rematch")
local resignEvent = remotes and remotes:FindFirstChild("Resign")
local offerDrawEvent = remotes and remotes:FindFirstChild("OfferDraw")
local drawResponseEvent = remotes and remotes:FindFirstChild("DrawResponse")
local leaveMatchEvent = remotes and remotes:FindFirstChild("LeaveMatch")
local gameStateEvent = remotes and remotes:WaitForChild("GameState", 5)

-- Resolve the active skin (the player's equipped skin, falling
-- back to the configured default, then the first defined skin)
local function resolveSkin(preferredName)
	local name = preferredName or SkinConfig.ActiveSkin
	local s = SkinConfig.Skins[name]
	if not s then
		name, s = next(SkinConfig.Skins)
	end
	return name, s
end
local skinName, skin = resolveSkin(player:GetAttribute("ChessEquippedSkin"))
assert(skin, "SkinConfig defines no skins")

-- Per-side skins: my pieces use my equipped skin, the opponent's
-- pieces use the skin the server reports in the match state.
local mySkin = skin
local oppSkin = skin

local sheet = skin.SpriteSheet
local frameW = sheet and sheet.SheetSize.X / sheet.Columns or 0
local frameH = sheet and sheet.SheetSize.Y / sheet.Rows or 0

local palette = SkinConfig.Palette

-- Board skin: only the local player's equipped board is rendered
-- (board skins are never sent to opponents).
local boardSkin = SkinConfig.Boards[player:GetAttribute("ChessEquippedBoard")]
if not boardSkin then
	boardSkin = SkinConfig.Boards[SkinConfig.ActiveBoard] or select(2, next(SkinConfig.Boards))
end
-- Mutable config: highlight styles and border size come from the base
-- config; square / border colours come from the equipped board skin.
local boardCfg = {
	BorderSize = SkinConfig.Board.BorderSize,
	BorderColor = boardSkin.BorderColor,
	LightSquare = boardSkin.LightSquare,
	DarkSquare = boardSkin.DarkSquare,
	CoordinateColor = SkinConfig.Board.CoordinateColor,
	Highlights = SkinConfig.Board.Highlights,
}
local hl = boardCfg.Highlights
local lockedColor = palette.Locked or Color3.fromRGB(217, 180, 91)
local raised = palette.Panel:Lerp(Color3.new(1, 1, 1), 0.07)
local dangerColor = hl.Check.Color

local GLYPHS = {
	w = { K = "♔", Q = "♕", R = "♖", B = "♗", N = "♘", P = "♙" },
	b = { K = "♚", Q = "♛", R = "♜", B = "♝", N = "♞", P = "♟" },
}
local FILES = { "a", "b", "c", "d", "e", "f", "g", "h" }
local PROMOTION_TYPES = { "Q", "R", "B", "N" }
local PROMOTION_NAMES = { Q = "Queen", R = "Rook", B = "Bishop", N = "Knight" }

local NAV_TABS = {
	"Play", "Watch", "Tournament", "Shop", "Inventory", "Puzzles",
	"Learn", "Analysis", "Clubs", "Rankings", "Profile",
}

-- Static for now: wire Progress to real data when daily tasks exist.
local DAILY_TASKS = {
	{ Title = "Play 7 games", Progress = 0, Goal = 7, Reward = "+1" },
	{ Title = "Win 3 games", Progress = 0, Goal = 3, Reward = "+3" },
	{ Title = "Capture 100 pieces", Progress = 0, Goal = 100, Reward = "+2" },
}

-- Layout constants
local TOP_H = 56
local GAP = 16
local LEFT_W = 340
local RIGHT_W = 300
local POCKET_H = 44 -- Crazyhouse reserve row
local FULL_MIN_W = 1180
local MEDIUM_MIN_W = 640

-- Runtime state (everything below is driven by the server's state pushes)
local state = nil
local selected = nil -- { file, rank } of the currently selected piece
local perspective = "w" -- which side sits at the bottom of the screen
local squareSize = 60
local pieceLabels = {} -- [boardIndex] = piece label
local animatedPieces = {} -- sprite-sheet entries { label, phase }
local dragging = nil -- { file, rank, label }
local pendingPromotion = nil -- { from, to } while the picker is open
local selectedDrop = nil -- Crazyhouse: reserve piece type waiting to be placed
local history = {} -- { board, lastMove, san, status, turn } (index 1 = start)
local viewIndex = nil -- nil = live position, otherwise a history index
local layoutMode = "full" -- "full", "medium" or "portrait"
local clockSnapshot = nil -- { w, b, activeColor, running, playing, myColor, at }

-- Forward declarations (these reference each other)
local partnerPlace -- Bughouse partner board (defined below)
local partnerRender
local createPieceLabel
local createPieceLabel_glyph
local createDuckLabel
local onPointerDown
local layout
local renderPieces
local renderHighlights
local rebuildMoveList
local refreshMoveButtons
local applyBoardSkin

local function boardIndex(file, rank)
	return (rank - 1) * 8 + file
end

local function gridPos(file, rank)
	-- Column/row (0-7) on screen for a board square, honoring perspective
	if perspective == "w" then
		return file - 1, 8 - rank
	else
		return 8 - file, rank - 1
	end
end

local function squareFromPoint(x, y)
	-- Board square under a point relative to the board's top-left, or nil
	local border = boardCfg.BorderSize
	local inner = squareSize * 8
	if x < border or y < border or x > border + inner or y > border + inner then
		return nil
	end
	local col = math.floor((x - border) / squareSize)
	local row = math.floor((y - border) / squareSize)
	if perspective == "w" then
		return col + 1, 8 - row
	else
		return 8 - col, row + 1
	end
end

local function movesFrom(file, rank)
	local out = {}
	if not state or not state.legalMoves then
		return out
	end
	for _, m in state.legalMoves do
		if m.from.file == file and m.from.rank == rank then
			table.insert(out, m)
		end
	end
	return out
end

local function pieceLabelPos(file, rank)
	local col, row = gridPos(file, rank)
	local border = boardCfg.BorderSize
	return border + col * squareSize, border + row * squareSize
end

local function formatClock(seconds)
	seconds = math.max(0, math.floor(seconds))
	local minutes = math.floor(seconds / 60)
	local secs = seconds % 60
	if minutes >= 60 then
		local hours = math.floor(minutes / 60)
		minutes = minutes % 60
		return string.format("%d:%02d:%02d", hours, minutes, secs)
	end
	return string.format("%d:%02d", minutes, secs)
end

----------------------------------------------------------------
-- UI helpers
----------------------------------------------------------------

local function make(className, props, parent)
	local inst = Instance.new(className)
	for k, v in props do
		inst[k] = v
	end
	inst.Parent = parent
	return inst
end

local function round(parent, radius)
	return make("UICorner", { CornerRadius = UDim.new(0, radius) }, parent)
end

local function pad(parent, all)
	return make("UIPadding", {
		PaddingTop = UDim.new(0, all),
		PaddingBottom = UDim.new(0, all),
		PaddingLeft = UDim.new(0, all),
		PaddingRight = UDim.new(0, all),
	}, parent)
end

local function stroke(parent, color, thickness, transparency)
	return make("UIStroke", {
		Color = color,
		Thickness = thickness,
		Transparency = transparency or 0,
		ApplyStrokeMode = Enum.ApplyStrokeMode.Border,
	}, parent)
end

local function textLabel(parent, name, str, size, font, color, align)
	return make("TextLabel", {
		Name = name,
		BackgroundTransparency = 1,
		Text = str,
		TextSize = size,
		Font = font,
		TextColor3 = color,
		TextXAlignment = align or Enum.TextXAlignment.Left,
		TextTruncate = Enum.TextTruncate.AtEnd,
	}, parent)
end

local function textButton(parent, name, str, size, font, bg, fg)
	return make("TextButton", {
		Name = name,
		Text = str,
		TextSize = size,
		Font = font or Enum.Font.GothamMedium,
		BackgroundColor3 = bg,
		TextColor3 = fg,
		AutoButtonColor = true,
		BorderSizePixel = 0,
	}, parent)
end

local function panelStyle(frame)
	round(frame, 16)
	stroke(frame, palette.Accent, 1, 0.8)
end

----------------------------------------------------------------
-- Screen, toast, top bar
----------------------------------------------------------------

local gui = make("ScreenGui", {
	Name = "ChessUI",
	ResetOnSpawn = false,
	IgnoreGuiInset = true,
	ZIndexBehavior = Enum.ZIndexBehavior.Sibling,
	DisplayOrder = 10,
	Enabled = false, -- the main menu owns the screen until a match starts
}, playerGui)

local root = make("Frame", {
	Name = "Root",
	Size = UDim2.fromScale(1, 1),
	BackgroundColor3 = palette.Background,
	BorderSizePixel = 0,
}, gui)

local toast = make("TextLabel", {
	Name = "Toast",
	AnchorPoint = Vector2.new(0.5, 0),
	Position = UDim2.new(0.5, 0, 0, 66),
	Size = UDim2.fromOffset(300, 34),
	BackgroundColor3 = palette.Panel,
	Font = Enum.Font.GothamMedium,
	TextSize = 14,
	TextColor3 = palette.Text,
	Visible = false,
	ZIndex = 80,
}, root)
round(toast, 8)
stroke(toast, palette.Accent, 1, 0.5)

local toastThread = nil
local function showToast(str)
	toast.Text = str
	toast.Visible = true
	if toastThread then
		task.cancel(toastThread)
	end
	toastThread = task.delay(2, function()
		toast.Visible = false
	end)
end

local topBar = make("Frame", {
	Name = "TopBar",
	Size = UDim2.new(1, 0, 0, TOP_H),
	BackgroundColor3 = palette.Background,
	BorderSizePixel = 0,
	ZIndex = 2,
}, root)

local logo = make("TextLabel", {
	Name = "Logo",
	AnchorPoint = Vector2.new(0, 0.5),
	Position = UDim2.new(0, 14, 0.5, 0),
	Size = UDim2.fromOffset(38, 38),
	BackgroundColor3 = palette.Panel,
	Font = Enum.Font.GothamBold,
	TextSize = 24,
	TextColor3 = palette.Accent,
	Text = "\u{265E}",
}, topBar)
round(logo, 10)
stroke(logo, palette.Accent, 1.5, 0.4)

textLabel(topBar, "Title", "Chess Variant", 22, Enum.Font.GothamBlack, palette.Text).Position =
	UDim2.new(0, 60, 0.5, -15)
topBar.Title.Size = UDim2.fromOffset(170, 30)

local navPill = make("ScrollingFrame", {
	Name = "Nav",
	AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.new(0.5, 0, 0.5, 0),
	Size = UDim2.new(0, 720, 0, 40),
	BackgroundColor3 = palette.Panel,
	BorderSizePixel = 0,
	ScrollBarThickness = 0,
	ScrollingDirection = Enum.ScrollingDirection.X,
	AutomaticCanvasSize = Enum.AutomaticSize.X,
	CanvasSize = UDim2.new(),
}, topBar)
round(navPill, 12)
make("UISizeConstraint", { MaxSize = Vector2.new(720, 40) }, navPill)
make("UIPadding", { PaddingLeft = UDim.new(0, 6), PaddingRight = UDim.new(0, 6) }, navPill)
make("UIListLayout", {
	FillDirection = Enum.FillDirection.Horizontal,
	VerticalAlignment = Enum.VerticalAlignment.Center,
	Padding = UDim.new(0, 4),
	SortOrder = Enum.SortOrder.LayoutOrder,
}, navPill)

for order, name in NAV_TABS do
	local isPlay = name == "Play"
	local b = textButton(navPill, "Nav_" .. name, name, 13, Enum.Font.GothamMedium,
		palette.Background, if isPlay then palette.Text else palette.Accent)
	b.Size = UDim2.fromOffset(0, 30)
	b.AutomaticSize = Enum.AutomaticSize.X
	b.LayoutOrder = order
	b.BackgroundTransparency = if isPlay then 0 else 1
	round(b, 9)
	make("UIPadding", { PaddingLeft = UDim.new(0, 13), PaddingRight = UDim.new(0, 13) }, b)
	if not isPlay then
		b.Activated:Connect(function()
			showToast(name .. " is coming soon")
		end)
	end
end

----------------------------------------------------------------
-- Board
----------------------------------------------------------------

local board = make("Frame", {
	Name = "Board",
	BackgroundColor3 = boardCfg.BorderColor,
	BorderSizePixel = 0,
	AnchorPoint = Vector2.new(0.5, 0.5),
}, root)
round(board, 14)
stroke(board, palette.Accent, 1, 0.7)

-- 8x8 grid of square frames with highlight overlays
local squareByIndex = {} -- [boardIndex] = { file, rank, frame, overlays... }
for rank = 1, 8 do
	for file = 1, 8 do
		local isLight = (file + rank) % 2 == 1
		local sq = make("Frame", {
			Name = FILES[file] .. rank,
			BackgroundColor3 = if isLight then boardCfg.LightSquare else boardCfg.DarkSquare,
			BorderSizePixel = 0,
			ZIndex = 1,
		}, nil)

		local lastTint = make("Frame", {
			Name = "LastMoveTint",
			Size = UDim2.fromScale(1, 1),
			BackgroundColor3 = hl.LastMove.Color,
			BackgroundTransparency = hl.LastMove.Transparency,
			BorderSizePixel = 0,
			Visible = false,
		}, sq)

		local fogTint = make("Frame", {
			Name = "Fog",
			Size = UDim2.fromScale(1, 1),
			BackgroundColor3 = Color3.fromRGB(12, 12, 18),
			BackgroundTransparency = 0.25,
			BorderSizePixel = 0,
			Visible = false,
		}, sq)

		local checkTint = make("Frame", {
			Name = "CheckTint",
			Size = UDim2.fromScale(1, 1),
			BackgroundColor3 = hl.Check.Color,
			BackgroundTransparency = hl.Check.Transparency,
			BorderSizePixel = 0,
			Visible = false,
		}, sq)

		local moveDot = make("Frame", {
			Name = "MoveDot",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromScale(0.32, 0.32),
			BackgroundColor3 = hl.LegalMove.Color,
			BackgroundTransparency = hl.LegalMove.Transparency,
			BorderSizePixel = 0,
			Visible = false,
		}, sq)
		make("UICorner", { CornerRadius = UDim.new(1, 0) }, moveDot)

		local captureRing = make("Frame", {
			Name = "CaptureRing",
			AnchorPoint = Vector2.new(0.5, 0.5),
			Position = UDim2.fromScale(0.5, 0.5),
			Size = UDim2.fromScale(0.92, 0.92),
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			Visible = false,
		}, sq)
		make("UICorner", { CornerRadius = UDim.new(1, 0) }, captureRing)
		make("UIStroke", {
			Color = hl.Capture.Color,
			Transparency = hl.Capture.Transparency,
			Thickness = hl.Capture.Thickness,
		}, captureRing)

		local selStroke = make("UIStroke", {
			Name = "SelectedStroke",
			Color = hl.Selected.Color,
			Thickness = hl.Selected.Thickness,
			Enabled = false,
		}, sq)

		squareByIndex[boardIndex(file, rank)] = {
			file = file,
			rank = rank,
			frame = sq,
			lastTint = lastTint,
			checkTint = checkTint,
			fogTint = fogTint,
			moveDot = moveDot,
			captureRing = captureRing,
			selStroke = selStroke,
		}
		sq.Parent = board
	end
end

-- Coordinates drawn inside the edge squares (rank top-left, file bottom-right)
local fileLabels = {}
local rankLabels = {}
for i = 1, 8 do
	table.insert(fileLabels, make("TextLabel", {
		Name = "File" .. i,
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(1, 1),
		Font = Enum.Font.GothamBold,
		TextXAlignment = Enum.TextXAlignment.Right,
		TextYAlignment = Enum.TextYAlignment.Bottom,
		TextColor3 = boardCfg.CoordinateColor,
		ZIndex = 3,
	}, board))
	table.insert(rankLabels, make("TextLabel", {
		Name = "Rank" .. i,
		BackgroundTransparency = 1,
		AnchorPoint = Vector2.new(0, 0),
		Font = Enum.Font.GothamBold,
		TextXAlignment = Enum.TextXAlignment.Left,
		TextYAlignment = Enum.TextYAlignment.Top,
		TextColor3 = boardCfg.CoordinateColor,
		ZIndex = 3,
	}, board))
end

-- Crazyhouse reserves: one row above and one below the board
local pocketUI = { types = { "P", "N", "B", "R", "Q" } }
for _, key in { "top", "bottom" } do
	local row = make("Frame", {
		Name = "Pocket_" .. key,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Visible = false,
		ZIndex = 2,
	}, root)
	make("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 6),
	}, row)
	pocketUI[key] = row
end

-- Bughouse: a small read-only view of the PARTNER's board, with its clocks
-- and reserves. Seen from the partner's side (partner at the bottom).
local partnerUI = { squares = {}, view = nil, at = 0 }
do
	local frame = make("Frame", {
		Name = "PartnerBoard",
		BackgroundColor3 = palette.Panel,
		BorderSizePixel = 0,
		Visible = false,
		ZIndex = 12,
	}, root)
	round(frame, 10)
	stroke(frame, palette.Accent, 2, 0.3)
	partnerUI.frame = frame
	partnerUI.title = textLabel(frame, "Title", "Partner board", 12, Enum.Font.GothamBold, palette.Text, Enum.TextXAlignment.Left)
	partnerUI.topLine = textLabel(frame, "Top", "", 12, Enum.Font.RobotoMono, palette.Text, Enum.TextXAlignment.Left)
	partnerUI.bottomLine = textLabel(frame, "Bottom", "", 12, Enum.Font.RobotoMono, palette.Text, Enum.TextXAlignment.Left)
	partnerUI.grid = make("Frame", { Name = "Grid", BackgroundTransparency = 1, BorderSizePixel = 0, ZIndex = 13 }, frame)
	for i = 1, 64 do
		local cell = make("TextLabel", {
			Name = "Sq" .. i,
			BackgroundColor3 = Color3.fromRGB(236, 240, 228),
			BorderSizePixel = 0,
			Text = "",
			TextScaled = true,
			Font = Enum.Font.GothamBold,
			ZIndex = 14,
		}, partnerUI.grid)
		partnerUI.squares[i] = cell
	end
end

-- Dice Chess: the roll sits above or below the board, on the side of
-- whoever rolled it
local diceUI = {
	faces = { P = 1, N = 2, B = 3, R = 4, Q = 5, K = 6 },
	names = { P = "Pawn", N = "Knight", B = "Bishop", R = "Rook", Q = "Queen", K = "King" },
}
for _, key in { "top", "bottom" } do
	local row = make("Frame", {
		Name = "Dice_" .. key,
		BackgroundTransparency = 1,
		BorderSizePixel = 0,
		Visible = false,
		ZIndex = 2,
	}, root)
	make("UIListLayout", {
		FillDirection = Enum.FillDirection.Horizontal,
		HorizontalAlignment = Enum.HorizontalAlignment.Center,
		SortOrder = Enum.SortOrder.LayoutOrder,
		Padding = UDim.new(0, 6),
	}, row)
	diceUI[key] = row
end

-- Result banner shown over the board when a game has ended
local banner = make("Frame", {
	Name = "ResultBanner",
	AnchorPoint = Vector2.new(0.5, 0.5),
	Size = UDim2.fromOffset(300, 56),
	BackgroundColor3 = palette.Panel,
	BorderSizePixel = 0,
	Visible = false,
	ZIndex = 30,
}, root)
round(banner, 14)
stroke(banner, palette.Accent, 2, 0.2)
local bannerLabel = textLabel(banner, "Text", "", 18, Enum.Font.GothamBold, palette.Text, Enum.TextXAlignment.Center)
bannerLabel.Size = UDim2.new(1, -20, 1, 0)
bannerLabel.Position = UDim2.fromOffset(10, 0)
bannerLabel.ZIndex = 31

----------------------------------------------------------------
-- Clock boxes and player cards
----------------------------------------------------------------

local function buildClockBox(parent, name, textSize)
	local frame = make("Frame", {
		Name = name,
		BackgroundColor3 = palette.Panel,
		BorderSizePixel = 0,
	}, parent)
	round(frame, 12)
	local s = stroke(frame, palette.Accent, 2, 0)
	s.Enabled = false
	local label = textLabel(frame, "Time", "--:--", textSize or 26, Enum.Font.RobotoMono, palette.Text, Enum.TextXAlignment.Right)
	label.Size = UDim2.new(1, -16, 1, 0)
	label.Position = UDim2.fromOffset(0, 0)
	return { frame = frame, label = label, stroke = s }
end

local function buildPlayerCard(parent, name, withClock, avatarSize)
	local av = avatarSize or 44
	local card = make("Frame", { Name = name, BackgroundTransparency = 1, BorderSizePixel = 0 }, parent)
	local avatar = make("ImageLabel", {
		Name = "Avatar",
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 10, 0.5, 0),
		Size = UDim2.fromOffset(av, av),
		BackgroundColor3 = palette.Background,
		BorderSizePixel = 0,
		Image = "",
	}, card)
	round(avatar, av / 2)

	local rightPad = if withClock then 112 else 12
	local textX = av + 20
	local nameLabel = textLabel(card, "Name", "", 16, Enum.Font.GothamBold, palette.Text)
	nameLabel.Position = UDim2.new(0, textX, 0.5, -20)
	nameLabel.Size = UDim2.new(1, -(textX + rightPad + 72), 0, 20)

	local subLabel = textLabel(card, "Sub", "", 13, Enum.Font.GothamMedium, palette.Accent)
	subLabel.Position = UDim2.new(0, textX, 0.5, 1)
	subLabel.Size = UDim2.new(1, -(textX + rightPad), 0, 18)

	local turnTag = textLabel(card, "TurnTag", "to move", 12, Enum.Font.GothamBold, lockedColor, Enum.TextXAlignment.Right)
	turnTag.AnchorPoint = Vector2.new(1, 0)
	turnTag.Position = UDim2.new(1, -rightPad, 0.5, -19)
	turnTag.Size = UDim2.fromOffset(70, 18)
	turnTag.Visible = false

	local view = {
		frame = card,
		avatar = avatar,
		name = nameLabel,
		sub = subLabel,
		turnTag = turnTag,
		avatarUserId = nil,
	}
	if withClock then
		local clock = buildClockBox(card, "Clock", 20)
		clock.frame.AnchorPoint = Vector2.new(1, 0.5)
		clock.frame.Position = UDim2.new(1, -8, 0.5, 0)
		clock.frame.Size = UDim2.fromOffset(96, 36)
		clock.frame.BackgroundColor3 = palette.Background
		view.clock = clock
	end
	return view
end

----------------------------------------------------------------
-- Right column: report + clocks, players and move list
----------------------------------------------------------------

local rightPanel = make("Frame", { Name = "RightPanel", BackgroundTransparency = 1, BorderSizePixel = 0 }, root)

local topRow = make("Frame", {
	Name = "TopRow",
	BackgroundTransparency = 1,
	Position = UDim2.fromOffset(0, 0),
	Size = UDim2.new(1, 0, 0, 48),
}, rightPanel)

local reportButton = textButton(topRow, "Report", "Report", 14, Enum.Font.GothamBold, palette.Panel, palette.Text)
reportButton.Size = UDim2.new(0, 112, 1, 0)
round(reportButton, 12)
reportButton.Activated:Connect(function()
	showToast("Reporting is coming soon")
end)

local oppClockBox = buildClockBox(topRow, "OppClock", 26)
oppClockBox.frame.Position = UDim2.fromOffset(120, 0)
oppClockBox.frame.Size = UDim2.new(1, -120, 1, 0)

local cardsPanel = make("Frame", {
	Name = "Players",
	BackgroundColor3 = palette.Panel,
	BorderSizePixel = 0,
}, rightPanel)
panelStyle(cardsPanel)

local oppCardPanel = buildPlayerCard(cardsPanel, "OppCard", false, 44)
oppCardPanel.frame.Position = UDim2.fromOffset(0, 0)
oppCardPanel.frame.Size = UDim2.new(1, 0, 0, 68)

local meCardPanel = buildPlayerCard(cardsPanel, "MeCard", false, 44)
meCardPanel.frame.AnchorPoint = Vector2.new(0, 1)
meCardPanel.frame.Position = UDim2.new(0, 0, 1, 0)
meCardPanel.frame.Size = UDim2.new(1, 0, 0, 68)

make("Frame", {
	Name = "DividerTop",
	BackgroundColor3 = palette.Background,
	BorderSizePixel = 0,
	Position = UDim2.new(0, 12, 0, 68),
	Size = UDim2.new(1, -24, 0, 1),
}, cardsPanel)
make("Frame", {
	Name = "DividerBottom",
	BackgroundColor3 = palette.Background,
	BorderSizePixel = 0,
	AnchorPoint = Vector2.new(0, 1),
	Position = UDim2.new(0, 12, 1, -68),
	Size = UDim2.new(1, -24, 0, 1),
}, cardsPanel)

local moveScroll = make("ScrollingFrame", {
	Name = "Moves",
	BackgroundTransparency = 1,
	BorderSizePixel = 0,
	Position = UDim2.fromOffset(0, 70),
	Size = UDim2.new(1, 0, 1, -140),
	ScrollBarThickness = 3,
	ScrollingDirection = Enum.ScrollingDirection.Y,
	CanvasSize = UDim2.new(),
	AutomaticCanvasSize = Enum.AutomaticSize.Y,
}, cardsPanel)
make("UIListLayout", {
	FillDirection = Enum.FillDirection.Vertical,
	Padding = UDim.new(0, 2),
	SortOrder = Enum.SortOrder.LayoutOrder,
}, moveScroll)
make("UIPadding", { PaddingTop = UDim.new(0, 6), PaddingBottom = UDim.new(0, 6) }, moveScroll)

local emptyMoves = textLabel(cardsPanel, "EmptyMoves", "Moves will appear here", 13, Enum.Font.GothamMedium,
	lockedColor, Enum.TextXAlignment.Center)
emptyMoves.AnchorPoint = Vector2.new(0.5, 0.5)
emptyMoves.Position = UDim2.new(0.5, 0, 0.5, 0)
emptyMoves.Size = UDim2.new(1, -24, 0, 20)

local meClockBox = buildClockBox(rightPanel, "MeClock", 26)

----------------------------------------------------------------
-- Player strips (portrait layout only)
----------------------------------------------------------------

local function buildStrip(name)
	local strip = make("Frame", {
		Name = name,
		BackgroundColor3 = palette.Panel,
		BorderSizePixel = 0,
		Visible = false,
	}, root)
	round(strip, 12)
	stroke(strip, palette.Accent, 1, 0.8)
	local card = buildPlayerCard(strip, "Card", true, 36)
	card.frame.Size = UDim2.fromScale(1, 1)
	return strip, card
end

local oppStrip, oppStripCard = buildStrip("OppStrip")
local meStrip, meStripCard = buildStrip("MeStrip")

local oppCards = { oppCardPanel, oppStripCard }
local meCards = { meCardPanel, meStripCard }
local oppClockViews = { oppClockBox, oppStripCard.clock }
local meClockViews = { meClockBox, meStripCard.clock }

----------------------------------------------------------------
-- Left panel: tabs, status, daily tasks, controls, actions
----------------------------------------------------------------

local leftPanel = make("Frame", {
	Name = "LeftPanel",
	BackgroundColor3 = palette.Panel,
	BorderSizePixel = 0,
}, root)
panelStyle(leftPanel)

local tabsRow = make("Frame", {
	Name = "Tabs",
	BackgroundColor3 = palette.Background,
	BorderSizePixel = 0,
	Position = UDim2.fromOffset(10, 10),
	Size = UDim2.new(1, -20, 0, 44),
}, leftPanel)
round(tabsRow, 12)
pad(tabsRow, 4)

local function makeTab(name, str, xScale, xOff)
	local b = textButton(tabsRow, name, str, 14, Enum.Font.GothamBold, palette.Panel, palette.Accent)
	b.Size = UDim2.new(0.5, -2, 1, 0)
	b.Position = UDim2.new(xScale, xOff, 0, 0)
	round(b, 9)
	return b
end
local gameTabButton = makeTab("GameTab", "Game", 0, 0)
local playersTabButton = makeTab("PlayersTab", "Players", 0.5, 2)

-- Status + info (reparented depending on layout)
local infoBlock = make("Frame", { Name = "Info", BackgroundTransparency = 1, BorderSizePixel = 0 }, leftPanel)
local statusLabel = textLabel(infoBlock, "Status", "Waiting for the server…", 17, Enum.Font.GothamBold, palette.Text)
statusLabel.Size = UDim2.new(1, 0, 0, 22)
local infoLabel = textLabel(infoBlock, "InfoLine", "", 13, Enum.Font.GothamMedium, palette.Accent)
infoLabel.Position = UDim2.fromOffset(0, 22)
infoLabel.Size = UDim2.new(1, 0, 0, 18)

-- Game tab: daily tasks
local gameTab = make("Frame", {
	Name = "GameTabContent",
	BackgroundTransparency = 1,
	Position = UDim2.fromOffset(10, 114),
	Size = UDim2.new(1, -20, 1, -228),
}, leftPanel)
make("UIListLayout", {
	FillDirection = Enum.FillDirection.Vertical,
	Padding = UDim.new(0, 8),
	SortOrder = Enum.SortOrder.LayoutOrder,
}, gameTab)

local tasksHeader = make("Frame", {
	Name = "TasksHeader",
	BackgroundTransparency = 1,
	Size = UDim2.new(1, 0, 0, 24),
	LayoutOrder = 1,
}, gameTab)
textLabel(tasksHeader, "Title", "Daily Tasks", 16, Enum.Font.GothamBold, palette.Text).Size = UDim2.new(0.6, 0, 1, 0)
local soonTag = textLabel(tasksHeader, "Soon", "Coming soon", 12, Enum.Font.GothamMedium, lockedColor, Enum.TextXAlignment.Right)
soonTag.AnchorPoint = Vector2.new(1, 0)
soonTag.Position = UDim2.new(1, 0, 0, 0)
soonTag.Size = UDim2.new(0.4, 0, 1, 0)

for order, task_ in DAILY_TASKS do
	local card = make("Frame", {
		Name = "Task" .. order,
		BackgroundColor3 = raised,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, 62),
		LayoutOrder = order + 1,
	}, gameTab)
	round(card, 12)
	textLabel(card, "Title", task_.Title, 14, Enum.Font.GothamBold, palette.Text).Position = UDim2.fromOffset(14, 9)
	card.Title.Size = UDim2.new(0.6, 0, 0, 18)
	local progress = textLabel(card, "Progress", string.format("%d / %d   %s", task_.Progress, task_.Goal, task_.Reward),
		13, Enum.Font.GothamMedium, palette.Accent, Enum.TextXAlignment.Right)
	progress.AnchorPoint = Vector2.new(1, 0)
	progress.Position = UDim2.new(1, -14, 0, 9)
	progress.Size = UDim2.new(0.4, 0, 0, 18)
	local track = make("Frame", {
		Name = "Track",
		BackgroundColor3 = palette.Background,
		BorderSizePixel = 0,
		AnchorPoint = Vector2.new(0, 1),
		Position = UDim2.new(0, 14, 1, -14),
		Size = UDim2.new(1, -28, 0, 6),
	}, card)
	round(track, 3)
	local fill = make("Frame", {
		Name = "Fill",
		BackgroundColor3 = palette.Accent,
		BorderSizePixel = 0,
		Size = UDim2.fromScale(math.clamp(task_.Progress / task_.Goal, 0, 1), 1),
	}, track)
	round(fill, 3)
end

-- Players tab: White / Black rows
local playersTab = make("Frame", {
	Name = "PlayersTabContent",
	BackgroundTransparency = 1,
	Position = UDim2.fromOffset(10, 114),
	Size = UDim2.new(1, -20, 1, -228),
	Visible = false,
}, leftPanel)
make("UIListLayout", {
	FillDirection = Enum.FillDirection.Vertical,
	Padding = UDim.new(0, 8),
	SortOrder = Enum.SortOrder.LayoutOrder,
}, playersTab)

local playerRows = {}
for order, color in { "w", "b" } do
	local row = make("Frame", {
		Name = "Row_" .. color,
		BackgroundColor3 = raised,
		BorderSizePixel = 0,
		Size = UDim2.new(1, 0, 0, 56),
		LayoutOrder = order,
	}, playersTab)
	round(row, 12)
	local chip = make("Frame", {
		Name = "Chip",
		AnchorPoint = Vector2.new(0, 0.5),
		Position = UDim2.new(0, 14, 0.5, 0),
		Size = UDim2.fromOffset(18, 18),
		BackgroundColor3 = if color == "w" then Color3.fromRGB(245, 245, 245) else Color3.fromRGB(25, 25, 25),
		BorderSizePixel = 0,
	}, row)
	round(chip, 5)
	stroke(chip, palette.Accent, 1, 0.3)
	local nameL = textLabel(row, "Name", "", 15, Enum.Font.GothamBold, palette.Text)
	nameL.Position = UDim2.new(0, 44, 0.5, -10)
	nameL.Size = UDim2.new(1, -140, 0, 20)
	local ratingL = textLabel(row, "Rating", "", 14, Enum.Font.GothamMedium, lockedColor, Enum.TextXAlignment.Right)
	ratingL.AnchorPoint = Vector2.new(1, 0.5)
	ratingL.Position = UDim2.new(1, -14, 0.5, 0)
	ratingL.Size = UDim2.fromOffset(80, 20)
	playerRows[color] = { name = nameL, rating = ratingL }
end

local function setTab(name)
	local isGame = name == "Game"
	gameTab.Visible = isGame
	playersTab.Visible = not isGame
	gameTabButton.BackgroundTransparency = if isGame then 0 else 1
	gameTabButton.TextColor3 = if isGame then palette.Text else palette.Accent
	playersTabButton.BackgroundTransparency = if isGame then 1 else 0
	playersTabButton.TextColor3 = if isGame then palette.Accent else palette.Text
end
gameTabButton.Activated:Connect(function()
	setTab("Game")
end)
playersTabButton.Activated:Connect(function()
	setTab("Players")
end)
setTab("Game")

-- Controls row: chat, flip, first / previous / next / last position
local controlsRow = make("Frame", { Name = "Controls", BackgroundTransparency = 1, BorderSizePixel = 0 }, leftPanel)
make("UIListLayout", {
	FillDirection = Enum.FillDirection.Horizontal,
	Padding = UDim.new(0, 6),
	SortOrder = Enum.SortOrder.LayoutOrder,
}, controlsRow)

local function makeControl(name, str, order)
	local b = textButton(controlsRow, name, str, 14, Enum.Font.GothamBold, raised, palette.Text)
	b.Size = UDim2.new(1 / 6, -5, 1, 0)
	b.LayoutOrder = order
	round(b, 10)
	return b
end
local chatButton = makeControl("Chat", "Chat", 1)
local flipButton = makeControl("Flip", "Flip", 2)
local firstButton = makeControl("First", "|<", 3)
local prevButton = makeControl("Prev", "<", 4)
local nextButton = makeControl("Next", ">", 5)
local lastButton = makeControl("Last", ">|", 6)

-- Action row: Offer Draw + Resign while playing, Rematch + Menu when ended
local actionRow = make("Frame", { Name = "Actions", BackgroundTransparency = 1, BorderSizePixel = 0 }, leftPanel)
make("UIListLayout", {
	FillDirection = Enum.FillDirection.Horizontal,
	Padding = UDim.new(0, 8),
	SortOrder = Enum.SortOrder.LayoutOrder,
}, actionRow)

local function makeAction(name, str, order, bg, fg)
	local b = textButton(actionRow, name, str, 15, Enum.Font.GothamBold, bg, fg)
	b.Size = UDim2.new(0.5, -4, 1, 0)
	b.LayoutOrder = order
	b.Visible = false
	round(b, 12)
	return b
end
local drawButton = makeAction("Draw", "Offer Draw", 1, palette.Background, palette.Accent)
local resignButton = makeAction("Resign", "Resign", 2, raised, palette.Text)
local newGameButton = makeAction("NewGame", "Rematch", 3, palette.Accent, palette.Background)
local menuButton = makeAction("Menu", "Menu", 4, raised, palette.Text)

-- Footer used when the left panel is hidden
local footer = make("Frame", { Name = "Footer", BackgroundTransparency = 1, BorderSizePixel = 0, Visible = false }, root)

chatButton.Activated:Connect(function()
	showToast("Chat is coming soon")
end)

----------------------------------------------------------------
-- Promotion picker modal
----------------------------------------------------------------

local promoOverlay = make("Frame", {
	Name = "PromotionOverlay",
	Size = UDim2.fromScale(1, 1),
	BackgroundColor3 = Color3.new(0, 0, 0),
	BackgroundTransparency = 0.45,
	BorderSizePixel = 0,
	ZIndex = 50,
	Active = true, -- sinks input while open
	Visible = false,
}, root)

local promoPanel = make("Frame", {
	Name = "PromotionPanel",
	AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.fromScale(0.5, 0.5),
	Size = UDim2.fromScale(0.75, 0.32),
	BackgroundColor3 = palette.Panel,
	BorderSizePixel = 0,
}, promoOverlay)
round(promoPanel, 14)
stroke(promoPanel, palette.Accent, 1, 0.5)
make("UISizeConstraint", { MaxSize = Vector2.new(460, 230), MinSize = Vector2.new(260, 170) }, promoPanel)

local promoTitle = textLabel(promoPanel, "Title", "Choose a promotion", 18, Enum.Font.GothamBold, palette.Text)
promoTitle.Position = UDim2.new(0, 12, 0, 8)
promoTitle.Size = UDim2.new(1, -24, 0, 24)

local promoButtonsHolder = make("Frame", {
	Name = "Buttons",
	BackgroundTransparency = 1,
	Position = UDim2.new(0, 12, 0, 40),
	Size = UDim2.new(1, -24, 1, -52),
}, promoPanel)
make("UIListLayout", {
	FillDirection = Enum.FillDirection.Horizontal,
	HorizontalAlignment = Enum.HorizontalAlignment.Center,
	VerticalAlignment = Enum.VerticalAlignment.Center,
	Padding = UDim.new(0, 10),
	SortOrder = Enum.SortOrder.LayoutOrder,
}, promoButtonsHolder)

local promoButtons = {}

----------------------------------------------------------------
-- Draw offer modal
----------------------------------------------------------------

local drawOverlay = make("Frame", {
	Name = "DrawOverlay",
	Size = UDim2.fromScale(1, 1),
	BackgroundColor3 = Color3.new(0, 0, 0),
	BackgroundTransparency = 0.45,
	BorderSizePixel = 0,
	ZIndex = 60,
	Active = true, -- sinks input while open
	Visible = false,
}, root)

local drawPanel = make("Frame", {
	Name = "DrawPanel",
	AnchorPoint = Vector2.new(0.5, 0.5),
	Position = UDim2.fromScale(0.5, 0.5),
	Size = UDim2.fromScale(0.7, 0.24),
	BackgroundColor3 = palette.Panel,
	BorderSizePixel = 0,
}, drawOverlay)
round(drawPanel, 14)
stroke(drawPanel, palette.Accent, 1, 0.5)
make("UISizeConstraint", { MaxSize = Vector2.new(420, 200), MinSize = Vector2.new(280, 150) }, drawPanel)

local drawTitle = textLabel(drawPanel, "Title", "Draw offer", 18, Enum.Font.GothamBold, palette.Text)
drawTitle.Position = UDim2.new(0, 12, 0, 10)
drawTitle.Size = UDim2.new(1, -24, 0, 24)
local drawMessage = textLabel(drawPanel, "Message", "Your opponent offers a draw.", 14, Enum.Font.Gotham, palette.Accent)
drawMessage.Position = UDim2.new(0, 12, 0, 38)
drawMessage.Size = UDim2.new(1, -24, 0, 20)

local drawButtonsHolder = make("Frame", {
	Name = "Buttons",
	BackgroundTransparency = 1,
	Position = UDim2.new(0, 12, 1, -56),
	Size = UDim2.new(1, -24, 0, 44),
}, drawPanel)
make("UIListLayout", {
	FillDirection = Enum.FillDirection.Horizontal,
	HorizontalAlignment = Enum.HorizontalAlignment.Center,
	VerticalAlignment = Enum.VerticalAlignment.Center,
	Padding = UDim.new(0, 10),
}, drawButtonsHolder)

local function makeDrawResponseButton(name, str, bg, fg)
	local b = textButton(drawButtonsHolder, name, str, 14, Enum.Font.GothamBold, bg, fg)
	b.Size = UDim2.fromOffset(120, 40)
	round(b, 10)
	return b
end
local acceptDrawButton = makeDrawResponseButton("AcceptDraw", "Accept", palette.Accent, palette.Background)
local declineDrawButton = makeDrawResponseButton("DeclineDraw", "Decline", palette.Background, palette.Accent)

----------------------------------------------------------------
-- Clocks
----------------------------------------------------------------

local function setClockView(view, seconds, active)
	view.label.Text = formatClock(seconds)
	view.label.TextColor3 = if active and seconds <= 10 then dangerColor else palette.Text
	view.label.TextTransparency = if active then 0 else 0.4
	view.stroke.Enabled = active
end

local function updateClocks()
	local snap = clockSnapshot
	if not snap then
		for _, v in oppClockViews do
			v.label.Text = "--:--"
			v.label.TextTransparency = 0.4
			v.stroke.Enabled = false
		end
		for _, v in meClockViews do
			v.label.Text = "--:--"
			v.label.TextTransparency = 0.4
			v.stroke.Enabled = false
		end
		return
	end
	local elapsed = snap.running and (os.clock() - snap.at) or 0
	local t = { w = snap.w, b = snap.b }
	if snap.activeColor and t[snap.activeColor] then
		t[snap.activeColor] = math.max(t[snap.activeColor] - elapsed, 0)
	end
	local myColor = snap.myColor
	local oppColor = if myColor == "w" then "b" else "w"
	for _, v in oppClockViews do
		setClockView(v, t[oppColor], snap.playing and snap.activeColor == oppColor)
	end
	for _, v in meClockViews do
		setClockView(v, t[myColor], snap.playing and snap.activeColor == myColor)
	end
end

RunService.Heartbeat:Connect(function()
	if clockSnapshot and clockSnapshot.running then
		updateClocks()
	end
end)

----------------------------------------------------------------
-- Layout
----------------------------------------------------------------

local function updateCoordinateLabels()
	local border = boardCfg.BorderSize
	local coordSize = math.clamp(squareSize * 0.2, 9, 15)
	for col = 0, 7 do
		local file = if perspective == "w" then col + 1 else 8 - col
		local rank = if perspective == "w" then 1 else 8
		local isLight = (file + rank) % 2 == 1
		local f = fileLabels[col + 1]
		f.Text = FILES[file]
		f.TextSize = coordSize
		f.TextColor3 = if isLight then boardCfg.DarkSquare else boardCfg.LightSquare
		f.Size = UDim2.fromOffset(coordSize * 2, coordSize + 4)
		f.Position = UDim2.fromOffset(border + (col + 1) * squareSize - 4, border + 8 * squareSize - 2)
	end
	for row = 0, 7 do
		local rank = if perspective == "w" then 8 - row else row + 1
		local file = if perspective == "w" then 1 else 8
		local isLight = (file + rank) % 2 == 1
		local r = rankLabels[row + 1]
		r.Text = tostring(rank)
		r.TextSize = coordSize
		r.TextColor3 = if isLight then boardCfg.DarkSquare else boardCfg.LightSquare
		r.Size = UDim2.fromOffset(coordSize * 2, coordSize + 4)
		r.Position = UDim2.fromOffset(border + 4, border + row * squareSize + 2)
	end
end

-- Re-applies board colours when the equipped board changes (the
-- board skin is local-only, so no server round trip is needed).
applyBoardSkin = function()
	local s = SkinConfig.Boards[player:GetAttribute("ChessEquippedBoard")]
	if not s then
		return
	end
	boardSkin = s
	boardCfg.BorderColor = s.BorderColor
	boardCfg.LightSquare = s.LightSquare
	boardCfg.DarkSquare = s.DarkSquare
	board.BackgroundColor3 = s.BorderColor
	for _, sq in squareByIndex do
		local isLight = (sq.file + sq.rank) % 2 == 1
		sq.frame.BackgroundColor3 = if isLight then s.LightSquare else s.DarkSquare
	end
	updateCoordinateLabels()
end
player:GetAttributeChangedSignal("ChessEquippedBoard"):Connect(function()
	applyBoardSkin()
end)

layout = function()
	local cam = workspace.CurrentCamera
	local vp = cam and cam.ViewportSize or Vector2.new(1280, 720)
	local border = boardCfg.BorderSize
	local short = vp.Y < 520

	if vp.X >= FULL_MIN_W and vp.X > vp.Y then
		layoutMode = "full"
	elseif vp.X > vp.Y and vp.X >= MEDIUM_MIN_W then
		layoutMode = "medium"
	else
		layoutMode = "portrait"
	end

	local function fitBoard(available)
		local inner = math.max(available - border * 2, 128)
		squareSize = inner / 8
		return inner + border * 2
	end

	local boardSize, boardCx, boardCy
	-- Crazyhouse reserves and the Dice Chess roll both need a row
	local pocketSpace = if state and (state.pockets or state.dice) then POCKET_H + 4 else 0

	if layoutMode == "full" then
		local top = TOP_H
		local h = vp.Y - top - 24
		topBar.Visible = true
		navPill.Visible = true
		leftPanel.Visible = true
		leftPanel.Position = UDim2.fromOffset(GAP, top + 12)
		leftPanel.Size = UDim2.fromOffset(LEFT_W, h)
		rightPanel.Visible = true
		rightPanel.Position = UDim2.fromOffset(vp.X - GAP - RIGHT_W, top + 12)
		rightPanel.Size = UDim2.fromOffset(RIGHT_W, h)
		footer.Visible = false
		oppStrip.Visible = false
		meStrip.Visible = false

		local areaX = GAP + LEFT_W + GAP
		local areaW = vp.X - areaX - (GAP + RIGHT_W + GAP)
		boardSize = fitBoard(math.min(areaW, h - 2 * pocketSpace))
		boardCx = areaX + areaW / 2
		boardCy = top + 12 + h / 2

		-- blocks live in the left panel
		infoBlock.Parent = leftPanel
		infoBlock.AnchorPoint = Vector2.new(0, 0)
		infoBlock.Position = UDim2.fromOffset(10, 62)
		infoBlock.Size = UDim2.new(1, -20, 0, 44)
		infoBlock.Visible = true
		controlsRow.Parent = leftPanel
		controlsRow.AnchorPoint = Vector2.new(0, 1)
		controlsRow.Position = UDim2.new(0, 10, 1, -66)
		controlsRow.Size = UDim2.new(1, -20, 0, 40)
		controlsRow.Visible = true
		actionRow.Parent = leftPanel
		actionRow.AnchorPoint = Vector2.new(0, 1)
		actionRow.Position = UDim2.new(0, 10, 1, -10)
		actionRow.Size = UDim2.new(1, -20, 0, 48)

		-- right column
		local clockH = 56
		cardsPanel.Position = UDim2.fromOffset(0, 56)
		cardsPanel.Size = UDim2.new(1, 0, 1, -(56 + 8 + clockH))
		meClockBox.frame.Parent = rightPanel
		meClockBox.frame.AnchorPoint = Vector2.new(0, 1)
		meClockBox.frame.Position = UDim2.new(0, 0, 1, 0)
		meClockBox.frame.Size = UDim2.new(1, 0, 0, clockH)
	elseif layoutMode == "medium" then
		local top = if short then 0 else TOP_H
		local h = vp.Y - top - 24
		local rightW = RIGHT_W - 20
		topBar.Visible = not short
		navPill.Visible = false
		leftPanel.Visible = false
		rightPanel.Visible = true
		rightPanel.Position = UDim2.fromOffset(vp.X - GAP - rightW, top + 12)
		rightPanel.Size = UDim2.fromOffset(rightW, h)
		oppStrip.Visible = false
		meStrip.Visible = false

		local areaW = vp.X - GAP - rightW - GAP * 2
		boardSize = fitBoard(math.min(areaW, h - 2 * pocketSpace))
		boardCx = GAP + areaW / 2
		boardCy = top + 12 + h / 2

		-- footer inside the right column holds info / controls / actions
		local footerH = if short then 44 else 134
		footer.Parent = rightPanel
		footer.Visible = true
		footer.AnchorPoint = Vector2.new(0, 1)
		footer.Position = UDim2.new(0, 0, 1, 0)
		footer.Size = UDim2.new(1, 0, 0, footerH)

		local clockH = 52
		cardsPanel.Position = UDim2.fromOffset(0, 56)
		cardsPanel.Size = UDim2.new(1, 0, 1, -(56 + 8 + clockH + 8 + footerH))
		meClockBox.frame.Parent = rightPanel
		meClockBox.frame.AnchorPoint = Vector2.new(0, 1)
		meClockBox.frame.Position = UDim2.new(0, 0, 1, -(footerH + 8))
		meClockBox.frame.Size = UDim2.new(1, 0, 0, clockH)

		infoBlock.Parent = footer
		controlsRow.Parent = footer
		actionRow.Parent = footer
		infoBlock.Visible = not short
		controlsRow.Visible = not short
		infoBlock.AnchorPoint = Vector2.new(0, 0)
		infoBlock.Position = UDim2.fromOffset(0, 0)
		infoBlock.Size = UDim2.new(1, 0, 0, 40)
		controlsRow.AnchorPoint = Vector2.new(0, 0)
		controlsRow.Position = UDim2.fromOffset(0, 46)
		controlsRow.Size = UDim2.new(1, 0, 0, 38)
		actionRow.AnchorPoint = Vector2.new(0, 0)
		actionRow.Position = UDim2.fromOffset(0, if short then 0 else 90)
		actionRow.Size = UDim2.new(1, 0, 0, 44)
	else -- portrait
		local stripH = 52
		local footerH = 134
		topBar.Visible = false
		leftPanel.Visible = false
		rightPanel.Visible = false

		local availW = vp.X - 16
		local availH = vp.Y - 16 - 2 * (stripH + 6) - (footerH + 6) - 2 * pocketSpace
		boardSize = fitBoard(math.max(math.min(availW, availH), 160))

		local total = stripH + 6 + boardSize + 2 * pocketSpace + 6 + stripH + 6 + footerH
		local y0 = math.max(8, (vp.Y - total) / 2)
		local x0 = (vp.X - boardSize) / 2

		oppStrip.Visible = true
		oppStrip.Position = UDim2.fromOffset(x0, y0)
		oppStrip.Size = UDim2.fromOffset(boardSize, stripH)
		boardCx = vp.X / 2
		boardCy = y0 + stripH + 6 + pocketSpace + boardSize / 2
		meStrip.Visible = true
		meStrip.Position = UDim2.fromOffset(x0, y0 + stripH + 6 + boardSize + 2 * pocketSpace + 6)
		meStrip.Size = UDim2.fromOffset(boardSize, stripH)

		footer.Parent = root
		footer.Visible = true
		footer.AnchorPoint = Vector2.new(0, 0)
		footer.Position = UDim2.fromOffset(x0, y0 + stripH + 6 + boardSize + 2 * pocketSpace + 6 + stripH + 6)
		footer.Size = UDim2.fromOffset(boardSize, footerH)

		infoBlock.Parent = footer
		controlsRow.Parent = footer
		actionRow.Parent = footer
		infoBlock.Visible = true
		controlsRow.Visible = true
		infoBlock.AnchorPoint = Vector2.new(0, 0)
		infoBlock.Position = UDim2.fromOffset(0, 0)
		infoBlock.Size = UDim2.new(1, 0, 0, 40)
		controlsRow.AnchorPoint = Vector2.new(0, 0)
		controlsRow.Position = UDim2.fromOffset(0, 46)
		controlsRow.Size = UDim2.new(1, 0, 0, 38)
		actionRow.AnchorPoint = Vector2.new(0, 0)
		actionRow.Position = UDim2.fromOffset(0, 90)
		actionRow.Size = UDim2.new(1, 0, 0, 44)
	end

	board.Size = UDim2.fromOffset(boardSize, boardSize)
	board.Position = UDim2.fromOffset(boardCx, boardCy)
	partnerPlace(boardCx, boardCy, boardSize, vp)
	for _, row in { pocketUI.top, pocketUI.bottom } do
		row.Size = UDim2.fromOffset(boardSize, POCKET_H)
	end
	local x = boardCx - boardSize / 2
	pocketUI.top.Position = UDim2.fromOffset(x, boardCy - boardSize / 2 - 4 - POCKET_H)
	pocketUI.bottom.Position = UDim2.fromOffset(x, boardCy + boardSize / 2 + 4)
	for _, key in { "top", "bottom" } do
		diceUI[key].Size = pocketUI[key].Size
		diceUI[key].Position = pocketUI[key].Position
	end
	banner.Position = UDim2.fromOffset(boardCx, boardCy)
	banner.Size = UDim2.fromOffset(math.clamp(boardSize * 0.8, 220, 420), 56)

	for _, sq in squareByIndex do
		local col, row = gridPos(sq.file, sq.rank)
		sq.frame.Position = UDim2.fromOffset(border + col * squareSize, border + row * squareSize)
		sq.frame.Size = UDim2.fromOffset(squareSize, squareSize)
	end
	updateCoordinateLabels()
end

----------------------------------------------------------------
-- Move list (built on the client from the states it receives)
----------------------------------------------------------------

local function squareName(sq)
	return FILES[sq.file] .. sq.rank
end

local function notate(prevBoard, move, prevLegal, newState)
	if move.drop then
		local mark = if newState.status == "checkmate" then "#" elseif newState.status == "check" then "+" else ""
		return (if move.drop == "P" then "" else move.drop) .. "@" .. squareName(move.to) .. mark
	end
	local fromCode = prevBoard[boardIndex(move.from.file, move.from.rank)]
	if not fromCode or fromCode == "" then
		return "?"
	end
	local ptype = string.sub(fromCode, 2, 2)
	local toCode = prevBoard[boardIndex(move.to.file, move.to.rank)]
	-- A pawn that just showed itself to be the secret queen
	if ptype == "P" and not move.promotion
		and string.sub(newState.board[boardIndex(move.to.file, move.to.rank)], 2, 2) == "Q" then
		local mark = if newState.status == "checkmate" then "#" elseif newState.status == "check" then "+" else ""
		return "Q" .. squareName(move.from) .. (if toCode ~= "" then "x" else "") .. squareName(move.to) .. mark
	end
	local text
	if ptype == "K" and math.abs(move.to.file - move.from.file) == 2 then
		text = if move.to.file > move.from.file then "O-O" else "O-O-O"
	else
		local capture = (toCode ~= nil and toCode ~= "") or (ptype == "P" and move.from.file ~= move.to.file)
		if ptype == "P" then
			text = (if capture then FILES[move.from.file] .. "x" else "") .. squareName(move.to)
			if move.promotion then
				text ..= "=" .. move.promotion
			end
		else
			local dis = ""
			if prevLegal then
				local others, sameFile, sameRank = false, false, false
				for _, m in prevLegal do
					local isOther = not (m.from.file == move.from.file and m.from.rank == move.from.rank)
					if isOther and m.to.file == move.to.file and m.to.rank == move.to.rank then
						if prevBoard[boardIndex(m.from.file, m.from.rank)] == fromCode then
							others = true
							if m.from.file == move.from.file then
								sameFile = true
							end
							if m.from.rank == move.from.rank then
								sameRank = true
							end
						end
					end
				end
				if others then
					if not sameFile then
						dis = FILES[move.from.file]
					elseif not sameRank then
						dis = tostring(move.from.rank)
					else
						dis = squareName(move.from)
					end
				end
			end
			text = ptype .. dis .. (if capture then "x" else "") .. squareName(move.to)
		end
	end
	if newState.status == "checkmate" then
		text ..= "#"
	elseif newState.status == "check" then
		text ..= "+"
	end
	return text
end

-- Returns true when the list of moves changed (new move or new game)
local function updateHistory(prev, new, newMatch)
	if newMatch or #history == 0 then
		history = { { board = new.board, lastMove = nil, san = "", status = new.status, turn = new.turn, duck = new.duck, pockets = new.pockets, visible = new.visible, ply = new.ply, secrets = new.secretSquares } }
		viewIndex = nil
		return true
	end
	local top = history[#history]
	if new.ply == top.ply then
		-- Same move: duck placement, draw offer, or the fog lifting at the end
		top.board = new.board
		top.visible = new.visible
		top.secrets = new.secretSquares
		top.status = new.status
		top.turn = new.turn
		-- A duck placement completes the last ply: append it to the notation
		local d, old = new.duck, top.duck
		if d and (not old or old.file ~= d.file or old.rank ~= d.rank) then
			top.duck = d
			top.san ..= "@" .. squareName(d)
			return true
		end
		return false
	end
	local san = if new.lastMove then notate(top.board, new.lastMove, prev and prev.legalMoves, new) else "?"
	history[#history + 1] = {
		board = new.board,
		lastMove = new.lastMove,
		san = san,
		status = new.status,
		turn = new.turn,
		duck = new.duck,
		pockets = new.pockets,
		visible = new.visible,
		ply = new.ply,
		secrets = new.secretSquares,
		-- Dice Chess: whose turn this move belonged to
		mover = new.dice and prev and prev.turn,
		turnNumber = new.dice and prev and prev.turnNumber,
	}
	return true
end

local plyButtons = {} -- [ply] = button

local function isPlyActive(ply)
	local plies = #history - 1
	if viewIndex then
		return viewIndex == ply + 1
	end
	return ply == plies
end

refreshMoveButtons = function()
	for ply, btn in plyButtons do
		local active = isPlyActive(ply)
		btn.BackgroundColor3 = if active then palette.Accent else raised
		btn.TextColor3 = if active then palette.Background else palette.Text
	end
end

local function viewPosition(index)
	if index and index >= #history then
		index = nil
	end
	if index and index < 1 then
		index = 1
	end
	viewIndex = index
	selected = nil
	selectedDrop = nil
	dragging = nil
	pendingPromotion = nil
	promoOverlay.Visible = false
	renderPieces(false)
	renderHighlights()
	refreshMoveButtons()
end

-- Dice Chess: one row per turn, holding up to three moves
local function buildDiceRows()
	local row, column, lastTurn, rows = nil, 0, nil, 0
	for ply = 1, #history - 1 do
		local entry = history[ply + 1]
		if not row or entry.turnNumber ~= lastTurn then
			lastTurn, column, rows = entry.turnNumber, 0, rows + 1
			row = make("Frame", {
				Name = "Row" .. rows,
				BackgroundTransparency = 1,
				BorderSizePixel = 0,
				Size = UDim2.new(1, 0, 0, 30),
				LayoutOrder = rows,
			}, moveScroll)
			local side = textLabel(row, "Num", if entry.mover == "b" then "B" else "W", 13,
				Enum.Font.GothamMedium, palette.Accent)
			side.Position = UDim2.fromOffset(12, 0)
			side.Size = UDim2.fromOffset(18, 30)
		end
		local btn = textButton(row, "Ply" .. ply, entry.san, 13, Enum.Font.GothamMedium, raised, palette.Text)
		btn.AutoButtonColor = false
		btn.Size = UDim2.new(1 / 3, -14, 0, 26)
		btn.Position = UDim2.new(column / 3, 30 - column * 10, 0.5, -13)
		round(btn, 8)
		btn.Activated:Connect(function()
			viewPosition(ply + 1)
		end)
		plyButtons[ply] = btn
		column += 1
	end
end

rebuildMoveList = function()
	for _, child in moveScroll:GetChildren() do
		if child:IsA("Frame") then
			child:Destroy()
		end
	end
	plyButtons = {}
	local plies = #history - 1
	emptyMoves.Visible = plies <= 0
	local isDice = state ~= nil and state.dice ~= nil
	if isDice then
		buildDiceRows()
	end
	for row = 1, if isDice then 0 else math.ceil(plies / 2) do
		local rowFrame = make("Frame", {
			Name = "Row" .. row,
			BackgroundTransparency = 1,
			BorderSizePixel = 0,
			Size = UDim2.new(1, 0, 0, 30),
			LayoutOrder = row,
		}, moveScroll)
		local num = textLabel(rowFrame, "Num", row .. ".", 13, Enum.Font.GothamMedium, palette.Accent)
		num.Position = UDim2.fromOffset(12, 0)
		num.Size = UDim2.fromOffset(30, 30)
		for c = 0, 1 do
			local ply = (row - 1) * 2 + c + 1
			local entry = history[ply + 1]
			if entry then
				local btn = textButton(rowFrame, "Ply" .. ply, entry.san, 14, Enum.Font.GothamMedium, raised, palette.Text)
				btn.AutoButtonColor = false
				btn.TextXAlignment = Enum.TextXAlignment.Left
				btn.Size = UDim2.new(0.5, -29, 0, 26)
				btn.Position = if c == 0 then UDim2.new(0, 44, 0.5, -13) else UDim2.new(0.5, 21, 0.5, -13)
				round(btn, 8)
				make("UIPadding", { PaddingLeft = UDim.new(0, 10) }, btn)
				btn.Activated:Connect(function()
					viewPosition(ply + 1)
				end)
				plyButtons[ply] = btn
			end
		end
	end
	refreshMoveButtons()
	task.defer(function()
		moveScroll.CanvasPosition = Vector2.new(0, math.max(0, moveScroll.AbsoluteCanvasSize.Y - moveScroll.AbsoluteSize.Y))
	end)
end

----------------------------------------------------------------
-- Rendering
----------------------------------------------------------------

local function viewEntry()
	return if viewIndex then history[viewIndex] else nil
end

local function displayBoard()
	local e = viewEntry()
	if e then
		return e.board
	end
	return state and state.board
end

local function displayDuck()
	local e = viewEntry()
	if e then
		return e.duck
	end
	return state and state.duck
end

local function displayLastMove()
	local e = viewEntry()
	if e then
		return e.lastMove
	end
	return state and state.lastMove
end

-- Redraws both reserve rows. Your side of the board gets your pieces.
pocketUI.render = function()
	local e = viewEntry()
	local pockets = if e then e.pockets elseif state then state.pockets else nil
	for _, key in { "top", "bottom" } do
		local row = pocketUI[key]
		for _, child in row:GetChildren() do
			if child:IsA("TextButton") then
				child:Destroy()
			end
		end
		row.Visible = pockets ~= nil
		if not pockets then
			continue
		end
		local color = if key == "bottom" then perspective else (if perspective == "w" then "b" else "w")
		for order, kind in pocketUI.types do
			local count = pockets[color][kind]
			local chosen = selectedDrop == kind and color == state.turn and not viewIndex
			local button = make("TextButton", {
				Name = kind,
				Text = "",
				LayoutOrder = order,
				Size = UDim2.fromOffset(POCKET_H, POCKET_H),
				BackgroundColor3 = if chosen then palette.Accent else palette.Panel,
				BorderSizePixel = 0,
				ZIndex = 3,
			}, row)
			round(button, 8)
			local icon = createPieceLabel(color, kind)
			icon.Size = UDim2.fromScale(0.85, 0.85)
			icon.Position = UDim2.fromScale(0.07, 0.07)
			icon.ZIndex = 4
			if count == 0 then
				if icon:IsA("ImageLabel") then
					icon.ImageTransparency = 0.7
				else
					icon.TextTransparency = 0.7
				end
			end
			icon.Parent = button
			local number = textLabel(button, "Count", if count > 0 then tostring(count) else "", 13,
				Enum.Font.GothamBold, palette.Text, Enum.TextXAlignment.Right)
			number.Size = UDim2.new(1, -3, 0, 14)
			number.Position = UDim2.new(0, 0, 1, -15)
			number.ZIndex = 5
			button.Activated:Connect(function()
				local mine = state and state.phase == "playing" and not viewIndex
					and state.yourColor == state.turn and color == state.turn
				if not mine or count == 0 or pendingPromotion then
					return
				end
				selectedDrop = if selectedDrop == kind then nil else kind
				selected = nil
				renderHighlights()
				pocketUI.render()
			end)
		end
	end
end

diceUI.render = function()
	diceUI.top.Visible = false
	diceUI.bottom.Visible = false
	for _, key in { "top", "bottom" } do
		for _, child in diceUI[key]:GetChildren() do
			if child:IsA("Frame") or child:IsA("TextLabel") then
				child:Destroy()
			end
		end
	end
	-- the roll belongs to the live position, so hide it while browsing
	if not state or not state.dice or viewIndex or state.phase ~= "playing" then
		return
	end
	local row = diceUI[if state.turn == perspective then "bottom" else "top"]
	row.Visible = true
	local title = textLabel(row, "Title",
		if state.turn == state.yourColor then "Your roll" else "Opponent\u{2019}s roll",
		14, Enum.Font.GothamBold, palette.Text, Enum.TextXAlignment.Right)
	title.Size = UDim2.fromOffset(120, POCKET_H)
	title.LayoutOrder = 0
	for order, die in state.dice do
		local face = make("Frame", {
			Name = "Die" .. order,
			LayoutOrder = order,
			Size = UDim2.fromOffset(POCKET_H, POCKET_H),
			BackgroundColor3 = palette.Panel,
			BackgroundTransparency = if die.used then 0.6 else 0,
			BorderSizePixel = 0,
			ZIndex = 3,
		}, row)
		round(face, 8)
		stroke(face, palette.Accent, 1.5, if die.used then 0.85 else 0.2)
		local icon = createPieceLabel(state.turn, die.type)
		icon.Size = UDim2.fromScale(0.82, 0.82)
		icon.Position = UDim2.fromScale(0.04, 0.04)
		icon.ZIndex = 4
		if die.used then
			if icon:IsA("ImageLabel") then
				icon.ImageTransparency = 0.7
			else
				icon.TextTransparency = 0.7
			end
		end
		icon.Parent = face
		local number = textLabel(face, "Number", tostring(diceUI.faces[die.type]), 11,
			Enum.Font.GothamBold, palette.Accent, Enum.TextXAlignment.Right)
		number.Size = UDim2.new(1, -3, 0, 12)
		number.Position = UDim2.new(0, 0, 1, -13)
		number.ZIndex = 5
		number.TextTransparency = if die.used then 0.6 else 0
	end
end

renderPieces = function(animate)
	for _, label in pieceLabels do
		label:Destroy()
	end
	pieceLabels = {}
	animatedPieces = {}
	dragging = nil
	local b = displayBoard()
	if not b then
		return
	end
	local lm = if animate and not viewIndex and state then state.lastMove else nil
	for i = 1, 64 do
		local code = b[i]
		if code ~= "" then
			local file = ((i - 1) % 8) + 1
			local rank = math.floor((i - 1) / 8) + 1
			local color = string.sub(code, 1, 1)
			local ptype = string.sub(code, 2, 2)
			local label = createPieceLabel(color, ptype)
			local x, y = pieceLabelPos(file, rank)
			label.Position = UDim2.fromOffset(x, y)
			label.Size = UDim2.fromOffset(squareSize, squareSize)
			label.ZIndex = 2
			label.Parent = board
			pieceLabels[i] = label
			-- Slide the piece that just moved from its origin square
			if lm and lm.from and file == lm.to.file and rank == lm.to.rank then
				local fx, fy = pieceLabelPos(lm.from.file, lm.from.rank)
				label.Position = UDim2.fromOffset(fx, fy)
				TweenService:Create(
					label,
					TweenInfo.new(0.22, Enum.EasingStyle.Quad, Enum.EasingDirection.Out),
					{ Position = UDim2.fromOffset(x, y) }
				):Play()
			end
		end
	end
	local duck = displayDuck()
	if duck then
		local label = createDuckLabel()
		local x, y = pieceLabelPos(duck.file, duck.rank)
		label.Position = UDim2.fromOffset(x, y)
		label.Size = UDim2.fromOffset(squareSize, squareSize)
		label.ZIndex = 2
		label.Parent = board
		pieceLabels.duck = label -- cleared with the pieces on the next render
	end
	pocketUI.render()
	diceUI.render()
	-- Crown badge on a secret queen (yours; both once the game is over)
	local shown = viewEntry()
	local secrets = if shown then shown.secrets elseif state then state.secretSquares else nil
	for _, i in secrets or {} do
		local x, y = pieceLabelPos(((i - 1) % 8) + 1, math.floor((i - 1) / 8) + 1)
		local piece = displayBoard()[i]
		local icons = SkinConfig.SecretQueenIcon
		local image = icons and icons[if string.sub(piece, 1, 1) == "w" then "White" else "Black"] or ""
		local crown
		if image ~= "" then
			crown = make("ImageLabel", {
				Name = "Secret",
				BackgroundTransparency = 1,
				Image = image,
				ScaleType = Enum.ScaleType.Fit,
			}, board)
		else
			crown = textLabel(board, "Secret", "Q", 14, Enum.Font.GothamBlack,
				Color3.fromRGB(40, 30, 0), Enum.TextXAlignment.Center)
			crown.BackgroundTransparency = 0
			crown.BackgroundColor3 = Color3.fromRGB(255, 200, 40)
			crown.TextScaled = true
			round(crown, 100)
		end
		crown.Size = UDim2.fromOffset(squareSize * 0.36, squareSize * 0.36)
		crown.Position = UDim2.fromOffset(x + squareSize * 0.62, y + squareSize * 0.02)
		crown.ZIndex = 4
		pieceLabels["secret" .. i] = crown
	end
end

renderHighlights = function()
	for _, sq in squareByIndex do
		sq.lastTint.Visible = false
		sq.checkTint.Visible = false
		sq.moveDot.Visible = false
		sq.captureRing.Visible = false
		sq.selStroke.Enabled = false
		sq.fogTint.Visible = false
	end
	if not state then
		return
	end
	local shown = viewEntry()
	local visible = if shown then shown.visible else state.visible
	if visible then
		for i, sq in squareByIndex do
			sq.fogTint.Visible = not visible[i]
		end
	end
	local b = displayBoard()
	local lm = displayLastMove()
	if lm then
		local fromSq = lm.from and squareByIndex[boardIndex(lm.from.file, lm.from.rank)]
		local toSq = squareByIndex[boardIndex(lm.to.file, lm.to.rank)]
		if fromSq then
			fromSq.lastTint.Visible = true
		end
		if toSq then
			toSq.lastTint.Visible = true
		end
	end
	local e = viewEntry()
	local status = if e then e.status else state.status
	local turn = if e then e.turn else state.turn
	if status == "check" or status == "checkmate" then
		-- Highlight the king of the side to move
		local kingCode = turn .. "K"
		for i = 1, 64 do
			if b[i] == kingCode then
				squareByIndex[i].checkTint.Visible = true
				break
			end
		end
	end
	if state.awaitingDuck and state.yourColor == state.turn and not viewIndex then
		-- Show where the duck can go
		for _, s in state.duckSquares do
			squareByIndex[boardIndex(s.file, s.rank)].moveDot.Visible = true
		end
	end
	if state.needsPick and not viewIndex then
		-- Ring the pawns that can be chosen
		for i, sq in squareByIndex do
			if state.board[i] == state.yourColor .. "P" then
				sq.captureRing.Visible = true
			end
		end
	end
	if selectedDrop and not viewIndex then
		for _, d in state.legalDrops do
			if d.drop == selectedDrop then
				squareByIndex[boardIndex(d.to.file, d.to.rank)].moveDot.Visible = true
			end
		end
	end
	if selected and not viewIndex then
		local selSq = squareByIndex[boardIndex(selected.file, selected.rank)]
		if selSq then
			selSq.selStroke.Enabled = true
		end
		for _, m in movesFrom(selected.file, selected.rank) do
			local target = squareByIndex[boardIndex(m.to.file, m.to.rank)]
			if target then
				local occupied = state.board[boardIndex(m.to.file, m.to.rank)] ~= ""
				if occupied then
					target.captureRing.Visible = true
				else
					target.moveDot.Visible = true
				end
			end
		end
	end
end

-- Bughouse partner board: redraw from the latest state push
local function pocketText(pockets, color)
	local parts = {}
	for _, kind in { "Q", "R", "B", "N", "P" } do
		local n = pockets and pockets[color] and pockets[color][kind] or 0
		if n > 0 then
			table.insert(parts, kind .. n)
		end
	end
	return if #parts > 0 then table.concat(parts, " ") else "-"
end

partnerRender = function()
	local bh = state and state.bughouse
	partnerUI.frame.Visible = bh ~= nil and state.phase ~= nil
	if not bh then
		partnerUI.view = nil
		return
	end
	local v = bh.partnerBoard
	partnerUI.view = v
	partnerUI.at = os.clock()
	local mine = v.partnerColor or "w" -- partner's color: shown at the bottom
	local flip = mine == "b"
	local light, dark = Color3.fromRGB(236, 240, 228), palette.Accent
	for rank = 1, 8 do
		for file = 1, 8 do
			local boardIdx = (rank - 1) * 8 + file
			-- screen row 0 = top
			local col = if flip then 8 - file else file - 1
			local row = if flip then rank - 1 else 8 - rank
			local cell = partnerUI.squares[row * 8 + col + 1]
			cell.BackgroundColor3 = if (file + rank) % 2 == 0 then dark else light
			local code = v.board[boardIdx]
			if code and code ~= "" then
				cell.Text = GLYPHS[string.sub(code, 1, 1)][string.sub(code, 2, 2)]
				cell.TextColor3 = if string.sub(code, 1, 1) == "w" then Color3.fromRGB(255, 255, 255) else Color3.fromRGB(20, 20, 20)
			else
				cell.Text = ""
			end
			local lm = v.lastMove
			local isLast = lm and lm.from and lm.to and ((lm.from.file == file and lm.from.rank == rank) or (lm.to.file == file and lm.to.rank == rank))
			if isLast then
				cell.BackgroundColor3 = cell.BackgroundColor3:Lerp(Color3.fromRGB(246, 214, 79), 0.55)
			end
		end
	end
	local opp = if mine == "w" then "b" else "w"
	partnerUI.title.Text = "Partner board \u{2022} " .. (if mine == "w" then v.whiteName else v.blackName)
	partnerUI.reserve = { top = opp, bottom = mine }
end

local function partnerTick()
	local v = partnerUI.view
	if not v or not state or not state.bughouse then
		return
	end
	local mine = v.partnerColor or "w"
	local opp = if mine == "w" then "b" else "w"
	local function clockOf(color)
		local t = v.clocks[color]
		if state.phase == "playing" and v.activeColor == color then
			t -= os.clock() - partnerUI.at
		end
		return formatClock(math.max(t, 0))
	end
	local oppName = if opp == "w" then v.whiteName else v.blackName
	local meName = if mine == "w" then v.whiteName else v.blackName
	partnerUI.topLine.Text = string.format("%s  %s  [%s]", clockOf(opp), oppName, pocketText(v.pockets, opp))
	partnerUI.bottomLine.Text = string.format("%s  %s  [%s]", clockOf(mine), meName, pocketText(v.pockets, mine))
end

-- Positions the partner board next to the main board when there is room,
-- otherwise as a small overlay in the corner.
partnerPlace = function(boardCx, boardCy, boardSize, vp)
	local frame = partnerUI.frame
	if not (state and state.bughouse) then
		frame.Visible = false
		return
	end
	local pad, head, foot = 6, 18, 16
	local cell = math.clamp(math.floor(boardSize * 0.36), 120, 230)
	local limitRight, limitLeft
	if layoutMode == "full" then
		limitRight = vp.X - GAP - RIGHT_W - GAP
		limitLeft = GAP + LEFT_W + GAP
	elseif layoutMode == "medium" then
		limitRight = vp.X - GAP - (RIGHT_W - 20) - GAP
		limitLeft = GAP
	else
		limitRight, limitLeft = vp.X, 0
	end
	local w = cell + pad * 2
	local h = head + foot * 2 + cell + pad * 2
	local boardLeft, boardRight = boardCx - boardSize / 2, boardCx + boardSize / 2
	local x, y
	if layoutMode ~= "portrait" and boardRight + 10 + w <= limitRight then
		x, y = boardRight + 10, boardCy - boardSize / 2
	elseif layoutMode ~= "portrait" and boardLeft - 10 - w >= limitLeft then
		x, y = boardLeft - 10 - w, boardCy - boardSize / 2
	else
		-- No room beside the board: a compact overlay in the top-right corner
		cell = 104
		w, h = cell + pad * 2, head + foot * 2 + cell + pad * 2
		x, y = vp.X - w - 6, 6
	end
	frame.Position = UDim2.fromOffset(x, y)
	frame.Size = UDim2.fromOffset(w, h)
	partnerUI.title.Position = UDim2.fromOffset(pad, 2)
	partnerUI.title.Size = UDim2.fromOffset(w - pad * 2, head)
	partnerUI.topLine.Position = UDim2.fromOffset(pad, head)
	partnerUI.topLine.Size = UDim2.fromOffset(w - pad * 2, foot)
	partnerUI.grid.Position = UDim2.fromOffset(pad, head + foot)
	partnerUI.grid.Size = UDim2.fromOffset(cell, cell)
	partnerUI.bottomLine.Position = UDim2.fromOffset(pad, head + foot + cell + 2)
	partnerUI.bottomLine.Size = UDim2.fromOffset(w - pad * 2, foot)
	for i, sqLabel in partnerUI.squares do
		local row, col = math.floor((i - 1) / 8), (i - 1) % 8
		sqLabel.Size = UDim2.fromOffset(cell / 8, cell / 8)
		sqLabel.Position = UDim2.fromOffset(col * cell / 8, row * cell / 8)
	end
end

task.spawn(function()
	while true do
		task.wait(0.25)
		partnerTick()
	end
end)

local function updateStatus()
	if not state then
		statusLabel.Text = "Waiting for the server…"
		infoLabel.Text = ""
		banner.Visible = false
		return
	end
	local turnName = if state.turn == "w" then "White" else "Black"
	local text
	if state.picking and state.phase == "playing" then
		text = if state.needsPick then "Pick your secret queen pawn" else "Waiting for opponent\u{2019}s pick"
	elseif state.skipped then
		text = turnName .. " has no legal move \u{2014} turn skipped"
	elseif state.awaitingDuck then
		text = turnName .. ": place the duck"
	elseif state.status == "ongoing" then
		text = turnName .. " to move"
	elseif state.status == "check" then
		text = turnName .. " is in check"
	elseif state.statusDetail then
		text = state.status .. " — " .. state.statusDetail
	else
		text = state.status
	end
	statusLabel.Text = text

	local parts = {}
	if state.mode then
		table.insert(parts, tostring(state.mode))
	end
	if state.timeControl then
		table.insert(parts, state.timeControl.name .. " " .. formatClock(state.timeControl.seconds))
	end
	if state.practice then
		table.insert(parts, "Practice")
	elseif state.ranked ~= nil then
		table.insert(parts, if state.ranked then "Ranked" else "Casual")
	end
	infoLabel.Text = table.concat(parts, " \u{2022} ")

	banner.Visible = state.phase == "ended"
	bannerLabel.Text = text
end

----------------------------------------------------------------
-- Player cards (names, ratings, avatars, who is to move)
----------------------------------------------------------------

local thumbCache = {}

local function setAvatar(view, userId)
	if view.avatarUserId == userId then
		return
	end
	view.avatarUserId = userId
	view.avatar.Image = ""
	if not userId then
		return
	end
	local cached = thumbCache[userId]
	if cached then
		view.avatar.Image = cached
		return
	end
	task.spawn(function()
		local ok, content = pcall(
			Players.GetUserThumbnailAsync,
			Players,
			userId,
			Enum.ThumbnailType.HeadShot,
			Enum.ThumbnailSize.Size100x100
		)
		if ok and content and content ~= "" then
			thumbCache[userId] = content
			if view.avatarUserId == userId then
				view.avatar.Image = content
			end
		end
	end)
end

local function getRatingOf(p)
	if not p then
		return nil
	end
	local r = p:GetAttribute("ChessRating")
	return if r then math.floor(r) else nil
end

-- Name, rating and user id of whoever plays this color
local function playerFor(color)
	if color == state.yourColor then
		return player.DisplayName, getRatingOf(player), player.UserId
	end
	if state.opponentName and state.opponentName ~= "" then
		local p = Players:FindFirstChild(state.opponentName)
		if p and p:IsA("Player") then
			return state.opponentName, getRatingOf(p), p.UserId
		end
		return state.opponentName, nil, nil
	end
	return "Practice", nil, nil
end

local function updateCards()
	if not state then
		return
	end
	local playing = state.phase == "playing"
	local function fill(views, color)
		local name, rating, userId = playerFor(color)
		local side = if color == "w" then "White" else "Black"
		local sub = (if rating then tostring(rating) .. " \u{2022} " else "") .. side
		for _, v in views do
			v.name.Text = name
			v.sub.Text = sub
			v.turnTag.Visible = playing and state.turn == color
			setAvatar(v, userId)
		end
		local row = playerRows[color]
		row.name.Text = name
		row.rating.Text = if rating then tostring(rating) else "-"
	end
	local myColor = state.yourColor or "w"
	local oppColor = if myColor == "w" then "b" else "w"
	fill(meCards, myColor)
	fill(oppCards, oppColor)
end
player:GetAttributeChangedSignal("ChessRating"):Connect(updateCards)

----------------------------------------------------------------
-- Moves and the promotion picker
----------------------------------------------------------------

local function sendDuck(file, rank)
	for _, sq in state.duckSquares do
		if sq.file == file and sq.rank == rank then
			if requestMoveEvent then
				requestMoveEvent:FireServer({ duck = { file = file, rank = rank } })
			end
			return
		end
	end
end

local function sendPick(file, rank)
	if state.board[boardIndex(file, rank)] == state.yourColor .. "P" and requestMoveEvent then
		requestMoveEvent:FireServer({ pick = { file = file, rank = rank } })
	end
end

local function sendMove(move)
	selected = nil
	if requestMoveEvent then
		requestMoveEvent:FireServer(move)
	end
	renderHighlights()
end

local function showPromotionPicker()
	if not state or not pendingPromotion then
		return
	end
	local color = state.turn
	for _, btn in promoButtons do
		btn:Destroy()
	end
	promoButtons = {}
	-- One button per legal way to promote. In Dice Chess the same piece can
	-- appear twice: once for the Pawn die and once for its own die.
	local choices = pendingPromotion.choices
	for order, choice in choices do
		local ptype = choice.promotion
		local btn = make("TextButton", {
			Name = "Promote" .. ptype,
			BackgroundColor3 = palette.Background,
			AutoButtonColor = true,
			BorderSizePixel = 0,
			Text = "",
			LayoutOrder = order,
			Size = if #choices > 4 then UDim2.new(1 / #choices, -10, 0, 96) else UDim2.fromOffset(72, 96),
		}, nil)
		round(btn, 10)
		make("UISizeConstraint", { MaxSize = Vector2.new(72, 96) }, btn)

		local content = createPieceLabel(color, ptype)
		content.AnchorPoint = Vector2.new(0.5, 0.5)
		content.Position = UDim2.fromScale(0.5, 0.42)
		content.Size = UDim2.fromScale(0.8, 0.62)
		content.Parent = btn

		local nameLabel = textLabel(btn, "PieceName", PROMOTION_NAMES[ptype], 13, Enum.Font.GothamMedium,
			palette.Accent, Enum.TextXAlignment.Center)
		nameLabel.AnchorPoint = Vector2.new(0.5, 1)
		nameLabel.Position = UDim2.fromScale(0.5, 0.94)
		nameLabel.Size = UDim2.fromScale(0.9, 0.2)
		if choice.die then
			nameLabel.Text = PROMOTION_NAMES[ptype] .. "\n" .. diceUI.names[choice.die] .. " die"
			nameLabel.Size = UDim2.fromScale(0.94, 0.3)
			nameLabel.TextScaled = true
		end

		btn.Activated:Connect(function()
			promoOverlay.Visible = false
			local pending = pendingPromotion
			pendingPromotion = nil
			if pending then
				sendMove({ from = pending.from, to = pending.to, promotion = ptype, die = choice.die })
			end
		end)
		btn.Parent = promoButtonsHolder
		table.insert(promoButtons, btn)
	end
	promoOverlay.Visible = true
end

local function attemptMove(fromFile, fromRank, toFile, toRank)
	local candidates = {}
	for _, m in movesFrom(fromFile, fromRank) do
		if m.to.file == toFile and m.to.rank == toRank then
			table.insert(candidates, m)
		end
	end
	if #candidates == 0 then
		return false
	end
	if candidates[1].promotion then
		-- A pawn reaching the last rank: ask which piece to promote to
		if #candidates == 1 then
			sendMove(candidates[1]) -- Dice Chess: only one die fits
			return true
		end
		pendingPromotion = {
			choices = candidates,
			from = { file = fromFile, rank = fromRank },
			to = { file = toFile, rank = toRank },
		}
		showPromotionPicker()
	else
		sendMove(candidates[1])
	end
	return true
end

----------------------------------------------------------------
-- Input: tap-to-move and drag-and-drop
----------------------------------------------------------------

local function handleSquareActivated(file, rank)
	if not state or pendingPromotion or viewIndex then
		return
	end
	if state.needsPick then
		sendPick(file, rank)
		return
	end
	local canMove = state.practice or state.yourColor == state.turn
	if not canMove then
		return
	end
	if state.awaitingDuck then
		sendDuck(file, rank)
		return
	end
	local code = state.board[boardIndex(file, rank)]
	local pieceColor = if code ~= "" then string.sub(code, 1, 1) else nil

	-- Crazyhouse: place the chosen reserve piece
	if selectedDrop then
		if code == "" then
			for _, d in state.legalDrops do
				if d.drop == selectedDrop and d.to.file == file and d.to.rank == rank then
					selectedDrop = nil
					sendMove({ drop = d.drop, to = d.to })
					pocketUI.render()
					return
				end
			end
		end
		selectedDrop = nil
		pocketUI.render()
		renderHighlights()
	end

	-- Moving to a legal destination (capture or quiet move)
	if selected then
		for _, m in movesFrom(selected.file, selected.rank) do
			if m.to.file == file and m.to.rank == rank and pieceColor ~= state.turn then
				attemptMove(selected.file, selected.rank, file, rank)
				return
			end
		end
	end

	-- Selecting (and beginning to drag) one of the side-to-move's pieces
	if pieceColor == state.turn then
		selected = { file = file, rank = rank }
		renderHighlights()
		local label = pieceLabels[boardIndex(file, rank)]
		if label then
			dragging = { file = file, rank = rank, label = label }
			label.ZIndex = 20
		end
		return
	end

	-- Tapped a non-target square: deselect
	selected = nil
	renderHighlights()
end

onPointerDown = function(input)
	if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then
		return
	end
	if pendingPromotion then
		return
	end
	local bp = board.AbsolutePosition
	local file, rank = squareFromPoint(input.Position.X - bp.X, input.Position.Y - bp.Y)
	if file then
		handleSquareActivated(file, rank)
	end
end

board.InputBegan:Connect(onPointerDown)
for _, sq in squareByIndex do
	sq.frame.InputBegan:Connect(onPointerDown)
end

UserInputService.InputChanged:Connect(function(input)
	if not dragging then
		return
	end
	if input.UserInputType ~= Enum.UserInputType.MouseMovement and input.UserInputType ~= Enum.UserInputType.Touch then
		return
	end
	local bp = board.AbsolutePosition
	dragging.label.Position = UDim2.fromOffset(
		input.Position.X - bp.X - squareSize / 2,
		input.Position.Y - bp.Y - squareSize / 2
	)
end)

UserInputService.InputEnded:Connect(function(input)
	if not dragging then
		return
	end
	if input.UserInputType ~= Enum.UserInputType.MouseButton1 and input.UserInputType ~= Enum.UserInputType.Touch then
		return
	end
	local d = dragging
	dragging = nil
	d.label.ZIndex = 2
	local bp = board.AbsolutePosition
	local file, rank = squareFromPoint(input.Position.X - bp.X, input.Position.Y - bp.Y)
	if file and (file ~= d.file or rank ~= d.rank) then
		if not attemptMove(d.file, d.rank, file, rank) then
			renderPieces(false) -- snap back; the selection stays
		end
	else
		renderPieces(false) -- dropped on the origin square: keep it selected
	end
end)

----------------------------------------------------------------
-- Buttons
----------------------------------------------------------------

flipButton.Activated:Connect(function()
	perspective = if perspective == "w" then "b" else "w"
	layout()
	renderPieces(false)
	renderHighlights()
end)

firstButton.Activated:Connect(function()
	viewPosition(1)
end)
prevButton.Activated:Connect(function()
	viewPosition(math.max(1, (viewIndex or #history) - 1))
end)
nextButton.Activated:Connect(function()
	if viewIndex then
		viewPosition(viewIndex + 1)
	end
end)
lastButton.Activated:Connect(function()
	viewPosition(nil)
end)

newGameButton.Activated:Connect(function()
	if rematchEvent then
		rematchEvent:FireServer()
	end
end)

menuButton.Activated:Connect(function()
	if leaveMatchEvent then
		leaveMatchEvent:FireServer()
	end
end)

resignButton.Activated:Connect(function()
	if resignEvent and state and state.phase == "playing" then
		resignEvent:FireServer()
	end
end)

drawButton.Activated:Connect(function()
	if offerDrawEvent and state and state.phase == "playing" and not state.drawOfferBy then
		offerDrawEvent:FireServer()
	end
end)

acceptDrawButton.Activated:Connect(function()
	if drawResponseEvent then
		drawResponseEvent:FireServer(true)
	end
end)

declineDrawButton.Activated:Connect(function()
	if drawResponseEvent then
		drawResponseEvent:FireServer(false)
	end
end)

----------------------------------------------------------------
-- Piece label factory (skin images, sprite sheets, glyph fallback)
----------------------------------------------------------------

createPieceLabel = function(color, ptype)
	-- Per-side skins: my colour uses my equipped skin, the opponent's
	-- colour uses the skin reported by the server.
	local yourColor = state and state.yourColor or "w"
	local useSkin = color == yourColor and mySkin or oppSkin
	local imageSet = useSkin.Pieces[color == "w" and "White" or "Black"]
	local image = imageSet and imageSet[ptype] or ""
	if image ~= "" then
		local label = Instance.new("ImageLabel")
		label.Name = "Piece_" .. color .. ptype
		label.BackgroundTransparency = 1
		label.Active = false
		label.Image = image
		label.ScaleType = Enum.ScaleType.Fit
		if sheet and sheet.FrameCount > 1 then
			label.ImageRectSize = Vector2.new(frameW, frameH)
			local phase = math.random() * sheet.FrameCount / sheet.FramesPerSecond
			table.insert(animatedPieces, { label = label, phase = phase })
		end
		label.InputBegan:Connect(onPointerDown)
		-- If the image can't load (wrong id, still moderating, no permission),
		-- say so in the Output and show the text glyph instead of nothing.
		task.spawn(function()
			local lastStatus = "unknown"
			pcall(function()
				ContentProvider:PreloadAsync({ label }, function(_, status)
					lastStatus = tostring(status)
				end)
			end)
			-- Give the image a moment to finish loading before giving up
			local t0 = os.clock()
			while label.Parent and not label.IsLoaded and os.clock() - t0 < 4 do
				task.wait(0.1)
			end
			if label.Parent and not label.IsLoaded then
				warn(("[Skin] Piece image not loaded: %s (%s) status=%s"):format(
					color .. ptype, image, lastStatus))
				label.Image = ""
				local glyph = createPieceLabel_glyph(color, ptype)
				glyph.Size = UDim2.fromScale(1, 1)
				glyph.Parent = label
			end
		end)
		return label
	end
	return createPieceLabel_glyph(color, ptype)
end

-- Text-glyph piece (used when a piece has no image, or its image fails to load)
createPieceLabel_glyph = function(color, ptype)
	local label = Instance.new("TextLabel")
	label.Name = "Piece_" .. color .. ptype
	label.BackgroundTransparency = 1
	label.Active = false
	label.Text = GLYPHS[color][ptype]
	label.TextScaled = true
	label.Font = Enum.Font.GothamBold
	local fb = SkinConfig.Fallback
	if color == "w" then
		label.TextColor3 = fb.WhitePieceColor
		label.TextStrokeColor3 = fb.WhitePieceStroke
	else
		label.TextColor3 = fb.BlackPieceColor
		label.TextStrokeColor3 = fb.BlackPieceStroke
	end
	label.TextStrokeTransparency = 0.6
	local padding = Instance.new("UIPadding")
	padding.PaddingTop = UDim.new(0.08, 0)
	padding.PaddingBottom = UDim.new(0.08, 0)
	padding.PaddingLeft = UDim.new(0.04, 0)
	padding.PaddingRight = UDim.new(0.04, 0)
	padding.Parent = label
	label.InputBegan:Connect(onPointerDown)
	return label
end

-- The Duck variant's blocker: SkinConfig.Duck.Image, or an emoji while
-- that is empty or fails to load
createDuckLabel = function()
	local function emoji()
		local text = Instance.new("TextLabel")
		text.Name = "Duck"
		text.BackgroundTransparency = 1
		text.Active = false
		text.Text = "\u{1F986}"
		text.TextScaled = true
		text.InputBegan:Connect(onPointerDown)
		return text
	end

	local image = SkinConfig.Duck and SkinConfig.Duck.Image or ""
	if image == "" then
		return emoji()
	end
	local label = Instance.new("ImageLabel")
	label.Name = "Duck"
	label.BackgroundTransparency = 1
	label.Active = false
	label.Image = image
	label.ScaleType = Enum.ScaleType.Fit
	label.InputBegan:Connect(onPointerDown)
	task.delay(4, function()
		if label.Parent and not label.IsLoaded then
			warn("[Duck] Image not loaded: " .. image)
			label.Image = ""
			local fallback = emoji()
			fallback.Size = UDim2.fromScale(1, 1)
			fallback.ZIndex = label.ZIndex
			fallback.Parent = label
		end
	end)
	return label
end

----------------------------------------------------------------
-- Sprite-sheet animation loop
----------------------------------------------------------------

if sheet and sheet.FrameCount > 1 then
	RunService.Heartbeat:Connect(function()
		local now = os.clock()
		for _, entry in animatedPieces do
			if entry.label.Parent then
				local frame = math.floor((now + entry.phase) * sheet.FramesPerSecond) % sheet.FrameCount
				local col = frame % sheet.Columns
				local row = math.floor(frame / sheet.Columns)
				entry.label.ImageRectOffset = Vector2.new(col * frameW, row * frameH)
			end
		end
	end)
end

----------------------------------------------------------------
-- State from the server
----------------------------------------------------------------

-- Match controls (clocks, buttons, draw-offer modal) driven by pushes
local function updateMatchControls()
	if not state then
		return
	end
	local playing = state.phase == "playing"
	local ended = state.phase == "ended"
	drawButton.Visible = playing
	resignButton.Visible = playing
	newGameButton.Visible = ended
	menuButton.Visible = ended
	drawButton.Text = if state.drawOfferBy == state.yourColor then "Draw offered" else "Offer Draw"
	drawOverlay.Visible = playing
		and state.drawOfferBy ~= nil
		and state.drawOfferBy ~= state.yourColor
	if state.clocks then
		clockSnapshot = {
			w = state.clocks.w,
			b = state.clocks.b,
			activeColor = state.activeColor,
			running = state.clockRunning and playing,
			playing = playing,
			myColor = state.yourColor or "w",
			at = os.clock(),
		}
	else
		clockSnapshot = nil
	end
	updateClocks()
end

local function applyState(newState)
	local phase = newState and newState.phase
	if phase ~= "playing" and phase ~= "ended" then
		-- Menu or searching: the main menu owns the screen.
		gui.Enabled = false
		state = nil
		partnerUI.frame.Visible = false
		history = {}
		viewIndex = nil
		clockSnapshot = nil
		return
	end
	gui.Enabled = true
	local prev = state
	state = newState

	-- Refresh per-side skins for this match (the opponent's skin is
	-- included in every state push).
	mySkin = SkinConfig.Skins[player:GetAttribute("ChessEquippedSkin")] or skin
	oppSkin = SkinConfig.Skins[newState.opponentSkin] or skin
	applyBoardSkin()

	local newMatch = prev == nil
		or (prev.phase == "ended" and newState.phase == "playing")
		or (newState.ply == 0 and #history > 1)
	if newMatch then
		-- Seat the player at the bottom (also fixes the board staying
		-- flipped after a game as Black)
		perspective = newState.yourColor or "w"
	end
	local listChanged = updateHistory(prev, newState, newMatch)

	-- Bughouse: a push caused by the PARTNER's board (same ply and turn
	-- here) must not drop your current selection or replay the last slide
	local partnerOnly = newState.bughouse ~= nil and prev ~= nil and not newMatch
		and prev.ply == newState.ply and prev.turn == newState.turn
		and prev.phase == "playing" and newState.phase == "playing"
	if not partnerOnly then
		selected = nil
		selectedDrop = nil
		pendingPromotion = nil
		promoOverlay.Visible = false
	end
	layout()
	-- Don't replay the piece slide when only the duck moved
	local duckPlaced = prev ~= nil and prev.awaitingDuck and not newState.awaitingDuck
		and newState.phase == "playing"
	-- Dice Chess: a skipped turn must not replay the previous move
	local passed = newState.dice ~= nil and prev ~= nil and prev.ply == newState.ply
	renderPieces(prev ~= nil and not newMatch and not duckPlaced and not passed and not partnerOnly)
	partnerRender()
	renderHighlights()
	updateStatus()
	updateMatchControls()
	updateCards()
	if newState.skipped then
		showToast((if newState.turn == newState.yourColor then "You have" else "Your opponent has")
			.. " no legal move \u{2014} turn skipped")
	end
	if listChanged then
		rebuildMoveList()
	else
		refreshMoveButtons()
	end
	if newState.phase == "ended" then
		-- ratings are updated around the same time as the final push
		task.delay(1.5, updateCards)
	end
end

if gameStateEvent then
	gameStateEvent.OnClientEvent:Connect(applyState)
end

-- Watch for viewport changes (device rotation, window resize)
local function watchCamera()
	local cam = workspace.CurrentCamera
	if cam then
		cam:GetPropertyChangedSignal("ViewportSize"):Connect(function()
			layout()
			renderPieces(false)
		end)
	end
end
workspace:GetPropertyChangedSignal("CurrentCamera"):Connect(function()
	watchCamera()
	layout()
	renderPieces(false)
end)
watchCamera()

layout()