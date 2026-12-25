--!strict
-- Stations on the same longitudinal path as the train. No required button,
-- hit time or judgment is authored. The gaps around the two lips are intentional.
local Transport = require("./RhythmTransport")
local Course = {
	songs = { ["G-1X"] = "g1", ["G-2X"] = "g2" } :: { [string]: string },
	revisions = { ["G-1X"] = "workshop-v2", ["G-2X"] = "workshop-v3" } :: { [string]: string },
	sight = 7,
	low = 2.65,
	fence = 5.25,
	clearance = 1.35,
}
export type Station = {
	beat: number,
	kind: string,
	side: number,
	lane: number,
	armed: boolean?,
	launched: boolean?,
	outcome: string?,
}

-- Each strip covers four bars. Positive/negative posts belong to red/blue in
-- the twin ride. On the shared ride they mark the right/left side of the bed.
-- A rocker launches the OTHER car over a spool two beats later.
-- Each spring faces the fence and cheese. A low hop can take the other
-- lane, or turn there after landing.
type Strip = { { any } }
local twin: { Strip } = {
	{ { 5, "spool", 1 }, { 8, "spool", -1 }, { 12, "spool", 0 } },
	{ { 0, "rocker", 1 }, { 4, "rocker", -1 }, { 8, "rocker", 1 }, { 14, "paw", 0 } },
	{ { 1, "spool", -1 }, { 3, "spool", 1 }, { 6, "rocker", -1 }, { 10, "rocker", 1 }, { 14, "rocker", -1 } },
	{ { 2, "rocker", 1 }, { 6, "rocker", -1 }, { 12, "paw", 0 } },
	{ { 5, "paw", 0 }, { 8, "rocker", -1 }, { 12, "rocker", 1 } },
	{ { 0, "rocker", -1 }, { 4, "rocker", 1 }, { 10, "spool", 0 }, { 13, "spool", 0 } },
	{ { 0, "rocker", 1 }, { 4, "rocker", -1 }, { 9, "paw", 1 }, { 11, "paw", -1 }, { 14, "spool", 0 } },
	{ { 2, "rocker", -1 }, { 6, "rocker", 1 }, { 10, "rocker", -1 }, { 15, "paw", 0 } },
	{ { 3, "spool", 0 }, { 6, "rocker", 1 }, { 10, "rocker", -1 }, { 14, "rocker", 1 } },
	{ { 2, "rocker", -1 }, { 7, "paw", -1 }, { 9, "paw", 1 }, { 12, "rocker", -1 } },
	{ { 0, "rocker", 1 }, { 4, "rocker", -1 }, { 9, "spool", 0 }, { 12, "paw", 0 } },
	{ { 0, "rocker", -1 }, { 4, "rocker", 1 }, { 8, "rocker", -1 }, { 12, "rocker", 1 } },
	{ { 2, "spool", -1 }, { 4, "spool", 1 }, { 7, "spool", 0 }, { 10, "rocker", 1 }, { 14, "rocker", -1 } },
	{ { 2, "rocker", 1 }, { 6, "rocker", -1 }, { 11, "paw", 0 }, { 14, "spool", 0 } },
}
local shared: { Strip } = {
	{ { 4, "crate", 1 }, { 8, "crate", -1 }, { 12, "spool", 0 } },
	{ { 0, "ramp", -1 }, { 6, "crate", 1 }, { 8, "ramp", 1 }, { 14, "paw", 0 } },
	{ { 1, "crate", -1 }, { 4, "ramp", -1 }, { 9, "crate", 1 }, { 12, "ramp", 1 } },
	{ { 2, "crate", -1 }, { 4, "crate", 1 }, { 8, "ramp", -1 } },
	{ { 5, "paw", 0 }, { 8, "ramp", 1 }, { 14, "crate", -1 } },
	{ { 0, "ramp", -1 }, { 6, "crate", 1 }, { 8, "ramp", -1 }, { 14, "spool", 0 } },
	{ { 1, "crate", -1 }, { 3, "crate", 1 }, { 6, "ramp", 1 }, { 12, "ramp", -1 } },
	{ { 2, "spool", 0 }, { 5, "crate", -1 }, { 8, "ramp", 1 }, { 14, "paw", 0 } },
	{ { 2, "crate", 1 }, { 4, "ramp", -1 }, { 10, "ramp", -1 } },
	{ { 1, "crate", -1 }, { 3, "crate", 1 }, { 5, "ramp", 1 }, { 11, "ramp", -1 } },
	{ { 1, "spool", 0 }, { 4, "ramp", 1 }, { 9, "paw", 0 }, { 12, "ramp", -1 } },
	{ { 2, "crate", 1 }, { 4, "ramp", 1 }, { 10, "ramp", -1 } },
	{ { 0, "ramp", -1 }, { 6, "crate", -1 }, { 8, "crate", 1 }, { 11, "ramp", 1 } },
	{ { 1, "ramp", -1 }, { 7, "ramp", 1 }, { 14, "paw", 0 } },
}
-- The chase and the cupboard use opposite rhythms after the junction.
-- Leave four beats from a launch to the next rocker, and space to land
-- after jumping the paw on the last beat of strip 8.
local inserts = {
	boss = { 4, 5, 12, 6, 11, 7, 3, 8 },
	cupboard = { 10, 7, 3, 4, 6, 11, 8, 9 },
}
function Course.make(mode: string, clock: Transport.Clock): { Station }
	assert(Course.songs[mode] and clock.track, "action rides require a music program")
	local split = mode == "G-1X"
	local strips = if split then twin else shared
	local route: { Station } = {}
	local function add(beat: number, kind: string, side: number, lane: number)
		assert(beat >= 0 and beat < clock.beats and (#route == 0 or beat >= route[#route].beat), "invalid station")
		table.insert(route, { beat = beat, kind = kind, side = side, lane = lane })
	end
	for base = 0, clock.beats - 1, 16 do
		local song, bar = clock.sourceBar(base / 4 + 1)
		local index = (bar - 1) / 4 + 1
		if song == "boss" or song == "cupboard" then
			index = inserts[song][index]
		end
		for _, row in strips[index] do
			local beat, kind = base + row[1], row[2]
			local sign = if clock.track.layout.mirror then -row[3] else row[3]
			if song == "boss" and kind == "spool" then
				kind = "paw"
			end
			if split then
				if sign >= 0 then
					add(beat, kind, 1, 0)
				end
				if sign <= 0 then
					add(beat, kind, 2, 0)
				end
				if kind == "rocker" then
					add(beat + 2, "vault", if sign == 1 then 2 else 1, 0)
				end
			else
				add(beat, kind, 1, sign)
				if kind == "ramp" then
					add(beat + 1, "rail", 1, 0)
					add(beat + 3, "arch", 1, -sign)
				end
			end
		end
	end
	return route
end
return Course
