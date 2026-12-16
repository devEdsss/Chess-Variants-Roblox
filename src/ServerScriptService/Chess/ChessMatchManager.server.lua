--[[
	ChessMatchManager: server-authoritative two-player match system
	with menu-driven matchmaking.
	Location: ServerScriptService.Chess.ChessMatchManager (Script)

	Responsibilities:
	- Validates matchmaking requests from the main menu (mode, time
	  control, ranked/casual) and pairs waiting players with identical
	  settings, preferring close ratings
	- Assigns colors and runs both clocks authoritatively (os.clock based)
	- Validates every remote request (moves, resign, draw, rematch)
	- Ends games on timeout, resignation, draw agreement, board result,
	  or disconnect; supports rematch with swapped colors
	- Updates Elo ratings after ranked games via the PlayerData
	  module (separate ratings per time control, persisted)

	All game state lives here. Clients only render what the GameState
	remote sends them.
]]

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local MarketplaceService = game:GetService("MarketplaceService")

local chessFolder = ReplicatedStorage:WaitForChild("Chess")
local TimeControls = require(chessFolder:WaitForChild("TimeControls"))
local SkinConfig = require(chessFolder:WaitForChild("SkinConfig"))
local ChessRules = require(script.Parent:WaitForChild("ChessRules"))
local PlayerData = require(script.Parent:WaitForChild("PlayerData"))

local remotes = chessFolder:WaitForChild("Remotes")
local gameStateEvent = remotes:WaitForChild("GameState")
local requestMoveEvent = remotes:WaitForChild("RequestMove")
local rematchEvent = remotes:WaitForChild("Rematch")
local resignEvent = remotes:WaitForChild("Resign")
local offerDrawEvent = remotes:WaitForChild("OfferDraw")
local drawResponseEvent = remotes:WaitForChild("DrawResponse")
local findGameEvent = remotes:WaitForChild("FindGame")
local cancelSearchEvent = remotes:WaitForChild("CancelSearch")
local leaveMatchEvent = remotes:WaitForChild("LeaveMatch")
local getLeaderboardEvent = remotes:WaitForChild("GetLeaderboard")
local setSkinEvent = remotes:WaitForChild("SetSkin")
local setBoardEvent = remotes:WaitForChild("SetBoard")
local buyItemEvent = remotes:WaitForChild("BuyItem")
local promptPurchaseEvent = remotes:WaitForChild("PromptPurchase")

local PICK_SECONDS = 30 -- Secret Queen: then a pawn is chosen at random
local SKIP_SECONDS = 2.5 -- Dice Chess: how long an unplayable roll stays on screen
local PROMOTION_TYPES = { Q = true, R = true, B = true, N = true }
local DROP_TYPES = { P = true, N = true, B = true, R = true, Q = true }

-- Modes the server will currently start. The menu may advertise more
-- modes as locked / coming soon.
local MODES = { Classic = true, Atomic = true, Duck = true, Crazyhouse = true, FogOfWar = true, SecretQueen = true, DiceChess = true }

-- matchByPlayer[player] = the match the player is currently in (if any)
local matchByPlayer = {}
-- Queue entries: { player, mode, category, presetIndex, ranked, rating }
local waitingQueue = {}
-- lastSearch[player] = the settings the player last searched with
local lastSearch = {}

-- Forward declarations (these reference each other)
local startMatch
local notifyWaiting
local tryPairPlayers

----------------------------------------------------------------
-- Ratings (delegated to PlayerData; server-only, persisted)
----------------------------------------------------------------

local function getRating(player, category)
	return PlayerData.getRating(player, category)
end

-- Applies an Elo update after a ranked match ends. winnerColor is
-- "w", "b", or nil for a draw. Casual matches never reach here.
local function applyElo(match, winnerColor)
	if not match.ranked or match.eloApplied then
		return
	end
	match.eloApplied = true
	local white, black = match.white, match.black
	if not white or not black then
		return
	end
	local whiteScore = if winnerColor == "w" then 1 elseif winnerColor == "b" then 0 else 0.5
	PlayerData.applyMatchResult(white, black, match.categoryName, whiteScore)
