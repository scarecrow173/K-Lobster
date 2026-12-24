--!strict
-- Read the G-2 chart at a song-relative time. Only the renderer chooses a scale in studs.
local Rhythm = require("./Rhythm")
local Chart = require("./RhythmChart")

export type Marker = { note: Chart.Note, lane: number, seconds: number }
export type Band = { lane: number, start: number, stop: number }

local directions: { [string]: number } = { L = -1, l = -1, ["<"] = -1, R = 1, r = 1, [">"] = 1 }
local horizon = (1 - Rhythm.line) / Rhythm.scroll

return function(notes: { Chart.Note }, song: number)
	local markers: { Marker } = {}
	local bands: { Band } = {}
	local holds: { [number]: Band } = {}

	local function seconds(slot: number): number
		return (Rhythm.position(slot, song) - Rhythm.line) / Rhythm.scroll
	end
	local function segment(hold: Band, stop: number)
		local first, last = math.max(0, hold.start), math.min(horizon, stop)
		if last > first then
			table.insert(bands, { lane = hold.lane, start = first, stop = last })
		end
	end

	for _, note in notes do
		local at = seconds(note.slot)
		if at >= horizon then
			break
		end
		local side = note.side
		local hold = holds[side]
		-- The release belongs to the last direction, even when its switch has scrolled past.
		local lane = directions[note.key] or (if side == 2 then 0 elseif hold then hold.lane else -1)
		if note.finish then
			holds[side] = { lane = lane, start = at, stop = seconds(note.finish) }
		elseif hold and (note.key == "<" or note.key == ">") then
			segment(hold, at)
			hold.lane, hold.start = lane, at
		elseif hold and note.key == "u" then
			segment(hold, at)
			holds[side] = nil
		end
		if at >= 0 then
			table.insert(markers, { note = note, lane = lane, seconds = at })
		end
	end
	for _, hold in holds do
		segment(hold, hold.stop)
	end
	return { markers = markers, bands = bands }
end
