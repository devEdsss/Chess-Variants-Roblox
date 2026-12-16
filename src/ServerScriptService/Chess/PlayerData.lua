--[[
	PlayerData: server-only persistence for chess profiles.
	Location: ServerScriptService.Chess.PlayerData (ModuleScript)

	Stores per player in a DataStore:
	- Separate Elo ratings for Bullet / Blitz / Rapid (start at 1200)
	- Games played per category, plus overall wins / losses / draws
	- The equipped skin name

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

-- Delay before each retry attempt (4 attempts total).
local RETRY_DELAYS = { 1, 2, 4 }
local AUTOSAVE_INTERVAL = 120
local LEADERBOARD_SIZE = 50

local CATEGORIES = {}
for _, category in TimeControls.Categories do
	table.insert(CATEGORIES, category.Name)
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
	}
	for _, category in CATEGORIES do
		profile.ratings[category] = DEFAULT_RATING
		profile.games[category] = 0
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
-- Validates the skin name against SkinConfig before saving.
function PlayerData.setEquippedSkin(player, skinName)
	if type(skinName) ~= "string" or not SkinConfig.Skins[skinName] then
		return false
	end
	local profile = profiles[player]
	if not profile then
		return false
	end
	profile.equippedSkin = skinName
	if player.Parent then
		player:SetAttribute("ChessEquippedSkin", skinName)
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