end

----------------------------------------------------------------
-- Match object
----------------------------------------------------------------

local Match = {}
Match.__index = Match

function Match.new(whitePlayer, blackPlayer, preset, categoryName, mode, ranked)
	local self = setmetatable({}, Match)
	self.white = whitePlayer
	self.black = blackPlayer
	self.rules = ChessRules.new(mode)
	self.preset = preset
	self.categoryName = categoryName
	self.mode = mode
	self.ranked = ranked
	self.eloApplied = false
	self.phase = "playing"
	self.status = "ongoing"
	self.statusDetail = nil
	self.clockSeconds = { w = preset.Seconds, b = preset.Seconds }
	self.increment = preset.Increment
	self.activeColor = "w"
	self.clockRunning = self.rules:isReady() -- clocks wait for secret picks
	self.lastTick = os.clock()
	self.drawOfferBy = nil
	self.rematchVotes = {}
	return self
end

function Match:colorOf(player)
	if player == self.white then
		return "w"
	elseif player == self.black then
		return "b"
	end
	return nil
end

function Match:playerOf(color)
	return color == "w" and self.white or self.black
end

-- Live remaining time for a color, without mutating stored state.
function Match:remainingOf(color)
	local remaining = self.clockSeconds[color]
	if self.clockRunning and color == self.activeColor then
		remaining -= os.clock() - self.lastTick
	end
	return math.max(remaining, 0)
end

-- Commits elapsed time to the active side's clock and resets the tick.
function Match:settleClock()
	if self.clockRunning then
		self.clockSeconds[self.activeColor] = self:remainingOf(self.activeColor)
		self.lastTick = os.clock()
	end
end

-- Ends the match. status/statusDetail are shown to both players.
-- winnerColor ("w"/"b"/nil) drives the ranked Elo update.
function Match:endGame(status, statusDetail, winnerColor)
	self:settleClock()
	self.clockRunning = false
	self.phase = "ended"
	self.status = status
	self.statusDetail = statusDetail
	self.drawOfferBy = nil
	-- Chess Token rewards for completing a match (ranked and casual).
	local economy = SkinConfig.Economy
	if self.white then
		PlayerData.awardTokens(self.white, economy.MatchReward)
	end
	if self.black then
		PlayerData.awardTokens(self.black, economy.MatchReward)
	end
	if winnerColor then
		local winner = self:playerOf(winnerColor)
		if winner then
			PlayerData.awardTokens(winner, economy.WinBonus + (self.ranked and economy.RankedWinBonus or 0))
		end
	end

	applyElo(self, winnerColor)
	self:broadcastState()
end

local function serializeBoard(rules)
	local out = table.create(64)
	for i = 1, 64 do
		local piece = rules.board[i]
		out[i] = piece and (piece.color .. piece.type) or ""
	end
	return out
end

