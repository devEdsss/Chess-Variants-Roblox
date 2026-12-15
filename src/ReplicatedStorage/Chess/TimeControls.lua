--[[
	TimeControls: shared time-control presets for chess matches.
	Location: ReplicatedStorage.Chess.TimeControls (ModuleScript)

	Single source of truth for clock settings. The server (ChessMatchManager)
	uses it to set match clocks; the client uses it to label the active
	time control. All increments are currently 0.
]]

local TimeControls = {}

TimeControls.Categories = {
	{
		Name = "Bullet",
		Presets = {
			{ Label = "1 min", Seconds = 60, Increment = 0 },
			{ Label = "1 min 25 s", Seconds = 85, Increment = 0 },
			{ Label = "2 min 25 s", Seconds = 145, Increment = 0 },
		},
	},
	{
		Name = "Blitz",
		Presets = {
			{ Label = "3 min", Seconds = 180, Increment = 0 },
			{ Label = "3 min 25 s", Seconds = 205, Increment = 0 },
			{ Label = "5 min", Seconds = 300, Increment = 0 },
		},
	},
	{
		Name = "Rapid",
		Presets = {
			{ Label = "10 min", Seconds = 600, Increment = 0 },
			{ Label = "15 min 25 s", Seconds = 925, Increment = 0 },
			{ Label = "20 min", Seconds = 1200, Increment = 0 },
		},
	},
}

-- The control used when pairing players into a new match.
TimeControls.DefaultCategory = "Blitz"
TimeControls.DefaultPresetIndex = 3

-- Returns the preset table for a category name and 1-based preset index,
-- or nil if the category/index does not exist.
function TimeControls.getPreset(categoryName, presetIndex)
	for _, category in TimeControls.Categories do
		if category.Name == categoryName then
			local index = math.clamp(presetIndex or 1, 1, #category.Presets)
			return category.Presets[index], category.Name
		end
	end
	-- Unknown category: fall back to the default.
	return TimeControls.getPreset(TimeControls.DefaultCategory, TimeControls.DefaultPresetIndex)
end

function TimeControls.getDefaultPreset()
	return TimeControls.getPreset(TimeControls.DefaultCategory, TimeControls.DefaultPresetIndex)
end

-- Formats remaining seconds as m:ss (or h:mm:ss for long controls).
function TimeControls.formatClock(seconds)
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

-- Human-readable name, e.g. "Blitz \u{2022} 5 min".
function TimeControls.describe(preset, categoryName)
	return string.format("%s \u{2022} %s", categoryName or "", preset.Label)
end

return TimeControls