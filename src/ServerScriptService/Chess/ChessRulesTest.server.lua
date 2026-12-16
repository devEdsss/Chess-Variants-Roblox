-- ChessRulesTest: prints PASS/FAIL for each rule to the Output window.
-- Location: ServerScriptService.Chess.ChessRulesTest (Script)
-- How to run: press Play (server test) and read the Output window.

local ChessRules = require(script.Parent.ChessRules)

local passed, failed = 0, 0
local function check(name, condition)
	if condition then
		passed += 1
		print("PASS: " .. name)
	else
		failed += 1
		warn("FAIL: " .. name)
	end
end

local function hasMove(moves, ff, fr, tf, tr, promo)
	for _, m in moves do
		if m.from.file == ff and m.from.rank == fr
			and m.to.file == tf and m.to.rank == tr
			and (m.promotion or "Q") == (promo or "Q") then
			return true
		end
	end
	return false
end

local function movesFrom(moves, ff, fr)
	local count = 0
	for _, m in moves do
		if m.from.file == ff and m.from.rank == fr then
			count += 1
		end
	end
	return count
end

-- 1. Initial position
local g = ChessRules.new()
local wMoves = g:getLegalMoves("w")
check("initial position has exactly 20 legal moves", #wMoves == 20)

-- 2. Pawn single and double pushes
check("pawn can push one square (e2-e3)", hasMove(wMoves, 5, 2, 5, 3))
check("pawn can push two squares from start (e2-e4)", hasMove(wMoves, 5, 2, 5, 4))
check("pawn cannot push three squares (e2-e5)", not hasMove(wMoves, 5, 2, 5, 5))

-- 3. Knight and bishop movement from the start
check("knight can reach f3 and h3 from g1", hasMove(wMoves, 7, 1, 6, 3) and hasMove(wMoves, 7, 1, 8, 3))
check("bishop is blocked by its own pawns at start", not hasMove(wMoves, 3, 1, 5, 3))

-- 4. makeMove applies legal moves, rejects illegal ones, toggles turn
check("makeMove accepts e2-e4", (g:makeMove({ from = { file = 5, rank = 2 }, to = { file = 5, rank = 4 } })))
check("turn toggles to black after white moves", g.turn == "b")
check("makeMove rejects a three-square pawn leap", not (g:makeMove({ from = { file = 4, rank = 7 }, to = { file = 4, rank = 4 } })))
check("turn is unchanged after a rejected move", g.turn == "b")

-- 5. Captures
check("black plays d7-d5", (g:makeMove({ from = { file = 4, rank = 7 }, to = { file = 4, rank = 5 } })))
check("white captures e4xd5", (g:makeMove({ from = { file = 5, rank = 4 }, to = { file = 4, rank = 5 } })))
local cap = g:getPiece(4, 5)
check("captured square now holds the capturing pawn", cap ~= nil and cap.color == "w" and cap.type == "P")

-- 6. Pinned piece cannot move (leaves own king in check)
g = ChessRules.new()
g:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "R", file = 5, rank = 2 },
	{ color = "b", type = "R", file = 5, rank = 8 },
	{ color = "b", type = "K", file = 8, rank = 8 },
})
local pinMoves = g:getLegalMoves("w")
check("pinned rook can still move along the pin line (e2-e4)", hasMove(pinMoves, 5, 2, 5, 4))
check("pinned rook cannot leave the pin line (e2-a2)", not hasMove(pinMoves, 5, 2, 1, 2))
check("pinned rook has exactly 6 legal moves on the e-file", movesFrom(pinMoves, 5, 2) == 6)

-- 7. King cannot step into an attacked square
g = ChessRules.new()
g:setPosition({
	{ color = "w", type = "K", file = 4, rank = 4 },
	{ color = "b", type = "Q", file = 5, rank = 8 },
	{ color = "b", type = "K", file = 8, rank = 1 },
})
local kingMoves = g:getLegalMoves("w")
check("king cannot move onto the attacked e-file (d4-e5)", not hasMove(kingMoves, 4, 4, 5, 5))
check("king can move to a safe square (d4-d5)", hasMove(kingMoves, 4, 4, 4, 5))

-- 8. Must answer check: irrelevant move is rejected
g = ChessRules.new()
g:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "N", file = 7, rank = 1 },
	{ color = "b", type = "R", file = 5, rank = 8 },
	{ color = "b", type = "K", file = 8, rank = 6 },
})
local status = g:getGameStatus()
check("side to move in check reports status 'check'", status == "check")
check("move that ignores check is rejected", not (g:makeMove({ from = { file = 7, rank = 1 }, to = { file = 6, rank = 3 } })))
check("king can escape check (e1-d2)", (g:makeMove({ from = { file = 5, rank = 1 }, to = { file = 4, rank = 2 } })))

