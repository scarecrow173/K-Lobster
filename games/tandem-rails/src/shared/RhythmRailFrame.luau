--!strict
-- Compile the authored edges once. The preview and the ride sample the very same geometry.
local Rhythm = require("./Rhythm")
local Transport = require("./RhythmTransport")
local Chart = require("./RhythmChart")

export type Marker = { note: Chart.Note, lane: number, glyph: string, beats: number }
export type Band = { note: Chart.Note, lane: number, first: number, last: number, start: number, stop: number }
local directions: { [string]: number } = { L = -1, l = -1, ["<"] = -1, R = 1, r = 1, [">"] = 1 }
local horizon = Rhythm.horizon

local function beats(slot: number, current: number): number
	local delta = slot / 2 - current
	return if math.abs(delta) < 1e-9 then 0 else delta
end

local function symbol(note: Chart.Note, lane: number, previous: Marker?): string
	local key = note.key
	if key == "u" then
		return "Release"
	elseif key == "<" or key == ">" then
		return "Switch"
	elseif lane == 0 then
		return "Diamond"
	elseif key == "x" then
		return "Button"
	elseif previous and previous.note.key == "u" and previous.lane == lane and previous.note.slot + 1 == note.slot then
		return "Repeat"
	end
	return "Direction"
end

local function placement(mode: string, note: Chart.Note, prior: Marker?): (number, string)
	if mode == "G-1" then
		return if note.side == 1 then -1 else 1, if note.side == 1 then "Circle" else "Diamond"
	end
	local lane = directions[note.key]
		or (if note.side == 2 then 0 elseif note.key == "u" then (prior :: Marker).lane else -1)
	return lane, symbol(note, lane, prior)
end

return function(mode: string, notes: { Chart.Note }, transport: Transport.Clock?)
	local clock = transport or Transport(nil)
	local markers: { Marker } = {}
	local bands: { Band } = {}
	local previous: { [number]: Marker } = {}
	local longest = 0
	local holds: { [number]: Chart.Note } = {}
	-- A release is in the lane reached by the LAST switch, even after the head has left the frame.
	for _, note in notes do
		local side = note.side
		local prior = previous[side]
		local lane, glyph = placement(mode, note, prior)
		local marker = { note = note, lane = lane, glyph = glyph, beats = 0 }
		table.insert(markers, marker)
		local hold = holds[side]
		if hold then
			longest = math.max(longest, beats(note.slot, prior.note.slot / 2))
			table.insert(bands, {
				note = hold,
				lane = prior.lane,
				first = prior.note.slot,
				last = note.slot,
				start = 0,
				stop = 0,
			})
			if note.key == "u" then
				holds[side] = nil
			end
		elseif note.finish then
			holds[side] = note
		end
		previous[side] = marker
	end

	-- Bands are ordered by end, not start (two hands may sustain at once).
	local firstMarker, firstBand, lastTime = 1, 1, -math.huge
	local frame: { markers: { Marker }, bands: { Band } } = { markers = {}, bands = {} }
	-- Borrowed until the next sample. Seeking backwards also resets the two cursors.
	local function sample(song: number)
		if song < lastTime then
			firstMarker, firstBand = 1, 1
		end
		lastTime = song
		local current = clock.at(song)
		table.clear(frame.markers)
		table.clear(frame.bands)
		for i = firstMarker, #markers do
			local m = markers[i]
			local at = beats(m.note.slot, current)
			if at >= horizon then
				break
			elseif at < 0 then
				firstMarker = i + 1
			else
				m.beats = at
				table.insert(frame.markers, m)
			end
		end
		for i = firstBand, #bands do
			local band = bands[i]
			local stop = beats(band.last, current)
			if stop <= 0 then
				firstBand = i + 1
			elseif stop >= horizon + longest then
				break
			else
				local start = beats(band.first, current)
				if start < horizon and band.note.result ~= "MISS" then
					band.start, band.stop = math.max(0, start), math.min(horizon, stop)
					table.insert(frame.bands, band)
				end
			end
		end
		return frame
	end
	return { sample = sample, markers = markers, bands = bands, horizon = horizon }
end
