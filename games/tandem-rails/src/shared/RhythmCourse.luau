--!strict
-- One unit tangent per sample. Each phrase describes the direction of travel,
-- never a second clock. Knots are (eighths of the section, grade°, heading°).
local Transport = require("./RhythmTransport")
local Travel = require("./RhythmTravel")
local resolution = 16
local phrases: { [string]: { { number } } } = {
	Dispatch = { { 0, 0, 0 }, { 1, 0, 0 }, { 2, 7, 7 }, { 4, 0, 42 }, { 6, -7, 8 }, { 8, 0, -28 } },
	Climb = { { 0, 0, -28 }, { 2, 24, -44 }, { 4, 30, -10 }, { 6, 27, 27 }, { 7, 25, 33 }, { 8, 0, 36 } },
	Drop = { { 0, 0, 36 }, { 1.5, -42, 29 }, { 3, -44, 10 }, { 5, -37, -30 }, { 6, -26, -44 }, { 8, 0, -32 } },
	Junction = { { 0, 0, -32 }, { 4, 18, 4 }, { 8, 0, 40 } },
	Lock = { { 0, 0, 40 }, { 4, 0, 13 }, { 8, 0, -20 } },
	-- Both inserts meet the main course on the same level -20° tangent.
	-- The cat climbs onto a springboard, dives twice, then ducks under a beam.
	Entrance = { { 0, 0, -20 }, { 4, 26, 7 }, { 8, 0, 32 } },
	Pounce = { { 0, 0, 32 }, { 1, -37, 17 }, { 2.5, -14, -26 }, { 4, 22, -43 }, { 6, 17, 14 }, { 8, 0, 39 } },
	Claws = { { 0, 0, 39 }, { 2, -32, 10 }, { 4, -4, -30 }, { 6, 30, -36 }, { 8, 0, -8 } },
	Escape = { { 0, 0, -8 }, { 4, -16, 27 }, { 8, 0, 37 } },
	Return = { { 0, 0, 37 }, { 4, 22, 10 }, { 8, 0, -20 } },
	-- The tea-room entrance is level. Round the handles in opposite directions.
	Cabinet = { { 0, 0, -20 }, { 3, 0, -44 }, { 5, 0, -7 }, { 8, 0, 32 } },
	["Tea cups"] = { { 0, 0, 32 }, { 2, 9, 2 }, { 4, 0, -39 }, { 6, -9, -12 }, { 8, 0, 26 } },
	Porcelain = { { 0, 0, 26 }, { 2, 0, 43 }, { 4, 0, 7 }, { 6, 0, -7 }, { 8, 0, 27 } },
	Bridge = { { 0, 0, 27 }, { 3, 6, 42 }, { 5, -6, 2 }, { 8, 0, -20 } },
	Resume = { { 0, 0, -20 }, { 2, 17, -46 }, { 4, 0, -15 }, { 6, -15, 29 }, { 8, 0, 45 } },
	Sprint = { { 0, 0, 45 }, { 2, 22, 13 }, { 4, 0, -30 }, { 6, -24, -46 }, { 8, 0, -12 } },
	Finish = { { 0, 0, -12 }, { 2, 16, 30 }, { 4, 0, 48 }, { 6, -15, 10 }, { 8, 0, 0 } },
}

local function smooth(x: number)
	local u = math.clamp(x, 0, 1)
	return u * u * (3 - 2 * u)
end

-- Cubic Bézier between samples, expressed in Hermite form.
local function curve(a: number, b: number, da: number, db: number, u: number): number
	return a + (b - a) * u * u * (3 - 2 * u) + u * (1 - u) * ((1 - u) * da - u * db)
end