-- 9. Kingside castling
g = ChessRules.new()
g:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "R", file = 8, rank = 1 },
	{ color = "b", type = "K", file = 5, rank = 8 },
}, "w", { wK = true, wQ = true, bK = true, bQ = true })
check("kingside castle (e1-g1) is offered", hasMove(g:getLegalMoves("w"), 5, 1, 7, 1))
check("kingside castle is legal", (g:makeMove({ from = { file = 5, rank = 1 }, to = { file = 7, rank = 1 } })))
local kingAfterCastle = g:getPiece(7, 1)
local rookAfterCastle = g:getPiece(6, 1)
check("after kingside castle: king on g1, rook on f1",
	kingAfterCastle ~= nil and kingAfterCastle.type == "K" and rookAfterCastle ~= nil and rookAfterCastle.type == "R")

-- 10. Queenside castling
g = ChessRules.new()
g:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "R", file = 1, rank = 1 },
	{ color = "b", type = "K", file = 5, rank = 8 },
}, "w", { wK = true, wQ = true, bK = true, bQ = true })
check("queenside castle (e1-c1) is legal", (g:makeMove({ from = { file = 5, rank = 1 }, to = { file = 3, rank = 1 } })))
local kingQ = g:getPiece(3, 1)
local rookQ = g:getPiece(4, 1)
check("after queenside castle: king on c1, rook on d1",
	kingQ ~= nil and kingQ.type == "K" and rookQ ~= nil and rookQ.type == "R")

-- 11. Cannot castle through an attacked square
g = ChessRules.new()
g:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "R", file = 8, rank = 1 },
	{ color = "b", type = "K", file = 5, rank = 8 },
	{ color = "b", type = "R", file = 6, rank = 8 },
}, "w", { wK = true, wQ = true, bK = true, bQ = true })
check("cannot castle through an attacked square (f1 hit by Rf8)", not hasMove(g:getLegalMoves("w"), 5, 1, 7, 1))

-- 12. Cannot castle while in check
g = ChessRules.new()
g:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "R", file = 8, rank = 1 },
	{ color = "b", type = "K", file = 5, rank = 8 },
	{ color = "b", type = "Q", file = 8, rank = 4 },
}, "w", { wK = true, wQ = true, bK = true, bQ = true })
check("cannot castle while in check (Qh4+ on the e1-h4 diagonal)", not hasMove(g:getLegalMoves("w"), 5, 1, 7, 1))

-- 13. En passant
g = ChessRules.new()
g:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "P", file = 5, rank = 5 },
	{ color = "b", type = "K", file = 5, rank = 8 },
	{ color = "b", type = "P", file = 4, rank = 7 },
}, "b")
check("black plays d7-d5", (g:makeMove({ from = { file = 4, rank = 7 }, to = { file = 4, rank = 5 } })))
check("en passant capture e5xd6 is offered", hasMove(g:getLegalMoves("w"), 5, 5, 4, 6))
check("en passant capture is legal", (g:makeMove({ from = { file = 5, rank = 5 }, to = { file = 4, rank = 6 } })))
check("en passant removes the pawn from d5", g:getPiece(4, 5) == nil)
local epPawn = g:getPiece(4, 6)
check("capturing pawn lands on d6", epPawn ~= nil and epPawn.color == "w" and epPawn.type == "P")

-- 14. En passant expires after one turn
g = ChessRules.new()
g:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "P", file = 5, rank = 5 },
	{ color = "b", type = "K", file = 5, rank = 8 },
	{ color = "b", type = "P", file = 4, rank = 7 },
}, "b")
g:makeMove({ from = { file = 4, rank = 7 }, to = { file = 4, rank = 5 } })
g:makeMove({ from = { file = 5, rank = 1 }, to = { file = 4, rank = 1 } }) -- king waits
g:makeMove({ from = { file = 5, rank = 8 }, to = { file = 6, rank = 8 } }) -- black king waits
check("en passant is gone after one turn", not hasMove(g:getLegalMoves("w"), 5, 5, 4, 6))

-- 15. Promotion with choice
g = ChessRules.new()
g:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "P", file = 1, rank = 7 },
	{ color = "b", type = "K", file = 5, rank = 8 },
})
local promoMoves = g:getLegalMoves("w")
check("promotion offers Queen", hasMove(promoMoves, 1, 7, 1, 8, "Q"))
check("promotion offers Rook", hasMove(promoMoves, 1, 7, 1, 8, "R"))
check("promotion offers Bishop", hasMove(promoMoves, 1, 7, 1, 8, "B"))
check("promotion offers Knight", hasMove(promoMoves, 1, 7, 1, 8, "N"))
check("promote to Knight works", (g:makeMove({ from = { file = 1, rank = 7 }, to = { file = 1, rank = 8 }, promotion = "N" })))
local promoted = g:getPiece(1, 8)
check("promoted piece on a8 is a Knight", promoted ~= nil and promoted.type == "N" and promoted.color == "w")

