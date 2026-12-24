--!strict
-- One immutable mapping per run. Song time excludes the count-in. Beats are zero-based.
local Music = require("./RhythmMusic")
local R = require("./Rhythm")
type Section = { beat: number, seconds: number, period: number, key: string, id: string }
local tracks: { [string]: any } = Music.tracks
local fixed = { beat = 0, seconds = 0, period = R.beat, key = "", id = "Fixed" }

local function new(song: string?)
	local track = if song then assert(tracks[song], "unknown song") else nil
	local sections: { Section } = if track then track.sections else { fixed }
	local beats = if track then track.beats else math.round(R.duration / R.beat)
	local function section(t: number): Section
		for i = #sections, 2, -1 do
			if t >= sections[i].seconds then
				return sections[i]
			end
		end
		return sections[1]
	end
	local function time(beat: number): number
		for i = #sections, 1, -1 do
			local s = sections[i]
			if beat >= s.beat or i == 1 then
				return s.seconds + (beat - s.beat) * s.period
			end
		end
		error("empty tempo map")
	end
	local function at(t: number): number
		local s = section(t)
		return s.beat + (t - s.seconds) / s.period
	end
	local ticks = table.create(beats * 2 + 1)
	for i = 0, beats * 2 do
		ticks[i + 1] = time(i / 2)
	end
	local function slot(index: number): number
		return ticks[index + 1] or time(index / 2)
	end
	-- The lane coordinate is proportional to distance, including across a tempo change.
	local function position(index: number, beat: number): number
		return R.line + (index / 2 - beat) * R.beat * R.scroll
	end
	local function arrival(x: number, t: number): number
		return time(at(t) + (x - R.line) / (R.beat * R.scroll))
	end
	local function nextGrid(earliest: number, step: number): number
		assert(step > 0, "positive beat subdivision required")
		return time(math.ceil(at(earliest) / step - 1e-9) * step)
	end
	return table.freeze({
		song = song,
		track = track,
		beats = beats,
		duration = time(beats),
		section = section,
		time = time,
		at = at,
		slot = slot,
		positionAtBeat = position,
		position = function(index: number, t: number)
			return position(index, at(t))
		end,
		arrival = arrival,
		nextGrid = nextGrid,
	})
end
export type Clock = typeof(new(nil))
return new
