--[[
	MainMenu: the game's front-end menu.
	Location: StarterPlayer.StarterPlayerScripts.MainMenu (LocalScript)

	Top bar with avatar, display name, rating, and Shop / Leaderboard /
	Settings buttons. Mode cards, time-control buttons grouped into
	Bullet / Blitz / Rapid, a Ranked / Casual switch, a large Play
	button, and Play a Friend.

	Matchmaking: Play sends the selection to the server via FindGame.
	The menu hides itself whenever the GameState remote reports a match;
	it shows a searching panel (with Cancel) while the server reports
	the waiting phase, and reappears on the menu phase.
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

local palette = SkinConfig.Palette
local lockedColor = palette.Locked or Color3.fromRGB(217, 180, 91)

-- Selection state (defaults follow TimeControls defaults)
local selectedMode = "Classic"
local selectedCategory = TimeControls.DefaultCategory
local selectedPresetIndex = TimeControls.DefaultPresetIndex
local ranked = true

local MODE_CARDS = {
	{ Key = "Classic", Title = "Classic Chess", Desc = "Standard rules", Available = true },
	{ Key = "Chess960", Title = "Chess 960", Desc = "Coming soon", Available = false },
	{ Key = "Horde", Title = "Horde", Desc = "Coming soon", Available = false },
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
	b.Text = text
	b.Parent = parent
	return b
end

----------------------------------------------------------------
-- Screen and top bar
----------------------------------------------------------------

local gui = Instance.new("ScreenGui")
gui.Name = "ChessMenu"
gui.ResetOnSpawn = false
gui.IgnoreGuiInset = true
gui.DisplayOrder = 5
gui.Parent = playerGui

local root = Instance.new("Frame")
root.Name = "Root"
root.Size = UDim2.fromScale(1, 1)
root.BackgroundColor3 = palette.Background
root.BorderSizePixel = 0
root.Parent = gui

local topBar = Instance.new("Frame")
topBar.Name = "TopBar"
topBar.Size = UDim2.new(1, 0, 0, 60)
topBar.BackgroundColor3 = palette.Panel
topBar.BorderSizePixel = 0
topBar.Parent = root

local avatar = Instance.new("ImageLabel")
avatar.Name = "Avatar"
avatar.AnchorPoint = Vector2.new(0, 0.5)
avatar.Position = UDim2.new(0, 12, 0.5, 0)
avatar.Size = UDim2.fromOffset(42, 42)
avatar.BackgroundColor3 = palette.Background
avatar.Image = ""
round(avatar, 21)
avatar.Parent = topBar

local nameLabel = Instance.new("TextLabel")
nameLabel.Name = "Name"
nameLabel.BackgroundTransparency = 1
nameLabel.Position = UDim2.new(0, 62, 0, 8)
nameLabel.Size = UDim2.new(1, -380, 0, 22)
nameLabel.TextXAlignment = Enum.TextXAlignment.Left
nameLabel.Font = Enum.Font.GothamBold
nameLabel.TextSize = 18
nameLabel.TextColor3 = palette.Text
nameLabel.TextTruncate = Enum.TextTruncate.AtEnd
nameLabel.Text = player.DisplayName
nameLabel.Parent = topBar

local ratingLabel = Instance.new("TextLabel")
ratingLabel.Name = "Rating"
ratingLabel.BackgroundTransparency = 1
ratingLabel.Position = UDim2.new(0, 62, 0, 30)
ratingLabel.Size = UDim2.new(1, -380, 0, 18)
ratingLabel.TextXAlignment = Enum.TextXAlignment.Left
ratingLabel.Font = Enum.Font.GothamMedium
ratingLabel.TextSize = 13
ratingLabel.TextColor3 = lockedColor
ratingLabel.Text = "Rating " .. tostring(player:GetAttribute("ChessRating") or 1000)
ratingLabel.Parent = topBar

-- Right-aligned Shop / Leaderboard / Settings buttons
local topButtons = Instance.new("Frame")
topButtons.Name = "TopButtons"
topButtons.AnchorPoint = Vector2.new(1, 0.5)
topButtons.Position = UDim2.new(1, -12, 0.5, 0)
topButtons.Size = UDim2.fromOffset(310, 36)
topButtons.BackgroundTransparency = 1
topButtons.Parent = topBar

local topButtonsList = Instance.new("UIListLayout")
topButtonsList.FillDirection = Enum.FillDirection.Horizontal
topButtonsList.HorizontalAlignment = Enum.HorizontalAlignment.Right
topButtonsList.VerticalAlignment = Enum.VerticalAlignment.Center
topButtonsList.Padding = UDim.new(0, 7)
topButtonsList.SortOrder = Enum.SortOrder.LayoutOrder
topButtonsList.Parent = topButtons

-- Toast for not-yet-implemented features
local toast = Instance.new("TextLabel")
toast.Name = "Toast"
toast.AnchorPoint = Vector2.new(0.5, 0)
toast.Position = UDim2.new(0.5, 0, 0, 70)
toast.Size = UDim2.fromOffset(280, 34)
toast.BackgroundColor3 = palette.Panel
toast.Font = Enum.Font.GothamMedium
toast.TextSize = 14
toast.TextColor3 = palette.Text
toast.Visible = false
toast.ZIndex = 40
round(toast, 8)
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

local function makeTopButton(name, text)
	local b = makeButton(topButtons, name, text, 13)
	b.Size = UDim2.fromOffset(96, 34)
	b.BackgroundColor3 = palette.Background
	b.TextColor3 = palette.Accent
	round(b, 8)
	return b
end

local shopButton = makeTopButton("Shop", "Shop")
local leaderboardButton = makeTopButton("Leaderboard", "Leaderboard")
local settingsButton = makeTopButton("Settings", "Settings")

shopButton.Activated:Connect(function()
	showToast("The shop is coming soon")
end)
leaderboardButton.Activated:Connect(function()
	showToast("The leaderboard is coming soon")
end)
settingsButton.Activated:Connect(function()
	showToast("Settings are coming soon")
end)

----------------------------------------------------------------
-- Scrollable content
----------------------------------------------------------------

local content = Instance.new("ScrollingFrame")
content.Name = "Content"
content.AnchorPoint = Vector2.new(0.5, 0)
content.Position = UDim2.new(0.5, 0, 0, 68)
content.Size = UDim2.new(1, -24, 1, -76)
content.BackgroundTransparency = 1
content.BorderSizePixel = 0
content.ScrollBarThickness = 4
content.ScrollingDirection = Enum.ScrollingDirection.Y
content.CanvasSize = UDim2.new()
content.AutomaticCanvasSize = Enum.AutomaticSize.Y
content.Parent = root

local contentCap = Instance.new("UISizeConstraint")
contentCap.MaxSize = Vector2.new(720, math.huge)
contentCap.Parent = content

local contentList = Instance.new("UIListLayout")
contentList.FillDirection = Enum.FillDirection.Vertical
contentList.Padding = UDim.new(0, 18)
contentList.SortOrder = Enum.SortOrder.LayoutOrder
contentList.Parent = content

local contentPad = Instance.new("UIPadding")
contentPad.PaddingTop = UDim.new(0, 6)
contentPad.PaddingBottom = UDim.new(0, 24)
contentPad.Parent = content

local function section(order, title)
	local holder = Instance.new("Frame")
	holder.Name = "Section" .. order
	holder.BackgroundTransparency = 1
	holder.Size = UDim2.new(1, 0, 0, 0)
	holder.AutomaticSize = Enum.AutomaticSize.Y
	holder.LayoutOrder = order
	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 10)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = holder
	holder.Parent = content
	local titleLabel = makeLabel(holder, "Title", title, 16, Enum.Font.GothamBold, palette.Accent)
	titleLabel.TextXAlignment = Enum.TextXAlignment.Left
	return holder
end

----------------------------------------------------------------
-- Mode cards
----------------------------------------------------------------

local modeSection = section(1, "Choose a mode")

local cardsHolder = Instance.new("Frame")
cardsHolder.Name = "Cards"
cardsHolder.BackgroundTransparency = 1
cardsHolder.Size = UDim2.new(1, 0, 0, 0)
cardsHolder.AutomaticSize = Enum.AutomaticSize.Y
cardsHolder.LayoutOrder = 2
local cardsList = Instance.new("UIListLayout")
cardsList.FillDirection = Enum.FillDirection.Horizontal
cardsList.HorizontalAlignment = Enum.HorizontalAlignment.Center
cardsList.Padding = UDim.new(0, 10)
cardsList.SortOrder = Enum.SortOrder.LayoutOrder
cardsList.Parent = cardsHolder
cardsHolder.Parent = modeSection

local modeCardButtons = {}

local function refreshModeCards()
	for _, entry in modeCardButtons do
		local data = entry.data
		local selected = data.Available and data.Key == selectedMode
		entry.stroke.Enabled = selected
		entry.title.TextColor3 = if data.Available then palette.Text else lockedColor
		entry.desc.TextColor3 = if data.Available then palette.Accent else lockedColor
		entry.button.AutoButtonColor = data.Available
	end
end

for order, data in MODE_CARDS do
	local card = makeButton(cardsHolder, "Mode_" .. data.Key, "")
	card.BackgroundColor3 = palette.Panel
	card.Size = UDim2.new(0.31, 0, 0, 104)
	card.LayoutOrder = order
	card.Text = ""
	card.AutoButtonColor = false
	round(card, 12)

	local stroke = Instance.new("UIStroke")
	stroke.Color = palette.Accent
	stroke.Thickness = 2
	stroke.Enabled = false
	stroke.Parent = card

	local title = Instance.new("TextLabel")
	title.BackgroundTransparency = 1
	title.Position = UDim2.new(0, 10, 0, 14)
	title.Size = UDim2.new(1, -20, 0, 20)
	title.Font = Enum.Font.GothamBold
	title.TextSize = 16
	title.Text = data.Title
	title.Parent = card

	local desc = Instance.new("TextLabel")
	desc.BackgroundTransparency = 1
	desc.Position = UDim2.new(0, 10, 1, -34)
	desc.Size = UDim2.new(1, -20, 0, 18)
	desc.Font = Enum.Font.GothamMedium
	desc.TextSize = 13
	desc.Text = data.Desc
	desc.Parent = card

	table.insert(modeCardButtons, { button = card, stroke = stroke, title = title, desc = desc, data = data })

	card.Activated:Connect(function()
		if data.Available then
			selectedMode = data.Key
			refreshModeCards()
		else
			showToast(data.Title .. " is coming soon")
		end
	end)
end
refreshModeCards()

----------------------------------------------------------------
-- Time controls
----------------------------------------------------------------

local timeSection = section(2, "Time control")

local timeButtons = {} -- [categoryName][presetIndex] = button

local function refreshTimeButtons()
	for categoryName, presets in timeButtons do
		for index, btn in presets do
			local selected = categoryName == selectedCategory and index == selectedPresetIndex
			if selected then
				btn.BackgroundColor3 = palette.Accent
				btn.TextColor3 = palette.Background
			else
				btn.BackgroundColor3 = palette.Panel
				btn.TextColor3 = palette.Text
			end
		end
	end
end

for catOrder, category in TimeControls.Categories do
	local holder = Instance.new("Frame")
	holder.Name = "Category_" .. category.Name
	holder.BackgroundTransparency = 1
	holder.Size = UDim2.new(1, 0, 0, 0)
	holder.AutomaticSize = Enum.AutomaticSize.Y
	holder.LayoutOrder = catOrder + 1
	local list = Instance.new("UIListLayout")
	list.Padding = UDim.new(0, 8)
	list.SortOrder = Enum.SortOrder.LayoutOrder
	list.Parent = holder
	holder.Parent = timeSection

	local header = makeLabel(holder, "Header", category.Name, 14, Enum.Font.GothamBold, palette.Accent)
	header.TextXAlignment = Enum.TextXAlignment.Left
	header.LayoutOrder = 1

	local row = Instance.new("Frame")
	row.BackgroundTransparency = 1
	row.Size = UDim2.new(1, 0, 0, 44)
	row.LayoutOrder = 2
	local rowList = Instance.new("UIListLayout")
	rowList.FillDirection = Enum.FillDirection.Horizontal
	rowList.Padding = UDim.new(0, 8)
	rowList.SortOrder = Enum.SortOrder.LayoutOrder
	rowList.Parent = row
	row.Parent = holder

	timeButtons[category.Name] = {}
	for presetIndex, preset in category.Presets do
		local btn = makeButton(row, "Time_" .. category.Name .. "_" .. presetIndex, preset.Label, 14)
		btn.Size = UDim2.new(0.31, 0, 1, 0)
		btn.LayoutOrder = presetIndex
		btn.BackgroundColor3 = palette.Panel
		btn.TextColor3 = palette.Text
		round(btn, 10)
		timeButtons[category.Name][presetIndex] = btn

		btn.Activated:Connect(function()
			selectedCategory = category.Name
			selectedPresetIndex = presetIndex
			refreshTimeButtons()
		end)
	end
end
refreshTimeButtons()

----------------------------------------------------------------
-- Ranked / Casual switch
----------------------------------------------------------------

local rankedSection = section(3, "Game type")

local toggleHolder = Instance.new("Frame")
toggleHolder.Name = "RankedToggle"
toggleHolder.BackgroundColor3 = palette.Panel
toggleHolder.Size = UDim2.new(1, 0, 0, 48)
toggleHolder.LayoutOrder = 2
round(toggleHolder, 12)
toggleHolder.Parent = rankedSection

local rankedButton = makeButton(toggleHolder, "Ranked", "Ranked", 15, Enum.Font.GothamBold)
rankedButton.Position = UDim2.new(0, 6, 0, 6)
rankedButton.Size = UDim2.new(0.5, -6, 1, -12)
round(rankedButton, 10)

local casualButton = makeButton(toggleHolder, "Casual", "Casual", 15, Enum.Font.GothamBold)
casualButton.Position = UDim2.new(0.5, 0, 0, 6)
casualButton.Size = UDim2.new(0.5, -6, 1, -12)
round(casualButton, 10)

local function refreshRankedToggle()
	local active, inactive = if ranked then rankedButton else casualButton, if ranked then casualButton else rankedButton
	active.BackgroundColor3 = palette.Accent
	active.TextColor3 = palette.Background
	inactive.BackgroundColor3 = palette.Panel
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

----------------------------------------------------------------
-- Play and Play a Friend
----------------------------------------------------------------

local playSection = section(4, "")

local playButton = makeButton(playSection, "Play", "Play", 20, Enum.Font.GothamBold)
playButton.BackgroundColor3 = palette.Accent
playButton.TextColor3 = palette.Background
playButton.Size = UDim2.new(1, 0, 0, 56)
playButton.LayoutOrder = 2
round(playButton, 12)

local friendButton = makeButton(playSection, "PlayFriend", "Play a Friend", 16)
friendButton.BackgroundTransparency = 1
friendButton.TextColor3 = palette.Accent
friendButton.Size = UDim2.new(1, 0, 0, 48)
friendButton.LayoutOrder = 3
round(friendButton, 12)
local friendStroke = Instance.new("UIStroke")
friendStroke.Color = palette.Accent
friendStroke.Thickness = 1.5
friendStroke.Parent = friendButton

friendButton.Activated:Connect(function()
	showToast("Friend challenges are coming soon")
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
searchPanel.Parent = root

local searchCap = Instance.new("UISizeConstraint")
searchCap.MaxSize = Vector2.new(420, 240)
searchCap.MinSize = Vector2.new(280, 180)
searchCap.Parent = searchPanel

local searchTitle = makeLabel(searchPanel, "Title", "Searching for a game", 20, Enum.Font.GothamBold, palette.Text)
searchTitle.Position = UDim2.new(0, 16, 0, 18)
searchTitle.Size = UDim2.new(1, -32, 0, 26)

local searchInfo = makeLabel(searchPanel, "Info", "", 14, Enum.Font.GothamMedium, palette.Accent)
searchInfo.Position = UDim2.new(0, 16, 0, 48)
searchInfo.Size = UDim2.new(1, -32, 0, 20)

local cancelButton = makeButton(searchPanel, "Cancel", "Cancel", 15)
cancelButton.AnchorPoint = Vector2.new(0.5, 1)
cancelButton.Position = UDim2.new(0.5, 0, 1, -16)
cancelButton.Size = UDim2.new(0.6, 0, 0, 44)
cancelButton.BackgroundColor3 = palette.Background
cancelButton.TextColor3 = palette.Accent
round(cancelButton, 10)

cancelButton.Activated:Connect(function()
	cancelSearchEvent:FireServer()
end)

-- Animated dots while searching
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

----------------------------------------------------------------
-- Avatar and rating
----------------------------------------------------------------

task.spawn(function()
	local ok, content = pcall(
		Players.GetUserThumbnailAsync,
		Players,
		player.UserId,
		Enum.ThumbnailType.HeadShot,
		Enum.ThumbnailSize.Size100x100
	)
	if ok and content and content ~= "" then
		avatar.Image = content
	end
end)

local function updateRatingLabel()
	ratingLabel.Text = "Rating " .. tostring(math.floor(player:GetAttribute("ChessRating") or 1000))
end
player:GetAttributeChangedSignal("ChessRating"):Connect(updateRatingLabel)
updateRatingLabel()