-- 16. Checkmate (fool's mate played from the initial position)
g = ChessRules.new()
g:makeMove({ from = { file = 6, rank = 2 }, to = { file = 6, rank = 3 } }) -- 1. f3
g:makeMove({ from = { file = 5, rank = 7 }, to = { file = 5, rank = 5 } }) -- 1... e5
g:makeMove({ from = { file = 7, rank = 2 }, to = { file = 7, rank = 4 } }) -- 2. g4
g:makeMove({ from = { file = 4, rank = 8 }, to = { file = 8, rank = 4 } }) -- 2... Qh4#
local mateStatus = g:getGameStatus()
check("fool's mate is detected as checkmate", mateStatus == "checkmate")
check("checkmated side has no legal moves", #g:getLegalMoves("w") == 0)
check("checkmated side is in check", g:isInCheck("w"))

-- 17. Stalemate
g = ChessRules.new()
g:setPosition({
	{ color = "w", type = "K", file = 2, rank = 6 },
	{ color = "w", type = "Q", file = 3, rank = 7 },
	{ color = "b", type = "K", file = 1, rank = 8 },
}, "b")
local staleStatus = g:getGameStatus()
check("stalemate is detected (black king a8, Qc7/Kb6)", staleStatus == "stalemate")
check("stalemated side is not in check", not g:isInCheck("b"))
check("stalemated side has no legal moves", #g:getLegalMoves("b") == 0)

-- 18. Threefold repetition (knight shuffle back to the start position)
g = ChessRules.new()
for _ = 1, 2 do
	g:makeMove({ from = { file = 7, rank = 1 }, to = { file = 6, rank = 3 } }) -- Nf3
	g:makeMove({ from = { file = 7, rank = 8 }, to = { file = 6, rank = 6 } }) -- Nf6
	g:makeMove({ from = { file = 6, rank = 3 }, to = { file = 7, rank = 1 } }) -- Ng1
	g:makeMove({ from = { file = 6, rank = 6 }, to = { file = 7, rank = 8 } }) -- Ng8
end
check("threefold repetition is detected", g:isThreefoldRepetition())

-- 19. 50-move rule (100 halfmoves with no pawn move or capture)
g = ChessRules.new()
g:setPosition({
	{ color = "w", type = "K", file = 1, rank = 1 },
	{ color = "w", type = "N", file = 2, rank = 1 },
	{ color = "b", type = "K", file = 8, rank = 8 },
})
for _ = 1, 50 do
	g:makeMove({ from = { file = 2, rank = 1 }, to = { file = 3, rank = 3 } }) -- Nb1-c3
	g:makeMove({ from = { file = 8, rank = 8 }, to = { file = 7, rank = 8 } }) -- Kh8-g8
	g:makeMove({ from = { file = 3, rank = 3 }, to = { file = 2, rank = 1 } }) -- Nc3-b1
	g:makeMove({ from = { file = 7, rank = 8 }, to = { file = 8, rank = 8 } }) -- Kg8-h8
end
check("halfmove clock reaches 100", g.halfmoveClock >= 100)
check("50-move rule draw is detected", g:isFiftyMoveDraw())

-- 20. Insufficient material
g = ChessRules.new()
g:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "b", type = "K", file = 5, rank = 8 },
})
check("K vs K is insufficient material", g:isInsufficientMaterial())

g:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "B", file = 3, rank = 1 },
	{ color = "b", type = "K", file = 5, rank = 8 },
})
check("K+B vs K is insufficient material", g:isInsufficientMaterial())

g:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "N", file = 2, rank = 1 },
	{ color = "b", type = "K", file = 5, rank = 8 },
})
check("K+N vs K is insufficient material", g:isInsufficientMaterial())

g:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "B", file = 3, rank = 1 },
	{ color = "b", type = "B", file = 6, rank = 8 },
	{ color = "b", type = "K", file = 5, rank = 8 },
})
check("K+B vs K+B same-color bishops is insufficient material", g:isInsufficientMaterial())

g:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "B", file = 3, rank = 1 },
	{ color = "b", type = "B", file = 3, rank = 8 },
	{ color = "b", type = "K", file = 5, rank = 8 },
})
check("bishops on opposite colors is NOT insufficient material", not g:isInsufficientMaterial())

g:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "P", file = 5, rank = 2 },
	{ color = "b", type = "K", file = 5, rank = 8 },
})
check("K+P vs K is NOT insufficient material", not g:isInsufficientMaterial())

