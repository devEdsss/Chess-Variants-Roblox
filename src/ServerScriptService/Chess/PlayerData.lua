--[[
	PlayerData: server-only persistence for chess profiles.
	Location: ServerScriptService.Chess.PlayerData (ModuleScript)

	Stores per player in a DataStore:
	- Separate Elo ratings for Bullet / Blitz / Rapid (start at 1200)
	- Games played per category, plus overall wins / losses / draws
	- The equipped piece skin and board name
- Chess Tokens and which skins / boards the player owns

Paid skins are unlocked permanently by Game Passes: ownership is
verified with UserOwnsGamePassAsync on join and when a purchase
prompt finishes. Free items are always owned.

	Elo rules: K = 40 for a player's first 30 games in a category,
	then K = 20. Only ranked matches call applyMatchResult; casual
	games never touch ratings.

	Leaderboards: one OrderedDataStore per category, refreshed after
	every ranked result and whenever a profile loads.

	Safety: every DataStore call is wrapped in pcall with retries. If
	loading fails after all retries, the player gets a fresh default
	profile and their data is never saved afterward, so a failed
	load cannot overwrite stored data.
]]

local Players = game:GetService("Players")
local DataStoreService = game:GetService("DataStoreService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local MarketplaceService = game:GetService("MarketplaceService")

local chessFolder = ReplicatedStorage:WaitForChild("Chess")
local SkinConfig = require(chessFolder:WaitForChild("SkinConfig"))
local TimeControls = require(chessFolder:WaitForChild("TimeControls"))

local PlayerData = {}

local STORE_NAME = "ChessPlayerData_v1"
local LEADERBOARD_PREFIX = "ChessLeaderboard_v1_"

local DEFAULT_RATING = 1200
local K_PROVISIONAL = 40
local K_STANDARD = 20
local PROVISIONAL_GAMES = 30
local MIN_RATING = 100
local STARTING_TOKENS = 100

-- Delay before each retry attempt (4 attempts total).
local RETRY_DELAYS = { 1, 2, 4 }
local AUTOSAVE_INTERVAL = 120
local LEADERBOARD_SIZE = 50

local CATEGORIES = {}
local PAID_SKINS = {} -- [gamePassId] = { kind = "Skin"/"Board", name = ... }
for _, category in TimeControls.Categories do
	table.insert(CATEGORIES, category.Name)
end
for name, skin in SkinConfig.Skins do
	if skin.GamePassId then
		PAID_SKINS[skin.GamePassId] = { kind = "Skin", name = name }
	end
end
for name, board in SkinConfig.Boards do
	if board.GamePassId then
		PAID_SKINS[board.GamePassId] = { kind = "Board", name = name }
	end
end

local dataStore
local leaderboardStores = {}
local profiles = {}
local loadFailed = {}
local activeCategory = {}
local nameCache = {}

----------------------------------------------------------------
-- DataStore access
----------------------------------------------------------------

local function getDataStore()
	if dataStore == nil then
		local ok, store = pcall(function()
			return DataStoreService:GetDataStore(STORE_NAME)
		end)
		dataStore = ok and store or false
	end
	return dataStore or nil
end
local function getLeaderboardStore(category)
	if leaderboardStores[category] == nil then
		local ok, store = pcall(function()
			return DataStoreService:GetOrderedDataStore(LEADERBOARD_PREFIX .. category)
		end)
		leaderboardStores[category] = ok and store or false
	end
	return leaderboardStores[category] or nil
end

-- Runs fn (a DataStore call) with retries and backoff.
-- Returns ok, result.
local function retryCall(fn)
	local lastError
	for _, delay in RETRY_DELAYS do
		local ok, result = pcall(fn)
		if ok then
			return true, result
		end
		lastError = result
		task.wait(delay)
	end
	local ok, result = pcall(fn)
	if ok then
		return true, result
	end
	return false, result or lastError
end

----------------------------------------------------------------
-- Profiles
----------------------------------------------------------------

local function defaultProfile()
	local profile = {
		ratings = {},
		games = {},
		wins = 0,
		losses = 0,
		draws = 0,
		equippedSkin = SkinConfig.ActiveSkin,
		equippedBoard = SkinConfig.ActiveBoard,
		tokens = STARTING_TOKENS,
		ownedSkins = {},
		ownedBoards = {},
	}
	for _, category in CATEGORIES do
		profile.ratings[category] = DEFAULT_RATING
		profile.games[category] = 0
	end
	-- Free items are always owned.
	for name, skin in SkinConfig.Skins do
		if skin.Price <= 0 then
			profile.ownedSkins[name] = true
		end
	end
	for name, board in SkinConfig.Boards do
		if board.Price <= 0 then
			profile.ownedBoards[name] = true
		end
	end
	return profile
end

-- Builds a clean profile from untrusted stored data.
local function sanitizeProfile(raw)
	local profile = defaultProfile()
	if type(raw) ~= "table" then
		return profile
	end
	if type(raw.ratings) == "table" then
		for _, category in CATEGORIES do
			local value = raw.ratings[category]
			if type(value) == "number" then
				profile.ratings[category] = math.max(MIN_RATING, math.floor(value))
			end
		end
	end
	if type(raw.games) == "table" then
		for _, category in CATEGORIES do
			local value = raw.games[category]
			if type(value) == "number" and value % 1 == 0 and value >= 0 then
				profile.games[category] = value
			end
		end
	end
	for _, stat in { "wins", "losses", "draws" } do
		local value = raw[stat]
		if type(value) == "number" and value % 1 == 0 and value >= 0 then
			profile[stat] = value
		end
	end
	if type(raw.equippedSkin) == "string" and SkinConfig.Skins[raw.equippedSkin] then
		profile.equippedSkin = raw.equippedSkin
	end
	if type(raw.equippedBoard) == "string" and SkinConfig.Boards[raw.equippedBoard] then
		profile.equippedBoard = raw.equippedBoard
	end
	if type(raw.tokens) == "number" and raw.tokens >= 0 then
		profile.tokens = math.floor(raw.tokens)
	end
	if type(raw.ownedSkins) == "table" then
		for name in raw.ownedSkins do
			if type(name) == "string" and SkinConfig.Skins[name] then
				profile.ownedSkins[name] = true
			end
		end
	end
	if type(raw.ownedBoards) == "table" then
		for name in raw.ownedBoards do
			if type(name) == "string" and SkinConfig.Boards[name] then
				profile.ownedBoards[name] = true
			end
		end
	end
	return profile
end

-- Mirrors the profile onto player attributes so the menu and match
-- UI can render without extra remotes.
local function syncAttributes(player)
	local profile = profiles[player]
	if not profile or not player.Parent then
		return
	end
	for _, category in CATEGORIES do
		player:SetAttribute("ChessRating_" .. category, profile.ratings[category])
		player:SetAttribute("ChessGames_" .. category, profile.games[category])
	end
	-- ChessRating is the rating of the category the player is
	-- currently involved in (used by the in-match cards).
	player:SetAttribute("ChessRating", profile.ratings[activeCategory[player] or TimeControls.DefaultCategory])
	player:SetAttribute("ChessWins", profile.wins)
	player:SetAttribute("ChessLosses", profile.losses)
	player:SetAttribute("ChessDraws", profile.draws)
	player:SetAttribute("ChessEquippedSkin", profile.equippedSkin)
	player:SetAttribute("ChessEquippedBoard", profile.equippedBoard)
	player:SetAttribute("ChessTokens", profile.tokens)
	local ownedSkins = {}
	for name in profile.ownedSkins do
		table.insert(ownedSkins, name)
	end
	player:SetAttribute("ChessOwnedSkins", table.concat(ownedSkins, ","))
	local ownedBoards = {}
	for name in profile.ownedBoards do
		table.insert(ownedBoards, name)
	end
	player:SetAttribute("ChessOwnedBoards", table.concat(ownedBoards, ","))
end
local function updateLeaderboardEntry(userId, category, rating)
	local store = getLeaderboardStore(category)
	if not store then
		return
	end
	pcall(function()
		store:SetAsync(tostring(userId), rating)
	end)
end
local function saveProfile(player)
	local profile = profiles[player]
	-- Never save when loading failed: a default profile would
	-- overwrite the player's real stored data.
	if not profile or loadFailed[player] then
		return false
	end
	local store = getDataStore()
	if not store then
		return false
	end
	local ok = retryCall(function()
		return store:UpdateAsync("Player_" .. player.UserId, function()
			return profile
		end)
	end)
	if not ok then
		warn("[PlayerData] Failed to save profile for " .. player.Name)
	end
	return ok
end
local function loadProfile(player)
	local store = getDataStore()
	local loaded, raw = false, nil
	if store then
		loaded, raw = retryCall(function()
			return store:GetAsync("Player_" .. player.UserId)
		end)
	end
	local profile = sanitizeProfile(raw)
	profiles[player] = profile
	if not loaded then
		loadFailed[player] = true
		warn("[PlayerData] Could not load data for " .. player.Name .. "; using defaults (will not save)")
	else
		-- Mirror saved ratings onto the leaderboards.
		for _, category in CATEGORIES do
			task.spawn(updateLeaderboardEntry, player.UserId, category, profile.ratings[category])
		end
	end
	syncAttributes(player)
end

----------------------------------------------------------------
-- Public API (server scripts only)
----------------------------------------------------------------

function PlayerData.getRating(player, category)
	local profile = profiles[player]
	if profile and profile.ratings[category] then
		return profile.ratings[category]
	end
	return DEFAULT_RATING
end
function PlayerData.getGames(player, category)
	local profile = profiles[player]
	if profile and profile.games[category] then
		return profile.games[category]
	end
	return 0
end
-- Marks the category the player is currently playing / viewing, so
-- the ChessRating attribute matches it.
function PlayerData.setActiveCategory(player, category)
	if profiles[player] and table.find(CATEGORIES, category) then
		activeCategory[player] = category
		syncAttributes(player)
	end
end
-- Applies an Elo update for a ranked match. whiteScore is 1 (white
-- won), 0 (black won) or 0.5 (draw). K is 40 while a player has fewer
-- than 30 games in the category, then 20.
function PlayerData.applyMatchResult(whitePlayer, blackPlayer, category, whiteScore)
	if whiteScore ~= 1 and whiteScore ~= 0 and whiteScore ~= 0.5 then
		return
	end
	local whiteProfile, blackProfile = profiles[whitePlayer], profiles[blackPlayer]
	if not whiteProfile or not blackProfile then
		return
	end
	if whiteProfile.ratings[category] == nil or blackProfile.ratings[category] == nil then
		return
	end

	local ratingWhite = whiteProfile.ratings[category]
	local ratingBlack = blackProfile.ratings[category]
	local expectedWhite = 1 / (1 + 10 ^ ((ratingBlack - ratingWhite) / 400))
	local kWhite = whiteProfile.games[category] < PROVISIONAL_GAMES and K_PROVISIONAL or K_STANDARD
	local kBlack = blackProfile.games[category] < PROVISIONAL_GAMES and K_PROVISIONAL or K_STANDARD

	whiteProfile.ratings[category] = math.max(MIN_RATING, math.floor(ratingWhite + kWhite * (whiteScore - expectedWhite) + 0.5))
	blackProfile.ratings[category] = math.max(MIN_RATING, math.floor(ratingBlack + kBlack * (1 - whiteScore - (1 - expectedWhite)) + 0.5))
	whiteProfile.games[category] += 1
	blackProfile.games[category] += 1

	if whiteScore == 1 then
		whiteProfile.wins += 1
		blackProfile.losses += 1
	elseif whiteScore == 0 then
		whiteProfile.losses += 1
		blackProfile.wins += 1
	else
		whiteProfile.draws += 1
		blackProfile.draws += 1
	end

	activeCategory[whitePlayer] = category
	activeCategory[blackPlayer] = category
	syncAttributes(whitePlayer)
	syncAttributes(blackPlayer)

	task.spawn(function()
		updateLeaderboardEntry(whitePlayer.UserId, category, whiteProfile.ratings[category])
		updateLeaderboardEntry(blackPlayer.UserId, category, blackProfile.ratings[category])
		saveProfile(whitePlayer)
		saveProfile(blackPlayer)
	end)
end
function PlayerData.getEquippedSkin(player)
	local profile = profiles[player]
	if profile and SkinConfig.Skins[profile.equippedSkin] then
		return profile.equippedSkin
	end
	return SkinConfig.ActiveSkin
end
function PlayerData.getEquippedBoard(player)
	local profile = profiles[player]
	if profile and SkinConfig.Boards[profile.equippedBoard] then
		return profile.equippedBoard
	end
	return SkinConfig.ActiveBoard
end
function PlayerData.getTokens(player)
	local profile = profiles[player]
	return profile and profile.tokens or 0
end
function PlayerData.ownsSkin(player, skinName)
	local profile = profiles[player]
	return profile ~= nil and profile.ownedSkins[skinName] == true
end
function PlayerData.ownsBoard(player, boardName)
	local profile = profiles[player]
	return profile ~= nil and profile.ownedBoards[boardName] == true
end
-- Awards tokens (clamped at 0) and syncs the attribute.
function PlayerData.awardTokens(player, amount)
	local profile = profiles[player]
	if not profile or type(amount) ~= "number" then
		return false
	end
	profile.tokens = math.max(0, profile.tokens + math.floor(amount))
	syncAttributes(player)
	return true
end
-- Spends tokens if the player can afford it. Returns success.
function PlayerData.spendTokens(player, amount)
	local profile = profiles[player]
	if not profile or type(amount) ~= "number" then
		return false
	end
	amount = math.floor(amount)
	if amount < 0 or profile.tokens < amount then
		return false
	end
	profile.tokens -= amount
	syncAttributes(player)
	return true
end
-- Grants a skin or board permanently (used after Game Pass purchases).
function PlayerData.grantItem(player, kind, name)
	local profile = profiles[player]
	if not profile then
		return false
	end
	if kind == "Skin" and SkinConfig.Skins[name] then
		profile.ownedSkins[name] = true
	elseif kind == "Board" and SkinConfig.Boards[name] then
		profile.ownedBoards[name] = true
	else
		return false
	end
	syncAttributes(player)
	task.spawn(saveProfile, player)
	return true
end
-- Checks and grants any items the player already owns via Game Passes.
function PlayerData.checkGamePassOwnership(player)
	for gamePassId, item in PAID_SKINS do
		local ok, owns = pcall(MarketplaceService.UserOwnsGamePassAsync, MarketplaceService, player.UserId, gamePassId)
		if ok and owns then
			PlayerData.grantItem(player, item.kind, item.name)
		end
	end
end
-- Validates the skin name and ownership before saving.
function PlayerData.setEquippedSkin(player, skinName)
	if type(skinName) ~= "string" or not SkinConfig.Skins[skinName] then
		return false
	end
	local profile = profiles[player]
	if not profile or not profile.ownedSkins[skinName] then
		return false
	end
	profile.equippedSkin = skinName
	if player.Parent then
		player:SetAttribute("ChessEquippedSkin", skinName)
	end
	task.spawn(saveProfile, player)
	return true
end
-- Validates the board name and ownership before saving.
function PlayerData.setEquippedBoard(player, boardName)
	if type(boardName) ~= "string" or not SkinConfig.Boards[boardName] then
		return false
	end
	local profile = profiles[player]
	if not profile or not profile.ownedBoards[boardName] then
		return false
	end
	profile.equippedBoard = boardName
	if player.Parent then
		player:SetAttribute("ChessEquippedBoard", boardName)
	end
	task.spawn(saveProfile, player)
	return true
end
-- Returns up to `limit` entries for a category leaderboard:
-- { { rank, userId, name, rating }, ... }. Sorted by rating, highest
-- first. Returns an empty table on failure.
function PlayerData.getLeaderboard(category, limit)
	if not table.find(CATEGORIES, category) then
		return {}
	end
	limit = math.clamp(tonumber(limit) or LEADERBOARD_SIZE, 1, 100)
	local store = getLeaderboardStore(category)
	if not store then
		return {}
	end
	local ok, pages = pcall(function()
		return store:GetSortedAsync(Enum.SortDirection.Descending, limit)
	end)
	if not ok or not pages then
		return {}
	end
	local entries = {}
	for rank, entry in pages:GetCurrentPage() do
		local userId = tonumber(entry.key)
		if userId then
			local name = nameCache[userId]
			if not name then
				local nameOk, fetched = pcall(Players.GetNameFromUserIdAsync, Players, userId)
				name = nameOk and fetched or "Player"
				nameCache[userId] = name
			end
			table.insert(entries, {
				rank = rank,
				userId = userId,
				name = name,
				rating = entry.value,
			})
		end
	end
	return entries
end
----------------------------------------------------------------
-- Lifecycle: load on join, save on leave, autosave periodically
----------------------------------------------------------------

local function onPlayerAdded(player)
	task.spawn(loadProfile, player)
	-- Grant items the player already owns through Game Passes.
	task.spawn(function()
		-- Wait until the profile exists so grants are not lost.
		local deadline = os.clock() + 30
		while profiles[player] == nil and player.Parent and os.clock() < deadline do
			task.wait(1)
		end
		if player.Parent and profiles[player] then
			PlayerData.checkGamePassOwnership(player)
		end
	end)
end

Players.PlayerAdded:Connect(onPlayerAdded)
for _, player in Players:GetPlayers() do
	onPlayerAdded(player)
end

Players.PlayerRemoving:Connect(function(player)
	saveProfile(player)
	profiles[player] = nil
	loadFailed[player] = nil
	activeCategory[player] = nil
end)

-- Game Pass purchase prompts: grant the item as soon as the purchase
-- completes so the player can equip it without rejoining.
MarketplaceService.PromptGamePassPurchaseFinished:Connect(function(player, gamePassId, wasPurchased)
	if not wasPurchased then
		return
	end
	local item = PAID_SKINS[gamePassId]
	if item then
		PlayerData.grantItem(player, item.kind, item.name)
	end
end)

game:BindToClose(function()
	for player in profiles do
		saveProfile(player)
	end
end)

task.spawn(function()
	while task.wait(AUTOSAVE_INTERVAL) do
		for player in profiles do
			task.spawn(saveProfile, player)
		end
	end
end)

return PlayerData