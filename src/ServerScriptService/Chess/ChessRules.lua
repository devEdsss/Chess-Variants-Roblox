--!strict
--[[
	ChessRules: server-authoritative base chess rules engine.
	Location: ServerScriptService.Chess.ChessRules (ModuleScript)

	The server owns all game state. Clients never run this module.
	Board: flat 64-array. Square index = (rank - 1) * 8 + file.
	Files 1-8 = a-h, ranks 1-8 = 1-8. White starts on ranks 1-2.
	Piece = { color = "w" | "b", type = "K","Q","R","B","N","P" }
	Move = { from = {file, rank}, to = {file, rank}, promotion = "Q"|"R"|"B"|"N" (optional) }
]]

local ChessRules = {}
ChessRules.__index = ChessRules

local KNIGHT_OFFSETS = { { 2, 1 }, { 2, -1 }, { -2, 1 }, { -2, -1 }, { 1, 2 }, { 1, -2 }, { -1, 2 }, { -1, -2 } }
local KING_OFFSETS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }
local BISHOP_DIRS = { { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }
local ROOK_DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }
local PROMOTION_TYPES = { "Q", "R", "B", "N" }
local DROP_TYPES = { "P", "N", "B", "R", "Q" }
-- Dice Chess: die faces 1-6, and how many dice are rolled each turn
local DIE_FACES = { "P", "N", "B", "R", "Q", "K" }
local DICE_PER_TURN = 3

local function idx(file, rank)
	return (rank - 1) * 8 + file
end

local function onBoard(file, rank)
	return file >= 1 and file <= 8 and rank >= 1 and rank <= 8
end

local function sameSquare(a, b)
	return a.file == b.file and a.rank == b.rank
end

local function enemyOf(color)
	return color == "w" and "b" or "w"
end

-- Would an ordinary pawn be able to make this move? (Path is already known
-- to be clear, because the move was generated.)
local function isPawnMove(self, piece, from, to)
	local dir = piece.color == "w" and 1 or -1
	local df, dr = to.file - from.file, to.rank - from.rank
	local target = self.board[idx(to.file, to.rank)]
	if df == 0 then
		if target then
			return false
		end
		if dr == dir then
			return true
		end
		local startRank = piece.color == "w" and 2 or 7
		return dr == 2 * dir and from.rank == startRank and not self.board[idx(from.file, from.rank + dir)]
	end
	local ep = self.enPassant
	return math.abs(df) == 1 and dr == dir and (target ~= nil or (ep ~= nil and sameSquare(to, ep)))
end

-- Applies a move with NO legality checks. Used by makeMove (after validation)
-- and by legality simulation on a cloned state. Returns the captured piece (if any).
local function applyMoveRaw(self, move)
	local from, to = move.from, move.to
	local piece = self.board[idx(from.file, from.rank)]
	local captured = self.board[idx(to.file, to.rank)]
	-- Secret Queen: decide whether this move gives the disguise away
	-- (checked before the board changes)
	local reveals = piece.secret
		and (to.rank == 1 or to.rank == 8 or not isPawnMove(self, piece, from, to))
	self.board[idx(from.file, from.rank)] = nil

	-- En passant capture: pawn moves diagonally onto the en passant target square (which is empty)
	if (piece.type == "P" or piece.exPawn) and self.enPassant and sameSquare(to, self.enPassant) and not captured
		and math.abs(to.file - from.file) == 1 and to.rank - from.rank == (piece.color == "w" and 1 or -1) then
		local capRank = to.rank + (piece.color == "w" and -1 or 1)
		captured = self.board[idx(to.file, capRank)]
		self.board[idx(to.file, capRank)] = nil
	end

	-- Crazyhouse: a captured piece joins the capturer's reserve. A promoted
	-- piece goes back to being a pawn.
	if self.variant == "Crazyhouse" and captured then
		local kind = captured.promoted and "P" or captured.type
		if kind ~= "K" then
			self.pockets[piece.color][kind] += 1
		end
	end

	-- Bughouse: the captured piece does NOT join this board's reserve. It
	-- goes to the capturer's partner on the other board, so the match
	-- manager reads lastCapture right after the move and passes it on.
	-- (A promoted piece reverts to a pawn.)
	self.lastCapture = nil
	if self.variant == "Bughouse" and captured then
		local kind = captured.promoted and "P" or captured.type
		if kind ~= "K" then
			self.lastCapture = { kind = kind, by = piece.color }
		end
	end

	-- A revealed secret queen is an ordinary-looking queen from now on
	if reveals then
		piece = { color = piece.color, type = "Q", exPawn = true }
	end

	-- Promotion (defaults to Queen if no choice supplied)
	if piece.type == "P" and not piece.secret and (to.rank == 8 or to.rank == 1) then
		piece = { color = piece.color, type = move.promotion or "Q", promoted = true }
	end
	self.board[idx(to.file, to.rank)] = piece

	-- Castling: king moves two files -> move the rook too
	if piece.type == "K" and math.abs(to.file - from.file) == 2 then
		if to.file == 7 then -- kingside: rook h -> f
			local rook = self.board[idx(8, from.rank)]
			self.board[idx(8, from.rank)] = nil
			self.board[idx(6, from.rank)] = rook
		else -- queenside: rook a -> d
			local rook = self.board[idx(1, from.rank)]
			self.board[idx(1, from.rank)] = nil
			self.board[idx(4, from.rank)] = rook
		end
	end

	-- Castling rights: king moved
	if piece.type == "K" then
		if piece.color == "w" then
			self.castling.wK, self.castling.wQ = false, false
		else
			self.castling.bK, self.castling.bQ = false, false
		end
	end
	-- Castling rights: rook moved away from, or was captured on, a home square
	if from.file == 1 and from.rank == 1 then self.castling.wQ = false end
	if from.file == 8 and from.rank == 1 then self.castling.wK = false end
	if from.file == 1 and from.rank == 8 then self.castling.bQ = false end
	if from.file == 8 and from.rank == 8 then self.castling.bK = false end
	if to.file == 1 and to.rank == 1 then self.castling.wQ = false end
	if to.file == 8 and to.rank == 1 then self.castling.wK = false end
	if to.file == 1 and to.rank == 8 then self.castling.bQ = false end
	if to.file == 8 and to.rank == 8 then self.castling.bK = false end

	-- Atomic variant: every capture explodes. The capturing piece, the
	-- captured piece, and all non-pawn pieces on the 8 surrounding squares
	-- are removed.
	if self.variant == "Atomic" and captured then
		self.board[idx(to.file, to.rank)] = nil
		for _, o in KING_OFFSETS do
			local f, r = to.file + o[1], to.rank + o[2]
			if onBoard(f, r) then
				local p = self.board[idx(f, r)]
				if p and p.type ~= "P" then
					self.board[idx(f, r)] = nil
					-- an exploded rook loses its castling right
					if p.type == "R" then
						if f == 1 and r == 1 then self.castling.wQ = false end
						if f == 8 and r == 1 then self.castling.wK = false end
						if f == 1 and r == 8 then self.castling.bQ = false end
						if f == 8 and r == 8 then self.castling.bK = false end
					end
				end
			end
		end
	end

	-- New en passant target after a double pawn push
	if piece.type == "P" and math.abs(to.rank - from.rank) == 2 then
		self.enPassant = { file = from.file, rank = (from.rank + to.rank) / 2 }
	else
		self.enPassant = nil
	end

	-- Halfmove clock resets on any pawn move or capture
	if piece.type == "P" or captured then
		self.halfmoveClock = 0
	else
		self.halfmoveClock += 1
	end

	if self.turn == "b" then
		self.fullmoveNumber += 1
	end
	self.turn = enemyOf(self.turn)

	return captured