-- Duck chess
local function sq(file, rank)
	return { file = file, rank = rank }
end
local function mv(ff, fr, tf, tr)
	return { from = sq(ff, fr), to = sq(tf, tr) }
end

local d = ChessRules.new("Duck")
check("duck: cannot place before moving", not (d:placeDuck(sq(5, 3))))
check("duck: e2-e4 accepted", (d:makeMove(mv(5, 2, 5, 4))))
check("duck: still white's turn until the duck is placed", d.turn == "w" and d.awaitingDuck)
check("duck: no second piece move", not (d:makeMove(mv(4, 2, 4, 4))))
check("duck: cannot go on an occupied square", not (d:placeDuck(sq(5, 4))))
check("duck: placed on e6", (d:placeDuck(sq(5, 6))))
check("duck: turn passes to black", d.turn == "b" and not d.awaitingDuck)
check("duck: blocks a single push", not hasMove(d:getLegalMoves(), 5, 7, 5, 6))
check("duck: blocks a double push", not hasMove(d:getLegalMoves(), 5, 7, 5, 5))
d:makeMove(mv(1, 7, 1, 6))
check("duck: must move to a different square", not (d:placeDuck(sq(5, 6))))

d:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "R", file = 8, rank = 1 },
	{ color = "w", type = "R", file = 1, rank = 1 },
	{ color = "w", type = "N", file = 1, rank = 3 },
	{ color = "b", type = "R", file = 6, rank = 8 },
	{ color = "b", type = "K", file = 8, rank = 8 },
}, "w", { wK = true, wQ = true, bK = false, bQ = false })
check("duck: may castle through an attacked square", hasMove(d:getLegalMoves(), 5, 1, 7, 1))
d.duck = sq(1, 2)
check("duck: rook cannot slide through the duck", not hasMove(d:getLegalMoves(), 1, 1, 1, 2))
d.duck = sq(2, 1)
check("duck: blocks queenside castling", not hasMove(d:getLegalMoves(), 5, 1, 3, 1))
d.duck = sq(1, 4)
check("duck: knight jumps over it", hasMove(d:getLegalMoves(), 1, 3, 2, 5))
check("duck: king may walk into attack", hasMove(d:getLegalMoves(), 5, 1, 6, 2))

d:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "Q", file = 5, rank = 2 },
	{ color = "b", type = "K", file = 5, rank = 8 },
})
d:makeMove(mv(5, 2, 5, 8))
local status, detail = d:getGameStatus()
check("duck: capturing the king wins", status == "king captured" and detail == "white wins" and not d.awaitingDuck)

d:setPosition({
	{ color = "w", type = "K", file = 1, rank = 1 },
	{ color = "w", type = "P", file = 1, rank = 2 },
	{ color = "b", type = "K", file = 8, rank = 8 },
	{ color = "b", type = "R", file = 2, rank = 8 },
}, "b")
d:makeMove(mv(2, 8, 2, 2))
d:placeDuck(sq(1, 3))
check("duck: a player with a capture is not stalemated", (d:getGameStatus()) == "ongoing")
d:setPosition({
	{ color = "w", type = "K", file = 1, rank = 1 },
	{ color = "w", type = "P", file = 2, rank = 1 },
	{ color = "w", type = "P", file = 2, rank = 2 },
	{ color = "w", type = "P", file = 1, rank = 2 },
	{ color = "w", type = "P", file = 2, rank = 3 },
	{ color = "b", type = "P", file = 2, rank = 4 },
	{ color = "b", type = "K", file = 8, rank = 8 },
}, "b")
d:makeMove(mv(8, 8, 8, 7))
d:placeDuck(sq(1, 3))
status, detail = d:getGameStatus()
check("duck: stalemated player wins", status == "stalemate" and detail == "white wins")

-- Crazyhouse
local function canDrop(game, kind, file, rank)
	for _, m in game:getLegalDrops() do
		if m.drop == kind and m.to.file == file and m.to.rank == rank then
			return true
		end
	end
	return false
end

local c = ChessRules.new("Crazyhouse")
c:makeMove(mv(5, 2, 5, 4))
c:makeMove(mv(4, 7, 4, 5))
c:makeMove(mv(5, 4, 4, 5))
check("zh: captured pawn joins the capturer's reserve", c.pockets.w.P == 1)
c:makeMove(mv(4, 8, 4, 5))
check("zh: black gets a pawn back", c.pockets.b.P == 1)
check("zh: cannot drop on an occupied square", not canDrop(c, "P", 1, 2))
check("zh: cannot drop a pawn on rank 8", not canDrop(c, "P", 4, 8))
check("zh: drop is accepted", (c:makeDrop({ drop = "P", to = sq(5, 4) })))
check("zh: drop uses the piece and passes the turn", c.pockets.w.P == 0 and c.turn == "b")

c:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "P", file = 1, rank = 7 },
	{ color = "b", type = "K", file = 8, rank = 7 },
	{ color = "b", type = "R", file = 2, rank = 8 },
})
c:makeMove({ from = sq(1, 7), to = sq(1, 8), promotion = "Q" })
c:makeMove(mv(2, 8, 1, 8))
check("zh: captured promoted queen returns as a pawn", c.pockets.b.P == 1 and c.pockets.b.Q == 0)

c:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "b", type = "K", file = 5, rank = 8 },
	{ color = "b", type = "R", file = 1, rank = 1 },
})
c.pockets.w.N = 1
check("zh: a drop can block check", canDrop(c, "N", 3, 1))
check("zh: a drop that ignores check is illegal", not canDrop(c, "N", 3, 3))

c:setPosition({
	{ color = "w", type = "K", file = 7, rank = 6 },
	{ color = "w", type = "N", file = 5, rank = 7 }, -- covers g8
	{ color = "b", type = "K", file = 8, rank = 8 },
})
c.pockets.w.P = 1
c:makeDrop({ drop = "P", to = sq(7, 7) })
local zhStatus, zhDetail = c:getGameStatus()
check("zh: pawn drop can checkmate", zhStatus == "checkmate" and zhDetail == "white wins")

c:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "b", type = "K", file = 5, rank = 8 },
}, "w", { wK = false, wQ = false, bK = false, bQ = false })
c.pockets.w.R = 1
c.pockets.w.P = 1
c:makeDrop({ drop = "R", to = sq(8, 1) })
c:makeMove(mv(5, 8, 4, 8))
check("zh: dropped rook cannot castle", not hasMove(c:getLegalMoves(), 5, 1, 7, 1))
c:makeDrop({ drop = "P", to = sq(1, 2) })
c:makeMove(mv(4, 8, 5, 8))
check("zh: pawn dropped on its start rank can advance two", hasMove(c:getLegalMoves(), 1, 2, 1, 4))

-- Fog of War
local function at(file, rank)
	return (rank - 1) * 8 + file
end

local f = ChessRules.new("FogOfWar")
local seen = f:getVisibleSquares("w")
check("fog: sees own pieces and reachable squares", seen[at(5, 1)] and seen[at(5, 4)])
check("fog: does not see the enemy side at the start", not seen[at(5, 5)] and not seen[at(5, 7)])

f:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "P", file = 4, rank = 4 },
	{ color = "b", type = "P", file = 4, rank = 5 },
	{ color = "b", type = "K", file = 5, rank = 8 },
})
seen = f:getVisibleSquares("w")
check("fog: a blocked pawn cannot see ahead", not seen[at(4, 5)])
check("fog: a pawn does not see empty diagonals", not seen[at(3, 5)])

f:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "P", file = 4, rank = 5 },
	{ color = "b", type = "P", file = 5, rank = 7 },
	{ color = "b", type = "K", file = 8, rank = 8 },
}, "b")
f:makeMove(mv(5, 7, 5, 5))
seen = f:getVisibleSquares("w")
check("fog: en passant reveals the pawn and the passed square", seen[at(5, 5)] and seen[at(5, 6)])

f:setPosition({
	{ color = "w", type = "K", file = 5, rank = 1 },
	{ color = "w", type = "Q", file = 5, rank = 2 },
	{ color = "b", type = "K", file = 5, rank = 8 },
})
check("fog: no check warning", not f:isInCheck("b"))
f:makeMove(mv(5, 2, 5, 8))
local fogStatus, fogDetail = f:getGameStatus()
check("fog: capturing the king wins", fogStatus == "king captured" and fogDetail == "white wins")

