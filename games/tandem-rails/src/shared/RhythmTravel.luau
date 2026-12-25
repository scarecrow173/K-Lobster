--!strict
-- Distances belong to the itinerary. Only the mixer clock decides which
-- beat to sample, even if the ride is mirrored, replayed or drawn late.
local Transport = require("./RhythmTransport")
local studsPerBeat = 22

-- Quarter notes relative to the drop accent, then multiples of the current
-- tempo's cruising speed. The final section cruises again at the new offset.
local profile = {
	{ -3, 1 },
	{ -1, 0.30 },
	{ 0, 0.30 },
	{ 1, 2 },
	{ 3, 2 },
	{ 5, 1 },
}

local function travel(clock: Transport.Clock)
	local drops: { number } = {}
	local spans = {}
	local offset = 0
	for _, section in if clock.track then clock.track.sections else {} do
		if section.id ~= "Drop" and section.id ~= "Pounce" then
			continue
		end
		table.insert(drops, section.beat)
		for i = 2, #profile do
			local a, b = profile[i - 1], profile[i]
			local start = section.beat + a[1]
			local length = b[1] - a[1]
			assert(length > 0 and a[2] > 0 and b[2] > 0, "crest must always move forward")
			assert(start >= 0 and (#spans == 0 or start >= spans[#spans].stop), "overlapping crest profiles")
			table.insert(spans, {
				start = start,
				stop = start + length,
				length = length,
				base = start + offset,
				initial = a[2],
				change = b[2] - a[2],
			})
			offset += length * ((a[2] + b[2]) / 2 - 1)
		end
	end

	-- Integral of smoothstep, smoothstep, and its derivative, respectively.
	-- No frame integration, rounding to slots, or mutable read cursor.
	local function at(beat: number): (number, number, number)
		for i = #spans, 1, -1 do
			local s = spans[i]
			if beat < s.start then
				continue
			end
			local u = math.min(1, (beat - s.start) / s.length)
			local area = s.initial * u + s.change * u ^ 3 * (1 - 0.5 * u)
			local station = s.base + s.length * area + math.max(0, beat - s.stop)
			return station * studsPerBeat,
				s.initial + s.change * u * u * (3 - 2 * u),
				s.change * 6 * u * (1 - u) / s.length
		end
		return beat * studsPerBeat, 1, 0
	end

	return { at = at, drops = table.freeze(drops), studsPerBeat = studsPerBeat }
end

return travel