end

local function emptyPockets()
	return {
		w = { P = 0, N = 0, B = 0, R = 0, Q = 0 },
		b = { P = 0, N = 0, B = 0, R = 0, Q = 0 },
	}
end

-- Crazyhouse drop with NO legality checks. Dropped rooks never regain
-- castling rights, because rights are only ever removed.
local function applyDropRaw(self, move)
	local color = self.turn
	self.board[idx(move.to.file, move.to.rank)] = { color = color, type = move.drop }
	self.pockets[color][move.drop] -= 1
	self.enPassant = nil
	self.halfmoveClock += 1
	if color == "b" then
		self.fullmoveNumber += 1
	end
	self.turn = enemyOf(color)
end

function ChessRules.new(variant)
	local self = setmetatable({}, ChessRules)
	self.variant = variant or "Classic"
	self.board = {}
	local backRank = { "R", "N", "B", "Q", "K", "B", "N", "R" }
	for file = 1, 8 do
		self.board[idx(file, 1)] = { color = "w", type = backRank[file] }
		self.board[idx(file, 2)] = { color = "w", type = "P" }
		self.board[idx(file, 7)] = { color = "b", type = "P" }
		self.board[idx(file, 8)] = { color = "b", type = backRank[file] }
	end
	self.turn = "w"
	self.castling = { wK = true, wQ = true, bK = true, bQ = true }
	self.enPassant = nil
	self.halfmoveClock = 0
	self.fullmoveNumber = 1
	self.positionCounts = {}
	self.moveHistory = {}
	-- Duck variant: the duck's square (nil until first placed), and
	-- whether the side to move still has to relocate it
	self.duck = nil
	self.awaitingDuck = false
	-- Crazyhouse reserves
	self.pockets = emptyPockets()
	-- Secret Queen: who has chosen their pawn
	self.secretPicked = { w = false, b = false }
	-- Dice Chess: this turn's roll, which dice are spent, and the pawns
	-- that may currently be taken en passant
	self.dice, self.diceUsed, self.epTargets = {}, {}, {}
	self.turnNumber = 1
	self.legalCache = nil
	if self.variant == "DiceChess" then
		self:rollDice()
	end
	self:recordPosition()
	return self
end

-- Load a custom position. Useful for tests and variant setup.
-- pieces: array of { color, type, file, rank }
-- castling: optional { wK, wQ, bK, bQ } (all false if omitted)
-- enPassant: optional { file, rank } target square
function ChessRules:setPosition(pieces, turn, castling, enPassant, halfmoveClock)
	self.board = {}
	for _, spec in pieces do
		self.board[idx(spec.file, spec.rank)] = { color = spec.color, type = spec.type, secret = spec.secret }
	end
	self.turn = turn or "w"
	self.castling = castling or { wK = false, wQ = false, bK = false, bQ = false }
	self.enPassant = enPassant
	self.halfmoveClock = halfmoveClock or 0
	self.fullmoveNumber = 1
	self.positionCounts = {}
	self.moveHistory = {}
	self.duck = nil
	self.awaitingDuck = false
	self.pockets = emptyPockets()
	self.secretPicked = { w = true, b = true }
	self.dice, self.diceUsed, self.epTargets = {}, {}, {}
	self.turnNumber = 1
	self.legalCache = nil
	self:recordPosition()