-- Secret Queen
local s = ChessRules.new("SecretQueen")
check("sq: no moves before picking", #s:getLegalMoves() == 0)
check("sq: cannot pick an enemy pawn", not s:pickSecret("w", 4, 7))
check("sq: both players pick once", s:pickSecret("w", 4, 2) and s:pickSecret("b", 5, 7) and not s:pickSecret("w", 1, 2))
s:makeMove(mv(4, 2, 4, 4))
check("sq: a pawn-like move stays hidden", s:getPiece(4, 4).secret == true and s:getPiece(4, 4).type == "P")
s:makeMove(mv(1, 7, 1, 6))
s:makeMove(mv(4, 4, 8, 4))
check("sq: a queen move reveals it", s:getPiece(8, 4).type == "Q" and #s:getSecretSquares("w") == 0)

local function hidden(extra)
	local pieces = {
		{ color = "w", type = "K", file = 1, rank = 1 },
		{ color = "w", type = "P", file = 5, rank = 4, secret = true },
		{ color = "b", type = "K", file = 5, rank = 8 },
	}
	for _, p in extra or {} do
		table.insert(pieces, p)
	end
	s:setPosition(pieces)
end
hidden()
check("sq: a hidden queen line is not check", not s:isInCheck("b"))
check("sq: the hidden queen can take the king", hasMove(s:getLegalMoves(), 5, 4, 5, 8))
s:makeMove(mv(5, 4, 5, 8))
local sqStatus, sqDetail = s:getGameStatus()
check("sq: capturing the king wins", sqStatus == "king captured" and sqDetail == "white wins")
hidden()
s:makeMove(mv(5, 4, 5, 5))
check("sq: a single push does not reveal or give check", s:getPiece(5, 5).secret == true and not s:isInCheck("b"))

s:setPosition({
	{ color = "w", type = "K", file = 1, rank = 1 },
	{ color = "w", type = "P", file = 3, rank = 7, secret = true },
	{ color = "b", type = "K", file = 8, rank = 6 },
})
s:makeMove(mv(3, 7, 3, 8))
check("sq: reaching the last rank makes a queen", s:getPiece(3, 8).type == "Q" and not s:getPiece(3, 8).secret)

do
	-- Dice Chess
	local d = ChessRules.new("DiceChess")
	local function pc(color, kind, file, rank)
		return { color = color, type = kind, file = file, rank = rank }
	end
	local function dmv(ff, fr, tf, tr, promo, die)
		return { from = { file = ff, rank = fr }, to = { file = tf, rank = tr }, promotion = promo, die = die }
	end
	local function has(ff, fr, tf, tr, die)
		for _, m in d:getLegalMoves() do
			if m.from.file == ff and m.from.rank == fr and m.to.file == tf and m.to.rank == tr
				and (die == nil or m.die == die) then
				return true
			end
		end
		return false
	end
	local function setup(dice, extra, castling, turn)
		local pieces = { pc("w", "K", 5, 1), pc("b", "K", 5, 8) }
		for _, p in extra or {} do
			table.insert(pieces, p)
		end
		d:setPosition(pieces, turn or "w", castling)
		d:setDice(dice)
	end

	check("dice: a new game rolls three dice", #d.dice == 3)

	d = ChessRules.new("DiceChess")
	d:setDice({ "R", "Q", "K" })
	check("dice: a roll with nothing movable is forfeited", d:isTurnForfeited() and #d:getLegalMoves() == 0)
	d:passTurn()
	check("dice: passing gives black a fresh roll", d.turn == "b" and #d.dice == 3 and d.turnNumber == 2)

	d = ChessRules.new("DiceChess")
	d:setDice({ "P", "N", "N" })
	check("dice: only rolled piece types move", has(5, 2, 5, 4) and has(7, 1, 6, 3) and not has(4, 1, 4, 2))
	check("dice: a move spends its die and keeps the turn", d:makeMove(dmv(5, 2, 5, 4)) and d.turn == "w" and d.diceUsed[1])
	check("dice: a spent die cannot be reused", not d:makeMove(dmv(4, 2, 4, 4)))
	d:makeMove(dmv(7, 1, 6, 3))
	d:makeMove(dmv(6, 3, 7, 5))
	check("dice: turn passes after the third die", d.turn == "b" and d.turnNumber == 2)

	-- Must use the most dice: only the pawn move opens the bishop
	d = ChessRules.new("DiceChess")
	d:setDice({ "P", "B", "R" })
	check("dice: a move that would strand a die is refused", not has(3, 2, 3, 3) and has(1, 2, 1, 3) and has(5, 2, 5, 4))

	setup({ "Q", "N", "N" }, { pc("w", "Q", 5, 4) })
	check("dice: the king can be captured", has(5, 4, 5, 8))
	d:makeMove(dmv(5, 4, 5, 8))
	local st, detail = d:getGameStatus()
	check("dice: capturing the king wins at once", st == "king captured" and detail == "white wins" and #d:getLegalMoves() == 0)

	setup({ "N", "N", "N" }, { pc("w", "N", 4, 6), pc("w", "P", 1, 2) })
	check("dice: no check, the king may stay attacked", not d:isInCheck("b"))

	-- Castling needs both a King die and a Rook die
	local rights = { wK = true, wQ = false, bK = false, bQ = false }
	setup({ "K", "N", "N" }, { pc("w", "R", 8, 1) }, rights)
	check("dice: no castling with a King die alone", not has(5, 1, 7, 1))
	setup({ "K", "R", "N" }, { pc("w", "R", 8, 1) }, rights)
	check("dice: castling with King and Rook dice", has(5, 1, 7, 1))
	d:makeMove(dmv(5, 1, 7, 1))
	check("dice: castling spends both and moves the rook", d:getPiece(6, 1).type == "R" and d.turn == "b")

	-- Promotion
	setup({ "Q", "K", "K" }, { pc("w", "P", 1, 7) })
	check("dice: a Queen die promotes to a queen", has(1, 7, 1, 8, "Q") and #d:getLegalMoves() >= 1)
	check("dice: a Queen die cannot make a rook", not d:makeMove(dmv(1, 7, 1, 8, "R")))
	d:makeMove(dmv(1, 7, 1, 8, "Q"))
	check("dice: promoted by its own die", d:getPiece(1, 8).type == "Q" and d.diceUsed[1])
	setup({ "P", "K", "K" }, { pc("w", "P", 1, 7) })
	local n = 0
	for _, m in d:getLegalMoves() do
		if m.promotion then
			n += 1
		end
	end
	check("dice: a Pawn die promotes to any piece", n == 4)
	setup({ "K", "K", "K" }, { pc("w", "P", 1, 7) })
	check("dice: a King die does not promote", not has(1, 7, 1, 8))

	-- En passant
	local function epSetup(blackDice)
		setup({ "P", "N", "N" }, { pc("w", "P", 4, 2), pc("b", "P", 5, 4), pc("b", "N", 1, 8) }, nil, "w")
		d:makeMove(dmv(4, 2, 4, 4))
		if d.turn == "w" then d:passTurn() end
		d:setDice(blackDice)
	end
	epSetup({ "N", "P", "N" })
	check("dice: en passant with a Pawn die on the next turn", has(5, 4, 4, 3, "P"))
	d:makeMove(dmv(1, 8, 2, 6))
	check("dice: en passant survives another die in the same turn", has(5, 4, 4, 3))
	d:makeMove(dmv(5, 4, 4, 3))
	check("dice: en passant removes the pawn", d:getPiece(4, 4) == nil and d:getPiece(4, 3).color == "b")
	epSetup({ "N", "N", "N" })
	check("dice: no en passant without a Pawn die", not has(5, 4, 4, 3))
	d:passTurn()
	d:passTurn()
	d:setDice({ "P", "P", "P" })
	check("dice: the en passant chance expires", not has(5, 4, 4, 3))

	-- Random games: every turn must terminate and never leave a stuck state
	local stuck, finished = 0, 0
	for game = 1, 40 do
		math.randomseed(game)
		d = ChessRules.new("DiceChess")
		for step = 1, 600 do
			if d:getGameStatus() ~= "ongoing" then
				finished += 1
				break
			end
			if d:isTurnForfeited() then
				d:passTurn()
			else
				local moves = d:getLegalMoves()
				if not d:makeMove(moves[math.random(#moves)]) then
					stuck += 1
					break
				end
			end
		end
	end
	print("random games finished: " .. finished .. " of 40")
	check("dice: random games never get stuck", stuck == 0)

	local t0 = os.clock()
	d:setPosition({ pc("w", "K", 1, 1), pc("b", "K", 8, 8), pc("w", "Q", 4, 4), pc("w", "Q", 5, 4), pc("w", "Q", 3, 3), pc("w", "R", 2, 1), pc("w", "B", 3, 1), pc("w", "N", 4, 2) })
	d:setDice({ "Q", "R", "B" })
	d:getLegalMoves()
	print("busy position move generation (s): " .. (os.clock() - t0))
	t0 = os.clock()
	-- the Bishop die can never be used, so no branch reaches three
	d:setPosition({ pc("w", "K", 1, 1), pc("b", "K", 8, 8), pc("w", "Q", 4, 4), pc("w", "Q", 5, 4), pc("w", "Q", 3, 3) })
	d:setDice({ "Q", "Q", "B" })
	check("dice: an unusable die is ignored", #d:getLegalMoves() > 0)
	print("dead-die move generation (s): " .. (os.clock() - t0))
end

-- Bughouse ---------------------------------------------------------
do
	local function sq(f, r)
		return { file = f, rank = r }
	end
	local function bpc(color, kind, file, rank)
		return { color = color, type = kind, file = file, rank = rank }
	end

	-- Captures do NOT go to the capturer's own reserve; they are reported
	-- through lastCapture so the manager can hand them to the partner.
	local b = ChessRules.new("Bughouse")
	b:makeMove({ from = sq(5, 2), to = sq(5, 4) })
	b:makeMove({ from = sq(4, 7), to = sq(4, 5) })
	check("bughouse: no capture yet means no lastCapture", b.lastCapture == nil)
	b:makeMove({ from = sq(5, 4), to = sq(4, 5) }) -- exd5
	check("bughouse: capture reports the piece for the partner", b.lastCapture ~= nil and b.lastCapture.kind == "P" and b.lastCapture.by == "w")
	check("bughouse: capturer's own reserve stays empty", b.pockets.w.P == 0 and b.pockets.b.P == 0)

	-- A promoted piece reverts to a pawn when captured
	local q = ChessRules.new("Bughouse")
	q:setPosition({ bpc("w", "K", 5, 1), bpc("b", "K", 8, 8), bpc("w", "P", 1, 7), bpc("b", "R", 1, 2) }, "w")
	q:makeMove({ from = sq(1, 7), to = sq(1, 8), promotion = "Q" }) -- a8=Q+
	q:makeMove({ from = sq(1, 2), to = sq(1, 8) }) -- Rxa8 takes the promoted queen
	check("bughouse: captured promoted piece reverts to a pawn", q.lastCapture ~= nil and q.lastCapture.kind == "P" and q.lastCapture.by == "b")

	-- Pieces from the partner board arrive in the reserve and can be dropped
	local d = ChessRules.new("Bughouse")
	check("bughouse: addToPocket accepts a knight", d:addToPocket("w", "N"))
	check("bughouse: reserve counts the knight", d.pockets.w.N == 1)
	local drops = d:getLegalDrops("w")
	local onD4, onE1 = false, false
	for _, dr in drops do
		if dr.drop == "N" and dr.to.file == 4 and dr.to.rank == 4 then onD4 = true end
		if dr.to.file == 5 and dr.to.rank == 1 then onE1 = true end
	end
	check("bughouse: a knight may be dropped on an empty square", onD4)
	check("bughouse: cannot drop onto an occupied square", not onE1)
	check("bughouse: makeDrop succeeds and uses the piece", d:makeDrop({ drop = "N", to = sq(4, 4) }) and d.pockets.w.N == 0)
	check("bughouse: a drop passes the turn", d.turn == "b")

	-- Pawns cannot be dropped on rank 1 or 8, but may be dropped on rank 2
	local pd = ChessRules.new("Bughouse")
	pd:setPosition({ bpc("w", "K", 5, 1), bpc("b", "K", 5, 8) }, "w")
	pd:addToPocket("w", "P")
	local rank1, rank8, rank2 = false, false, false
	for _, dr in pd:getLegalDrops("w") do
		if dr.to.rank == 1 then rank1 = true end
		if dr.to.rank == 8 then rank8 = true end
		if dr.to.rank == 2 then rank2 = true end
	end
	check("bughouse: no pawn drop on rank 1", not rank1)
	check("bughouse: no pawn drop on rank 8", not rank8)
	check("bughouse: pawn may be dropped on rank 2", rank2)
	pd:makeDrop({ drop = "P", to = sq(1, 2) })
	pd:makeMove({ from = sq(5, 8), to = sq(5, 7) })
	check("bughouse: a pawn dropped on rank 2 can advance two squares", hasMove(pd:getLegalMoves("w"), 1, 2, 1, 4))

	-- Checkmate stands only if the defender has no blocking drop
	local function backRankMate()
		local m = ChessRules.new("Bughouse")
		-- White rook delivers check along the 8th rank; black king boxed in by own pawns
		m:setPosition({
			bpc("w", "K", 1, 1), bpc("b", "K", 7, 8),
			bpc("b", "P", 6, 7), bpc("b", "P", 7, 7), bpc("b", "P", 8, 7),
			bpc("w", "R", 1, 7),
		}, "w")
		m:makeMove({ from = sq(1, 7), to = sq(1, 8) })
		return m
	end
	local m1 = backRankMate()
	local status = m1:getGameStatus()
	check("bughouse: back-rank mate with empty reserve is checkmate", status == "checkmate")
	local m2 = backRankMate()
	m2:addToPocket("b", "R")
	check("bughouse: a blocking drop in reserve prevents checkmate", m2:getGameStatus() == "check")
	local blocks = false
	for _, dr in m2:getLegalDrops("b") do
		if dr.drop == "R" and dr.to.rank == 8 and dr.to.file >= 2 and dr.to.file <= 6 then blocks = true end
	end
	check("bughouse: the rook can be dropped on the checking line", blocks)

	-- No insufficient-material or fifty-move draws (pieces come back)
	local kk = ChessRules.new("Bughouse")
	kk:setPosition({ bpc("w", "K", 1, 1), bpc("b", "K", 8, 8) }, "w")
	check("bughouse: K vs K is not an automatic draw", kk:getGameStatus() == "ongoing")
end

print(string.format("ChessRules tests complete: %d passed, %d failed", passed, failed))
if failed > 0 then
	warn("CHESS RULES TESTS FAILED")
else
	print("ALL CHESS RULES TESTS PASSED")
end