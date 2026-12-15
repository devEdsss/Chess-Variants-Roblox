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

-- Glyph colours used for any piece without an image
SkinConfig.Fallback = {
	WhitePieceColor = Color3.fromRGB(255, 255, 255),
	WhitePieceStroke = Color3.fromRGB(0, 0, 0),
	BlackPieceColor = Color3.fromRGB(25, 25, 25),
	BlackPieceStroke = Color3.fromRGB(255, 255, 255),
}



SkinConfig.Skins = {
	Default = {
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
}


SkinConfig.ActiveSkin = "Default"

return SkinConfig