local function new(clock: Transport.Clock)
	local travel = Travel(clock)
	local studsPerBeat = travel.studsPerBeat
	local sections = if clock.track then clock.track.sections else {}
	local handedness = if clock.track and clock.track.layout.mirror then -1 else 1
	local shapes = {}
	for i, section in sections do
		local shape = section.id
		if section.song == "cupboard" then
			shape = if shape == "Entrance" then "Cabinet" elseif shape == "Return" then "Bridge" else shape
		end
		shapes[i] = assert(phrases[shape], "missing course phrase: " .. shape)
	end
	for i, section in sections do
		local knots = shapes[i]
		local entry, exit = knots[1], knots[#knots]
		local nextKnots = shapes[i + 1]
		assert(entry[1] == 0 and exit[1] == 8, "incomplete course phrase: " .. section.id)
		assert(
			(i > 1 or (entry[2] == 0 and entry[3] == 0))
				and exit[2] == (if nextKnots then nextKnots[1][2] else 0)
				and exit[3] == (if nextKnots then nextKnots[1][3] else 0),
			"discontinuous course tangent: " .. section.id
		)
	end
	-- Phrase boundaries stay on their musical beats. Interpolate the grade
	-- by arc length so slowing down actually rounds the lip of the hill.
	local boundaries = {}
	for i, section in sections do
		boundaries[i] = travel.at(section.beat)
	end
	boundaries[#sections + 1] = travel.at(clock.beats)
	local function tangent(distance: number): (number, number)
		for i = 1, #sections do
			local start, stop = boundaries[i], boundaries[i + 1]
			if distance < start or distance >= stop then
				continue
			end
			local knots = shapes[i]
			local at = (distance - start) * 8 / (stop - start)
			for j = 2, #knots do
				local a, b = knots[j - 1], knots[j]
				if at <= b[1] then
					local u = smooth((at - a[1]) / (b[1] - a[1]))
					return math.rad(a[2] + u * (b[2] - a[2])), handedness * math.rad(a[3] + u * (b[3] - a[3]))
				end
			end
		end
		return 0, 0
	end
	-- Store the actual distance at each musical sample. A shared unit
	-- tangent must be scaled by the length of the span being traversed.
	local steps = clock.beats * resolution
	local stations = { [0] = 0 }
	local valleys: { number } = {}
	local forward, height, lateral = { [0] = 0 }, { [0] = 0 }, { [0] = 0 }
	local pitch, yaw = { [0] = 0 }, { [0] = 0 }
	local dz, dy, dx = { [0] = 1 }, { [0] = 0 }, { [0] = 0 }
	for i = 1, steps do
		stations[i] = travel.at(i / resolution)
		local step = stations[i] - stations[i - 1]
		pitch[i], yaw[i] = tangent(stations[i])
		-- The first level tangent after each plunge marks the bottom. Pounce
		-- pulls out within its phrase, not at a music section boundary.
		local drop = travel.drops[#valleys + 1]
		if drop and i / resolution > drop and pitch[i - 1] < 0 and pitch[i] >= 0 then
			local u = -pitch[i - 1] / (pitch[i] - pitch[i - 1])
			table.insert(valleys, clock.time((i - 1 + u) / resolution))
		end
		local grade, heading = (pitch[i - 1] + pitch[i]) / 2, (yaw[i - 1] + yaw[i]) / 2
		local direction = math.cos(pitch[i])
		dz[i], dy[i], dx[i] = direction * math.cos(yaw[i]), math.sin(pitch[i]), direction * math.sin(yaw[i])
		local horizontal = step * math.cos(grade)
		forward[i] = forward[i - 1] + horizontal * math.cos(heading)
		height[i] = height[i - 1] + step * math.sin(grade)
		lateral[i] = lateral[i - 1] + horizontal * math.sin(heading)
	end
	assert(#valleys == #travel.drops, "a drop needs a pull-out")
	local function point(beat: number): (number, number, number, number, number)
		-- Continue straight through the count-in and beyond the finish.
		if beat <= 0 then
			return beat * studsPerBeat, 0, 0, 0, 0
		elseif beat >= clock.beats then
			return forward[steps] + (beat - clock.beats) * studsPerBeat, height[steps], 0, lateral[steps], 0
		end
		local at = beat * resolution
		local i = math.floor(at)
		local length = stations[i + 1] - stations[i]
		local u = (travel.at(beat) - stations[i]) / length
		return curve(forward[i], forward[i + 1], dz[i] * length, dz[i + 1] * length, u),
			curve(height[i], height[i + 1], dy[i] * length, dy[i + 1] * length, u),
			pitch[i] + u * (pitch[i + 1] - pitch[i]),
			curve(lateral[i], lateral[i + 1], dx[i] * length, dx[i + 1] * length, u),
			yaw[i] + u * (yaw[i + 1] - yaw[i])
	end
	-- Signed change of heading over a three-beat wheelbase. Use the same
	-- normalization for banking, steering into turns and flange friction.
	local function turn(at: number)
		local _, _, _, _, before = point(at - 1.5)
		local _, _, _, _, after = point(at + 1.5)
		return math.clamp((after - before) / math.rad(21), -1, 1)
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
		drops = travel.drops,
		valleys = table.freeze(valleys),
		atBeat = travel.at,
		distance = function(t: number): number
			return (travel.at(clock.at(t)))
		end,
		speed = function(t: number)
			local _, multiplier = travel.at(clock.at(t))
			return multiplier * studsPerBeat / clock.section(t).period
		end,
		point = point,
		turn = turn,
		warning = warning,
	}
end
export type Course = typeof(new(Transport(nil)))
return new
