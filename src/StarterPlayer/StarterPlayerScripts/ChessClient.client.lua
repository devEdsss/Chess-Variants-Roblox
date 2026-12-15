--[[
	ChessClient: builds and drives the chess board UI.
	Location: StarterPlayer.StarterPlayerScripts.ChessClient (LocalScript)

	The client never runs the rules engine. The server sends the full visible
	state (board, turn, last move, legal moves, status) via the GameState
	remote; this script only renders it, collects input, and sends move
	requests via the RequestMove remote.

	Features:
	- Tap-to-move and drag-and-drop input (mouse and touch)
	- Legal move dots / capture rings, selected square, last move, check
	- Board auto-flips for the Black player (plus a manual flip button)
	- Promotion picker modal
	- Skins from SkinConfig, including animated sprite-sheet pieces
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

-- Resolve the active skin (fall back to the first defined skin)
local skinName = SkinConfig.ActiveSkin
local skin = SkinConfig.Skins[skinName]
if not skin then
	skinName, skin = next(SkinConfig.Skins)
end
assert(skin, "SkinConfig defines no skins")
local sheet = skin.SpriteSheet
local frameW = sheet and sheet.SheetSize.X / sheet.Columns or 0
local frameH = sheet and sheet.SheetSize.Y / sheet.Rows or 0

local palette = SkinConfig.Palette
local boardCfg = SkinConfig.Board
local hl = boardCfg.Highlights

local GLYPHS = {
	w = { K = "♔", Q = "♕", R = "♖", B = "♗", N = "♘", P = "♙" },
	b = { K = "♚", Q = "♛", R = "♜", B = "♝", N = "♞", P = "♟" },
}
local FILES = { "a", "b", "c", "d", "e", "f", "g", "h" }
local PROMOTION_TYPES = { "Q", "R", "B", "N" }
local PROMOTION_NAMES = { Q = "Queen", R = "Rook", B = "Bishop", N = "Knight" }

-- Runtime state (everything below is driven by the server's state pushes)
local state = nil
local selected = nil -- { file, rank } of the currently selected piece
local perspective = "w" -- which side sits at the bottom of the screen
local flippedForBlack = false
local squareSize = 60
local pieceLabels = {} -- [boardIndex] = piece label
local animatedPieces = {} -- sprite-sheet entries { label, phase }
local dragging = nil -- { file, rank, label }
local pendingPromotion = nil -- { from, to } while the picker is open

-- Forward declarations (these reference each other)
local createPieceLabel
local createPieceLabel_glyph
local onPointerDown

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

----------------------------------------------------------------
-- UI construction
----------------------------------------------------------------

local gui = Instance.new("ScreenGui")
gui.Name = "ChessUI"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 10
-- The main menu owns the screen until a match or search starts.
gui.Enabled = false
gui.Parent = playerGui

local root = Instance.new("Frame")
root.Name = "Root"
root.Size = UDim2.fromScale(1, 1)
root.BackgroundColor3 = palette.Background
root.BorderSizePixel = 0
root.Parent = gui

local topBar = Instance.new("Frame")
topBar.Name = "TopBar"
topBar.Size = UDim2.new(1, 0, 0, 56)
topBar.BackgroundColor3 = palette.Panel
local statusLabel = Instance.new("TextLabel")
statusLabel.Name = "Status"
statusLabel.BackgroundTransparency = 1
statusLabel.Position = UDim2.new(0, 12, 0, 8)
statusLabel.Size = UDim2.new(0.6, -12, 0, 24)
statusLabel.TextXAlignment = Enum.TextXAlignment.Left
statusLabel.Font = Enum.Font.GothamBold
statusLabel.TextSize = 18
statusLabel.TextColor3 = palette.Text
statusLabel.Text = "Waiting for the server…"
statusLabel.Parent = topBar

local infoLabel = Instance.new("TextLabel")
infoLabel.Name = "Info"
infoLabel.BackgroundTransparency = 1
infoLabel.Position = UDim2.new(0, 12, 0, 32)
infoLabel.Size = UDim2.new(0.6, -12, 0, 16)
infoLabel.TextXAlignment = Enum.TextXAlignment.Left
infoLabel.Font = Enum.Font.Gotham
infoLabel.TextSize = 13
infoLabel.TextColor3 = palette.Accent
infoLabel.Text = ""
infoLabel.Parent = topBar

-- Clock display (both clocks live in the top bar; the active one is
-- resynced by every server push and counted down locally in between)
local clockHolder = Instance.new("Frame")
clockHolder.Name = "Clocks"
clockHolder.BackgroundTransparency = 1
clockHolder.AnchorPoint = Vector2.new(0.5, 0)
clockHolder.Position = UDim2.new(0.5, 0, 0, 14)
clockHolder.Size = UDim2.fromOffset(260, 28)
clockHolder.Parent = topBar

local whiteClockLabel = Instance.new("TextLabel")
whiteClockLabel.Name = "WhiteClock"
whiteClockLabel.BackgroundTransparency = 1
whiteClockLabel.Size = UDim2.new(0.5, -6, 1, 0)
whiteClockLabel.Font = Enum.Font.GothamBold
whiteClockLabel.TextSize = 16
whiteClockLabel.TextXAlignment = Enum.TextXAlignment.Right
whiteClockLabel.TextColor3 = palette.Text
whiteClockLabel.Text = ""
whiteClockLabel.Parent = clockHolder

local blackClockLabel = Instance.new("TextLabel")
blackClockLabel.Name = "BlackClock"
blackClockLabel.BackgroundTransparency = 1
blackClockLabel.Position = UDim2.new(0.5, 6, 0, 0)
blackClockLabel.Size = UDim2.new(0.5, -6, 1, 0)
blackClockLabel.Font = Enum.Font.GothamBold
blackClockLabel.TextSize = 16
blackClockLabel.TextXAlignment = Enum.TextXAlignment.Left
blackClockLabel.TextColor3 = palette.Text
blackClockLabel.Text = ""
blackClockLabel.Parent = clockHolder

local function makeTopButton(name: string, text: string, order: number)
	local btn = Instance.new("TextButton")
	btn.Name = name
	btn.BackgroundColor3 = palette.Background
	btn.Size = UDim2.fromOffset(96, 34)
	btn.Position = UDim2.new(1, -12 - (order - 1) * 104, 0.5, 0)
	btn.AnchorPoint = Vector2.new(1, 0.5)
	btn.Font = Enum.Font.GothamMedium
	btn.TextSize = 14
	btn.TextColor3 = palette.Accent
	btn.Text = text
	btn.AutoButtonColor = true
	btn.LayoutOrder = order
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = btn
	btn.Parent = topBar
	return btn
end

local menuButton = makeTopButton("Menu", "Menu", 0)
local flipButton = makeTopButton("Flip", "Flip", 2)
local newGameButton = makeTopButton("NewGame", "New Game", 1)
local resignButton = makeTopButton("Resign", "Resign", 3)
local drawButton = makeTopButton("Draw", "Offer Draw", 4)
menuButton.Visible = false
newGameButton.Visible = false
resignButton.Visible = false
drawButton.Visible = false

local board = Instance.new("Frame")
board.Name = "Board"
board.BackgroundColor3 = boardCfg.BorderColor
board.BorderSizePixel = 0
board.AnchorPoint = Vector2.new(0.5, 0)
board.Parent = root

-- 8x8 grid of square frames with highlight overlays
local squareByIndex = {} -- [boardIndex] = { file, rank, frame, overlays... }
for rank = 1, 8 do
	for file = 1, 8 do
		local sq = Instance.new("Frame")
		sq.Name = FILES[file] .. rank
		local isLight = (file + rank) % 2 == 1
		sq.BackgroundColor3 = if isLight then boardCfg.LightSquare else boardCfg.DarkSquare
		sq.BorderSizePixel = 0
		sq.ZIndex = 1

		local lastTint = Instance.new("Frame")
		lastTint.Name = "LastMoveTint"
		lastTint.Size = UDim2.fromScale(1, 1)
		lastTint.BackgroundColor3 = hl.LastMove.Color
		lastTint.BackgroundTransparency = hl.LastMove.Transparency
		lastTint.BorderSizePixel = 0
		lastTint.Visible = false
		lastTint.Parent = sq

		local checkTint = Instance.new("Frame")
		checkTint.Name = "CheckTint"
		checkTint.Size = UDim2.fromScale(1, 1)
		checkTint.BackgroundColor3 = hl.Check.Color
		checkTint.BackgroundTransparency = hl.Check.Transparency
		checkTint.BorderSizePixel = 0
		checkTint.Visible = false
		checkTint.Parent = sq

		local moveDot = Instance.new("Frame")
		moveDot.Name = "MoveDot"
		moveDot.AnchorPoint = Vector2.new(0.5, 0.5)
		moveDot.Position = UDim2.fromScale(0.5, 0.5)
		moveDot.Size = UDim2.fromScale(0.32, 0.32)
		moveDot.BackgroundColor3 = hl.LegalMove.Color
		moveDot.BackgroundTransparency = hl.LegalMove.Transparency
		moveDot.BorderSizePixel = 0
		moveDot.Visible = false
		local dotCorner = Instance.new("UICorner")
		dotCorner.CornerRadius = UDim.new(1, 0)
		dotCorner.Parent = moveDot
		moveDot.Parent = sq

		local captureRing = Instance.new("Frame")
		captureRing.Name = "CaptureRing"
		captureRing.AnchorPoint = Vector2.new(0.5, 0.5)
		captureRing.Position = UDim2.fromScale(0.5, 0.5)
		captureRing.Size = UDim2.fromScale(0.92, 0.92)
		captureRing.BackgroundTransparency = 1
		captureRing.BorderSizePixel = 0
		captureRing.Visible = false
		local ringStroke = Instance.new("UIStroke")
		ringStroke.Color = hl.Capture.Color
		ringStroke.Transparency = hl.Capture.Transparency
		ringStroke.Thickness = hl.Capture.Thickness
		ringStroke.Parent = captureRing
		captureRing.Parent = sq

		local selStroke = Instance.new("UIStroke")
		selStroke.Name = "SelectedStroke"
		selStroke.Color = hl.Selected.Color
		selStroke.Thickness = hl.Selected.Thickness
		selStroke.Enabled = false
		selStroke.Parent = sq

		squareByIndex[boardIndex(file, rank)] = {
			file = file,
			rank = rank,
			frame = sq,
			lastTint = lastTint,
			checkTint = checkTint,
			moveDot = moveDot,
			captureRing = captureRing,
			selStroke = selStroke,
		}
		sq.Parent = board
	end
end

-- Coordinate labels on the board border
local fileLabels = {}
local rankLabels = {}
for i = 1, 8 do
	local f = Instance.new("TextLabel")
	f.Name = "File" .. i
	f.BackgroundTransparency = 1
	f.AnchorPoint = Vector2.new(0.5, 0.5)
	f.Font = Enum.Font.GothamMedium
	f.TextColor3 = boardCfg.CoordinateColor
	f.ZIndex = 3
	f.Parent = board
	table.insert(fileLabels, f)

	local r = Instance.new("TextLabel")
	r.Name = "Rank" .. i
	r.BackgroundTransparency = 1
	r.AnchorPoint = Vector2.new(0.5, 0.5)
	r.Font = Enum.Font.GothamMedium
	r.TextColor3 = boardCfg.CoordinateColor
	r.ZIndex = 3
	r.Parent = board
	table.insert(rankLabels, r)
end

-- Promotion picker modal
local promoOverlay = Instance.new("Frame")
promoOverlay.Name = "PromotionOverlay"
promoOverlay.Size = UDim2.fromScale(1, 1)
promoOverlay.BackgroundColor3 = Color3.new(0, 0, 0)
promoOverlay.BackgroundTransparency = 0.45
promoOverlay.BorderSizePixel = 0
promoOverlay.ZIndex = 50
promoOverlay.Active = true -- sinks input while open
promoOverlay.Visible = false
promoOverlay.Parent = root

local promoPanel = Instance.new("Frame")
promoPanel.Name = "PromotionPanel"
promoPanel.AnchorPoint = Vector2.new(0.5, 0.5)
promoPanel.Position = UDim2.fromScale(0.5, 0.5)
promoPanel.Size = UDim2.fromScale(0.75, 0.32)
promoPanel.BackgroundColor3 = palette.Panel
promoPanel.BorderSizePixel = 0
local panelCorner = Instance.new("UICorner")
panelCorner.CornerRadius = UDim.new(0, 12)
panelCorner.Parent = promoPanel
local panelSize = Instance.new("UISizeConstraint")
panelSize.MaxSize = Vector2.new(460, 230)
panelSize.MinSize = Vector2.new(260, 170)
panelSize.Parent = promoPanel
promoPanel.Parent = promoOverlay

local promoTitle = Instance.new("TextLabel")
promoTitle.Name = "Title"
promoTitle.BackgroundTransparency = 1
promoTitle.Position = UDim2.new(0, 12, 0, 8)
promoTitle.Size = UDim2.new(1, -24, 0, 24)
promoTitle.Font = Enum.Font.GothamBold
promoTitle.TextSize = 18
promoTitle.TextColor3 = palette.Text
promoTitle.Text = "Choose a promotion"
promoTitle.Parent = promoPanel

local promoButtonsHolder = Instance.new("Frame")
promoButtonsHolder.Name = "Buttons"
promoButtonsHolder.BackgroundTransparency = 1
promoButtonsHolder.Position = UDim2.new(0, 12, 0, 40)
promoButtonsHolder.Size = UDim2.new(1, -24, 1, -52)
promoButtonsHolder.Parent = promoPanel

local promoList = Instance.new("UIListLayout")
promoList.FillDirection = Enum.FillDirection.Horizontal
promoList.HorizontalAlignment = Enum.HorizontalAlignment.Center
promoList.VerticalAlignment = Enum.VerticalAlignment.Center
promoList.Padding = UDim.new(0, 10)
promoList.SortOrder = Enum.SortOrder.LayoutOrder
promoList.Parent = promoButtonsHolder

local promoButtons = {}

-- Draw offer modal (shown when the opponent offers a draw)
local drawOverlay = Instance.new("Frame")
drawOverlay.Name = "DrawOverlay"
drawOverlay.Size = UDim2.fromScale(1, 1)
drawOverlay.BackgroundColor3 = Color3.new(0, 0, 0)
drawOverlay.BackgroundTransparency = 0.45
drawOverlay.BorderSizePixel = 0
drawOverlay.ZIndex = 60
drawOverlay.Active = true -- sinks input while open
drawOverlay.Visible = false
drawOverlay.Parent = root

local drawPanel = Instance.new("Frame")
drawPanel.Name = "DrawPanel"
drawPanel.AnchorPoint = Vector2.new(0.5, 0.5)
drawPanel.Position = UDim2.fromScale(0.5, 0.5)
drawPanel.Size = UDim2.fromScale(0.7, 0.24)
drawPanel.BackgroundColor3 = palette.Panel
drawPanel.BorderSizePixel = 0
local drawPanelCorner = Instance.new("UICorner")
drawPanelCorner.CornerRadius = UDim.new(0, 12)
drawPanelCorner.Parent = drawPanel
local drawPanelSize = Instance.new("UISizeConstraint")
drawPanelSize.MaxSize = Vector2.new(420, 200)
drawPanelSize.MinSize = Vector2.new(280, 150)
drawPanelSize.Parent = drawPanel
drawPanel.Parent = drawOverlay

local drawTitle = Instance.new("TextLabel")
drawTitle.Name = "Title"
drawTitle.BackgroundTransparency = 1
drawTitle.Position = UDim2.new(0, 12, 0, 10)
drawTitle.Size = UDim2.new(1, -24, 0, 24)
drawTitle.Font = Enum.Font.GothamBold
drawTitle.TextSize = 18
drawTitle.TextColor3 = palette.Text
drawTitle.Text = "Draw offer"
drawTitle.Parent = drawPanel

local drawMessage = Instance.new("TextLabel")
drawMessage.Name = "Message"
drawMessage.BackgroundTransparency = 1
drawMessage.Position = UDim2.new(0, 12, 0, 38)
drawMessage.Size = UDim2.new(1, -24, 0, 20)
drawMessage.Font = Enum.Font.Gotham
drawMessage.TextSize = 14
drawMessage.TextColor3 = palette.Accent
drawMessage.Text = "Your opponent offers a draw."
drawMessage.Parent = drawPanel

local drawButtonsHolder = Instance.new("Frame")
drawButtonsHolder.Name = "Buttons"
drawButtonsHolder.BackgroundTransparency = 1
drawButtonsHolder.Position = UDim2.new(0, 12, 1, -56)
drawButtonsHolder.Size = UDim2.new(1, -24, 0, 44)
drawButtonsHolder.Parent = drawPanel

local drawButtonList = Instance.new("UIListLayout")
drawButtonList.FillDirection = Enum.FillDirection.Horizontal
drawButtonList.HorizontalAlignment = Enum.HorizontalAlignment.Center
drawButtonList.VerticalAlignment = Enum.VerticalAlignment.Center
drawButtonList.Padding = UDim.new(0, 10)
drawButtonList.Parent = drawButtonsHolder

local function makeDrawResponseButton(name: string, text: string)
	local btn = Instance.new("TextButton")
	btn.Name = name
	btn.BackgroundColor3 = palette.Background
	btn.Size = UDim2.fromOffset(110, 40)
	btn.Font = Enum.Font.GothamMedium
	btn.TextSize = 14
	btn.TextColor3 = palette.Accent
	btn.Text = text
	btn.AutoButtonColor = true
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, 6)
	corner.Parent = btn
	btn.Parent = drawButtonsHolder
	return btn
end

local acceptDrawButton = makeDrawResponseButton("AcceptDraw", "Accept")
local declineDrawButton = makeDrawResponseButton("DeclineDraw", "Decline")

----------------------------------------------------------------
-- Clock countdown
----------------------------------------------------------------

-- Snapshot of the server clocks at the last state push
local clockSnapshot = nil -- { w, b, activeColor, running, at }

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

local function updateClocks()
	if not clockSnapshot then
		whiteClockLabel.Text = ""
		blackClockLabel.Text = ""
		return
	end
	local snap = clockSnapshot
	local elapsed = snap.running and (os.clock() - snap.at) or 0
	local white, black = snap.w, snap.b
	if snap.activeColor == "w" then
		white = math.max(white - elapsed, 0)
	else
		black = math.max(black - elapsed, 0)
	end
	whiteClockLabel.Text = "White " .. formatClock(white)
	blackClockLabel.Text = "Black " .. formatClock(black)
	whiteClockLabel.TextTransparency = snap.activeColor == "w" and 0 or 0.45
	blackClockLabel.TextTransparency = snap.activeColor == "b" and 0 or 0.45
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
	for col = 0, 7 do
		fileLabels[col + 1].Text = if perspective == "w" then FILES[col + 1] else FILES[8 - col]
	end
	for row = 0, 7 do
		rankLabels[row + 1].Text = if perspective == "w" then tostring(8 - row) else tostring(row + 1)
	end
end

local function layout()
	local cam = workspace.CurrentCamera
	local vp = cam and cam.ViewportSize or Vector2.new(1024, 768)
	local border = boardCfg.BorderSize
	local topSpace = 64 -- top bar plus a margin
	local available = math.min(vp.X * 0.95, vp.Y - topSpace - 8)
	local inner = math.max(available - border * 2, 128)
	squareSize = inner / 8
	local boardSize = inner + border * 2
	board.Size = UDim2.fromOffset(boardSize, boardSize)
	board.Position = UDim2.new(0.5, 0, 0, topSpace + math.max(4, (vp.Y - topSpace - boardSize) / 2))

	for _, sq in squareByIndex do
		local col, row = gridPos(sq.file, sq.rank)
		sq.frame.Position = UDim2.fromOffset(border + col * squareSize, border + row * squareSize)
		sq.frame.Size = UDim2.fromOffset(squareSize, squareSize)
	end

	local coordSize = math.clamp(squareSize * 0.2, 9, 16)
	for col = 0, 7 do
		local f = fileLabels[col + 1]
		f.TextSize = coordSize
		f.Size = UDim2.fromOffset(squareSize, coordSize + 4)
		f.Position = UDim2.fromOffset(border + (col + 0.5) * squareSize, boardSize - border / 2)
	end
	for row = 0, 7 do
		local r = rankLabels[row + 1]
		r.TextSize = coordSize
		r.Size = UDim2.fromOffset(coordSize + 6, squareSize)
		r.Position = UDim2.fromOffset(border / 2, border + (row + 0.5) * squareSize)
	end

	updateCoordinateLabels()
end

----------------------------------------------------------------
-- Rendering
----------------------------------------------------------------

local function renderPieces(animate: boolean?)
	for _, label in pieceLabels do
		label:Destroy()
	end
	pieceLabels = {}
	animatedPieces = {}
	if not state then
		return
	end
	local lm = animate and state.lastMove or nil
	for i = 1, 64 do
		local code = state.board[i]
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
			if lm and file == lm.to.file and rank == lm.to.rank then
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
end

local function renderHighlights()
	for _, sq in squareByIndex do
		sq.lastTint.Visible = false
		sq.checkTint.Visible = false
		sq.moveDot.Visible = false
		sq.captureRing.Visible = false
		sq.selStroke.Enabled = false
	end
	if not state then
		return
	end
	local lm = state.lastMove
	if lm then
		local fromSq = squareByIndex[boardIndex(lm.from.file, lm.from.rank)]
		local toSq = squareByIndex[boardIndex(lm.to.file, lm.to.rank)]
		if fromSq then
			fromSq.lastTint.Visible = true
		end
		if toSq then
			toSq.lastTint.Visible = true
		end
	end
	if state.status == "check" or state.status == "checkmate" then
		-- Highlight the king of the side to move
		local kingCode = state.turn .. "K"
		for i = 1, 64 do
			if state.board[i] == kingCode then
				squareByIndex[i].checkTint.Visible = true
				break
			end
		end
	end
	if selected then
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

local function updateTopBar()
	if not state then
		statusLabel.Text = "Waiting for the server…"
		infoLabel.Text = ""
		return
	end
	local turnName = if state.turn == "w" then "White" else "Black"
	local text
	if state.status == "ongoing" then
		text = turnName .. " to move"
	elseif state.status == "check" then
		text = turnName .. " is in check"
	elseif state.statusDetail then
		text = state.status .. " — " .. state.statusDetail
	else
		text = state.status
	end
	statusLabel.Text = text
	local info = "You play " .. (if state.yourColor == "w" then "White" else "Black")
	if state.opponentName and state.opponentName ~= "" then
		info ..= " vs " .. state.opponentName
	end
	if state.timeControl then
		info ..= " · " .. state.timeControl.name .. " (" .. formatClock(state.timeControl.seconds) .. ")"
	end
	if state.practice then
		info ..= " · practice mode (move both sides)"
	end
	infoLabel.Text = info
end

----------------------------------------------------------------
-- Moves and the promotion picker
----------------------------------------------------------------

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
	for order, ptype in PROMOTION_TYPES do
		local btn = Instance.new("TextButton")
		btn.Name = "Promote" .. ptype
		btn.BackgroundColor3 = palette.Background
		btn.AutoButtonColor = true
		btn.LayoutOrder = order
		local corner = Instance.new("UICorner")
		corner.CornerRadius = UDim.new(0, 8)
		corner.Parent = btn

		local content = createPieceLabel(color, ptype)
		content.AnchorPoint = Vector2.new(0.5, 0.5)
		content.Position = UDim2.fromScale(0.5, 0.42)
		content.Size = UDim2.fromScale(0.8, 0.62)
		content.Parent = btn

		local name = Instance.new("TextLabel")
		name.BackgroundTransparency = 1
		name.AnchorPoint = Vector2.new(0.5, 1)
		name.Position = UDim2.fromScale(0.5, 0.94)
		name.Size = UDim2.fromScale(0.9, 0.2)
		name.Font = Enum.Font.GothamMedium
		name.TextSize = 13
		name.TextColor3 = palette.Accent
		name.Text = PROMOTION_NAMES[ptype]
		name.Parent = btn

		btn.Activated:Connect(function()
			promoOverlay.Visible = false
			local pending = pendingPromotion
			pendingPromotion = nil
			if pending then
				sendMove({ from = pending.from, to = pending.to, promotion = ptype })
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
		pendingPromotion = {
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
	if not state or pendingPromotion then
		return
	end
	local canMove = state.practice or state.yourColor == state.turn
	if not canMove then
		return
	end
	local code = state.board[boardIndex(file, rank)]
	local pieceColor = if code ~= "" then string.sub(code, 1, 1) else nil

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

flipButton.Activated:Connect(function()
	perspective = if perspective == "w" then "b" else "w"
	flippedForBlack = true -- manual flip overrides the auto-flip
	layout()
	renderPieces(false)
	renderHighlights()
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
	local imageSet = skin.Pieces[color == "w" and "White" or "Black"]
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
	local pad = Instance.new("UIPadding")
	pad.PaddingTop = UDim.new(0.08, 0)
	pad.PaddingBottom = UDim.new(0.08, 0)
	pad.PaddingLeft = UDim.new(0.04, 0)
	pad.PaddingRight = UDim.new(0.04, 0)
	pad.Parent = label
	label.InputBegan:Connect(onPointerDown)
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
	resignButton.Visible = playing
	drawButton.Visible = playing
	newGameButton.Visible = state.phase == "ended"
	menuButton.Visible = state.phase == "ended"
	if state.drawOfferBy == state.yourColor then
		drawButton.Text = "Offered…"
	elseif state.drawOfferBy then
		drawButton.Text = "Offer sent"
	else
		drawButton.Text = "Offer Draw"
	end
	drawOverlay.Visible = playing
		and state.drawOfferBy ~= nil
		and state.drawOfferBy ~= state.yourColor
	if state.clocks then
		clockSnapshot = {
			w = state.clocks.w,
			b = state.clocks.b,
			activeColor = state.activeColor,
			running = state.clockRunning and playing,
			at = os.clock(),
		}
	else
		clockSnapshot = nil
	end
	updateClocks()
end

local function applyState(newState, animate)
	local phase = newState and newState.phase
	if phase ~= "playing" and phase ~= "ended" then
		-- Menu or searching: the main menu owns the screen.
		gui.Enabled = false
		state = nil
		return
	end
	gui.Enabled = true
	local hadState = state ~= nil
	state = newState
	if state.yourColor == "b" and not flippedForBlack then
		perspective = "b"
		flippedForBlack = true
	end
	selected = nil
	pendingPromotion = nil
	promoOverlay.Visible = false
	layout()
	renderPieces(hadState and animate ~= false)
	renderHighlights()
	updateTopBar()
	updateMatchControls()
end

if gameStateEvent then
	gameStateEvent.OnClientEvent:Connect(function(newState)
		applyState(newState, true)
	end)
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
updateTopBar()