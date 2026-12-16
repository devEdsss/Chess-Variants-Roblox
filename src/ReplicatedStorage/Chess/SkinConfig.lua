--[[
	SkinConfig: shared look-and-feel settings for the menu and the board.
	Location: ReplicatedStorage.Chess.SkinConfig (ModuleScript)

	Required by MainMenu and ChessClient. If this module is missing, both
	scripts wait on it forever and the main menu never appears.
]]

local SkinConfig = {}

-- Menu / UI colours
SkinConfig.Palette = {
	Background = Color3.fromRGB(30, 30, 36),
	Panel = Color3.fromRGB(45, 45, 54),
	Text = Color3.fromRGB(240, 240, 240),
	Accent = Color3.fromRGB(129, 182, 76),
	Locked = Color3.fromRGB(217, 180, 91),
}

-- Board look and move highlights
SkinConfig.Board = {
	BorderSize = 8,
	BorderColor = Color3.fromRGB(30, 30, 36),
	LightSquare = Color3.fromRGB(238, 238, 210),
	DarkSquare = Color3.fromRGB(118, 150, 86),
	CoordinateColor = Color3.fromRGB(200, 200, 200),
	Highlights = {
		LastMove = { Color = Color3.fromRGB(246, 246, 105), Transparency = 0.5 },
		Check = { Color = Color3.fromRGB(235, 64, 52), Transparency = 0.35 },
		LegalMove = { Color = Color3.fromRGB(20, 20, 20), Transparency = 0.8 },
		Capture = { Color = Color3.fromRGB(20, 20, 20), Transparency = 0.8, Thickness = 4 },
		Selected = { Color = Color3.fromRGB(255, 255, 255), Thickness = 3 },
	},
}

-- Duck chess: the shared duck's picture.
-- Paste your Roblox image asset id between the quotes, e.g.
--   Image = "rbxassetid://1234567890",
-- While it is "", a duck emoji is shown instead.
SkinConfig.Duck = {
	Image = "rbxassetid://75524303833382",
}

-- Secret Queen: the badge shown on a secret queen pawn.
-- Paste your Roblox image asset ids between the quotes, e.g.
--   White = "rbxassetid://1234567890",
-- While one is "", a gold "Q" badge is shown instead.
SkinConfig.SecretQueenIcon = {
	White = "rbxassetid://113725733326650",
	Black = "rbxassetid://102383511150107",
}

-- Glyph colours used for any piece without an image
SkinConfig.Fallback = {
	WhitePieceColor = Color3.fromRGB(255, 255, 255),
	WhitePieceStroke = Color3.fromRGB(0, 0, 0),
	BlackPieceColor = Color3.fromRGB(25, 25, 25),
	BlackPieceStroke = Color3.fromRGB(255, 255, 255),
}



-- Piece-set skins.
-- Price = cost in Chess Tokens (0 = free).
-- GamePassId = Game Pass that permanently unlocks the skin (nil = no pass needed).
--   Replace the placeholder IDs below with your real Game Pass IDs from the
--   Creator Dashboard (Monetization -> Game Passes).
SkinConfig.Skins = {
	Default = {
		Price = 0,
		GamePassId = nil,
		SpriteSheet = nil, -- set this only for animated sprite-sheet pieces
		Pieces = {
			-- Put "rbxassetid://..." image ids here; "" shows a text glyph instead
			White = { 
				K = "rbxassetid://94070102533580",
				Q = "rbxassetid://113725733326650",
				R = "rbxassetid://71208714341482",
				B = "rbxassetid://112684664338208",
				N = "rbxassetid://131805265147079",
				P = "rbxassetid://85327445530291", 
			},
			Black = { 
				K = "rbxassetid://71841309708611",
				Q = "rbxassetid://102383511150107", 
				R = "rbxassetid://98268339927034",
				B = "rbxassetid://88719332009227",
				N = "rbxassetid://116556341861396",
				P = "rbxassetid://116042240476797", 
			},
		},
	},
	Wood = {
		Price = 0,
		GamePassId = nil,
		SpriteSheet = nil,
		Pieces = {
			White = {
				K = "", Q = "", R = "", B = "", N = "", P = "",
			},
			Black = {
				K = "", Q = "", R = "", B = "", N = "", P = "",
			},
		},
	},
	Neon = {
		Price = 750,
		GamePassId = nil, -- bought with Chess Tokens
		SpriteSheet = nil,
		Pieces = {
			White = {
				K = "", Q = "", R = "", B = "", N = "", P = "",
			},
			Black = {
				K = "", Q = "", R = "", B = "", N = "", P = "",
			},
		},
	},
	Golden = {
		Price = 1500,
		GamePassId = 100000001, -- TODO: replace with real Game Pass ID
		SpriteSheet = nil,
		Pieces = {
			White = {
				K = "", Q = "", R = "", B = "", N = "", P = "",
			},
			Black = {
				K = "", Q = "", R = "", B = "", N = "", P = "",
			},
		},
	},
}

-- Board skins: what the squares/border look like.
-- Boards are only visible to their owner; opponents never see them.
SkinConfig.Boards = {
	Classic = {
		Price = 0,
		GamePassId = nil,
		LightSquare = Color3.fromRGB(238, 238, 210),
		DarkSquare = Color3.fromRGB(118, 150, 86),
		BorderColor = Color3.fromRGB(30, 30, 36),
	},
	Marble = {
		Price = 0,
		GamePassId = nil,
		LightSquare = Color3.fromRGB(245, 245, 245),
		DarkSquare = Color3.fromRGB(160, 160, 170),
		BorderColor = Color3.fromRGB(60, 60, 70),
	},
	Midnight = {
		Price = 400,
		GamePassId = nil, -- bought with Chess Tokens
		LightSquare = Color3.fromRGB(70, 80, 110),
		DarkSquare = Color3.fromRGB(30, 35, 55),
		BorderColor = Color3.fromRGB(15, 15, 25),
	},
	Emerald = {
		Price = 900,
		GamePassId = 100000003, -- TODO: replace with real Game Pass ID
		LightSquare = Color3.fromRGB(210, 245, 220),
		DarkSquare = Color3.fromRGB(40, 120, 80),
		BorderColor = Color3.fromRGB(20, 60, 40),
	},
}

-- Chess Token economy
SkinConfig.Economy = {
	TokenName = "Chess Tokens",
	MatchReward = 25, -- tokens earned per completed match
	WinBonus = 25, -- extra tokens for a win
	RankedWinBonus = 15, -- extra tokens for a ranked win
}

-- Shop entry points (what the shop tab offers, in display order)
SkinConfig.Shop = {
	PieceSkins = { "Default", "Wood", "Neon", "Golden" },
	Boards = { "Classic", "Marble", "Midnight", "Emerald" },
}


SkinConfig.ActiveSkin = "Default"
SkinConfig.ActiveBoard = "Classic"

return SkinConfig