end

function ChessRules:getPiece(file, rank)
	if not onBoard(file, rank) then
		return nil
	end
	return self.board[idx(file, rank)]
end

function ChessRules:isDuck(file, rank)
	return self.duck ~= nil and self.duck.file == file and self.duck.rank == rank
end

-- Empty, on the board, and not holding the duck
function ChessRules:isOpen(file, rank)
	return onBoard(file, rank) and not self.board[idx(file, rank)] and not self:isDuck(file, rank)
end

function ChessRules:findKing(color)
	for i = 1, 64 do
		local p = self.board[i]
		if p and p.color == color and p.type == "K" then
			local rank = math.floor((i - 1) / 8) + 1
			local file = ((i - 1) % 8) + 1
			return file, rank
		end
	end
	return nil, nil
end

function ChessRules:isSquareAttacked(file, rank, byColor, includeKing)
	-- Pawns: an attacking pawn sits one rank behind the target (toward its own side)
	local pawnRank = rank + (byColor == "w" and -1 or 1)
	for df = -1, 1, 2 do
		local p = self:getPiece(file + df, pawnRank)
		if p and p.color == byColor and p.type == "P" then
			return true
		end
	end
	-- Knights
	for _, o in KNIGHT_OFFSETS do
		local p = self:getPiece(file + o[1], rank + o[2])
		if p and p.color == byColor and p.type == "N" then
			return true
		end
	end
	-- King (kings never capture in Atomic, so their "attacks" don't count there)
	if includeKing ~= false then
		for _, o in KING_OFFSETS do
			local p = self:getPiece(file + o[1], rank + o[2])
			if p and p.color == byColor and p.type == "K" then
				return true
			end
		end
	end
	-- Sliding pieces
	local slideSets = { { ROOK_DIRS, "R" }, { BISHOP_DIRS, "B" } }
	for _, set in slideSets do
		local dirs, primary = set[1], set[2]
		for _, d in dirs do
			local f, r = file + d[1], rank + d[2]
			while onBoard(f, r) do
				local p = self.board[idx(f, r)]
				if p then
					if p.color == byColor and (p.type == primary or p.type == "Q") then
						return true
					end
					break
				end
				f += d[1]
				r += d[2]
			end
		end
	end
	return false
end

function ChessRules:isInCheck(color)
	if self.variant == "Duck" or self.variant == "FogOfWar" or self.variant == "DiceChess" then
		return false -- no check in these variants
	end
	if self.variant == "Atomic" then
		return self:isAtomicCheck(color)
	end
	local kf, kr = self:findKing(color)
	if not kf then
		return false
	end
	return self:isSquareAttacked(kf, kr, enemyOf(color))
end

-- Atomic check: the king is threatened with explosion if an enemy piece
-- could capture onto the king's square or any of the 8 adjacent squares
-- (the explosion removes every non-pawn piece around the capture square).
-- Kings can't capture, so enemy king attacks never count.
function ChessRules:isAtomicCheck(color)
	local kf, kr = self:findKing(color)
	if not kf then
		return false
	end
	local enemy = enemyOf(color)
	for df = -1, 1 do
		for dr = -1, 1 do
			local f, r = kf + df, kr + dr
			if onBoard(f, r) then
				local p = self.board[idx(f, r)]
				-- a capturable piece of ours on that square means the enemy
				-- can explode there and take our king with it
				if p and p.color == color and self:isSquareAttacked(f, r, enemy, false) then
					return true
				end
			end
		end
	end
	return false
end

-- Shallow clone for move simulation. Board slots are replaced (never mutated
-- in place), so sharing piece tables is safe.
function ChessRules:clone()
	local copy = setmetatable({}, ChessRules)
	copy.board = {}
	for i = 1, 64 do
		copy.board[i] = self.board[i]
	end
	copy.turn = self.turn
	copy.castling = table.clone(self.castling)
	copy.enPassant = self.enPassant and { file = self.enPassant.file, rank = self.enPassant.rank } or nil
	copy.variant = self.variant
	copy.halfmoveClock = self.halfmoveClock
	copy.fullmoveNumber = self.fullmoveNumber
	copy.positionCounts = self.positionCounts
	copy.moveHistory = self.moveHistory
	copy.duck = self.duck
	copy.awaitingDuck = self.awaitingDuck
	copy.secretPicked = self.secretPicked
	-- Dice tables are replaced or copied, never shared with a simulation
	copy.dice = self.dice
	copy.diceUsed = table.clone(self.diceUsed)
	copy.epTargets = table.clone(self.epTargets)
	copy.turnNumber = self.turnNumber
	copy.pockets = { w = table.clone(self.pockets.w), b = table.clone(self.pockets.b) }
	return copy
end

function ChessRules:generateCastlingMoves(file, rank, color, moves)
	local homeRank = color == "w" and 1 or 8
	if file ~= 5 or rank ~= homeRank then
		return
	end
	local enemy = enemyOf(color)
	-- Duck chess allows castling out of, through and into attacks
	local ignoreAttacks = self.variant == "Duck" or self.variant == "FogOfWar" or self.variant == "DiceChess"
	local function safe(f)
		return ignoreAttacks or not self:isSquareAttacked(f, homeRank, enemy)
	end
	-- Kingside: f1/g1 open, king not in check, f1 and g1 not attacked
	if self.castling[color .. "K"]
		and self:isOpen(6, homeRank)
		and self:isOpen(7, homeRank)
		and safe(5) and safe(6) and safe(7) then
		moves[#moves + 1] = { from = { file = 5, rank = homeRank }, to = { file = 7, rank = homeRank }, castling = "K" }
	end
	-- Queenside: b1/c1/d1 open, king not in check, d1 and c1 not attacked
	if self.castling[color .. "Q"]
		and self:isOpen(2, homeRank)
		and self:isOpen(3, homeRank)
		and self:isOpen(4, homeRank)
		and safe(5) and safe(4) and safe(3) then
		moves[#moves + 1] = { from = { file = 5, rank = homeRank }, to = { file = 3, rank = homeRank }, castling = "Q" }
	end
end

function ChessRules:generatePieceMoves(file, rank, piece, moves)
	local color = piece.color
	local enemy = enemyOf(color)

	local function add(tf, tr, promo)
		moves[#moves + 1] = { from = { file = file, rank = rank }, to = { file = tf, rank = tr }, promotion = promo }
	end

	if piece.secret then
		local seen = {}
		for _, kind in { "P", "Q" } do
			local found = {}
			self:generatePieceMoves(file, rank, { color = color, type = kind }, found)
			for _, m in found do
				local key = idx(m.to.file, m.to.rank)
				if not seen[key] then
					seen[key] = true
					m.promotion = nil -- always becomes a queen
					moves[#moves + 1] = m
				end
			end
		end
	elseif piece.type == "P" then
		local dir = color == "w" and 1 or -1
		local startRank = color == "w" and 2 or 7
		local promoRank = color == "w" and 8 or 1
		local one = rank + dir
		if self:isOpen(file, one) then
			if one == promoRank then
				for _, t in PROMOTION_TYPES do
					add(file, one, t)
				end
			else
				add(file, one)
				local two = rank + dir * 2
				if rank == startRank and self:isOpen(file, two) then
					add(file, two)
				end
			end
		end
		for df = -1, 1, 2 do
			local f, r = file + df, rank + dir
			if onBoard(f, r) then
				local target = self:getPiece(f, r)
				if target and target.color == enemy then
					if r == promoRank then
						for _, t in PROMOTION_TYPES do
							add(f, r, t)
						end
					else
						add(f, r)
					end
				elseif self.enPassant and self.enPassant.file == f and self.enPassant.rank == r
					and not self:isDuck(f, r) then
					add(f, r)
				end
			end
		end
	elseif piece.type == "N" then
		for _, o in KNIGHT_OFFSETS do
			local f, r = file + o[1], rank + o[2]
			if onBoard(f, r) and not self:isDuck(f, r) then
				local target = self:getPiece(f, r)
				if not target or target.color == enemy then
					add(f, r)
				end
			end
		end
	elseif piece.type == "K" then
		for _, o in KING_OFFSETS do
			local f, r = file + o[1], rank + o[2]
			if onBoard(f, r) and not self:isDuck(f, r) then
				local target = self:getPiece(f, r)
				if self.variant == "Atomic" then
					-- Kings may never capture (the explosion would remove
					-- the king itself)
					if not target then
						add(f, r)
					end
				elseif not target or target.color == enemy then
					add(f, r)
				end
			end
		end
		self:generateCastlingMoves(file, rank, color, moves)
	else -- B, R, Q
		local dirSets
		if piece.type == "B" then
			dirSets = { BISHOP_DIRS }
		elseif piece.type == "R" then
			dirSets = { ROOK_DIRS }
		else
			dirSets = { BISHOP_DIRS, ROOK_DIRS }
		end
		for _, dirSet in dirSets do
			for _, d in dirSet do
				local f, r = file + d[1], rank + d[2]
				while onBoard(f, r) and not self:isDuck(f, r) do
					local target = self.board[idx(f, r)]
					if target then
						if target.color == enemy then
							add(f, r)
						end
						break
					end
					add(f, r)
					f += d[1]
					r += d[2]
				end
			end
		end
	end
end

function ChessRules:generatePseudoMoves(color)
	local moves = {}
	for rank = 1, 8 do
		for file = 1, 8 do
			local p = self.board[idx(file, rank)]
			if p and p.color == color then
				self:generatePieceMoves(file, rank, p, moves)
			end
		end
	end
	return moves
end

-- Dice Chess ----------------------------------------------------------
--
-- A turn is up to three moves, one per die. A move records the die it
-- spends in move.die; castling spends a King die AND a Rook die.
-- There is no check: a game is won by capturing the king.

local function findUnusedDie(self, kind)
	for i = 1, #self.dice do
		if self.dice[i] == kind and not self.diceUsed[i] then
			return i
		end
	end
	return nil
end

local function unusedDiceCount(self)
	local n = 0
	for i = 1, #self.dice do
		if not self.diceUsed[i] then
			n += 1
		end
	end
	return n
end

-- Every move the unused dice allow, ignoring the "use as many dice as
-- possible" rule
local function diceCandidates(self)
	local color = self.turn
	local has = {}
	for _, kind in DIE_FACES do
		has[kind] = findUnusedDie(self, kind) ~= nil
	end
	local promoRank = color == "w" and 8 or 1
	local prePromoRank = color == "w" and 7 or 2
	local dir = color == "w" and 1 or -1
	local moves = {}

	-- En passant is handled below, from epTargets
	local savedEP = self.enPassant
	self.enPassant = nil
	for rank = 1, 8 do
		for file = 1, 8 do
			local piece = self.board[idx(file, rank)]
			if piece and piece.color == color then
				local kind = piece.type
				-- A pawn about to promote can also be moved by the die of the
				-- piece it becomes
				local promoting = kind == "P" and rank == prePromoRank
				if has[kind] or (promoting and (has.N or has.B or has.R or has.Q)) then
					local found = {}
					self:generatePieceMoves(file, rank, piece, found)
					for _, m in found do
						if m.castling then
							if has.K and has.R then
								m.die = "K"
								moves[#moves + 1] = m
							end
						else
							if has[kind] then
								m.die = kind
								moves[#moves + 1] = m
							end
							if promoting and m.to.rank == promoRank and has[m.promotion] then
								moves[#moves + 1] = { from = m.from, to = m.to, promotion = m.promotion, die = m.promotion }
							end
						end
					end
				end
			end
		end
	end
	self.enPassant = savedEP

	if has.P then
		for _, t in self.epTargets do
			-- The double-pushed pawn must still be there, with the square it
			-- skipped still empty
			local victimRank = t.rank - dir
			local victim = self.board[idx(t.file, victimRank)]
			if t.color ~= color and victim and victim.color == t.color and victim.type == "P"
				and not self.board[idx(t.file, t.rank)] then
				for df = -1, 1, 2 do
					local file = t.file + df
					local pawn = onBoard(file, victimRank) and self.board[idx(file, victimRank)]
					if pawn and pawn.color == color and pawn.type == "P" then
						moves[#moves + 1] = {
							from = { file = file, rank = victimRank },
							to = { file = t.file, rank = t.rank },
							enPassant = true,
							die = "P",
						}
					end
				end
			end
		end
	end
	return moves
end

-- Applies one die's worth of a turn. The turn does NOT pass here.
local function applyDiceMove(self, move)
	local mover = self.turn
	local fullmove = self.fullmoveNumber
	self.enPassant = move.enPassant and { file = move.to.file, rank = move.to.rank } or nil
	local captured = applyMoveRaw(self, move)
	if self.enPassant then -- this was a double pawn push
		self.epTargets[#self.epTargets + 1] = { file = self.enPassant.file, rank = self.enPassant.rank, color = mover }
		self.enPassant = nil
	end
	self.turn = mover
	self.fullmoveNumber = fullmove
	self.diceUsed[findUnusedDie(self, move.die)] = true
	if move.castling then
		self.diceUsed[findUnusedDie(self, "R")] = true
	end
	return captured
end

local function diceSpentBy(move)
	return move.castling and 2 or 1
end

-- Upper bound on the dice that can still be spent: a die whose piece type
-- is gone is dead, unless a pawn is close enough to promoting to bring it
-- back. Lets the search stop early instead of trying every sequence.
local function usableDiceCount(self)
	local color = self.turn
	local owned = {}
	for i = 1, 64 do
		local p = self.board[i]
		if p and p.color == color then
			local rank = math.floor((i - 1) / 8) + 1
			if p.type == "P" and (color == "w" and rank >= 6 or color == "b" and rank <= 3) then
				return unusedDiceCount(self)
			end
			owned[p.type] = true
		end
	end
	local n = 0
	for i = 1, #self.dice do
		if not self.diceUsed[i] and owned[self.dice[i]] then
			n += 1
		end
	end
	return n
end

local bestDiceUse

-- The most dice that can be spent by a sequence starting with this move.
-- Capturing the king ends the game, so it always counts as a full turn.
local function diceValue(self, move, available)
	local target = self.board[idx(move.to.file, move.to.rank)]
	if target and target.type == "K" then
		return available
	end
	local spent = diceSpentBy(move)
	if spent >= available then
		return spent
	end
	local sim = self:clone()
	applyDiceMove(sim, move)
	return spent + bestDiceUse(sim)
end

bestDiceUse = function(self)
	local available = unusedDiceCount(self)
	local moves = diceCandidates(self)
	if available == 1 then
		return #moves > 0 and 1 or 0
	end
	local cap = usableDiceCount(self)
	local best = 0
	for _, move in moves do
		best = math.max(best, diceValue(self, move, available))
		if best >= cap then
			break
		end
	end
	return best
end

-- Candidates that keep the player on course to use the most dice
local function diceLegalMoves(self)
	if self.legalCache then
		return self.legalCache
	end
	local legal = {}
	if self:findKing("w") and self:findKing("b") then
		local available = unusedDiceCount(self)
		local values, best = {}, 0
		local moves = diceCandidates(self)
		for i, move in moves do
			values[i] = diceValue(self, move, available)
			best = math.max(best, values[i])
		end
		for i, move in moves do
			local target = self.board[idx(move.to.file, move.to.rank)]
			if values[i] == best or (target and target.type == "K") then
				legal[#legal + 1] = move
			end
		end
	end
	self.legalCache = legal
	return legal
end

-- Sets the roll for the current turn (rollDice and tests use this)
function ChessRules:setDice(faces)
	self.dice = table.clone(faces)
	self.diceUsed = {}
	for i = 1, #faces do
		self.diceUsed[i] = false
	end
	self.legalCache = nil
end

function ChessRules:rollDice()
	local faces = {}
	for i = 1, DICE_PER_TURN do
		faces[i] = DIE_FACES[math.random(#DIE_FACES)]
	end
	self:setDice(faces)
end

-- Ends the current turn and rolls for the next player. En passant chances
-- the outgoing player did not take are lost.
function ChessRules:passTurn()
	local mover = self.turn
	local kept = {}
	for _, t in self.epTargets do
		if t.color == mover then
			kept[#kept + 1] = t
		end
	end
	self.epTargets = kept
	if mover == "b" then
		self.fullmoveNumber += 1
	end
	self.turn = enemyOf(mover)
	self.turnNumber += 1
	self:rollDice()
end

-- True when the side to move cannot use any of its dice
function ChessRules:isTurnForfeited()
	return self.variant == "DiceChess"
		and self:findKing("w") ~= nil and self:findKing("b") ~= nil
		and #diceLegalMoves(self) == 0
end

local function makeDiceMove(self, move)
	for _, m in diceLegalMoves(self) do
		if sameSquare(m.from, move.from) and sameSquare(m.to, move.to)
			and (m.promotion or "Q") == (move.promotion or "Q")
			and (move.die == nil or move.die == m.die) then
			applyDiceMove(self, m)
			self.legalCache = nil
			self.moveHistory[#self.moveHistory + 1] = m
			-- The turn passes once nothing more can be played
			if self:findKing("w") and self:findKing("b") and #diceLegalMoves(self) == 0 then
				self:passTurn()
			end
			return true
		end
	end
	return false, "illegal move"
end

-- All fully legal moves for a color (defaults to side to move).
-- A move is legal only if it does not leave that color's own king in check.
function ChessRules:getLegalMoves(color)
	color = color or self.turn
	if self.variant == "DiceChess" then
		-- only the side to move has dice
		return color == self.turn and diceLegalMoves(self) or {}
	end
	if self.variant == "Duck" then
		-- No check, so every pseudo-legal move is legal. None are available
		-- while the duck is waiting to be placed or once a king is gone.
		if self.awaitingDuck or not self:findKing("w") or not self:findKing("b") then
			return {}
		end
		return self:generatePseudoMoves(color)
	end
	if self.variant == "FogOfWar" then
		if not self:findKing("w") or not self:findKing("b") then
			return {}
		end
		return self:generatePseudoMoves(color)
	end
	local secretQueen = self.variant == "SecretQueen"
	if secretQueen and not (self:isReady() and self:findKing("w") and self:findKing("b")) then
		return {}
	end
	local pseudo = self:generatePseudoMoves(color)
	local legal = {}
	if self.variant == "Atomic" then
		-- A move is legal only if the player's own king survives it (not
		-- removed by the explosion). A capture that explodes the ENEMY king
		-- is always legal -- it wins on the spot, even if the mover's own
		-- king would otherwise be left in check (explosions beat check).
		for _, move in pseudo do
			local sim = self:clone()
			applyMoveRaw(sim, move)
			if sim:findKing(color) then
				if not sim:findKing(enemyOf(color)) or not sim:isInCheck(color) then
					legal[#legal + 1] = move
				end
			end
		end
		return legal
	end
	for _, move in pseudo do
		local sim = self:clone()
		applyMoveRaw(sim, move)
		-- Capturing the king (possible only for a hidden queen) wins at once
		if (secretQueen and not sim:findKing(enemyOf(color))) or not sim:isInCheck(color) then
			legal[#legal + 1] = move
		end
	end
	return legal
end

function ChessRules:isLegalMove(move)
	for _, m in self:getLegalMoves(self.turn) do
		if sameSquare(m.from, move.from)
			and sameSquare(m.to, move.to)
			and (m.promotion or "Q") == (move.promotion or "Q") then
			return true
		end
	end
	return false
end

-- Public move entry point. Validates, applies, and records the position.
-- Returns true on success; false, reason on rejection.
function ChessRules:makeMove(move)
	if self.variant == "DiceChess" then
		return makeDiceMove(self, move)
	end
	if not self:isLegalMove(move) then
		return false, "illegal move"
	end
	local mover = self.turn
	applyMoveRaw(self, move)
	self.moveHistory[#self.moveHistory + 1] = move
	if self.variant == "Duck" and self:findKing(enemyOf(mover)) then
		-- The turn is only half done: the mover still has to place the duck.
		-- (Capturing the king ends the game at once, with no duck step.)
		self.turn = mover
		self.awaitingDuck = true
		return true
	end
	self:recordPosition()
	return true
end

-- Squares the duck may move to: any empty square except the one it is on
function ChessRules:getDuckSquares()
	local out = {}
	if not self.awaitingDuck then
		return out
	end
	for rank = 1, 8 do
		for file = 1, 8 do
			if self:isOpen(file, rank) then
				out[#out + 1] = { file = file, rank = rank }
			end
		end
	end
	return out
end

-- Second half of a Duck turn. Returns true on success; false, reason otherwise.
function ChessRules:placeDuck(square)
	if not self.awaitingDuck or not self:isOpen(square.file, square.rank) then
		return false, "illegal duck square"
	end
	self.duck = { file = square.file, rank = square.rank }
	self.awaitingDuck = false
	self.turn = enemyOf(self.turn)
	self:recordPosition()
	return true
end

-- Variants with reserves and drops.
function ChessRules:hasPockets()
	return self.variant == "Crazyhouse" or self.variant == "Bughouse"
end

-- Bughouse: a piece captured on the partner board arrives in this
-- board's reserve for `color`. Kings are ignored; pieces are never lost.
function ChessRules:addToPocket(color, kind)
	if self:hasPockets() and self.pockets[color] and self.pockets[color][kind] ~= nil then
		self.pockets[color][kind] += 1
		return true
	end
	return false
end

-- Crazyhouse: every legal drop for a color, as { drop = type, to = square }.
-- Kept separate from getLegalMoves because drops have no "from" square.
function ChessRules:getLegalDrops(color)
	color = color or self.turn
	local drops = {}
	if not self:hasPockets() then
		return drops
	end
	-- A drop can never expose your own king, so only test when in check
	local inCheck = self:isInCheck(color)
	for _, kind in DROP_TYPES do
		if self.pockets[color][kind] > 0 then
			for rank = 1, 8 do
				for file = 1, 8 do
					local backRank = rank == 1 or rank == 8
					if not self.board[idx(file, rank)] and not (kind == "P" and backRank) then
						local ok = true
						if inCheck then
							-- only blocking drops survive
							local sim = self:clone()
							sim.board[idx(file, rank)] = { color = color, type = kind }
							ok = not sim:isInCheck(color)
						end
						if ok then
							drops[#drops + 1] = { drop = kind, to = { file = file, rank = rank } }
						end
					end
				end
			end
		end
	end
	return drops
end

function ChessRules:makeDrop(move)
	for _, d in self:getLegalDrops(self.turn) do
		if d.drop == move.drop and sameSquare(d.to, move.to) then
			applyDropRaw(self, d)
			self.moveHistory[#self.moveHistory + 1] = d
			self:recordPosition()
			return true
		end
	end
	return false, "illegal drop"
end

-- Fog of War: a 64-array of booleans. A color sees its own pieces and
-- every square they can move to or capture on.
function ChessRules:getVisibleSquares(color)
	local visible = table.create(64, false)
	for i = 1, 64 do
		local p = self.board[i]
		if p and p.color == color then
			visible[i] = true
		end
	end
	local view = self:clone()
	if color ~= self.turn then
		view.enPassant = nil -- only the side to move can capture en passant
	end
	for _, m in view:generatePseudoMoves(color) do
		visible[idx(m.to.file, m.to.rank)] = true
		local ep = view.enPassant
		local p = view.board[idx(m.from.file, m.from.rank)]
		if ep and p.type == "P" and sameSquare(m.to, ep) then
			-- also reveal the pawn that can be taken
			visible[idx(m.to.file, m.from.rank)] = true
		end
	end
	return visible
end

-- Secret Queen setup -------------------------------------------------

function ChessRules:isReady()
	return self.variant ~= "SecretQueen" or (self.secretPicked.w and self.secretPicked.b)
end

function ChessRules:pickSecret(color, file, rank)
	local p = self:getPiece(file, rank)
	if self.variant ~= "SecretQueen" or self.secretPicked[color]
		or not p or p.color ~= color or p.type ~= "P" or rank ~= (color == "w" and 2 or 7) then
		return false
	end
	self.board[idx(file, rank)] = { color = color, type = "P", secret = true }
	self.secretPicked[color] = true
	if self:isReady() then
		self.positionCounts = {}
		self:recordPosition()
	end
	return true
end

-- Board indices of still-hidden queens, for one color or (nil) both
function ChessRules:getSecretSquares(color)
	local out = {}
	for i = 1, 64 do
		local p = self.board[i]
		if p and p.secret and (color == nil or p.color == color) then
			out[#out + 1] = i
		end
	end
	return out
end

function ChessRules:positionKey()
	local parts = {}
	for rank = 1, 8 do
		for file = 1, 8 do
			local p = self.board[idx(file, rank)]
			parts[#parts + 1] = p and (p.color .. p.type .. (p.promoted and "~" or "") .. (p.secret and "*" or "") .. (p.exPawn and "^" or "")) or "-"
		end
	end
	parts[#parts + 1] = self.turn
	parts[#parts + 1] = (self.castling.wK and "K" or "-") .. (self.castling.wQ and "Q" or "-")
		.. (self.castling.bK and "k" or "-") .. (self.castling.bQ and "q" or "-")
	parts[#parts + 1] = self.enPassant and (self.enPassant.file .. ":" .. self.enPassant.rank) or "-"
	if self.duck then
		parts[#parts + 1] = "duck" .. self.duck.file .. self.duck.rank
	end
	if self:hasPockets() then
		for _, color in { "w", "b" } do
			for _, kind in DROP_TYPES do
				parts[#parts + 1] = tostring(self.pockets[color][kind])
			end
		end
	end
	return table.concat(parts, ",")
end

function ChessRules:recordPosition()
	local key = self:positionKey()
	self.positionCounts[key] = (self.positionCounts[key] or 0) + 1
end

function ChessRules:isThreefoldRepetition()
	for _, count in self.positionCounts do
		if count >= 3 then
			return true
		end
	end
	return false
end

function ChessRules:isFiftyMoveDraw()
	return self.halfmoveClock >= 100
end

-- K vs K, K+single minor vs K, or only bishops all on the same square color.
function ChessRules:isInsufficientMaterial()
	local minors = {}
	local allBishopsSameColor = true
	local sawKnight = false
	local firstBishopSquareColor = nil
	local hasOther = false
	for rank = 1, 8 do
		for file = 1, 8 do
			local p = self.board[idx(file, rank)]
			if p and p.type ~= "K" then
				if p.type == "B" then
					local sqColor = (file + rank) % 2
					if firstBishopSquareColor == nil then
						firstBishopSquareColor = sqColor
					elseif sqColor ~= firstBishopSquareColor then
						allBishopsSameColor = false
					end
					minors[#minors + 1] = p
				elseif p.type == "N" then
					minors[#minors + 1] = p
					sawKnight = true
				else
					hasOther = true
				end
			end
		end
	end
	if hasOther then
		return false
	end
	if #minors == 0 then
		return true -- K vs K
	end
	if #minors == 1 then
		return true -- K+minor vs K
	end
	return allBishopsSameColor and not sawKnight
end

-- Returns status string, plus a detail string for terminal positions:
-- "checkmate" | "stalemate" | "insufficient material" | "threefold repetition"
-- | "50-move rule" | "check" | "ongoing"
function ChessRules:getGameStatus()
	if self.variant == "DiceChess" then
		-- No check, stalemate or automatic draws: only a king capture ends it
		if not self:findKing("b") then
			return "king captured", "white wins"
		end
		if not self:findKing("w") then
			return "king captured", "black wins"
		end
		return "ongoing"
	end
	if self.variant == "SecretQueen" then
		if not self:findKing("b") then
			return "king captured", "white wins"
		end
		if not self:findKing("w") then
			return "king captured", "black wins"
		end
		if not self:isReady() then
			return "ongoing"
		end
	end
	if self.variant == "FogOfWar" then
		if not self:findKing("b") then
			return "king captured", "white wins"
		end
		if not self:findKing("w") then
			return "king captured", "black wins"
		end
		if #self:getLegalMoves(self.turn) == 0 then
			return "stalemate", "draw"
		end
		if self:isThreefoldRepetition() then
			return "threefold repetition", "draw"
		end
		if self:isFiftyMoveDraw() then
			return "50-move rule", "draw"
		end
		return "ongoing"
	end
	if self.variant == "Duck" then
		if not self:findKing("b") then
			return "king captured", "white wins"
		end
		if not self:findKing("w") then
			return "king captured", "black wins"
		end
		if self.awaitingDuck then
			return "ongoing"
		end
		-- Stalemate WINS for the player who has no moves
		if #self:getLegalMoves(self.turn) == 0 then
			return "stalemate", self.turn == "w" and "white wins" or "black wins"
		end
		if self:isThreefoldRepetition() then
			return "threefold repetition", "draw"
		end
		if self:isFiftyMoveDraw() then
			return "50-move rule", "draw"
		end
		return "ongoing"
	end
	if self.variant == "Atomic" then
		-- A missing king means it was exploded by the previous move
		if not self:findKing("b") then
			return "king exploded", "white wins"
		end
		if not self:findKing("w") then
			return "king exploded", "black wins"
		end
		local moves = self:getLegalMoves(self.turn)
		if #moves == 0 then
			if self:isInCheck(self.turn) then
				return "checkmate", self.turn == "w" and "black wins" or "white wins"
			end
			return "stalemate", "draw"
		end
		if self:isInsufficientMaterial() then
			return "insufficient material", "draw"
		end
		if self:isThreefoldRepetition() then
			return "threefold repetition", "draw"
		end
		if self:isFiftyMoveDraw() then
			return "50-move rule", "draw"
		end
		if self:isInCheck(self.turn) then
			return "check"
		end
		return "ongoing"
	end
	local moves = self:getLegalMoves(self.turn)
	if #moves == 0 and #self:getLegalDrops(self.turn) == 0 then
		if self:isInCheck(self.turn) then
			return "checkmate", self.turn == "w" and "black wins" or "white wins"
		end
		return "stalemate", "draw"
	end
	-- Pieces come back in Crazyhouse, so no material or 50-move draws
	local classicDraws = not self:hasPockets()
	if classicDraws and self:isInsufficientMaterial() then
		return "insufficient material", "draw"
	end
	if self:isThreefoldRepetition() then
		return "threefold repetition", "draw"
	end
	if classicDraws and self:isFiftyMoveDraw() then
		return "50-move rule", "draw"
	end
	if self:isInCheck(self.turn) then
		return "check"
	end
	return "ongoing"
end

return ChessRules