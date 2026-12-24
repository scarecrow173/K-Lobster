--!strict
-- Vertical profile in the plane of travel. Parallel tracks share this arc exactly.
local Transport = require("./RhythmTransport")
local studsPerBeat = 22
local resolution = 16
local grades: { [string]: number } = { Climb = math.rad(11), Drop = math.rad(-12) }

local function new(clock: Transport.Clock)
	local sections = if clock.track then clock.track.sections else {}
	local function grade(beat: number): number
		for i, section in sections do
			local stop = if sections[i + 1] then sections[i + 1].beat else clock.beats
			if beat >= section.beat and beat < stop then
				-- A short roll-over hides distant prompts behind the crest.
				local ramp = math.min(12, (stop - section.beat) / 2)
				local u = math.min(1, (beat - section.beat) / ramp, (stop - beat) / ramp)
				return (grades[section.id] or 0) * u * u * (3 - 2 * u)
			end
		end
		return 0
	end
	-- Integrate the unit tangent once in equal arc steps. Seeking or skipping a
	-- render frame gives the same position as travelling through every sample.
	local steps = clock.beats * resolution
	local forward, height, pitch = { [0] = 0 }, { [0] = 0 }, { [0] = 0 }
	for i = 1, steps do
		pitch[i] = grade(i / resolution)
		local mid = (pitch[i - 1] + pitch[i]) / 2
		forward[i] = forward[i - 1] + math.cos(mid) * studsPerBeat / resolution
		height[i] = height[i - 1] + math.sin(mid) * studsPerBeat / resolution
	end
	local function point(beat: number): (number, number, number)
		local at = beat * resolution
		local i = math.clamp(math.floor(at), 0, steps - 1)
		local u = at - i
		return forward[i] + u * (forward[i + 1] - forward[i]),
			height[i] + u * (height[i + 1] - height[i]),
			pitch[i] + u * (pitch[i + 1] - pitch[i])
	end
	-- The side lights announce the incoming tempo, even on the slow approach.
	local function warning(t: number)
		local beat = clock.at(t)
		for i = 2, #sections do
			local nextSection = sections[i]
			if nextSection.beat > beat then
				local left = nextSection.beat - beat
				if left <= 8 and sections[i - 1].period ~= nextSection.period then
					return nextSection.id, left, ((t - nextSection.seconds) / nextSection.period) % 1
				end
				break
			end
		end
		return nil, nil, nil
	end
	return {
		studsPerBeat = studsPerBeat,
		distance = function(t: number)
			return clock.at(t) * studsPerBeat
		end,
		speed = function(t: number)
			return studsPerBeat / clock.section(t).period
		end,
		point = point,
		warning = warning,
	}
end
export type Course = typeof(new(Transport(nil)))
return new
