--!strict
-- One unit tangent per sample. Each phrase describes the direction of travel,
-- never a second clock. Knots are (eighths of the section, grade°, heading°).
local Transport = require("./RhythmTransport")
local studsPerBeat = 22
local resolution = 16
local phrases: { [string]: { { number } } } = {
	Dispatch = { { 0, 0, 0 }, { 2, 14, 9 }, { 4, 0, 42 }, { 6, -13, 8 }, { 8, 0, -28 } },
	Climb = { { 0, 0, -28 }, { 2, 24, -44 }, { 4, 30, -10 }, { 6, 27, 27 }, { 7, 25, 33 }, { 8, 0, 36 } },
	Drop = { { 0, 0, 36 }, { 1.5, -42, 29 }, { 3, -44, 10 }, { 5, -37, -30 }, { 6, -26, -44 }, { 8, 0, -32 } },
	Junction = { { 0, 0, -32 }, { 4, 18, 4 }, { 8, 0, 40 } },
	Lock = { { 0, 0, 40 }, { 4, -12, 24 }, { 8, 0, -20 } },
	Resume = { { 0, 0, -20 }, { 2, 17, -46 }, { 4, 0, -15 }, { 6, -15, 29 }, { 8, 0, 45 } },
	Sprint = { { 0, 0, 45 }, { 2, 22, 13 }, { 4, 0, -30 }, { 6, -24, -46 }, { 8, 0, -12 } },
	Finish = { { 0, 0, -12 }, { 2, 16, 30 }, { 4, 0, 48 }, { 6, -15, 10 }, { 8, 0, 0 } },
}

local function smooth(x: number)
	local u = math.clamp(x, 0, 1)
	return u * u * (3 - 2 * u)
end

local function new(clock: Transport.Clock)
	local sections = if clock.track then clock.track.sections else {}
	local function tangent(beat: number): (number, number)
		for i, section in sections do
			local stop = if sections[i + 1] then sections[i + 1].beat else clock.beats
			if beat < section.beat or beat >= stop then
				continue
			end
			local knots = assert(phrases[section.id], "missing course phrase: " .. section.id)
			local at = (beat - section.beat) * 8 / (stop - section.beat)
			for j = 2, #knots do
				local a, b = knots[j - 1], knots[j]
				if at <= b[1] then
					local u = smooth((at - a[1]) / (b[1] - a[1]))
					return math.rad(a[2] + u * (b[2] - a[2])), math.rad(a[3] + u * (b[3] - a[3]))
				end
			end
		end
		return 0, 0
	end
	-- Integrate equal arc steps once. Heading to the right is positive.
	local steps, step = clock.beats * resolution, studsPerBeat / resolution
	local forward, height, lateral = { [0] = 0 }, { [0] = 0 }, { [0] = 0 }
	local pitch, yaw = { [0] = 0 }, { [0] = 0 }
	for i = 1, steps do
		pitch[i], yaw[i] = tangent(i / resolution)
		local grade, heading = (pitch[i - 1] + pitch[i]) / 2, (yaw[i - 1] + yaw[i]) / 2
		local horizontal = step * math.cos(grade)
		forward[i] = forward[i - 1] + horizontal * math.cos(heading)
		height[i] = height[i - 1] + step * math.sin(grade)
		lateral[i] = lateral[i - 1] + horizontal * math.sin(heading)
	end
	local function point(beat: number): (number, number, number, number, number)
		-- Continue straight through the count-in and beyond the finish.
		if beat <= 0 then
			return beat * studsPerBeat, 0, 0, 0, 0
		elseif beat >= clock.beats then
			return forward[steps] + (beat - clock.beats) * studsPerBeat, height[steps], 0, lateral[steps], 0
		end
		local at = beat * resolution
		local i = math.floor(at)
		local u = at - i
		return forward[i] + u * (forward[i + 1] - forward[i]),
			height[i] + u * (height[i + 1] - height[i]),
			pitch[i] + u * (pitch[i + 1] - pitch[i]),
			lateral[i] + u * (lateral[i + 1] - lateral[i]),
			yaw[i] + u * (yaw[i + 1] - yaw[i])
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