function Match:buildState(forPlayer)
	local yourColor = self:colorOf(forPlayer) or "w"
	local legalMoves = {}
	if self.phase == "playing" then
		legalMoves = self.rules:getLegalMoves(self.rules.turn)
	end
	local history = self.rules.moveHistory
	local lastMove = history[#history]
	local opponent = yourColor == "w" and self.black or self.white
	-- The opponent's equipped piece skin travels with the state so each
	-- player renders the other side with that skin. Boards never travel:
	-- a board skin is only ever visible to its owner.
	local opponentSkin = nil
	if opponent then
		opponentSkin = PlayerData.getEquippedSkin(opponent)
	end
	local board = serializeBoard(self.rules)
	local visible = nil
	-- Fog of War: strip everything this player cannot see BEFORE sending.
	-- The whole board is revealed once the game is over.
	if self.mode == "FogOfWar" and self.phase == "playing" then
		visible = self.rules:getVisibleSquares(yourColor)
		for i = 1, 64 do
			if not visible[i] then
				board[i] = ""
			end
		end
		local myTurn = self.rules.turn == yourColor
		if not myTurn then
			legalMoves = {} -- never send the opponent's moves
		end
		-- After my own move it is not my turn. The opponent's move is only
		-- sent if both of its squares are in view.
		if lastMove and myTurn then
			local from, to = lastMove.from, lastMove.to
			if not (visible[(from.rank - 1) * 8 + from.file] and visible[(to.rank - 1) * 8 + to.file]) then
				lastMove = nil
			end
		end
	end
	local secretSquares, needsPick, picking = nil, false, false
	if self.mode == "SecretQueen" then
		if self.phase == "playing" then
			-- Each player only ever learns their OWN secret, and only the
			-- side to move gets the move list (it would expose the pawn)
			secretSquares = self.rules:getSecretSquares(yourColor)
			if self.rules.turn ~= yourColor then
				legalMoves = {}
			end
			picking = not self.rules:isReady()
			needsPick = not self.rules.secretPicked[yourColor]
		else
			secretSquares = self.rules:getSecretSquares(nil) -- reveal both
		end
	end
	-- Dice Chess: the current roll is public to both players
	local dice, skipped = nil, false
	if self.mode == "DiceChess" then
		dice = {}
		for i, kind in self.rules.dice do
			dice[i] = { type = kind, used = self.rules.diceUsed[i] }
		end
		skipped = self.phase == "playing" and self.rules:isTurnForfeited()
	end
	return {
		dice = dice,
		skipped = skipped,
		turnNumber = self.rules.turnNumber,
		secretSquares = secretSquares,
		needsPick = needsPick,
		picking = picking,
		board = board,
		visible = visible,
		ply = #history,
		turn = self.rules.turn,
		yourColor = yourColor,
		legalMoves = legalMoves,
		lastMove = lastMove,
		pockets = self.mode == "Crazyhouse" and self.rules.pockets or nil,
		legalDrops = self.phase == "playing" and self.rules:getLegalDrops(self.rules.turn) or {},
		duck = self.rules.duck,
		awaitingDuck = self.phase == "playing" and self.rules.awaitingDuck,
		duckSquares = self.phase == "playing" and self.rules:getDuckSquares() or {},
		status = self.status,
		statusDetail = self.statusDetail,
		practice = false,
		phase = self.phase,
		mode = self.mode,
		ranked = self.ranked,
		clocks = { w = self:remainingOf("w"), b = self:remainingOf("b") },
		activeColor = self.activeColor,
		clockRunning = self.clockRunning,
		timeControl = {
			name = self.categoryName,
			seconds = self.preset.Seconds,
			increment = self.preset.Increment,
		},
		drawOfferBy = self.drawOfferBy,
		opponentName = opponent and opponent.Name or "",
		opponentSkin = opponentSkin,
	}
end

function Match:broadcastState()
	for _, player in { self.white, self.black } do
		if player and player.Parent then
			gameStateEvent:FireClient(player, self:buildState(player))
		end
	end
end

----------------------------------------------------------------
-- Request handlers (all validated)
----------------------------------------------------------------

local function isValidSquare(sq)
	return type(sq) == "table"
		and type(sq.file) == "number" and sq.file % 1 == 0
		and type(sq.rank) == "number" and sq.rank % 1 == 0
		and sq.file >= 1 and sq.file <= 8
		and sq.rank >= 1 and sq.rank <= 8
end

function Match:handlePick(color, square)
	if not self.rules:pickSecret(color, square.file, square.rank) then
		return
	end
	if self.rules:isReady() then
		self.clockRunning = true
		self.lastTick = os.clock()
	end
	self:broadcastState()
end

-- Dice Chess: if the side to move can't use any die, pause their clock,
-- let both players see the roll, then pass the turn.
function Match:scheduleSkip()
	if self.mode ~= "DiceChess" or self.phase ~= "playing" or not self.rules:isTurnForfeited() then
		return
	end
	self:settleClock()
	self.clockRunning = false
	self:broadcastState()
	local turnNumber = self.rules.turnNumber
	task.delay(SKIP_SECONDS, function()
		if self.phase ~= "playing" or self.rules.turnNumber ~= turnNumber then
			return
		end
		self.rules:passTurn()
		self.activeColor = self.rules.turn
		self.clockRunning = true
		self.lastTick = os.clock()
		self:broadcastState()
		self:scheduleSkip() -- the next roll may be unplayable too
	end)
end

function Match:handleRequestMove(player, move)
	if self.phase ~= "playing" then
		return
	end
	local color = self:colorOf(player)
	-- Secret Queen: both players pick at once, whoever's turn it is
	if color and type(move) == "table" and move.pick ~= nil then
		if isValidSquare(move.pick) then
			self:handlePick(color, move.pick)
		end
		return
	end
	if not color or color ~= self.rules.turn then
		return -- not this player's turn
	end
	if type(move) ~= "table" then
		return
	end

	if move.duck ~= nil then
		-- Second half of a Duck turn
		if not isValidSquare(move.duck) or not self.rules:placeDuck(move.duck) then
			return
		end
	elseif move.drop ~= nil then
		-- Crazyhouse: place a reserve piece
		if not DROP_TYPES[move.drop] or not isValidSquare(move.to) or not self.rules:makeDrop(move) then
			return
		end
	else
		if not isValidSquare(move.from) or not isValidSquare(move.to) then
			return
		end
		if move.promotion ~= nil and not PROMOTION_TYPES[move.promotion] then
			return
		end
		-- Dice Chess: which die to spend (only ambiguous for promotions)
		if move.die ~= nil and type(move.die) ~= "string" then
			return
		end
		if not self.rules:makeMove(move) then
			return -- illegal move; state stays as-is
		end
		-- Dice Chess: same player, same clock, while dice remain
		if self.mode == "DiceChess" and self.rules.turn == color
			and self.rules:findKing("w") and self.rules:findKing("b") then
			self:broadcastState()
			return
		end
		if self.rules.awaitingDuck then
			-- Same player, same clock, until the duck is placed
			self:broadcastState()
			return
		end
	end

	-- Clock bookkeeping: the mover's clock stops, gains the increment,
	-- and the opponent's clock starts.
	self:settleClock()
	self.clockSeconds[color] += self.increment
	self.activeColor = self.rules.turn
	self.lastTick = os.clock()
	self.drawOfferBy = nil -- a move invalidates any pending draw offer

	local status, detail = self.rules:getGameStatus()
	if (status == "king captured" and self.mode ~= "Classic")
		or (status == "stalemate" and (self.mode == "Duck" or self.mode == "FogOfWar")) then
		self:endGame(status, detail, detail == "white wins" and "w" or "b")
	elseif status == "checkmate" then
		-- The side that just moved delivered mate.
		self:endGame(status, detail, color)
	elseif status == "king exploded" then
		-- Atomic: the mover's capture exploded the enemy king. The
		-- surviving king's color is the winner.
		local winnerColor = self.rules:findKing("w") and "w" or "b"
		self:endGame(status, detail, winnerColor)
	elseif status == "stalemate"
		or status == "insufficient material"
		or status == "threefold repetition"
		or status == "50-move rule" then
		self:endGame(status, detail, nil)
	else
		self.status = status -- "ongoing" or "check"
		self:broadcastState()
		self:scheduleSkip()
	end
end

function Match:handleResign(player)
	if self.phase ~= "playing" then
		return
	end
	local color = self:colorOf(player)
	if not color then
		return
	end
	local winnerColor = color == "w" and "b" or "w"
	local winner = self:playerOf(winnerColor)
	self:endGame("resigned", (winner and winner.Name or "Opponent") .. " wins by resignation", winnerColor)
end

function Match:handleOfferDraw(player)
	if self.phase ~= "playing" or self.drawOfferBy then
		return
	end
	local color = self:colorOf(player)
	if not color then
		return
	end
	self.drawOfferBy = color
	self:broadcastState()
end

function Match:handleDrawResponse(player, accepted)
	if self.phase ~= "playing" or not self.drawOfferBy then
		return
	end
	local color = self:colorOf(player)
	if not color or color == self.drawOfferBy then
		return -- only the opponent may respond
	end
	if accepted == true then
		self:endGame("draw agreed", "draw by agreement", nil)
	else
		self.drawOfferBy = nil
		self:broadcastState()
	end
end

function Match:handleRematchVote(player)
	if self.phase ~= "ended" then
		return
	end
	if not self:colorOf(player) then
		return
	end
	self.rematchVotes[player] = true
	if self.rematchVotes[self.white] and self.rematchVotes[self.black] then
		-- Both players want a rematch: start a new game with swapped colors.
		local white, black = self.white, self.black
		matchByPlayer[white] = nil
		matchByPlayer[black] = nil
		startMatch(black, white, self.preset, self.categoryName, self.mode, self.ranked)
	end
end

-- The given player left the game.
function Match:handleDisconnect(player)
	if self.phase == "playing" then
		local winner = player == self.white and self.black or self.white
		local winnerColor = winner == self.white and "w" or "b"
		self:endGame("abandoned", (winner and winner.Name or "Opponent") .. " wins \u{2014} opponent left the game", winnerColor)
	end
	matchByPlayer[self.white] = nil
	matchByPlayer[self.black] = nil
	-- The remaining player goes back into the queue with their last
	-- search settings, or to the menu if we never saw any.
	local remaining = player == self.white and self.black or self.white
	if remaining and remaining.Parent then
		local search = lastSearch[remaining]
		if search then
			local entry = {
				player = remaining,
				mode = search.mode,
				category = search.category,
				presetIndex = search.presetIndex,
				ranked = search.ranked,
				rating = getRating(remaining, search.category),
			}
			table.insert(waitingQueue, entry)
			notifyWaiting(entry)
			tryPairPlayers()
		else
			pushMenuState(remaining)
		end
	end
end

----------------------------------------------------------------
-- Matchmaking
----------------------------------------------------------------

startMatch = function(whitePlayer, blackPlayer, preset, categoryName, mode, ranked)
	local match = Match.new(whitePlayer, blackPlayer, preset, categoryName, mode, ranked)
	matchByPlayer[whitePlayer] = match
	matchByPlayer[blackPlayer] = match
	-- Surface the played category's rating on both players' cards.
	PlayerData.setActiveCategory(whitePlayer, categoryName)
	PlayerData.setActiveCategory(blackPlayer, categoryName)
	match:broadcastState()
	match:scheduleSkip() -- White's opening roll may be unplayable
	if mode == "SecretQueen" then
		task.delay(PICK_SECONDS, function()
			for _, color in { "w", "b" } do
				if match.phase == "playing" and not match.rules.secretPicked[color] then
					local rank = color == "w" and 2 or 7
					match:handlePick(color, { file = math.random(8), rank = rank })
				end
			end
		end)
	end
end

-- Tells the client to show the main menu again.
function pushMenuState(player)
	if player and player.Parent then
		gameStateEvent:FireClient(player, { phase = "menu" })
	end
end

-- A state telling a queued player they are searching.
local function buildWaitingState(entry)
	local preset = TimeControls.getPreset(entry.category, entry.presetIndex)
	return {
		board = table.create(64, ""),
		turn = "w",
		yourColor = "w",
		legalMoves = {},
		lastMove = nil,
		status = "waiting",
		statusDetail = "Searching for an opponent\u{2026}",
		practice = false,
		phase = "waiting",
		searching = {
			mode = entry.mode,
			category = entry.category,
			presetLabel = preset and preset.Label or "",
			ranked = entry.ranked,
		},
		clocks = nil,
		activeColor = nil,
		clockRunning = false,
		timeControl = nil,
		drawOfferBy = nil,
		opponentName = "",
	}
end

notifyWaiting = function(entry)
	if entry.player and entry.player.Parent then
		gameStateEvent:FireClient(entry.player, buildWaitingState(entry))
	end
end

local function removeFromQueue(player)
	for i, entry in waitingQueue do
		if entry.player == player then
			table.remove(waitingQueue, i)
			return true
		end
	end
	return false
end

local function sameSettings(a, b)
	return a.mode == b.mode
		and a.category == b.category
		and a.presetIndex == b.presetIndex
		and a.ranked == b.ranked
end

-- Pairs queued players with identical settings, preferring the
-- closest rating to the longest-waiting compatible player.
tryPairPlayers = function()
	local i = 1
	while i <= #waitingQueue do
		local first = waitingQueue[i]
		if not first.player.Parent then
			table.remove(waitingQueue, i)
		else
			local bestIndex, bestDiff = nil, math.huge
			for j = i + 1, #waitingQueue do
				local other = waitingQueue[j]
				if other.player.Parent and sameSettings(first, other) then
					local diff = math.abs(first.rating - other.rating)
					if diff < bestDiff then
						bestIndex, bestDiff = j, diff
					end
				end
			end
			if bestIndex then
				local second = table.remove(waitingQueue, bestIndex)
				table.remove(waitingQueue, i)
				local preset, categoryName = TimeControls.getPreset(first.category, first.presetIndex)
				-- Randomize who plays White.
				if math.random() < 0.5 then
					startMatch(second.player, first.player, preset, categoryName, first.mode, first.ranked)
				else
					startMatch(first.player, second.player, preset, categoryName, first.mode, first.ranked)
				end
				-- Do not advance i: a new entry now sits at i.
			else
				i += 1
			end
		end
	end
	-- Anyone still queued gets (or keeps) the searching screen.
	for _, entry in waitingQueue do
		notifyWaiting(entry)
	end
end

local function categoryExists(name)
	for _, category in TimeControls.Categories do
		if category.Name == name then
			return true
		end
	end
	return false
end

-- Player attributes (ratings, stats, equipped skin) are managed by
-- the PlayerData module.

Players.PlayerRemoving:Connect(function(player)
	-- Remove from the queue if still searching.
	removeFromQueue(player)
	lastSearch[player] = nil
	local match = matchByPlayer[player]
	if match then
		match:handleDisconnect(player)
	end
end)

----------------------------------------------------------------
-- Remote wiring (validation happens inside the handlers)
----------------------------------------------------------------

requestMoveEvent.OnServerEvent:Connect(function(player, move)
	local match = matchByPlayer[player]
	if match then
		match:handleRequestMove(player, move)
	end
end)

resignEvent.OnServerEvent:Connect(function(player)
	local match = matchByPlayer[player]
	if match then
		match:handleResign(player)
	end
end)

offerDrawEvent.OnServerEvent:Connect(function(player)
	local match = matchByPlayer[player]
	if match then
		match:handleOfferDraw(player)
	end
end)

drawResponseEvent.OnServerEvent:Connect(function(player, accepted)
	local match = matchByPlayer[player]
	if match then
		match:handleDrawResponse(player, accepted)
	end
end)

rematchEvent.OnServerEvent:Connect(function(player)
	local match = matchByPlayer[player]
	if match then
		match:handleRematchVote(player)
	end
end)

-- Start searching with the chosen settings (validated against the
-- shared TimeControls module and the server's mode list).
findGameEvent.OnServerEvent:Connect(function(player, request)
	if matchByPlayer[player] then
		return -- already in a match
	end
	if type(request) ~= "table" then
		return
	end
	local mode = request.mode
	if type(mode) ~= "string" or not MODES[mode] then
		return
	end
	local category = request.category
	if type(category) ~= "string" or not categoryExists(category) then
		return
	end
	local presetIndex = request.presetIndex
	if type(presetIndex) ~= "number" or presetIndex % 1 ~= 0 or presetIndex < 1 then
		return
	end
	local preset = TimeControls.getPreset(category, presetIndex)
	if not preset then
		return
	end
	local ranked = request.ranked == true

	-- Refresh the entry if the player was already queued.
	removeFromQueue(player)
	local entry = {
		player = player,
		mode = mode,
		category = category,
		presetIndex = presetIndex,
		ranked = ranked,
		rating = getRating(player, category),
	}
	lastSearch[player] = {
		mode = mode,
		category = category,
		presetIndex = presetIndex,
		ranked = ranked,
	}
	table.insert(waitingQueue, entry)
	tryPairPlayers()
end)

cancelSearchEvent.OnServerEvent:Connect(function(player)
	if removeFromQueue(player) then
		pushMenuState(player)
	end
end)

-- Leave a finished (or ongoing) match and return to the menu.
leaveMatchEvent.OnServerEvent:Connect(function(player)
	local match = matchByPlayer[player]
	if match then
		if match.phase == "playing" then
			match:handleDisconnect(player)
		else
			matchByPlayer[match.white] = nil
			matchByPlayer[match.black] = nil
		end
	end
	pushMenuState(player)
end)

-- Request a category leaderboard. The reply arrives on the same
-- remote as (category, entries).
getLeaderboardEvent.OnServerEvent:Connect(function(player, category, limit)
	if type(category) ~= "string" then
		return
	end
	local entries = PlayerData.getLeaderboard(category, limit)
	getLeaderboardEvent:FireClient(player, category, entries)
end)

-- Equip a skin (validated against SkinConfig inside PlayerData).
setSkinEvent.OnServerEvent:Connect(function(player, skinName)
	PlayerData.setEquippedSkin(player, skinName)
end)

-- Equip a board (validated and ownership-checked inside PlayerData).
setBoardEvent.OnServerEvent:Connect(function(player, boardName)
	PlayerData.setEquippedBoard(player, boardName)
end)

-- Looks up a shop item's config by kind ("Skin" or "Board").
local function findItemConfig(kind, name)
	local list = kind == "Skin" and SkinConfig.Skins or kind == "Board" and SkinConfig.Boards or nil
	if not list then
		return nil
	end
	return list[name]
end

-- Buy an item with Chess Tokens. The server validates the price and
-- the player's balance; the reply is (ok, message).
buyItemEvent.OnServerEvent:Connect(function(player, kind, name)
	if type(kind) ~= "string" or type(name) ~= "string" then
		return
	end
	local config = findItemConfig(kind, name)
	if not config then
		return
	end
	local owned = kind == "Skin" and PlayerData.ownsSkin(player, name)
		or PlayerData.ownsBoard(player, name)
	if owned then
		buyItemEvent:FireClient(player, false, "You already own this.")
		return
	end
	if config.Price <= 0 then
		-- Free items are granted directly.
		PlayerData.grantItem(player, kind, name)
		buyItemEvent:FireClient(player, true, "Unlocked!")
		return
	end
	if config.GamePassId then
		-- Paid items are unlocked with a Game Pass, not tokens.
		buyItemEvent:FireClient(player, false, "This item is unlocked with a Game Pass.")
		return
	end
	if PlayerData.spendTokens(player, config.Price) then
		PlayerData.grantItem(player, kind, name)
		buyItemEvent:FireClient(player, true, "Purchased!")
	else
		buyItemEvent:FireClient(player, false, "Not enough Chess Tokens.")
	end
end)

-- Prompt the Game Pass purchase flow for a paid item.
promptPurchaseEvent.OnServerEvent:Connect(function(player, kind, name)
	if type(kind) ~= "string" or type(name) ~= "string" then
		return
	end
	local config = findItemConfig(kind, name)
	if not config or not config.GamePassId then
		return
	end
	local owned = kind == "Skin" and PlayerData.ownsSkin(player, name)
		or PlayerData.ownsBoard(player, name)
	if not owned then
		MarketplaceService:PromptGamePassPurchase(player, config.GamePassId)
	end
end)

----------------------------------------------------------------
-- Authoritative clock loop
----------------------------------------------------------------

-- Checks every match for a timeout. The active clock is derived from
-- os.clock(), so the loop only needs to catch the moment it hits zero.
local CHECK_INTERVAL = 0.25
local accumulated = 0

RunService.Heartbeat:Connect(function(dt)
	accumulated += dt
	if accumulated < CHECK_INTERVAL then
		return
	end
	accumulated = 0
	for player, match in matchByPlayer do
		if match.phase == "playing" and match.clockRunning then
			if match:remainingOf(match.activeColor) <= 0 then
				local winnerColor = match.activeColor == "w" and "b" or "w"
				local winner = match:playerOf(winnerColor)
				match.clockSeconds[match.activeColor] = 0
				match:endGame("timeout", (winner and winner.Name or "Opponent") .. " wins on time", winnerColor)
			end
		end
	end
end)