--!strict
-- The playfield scrolls in musical time. Contacts sample the *same* lateral
-- position and flight as the camera, including when a frame skips a station.
local Map = require("./RhythmActionCourse")
local Transport = require("./RhythmTransport")
local smooth = function(u: number)
	return u * u * (3 - 2 * u)
end

export type Event = (side: number, kind: string, beat: number, link: string?) -> ()
local function car()
	return {
		from = 0,
		lane = 0,
		turnAt = -10,
		up = -10,
		down = -10,
		height = 0,
		plunge = false,
		load = nil :: number?,
		brace = false,
		bump = -10,
		land = -10,
		lift = -10,
		reward = -10,
		stamp = -10,
		cushioned = false,
	}
end
export type Car = typeof(car())

-- A stroke has a finite travel time. Reversing mid-stroke starts at the
-- current position, not at one of the outer rails.
local function across(c: Car, beat: number): number
	local u = math.clamp((beat - c.turnAt) / 0.62, 0, 1)
	return c.from + (c.lane - c.from) * smooth(u)
end
local function above(c: Car, beat: number): number
	if beat >= c.down or beat < c.up then
		return 0
	end
	local u = (beat - c.up) / (c.down - c.up)
	return c.height * (if c.plunge then 1 - u * u else 4 * u * (1 - u))
end

local function new(mode: string, clock: Transport.Clock, emit: Event?)
	local split = mode == "G-1X"
	local cars = if split then { car(), car() } else { car() }
	local course = Map.make(mode, clock)
	local stats = {
		points = 0,
		links = 0,
		burst = 0,
		layers = 1,
		cleared = 0,
		collisions = 0,
		cheese = 0,
		recoveries = 0,
		tosses = 0,
		cushions = 0,
		tunnels = 0,
	}
	local bars = {}
	local maximum = 0
	for _ = 1, clock.beats / 4 do
		table.insert(bars, { earned = 0, possible = 0 })
	end
	for _, s in course do
		local bar = bars[math.floor(s.beat / 4) + 1]
		local points = if s.kind == "rocker" or s.kind == "ramp"
			then 0
			elseif s.kind == "vault" or s.kind == "arch" then 200
			else 100
		bar.possible += points
		maximum += points
	end
	local cursor = 1
	local history: { string } = {}
	local function sound(side: number, kind: string, beat: number, link: string?)
		if emit then
			emit(side, kind, beat, link)
		end
	end
	local function jump(side: number, beat: number, high: boolean)
		local c = cars[side]
		if not split then
			-- Stop even an unfinished lane change at the axle's actual position.
			local x = across(c, beat)
			c.from, c.turnAt, c.lane = x, beat, x
		end
		c.up, c.down = beat, beat + (if high then 4 else 2)
		c.height = if high then 8.8 else 4.4
		c.brace, c.plunge, c.load = false, false, nil
		if high then
			c.lift = beat
			stats.tosses += 1
		end
		sound(if split then side else 2, "jump", beat, if high then "relay" else nil)
	end
	local function stamp(s: Map.Station, beat: number)
		s.launched = true
		local c = cars[s.side]
		c.stamp = beat
		local passenger = if split then 3 - s.side else 1
		-- A cart that jumped off the far end doesn't get dragged back
		-- down to the plank or credited with a second launch.
		if cars[passenger].down <= beat then
			jump(passenger, beat, true)
		end
	end
	local function land(beat: number)
		for side, c in cars do
			if c.height > 0 and c.down <= beat then
				c.land, c.height = c.down, 0
				c.cushioned = c.brace
				if c.cushioned then
					stats.cushions += 1
				end
				sound(if split then side else 2, if c.cushioned then "soft" else "land", c.land, nil)
				c.brace = false
			end
		end
	end
	local function contact(s: Map.Station)
		local at, kind = s.beat, s.kind
		local c = cars[s.side]
		local x, y = across(c, at), above(c, at)
		if kind == "rocker" then
			if s.armed then
				stamp(s, at)
			end
			return
		elseif kind == "ramp" then
			if y == 0 and (c.load or s.armed) then
				local charged = s.armed or (c.load and at - c.load >= 0.5)
				if charged and x * s.lane >= 0.7 then
					stamp(s, at)
				else
					jump(1, at, false)
				end
			end
			return
		end
		local pass, cheese = false, false
		if kind == "crate" then
			pass = x * s.lane <= -0.68
		elseif kind == "arch" then
			local under = x * s.lane >= 0.68 and y <= Map.clearance
			cheese = x * s.lane <= -0.68 and y >= Map.fence
			pass = under or cheese
			if under then
				stats.tunnels += 1
			end
		else
			pass = y >= Map.low
			if kind == "vault" then
				cheese = y >= Map.fence
				if pass and not cheese then
					stats.recoveries += 1
				end
			end
		end
		if pass then
			stats.cleared += 1
			local points = if cheese then 200 else 100
			local bar = bars[math.floor(at / 4) + 1]
			bar.earned += points
			stats.points += points
			c.reward = at
			if cheese then
				stats.cheese += 1
				stats.links += 1
				if stats.cheese % 4 == 0 then
					stats.burst += 1
				end
			end
		else
			c.bump = at
			stats.collisions += 1
		end
		local outcome = if cheese then "cheese" elseif pass then "clear" else "bump"
		s.outcome = outcome
		table.insert(history, outcome)
		local link = if cheese then (if stats.cheese % 4 == 0 then "burst" else "cooperation") else nil
		sound(if not split and kind == "rail" then 2 else s.side, outcome, at, link)
	end
	local function advance(beat: number)
		while course[cursor] and course[cursor].beat <= beat do
			local s = course[cursor]
			land(s.beat)
			contact(s)
			cursor += 1
		end
		land(beat)
	end
	local function board(side: number, beat: number): Map.Station?
		-- The plank extends one beat in front of its fulcrum. A rocker
		-- still has a short heel on the other side of the pivot.
		for i = math.max(1, cursor - 1), #course do
			local s = course[i]
			local left = s.beat - beat
			if left > 1 then
				break
			end
			if
				s.side == side
				and not s.launched
				and ((s.kind == "rocker" and left >= -0.25) or (s.kind == "ramp" and left > 0))
			then
				return s
			end
		end
		return nil
	end
	local function control(side: number, key: string, down: boolean, beat: number)
		advance(beat)
		local c = cars[if split then side else 1]
		if split then
			if key ~= "A" or not down then
				return
			end
			local plate = board(side, beat)
			if plate and plate.armed then
				return
			end
			local airborne = beat < c.down
			if airborne then
				-- A second press dives. It can land on a rocker, but cannot
				-- extend the flight or press a plank that's already behind us.
				c.height = above(c, beat)
				c.up, c.down, c.plunge = beat, math.min(c.down, beat + 0.42), true
				sound(side, "dive", beat, nil)
			end
			if plate and (not airborne or c.down <= plate.beat) then
				plate.armed = true
				c.stamp = beat
				if not airborne then
					sound(side, "stamp", beat, nil)
				end
				if beat >= plate.beat then
					stamp(plate, beat)
				end
			elseif not airborne then
				jump(side, beat, false)
			end
		elseif side == 1 then
			if key == "A" or not down or beat < c.down then
				return
			end
			local lane = if key == "L" then -1 else 1
			if c.lane == lane then
				return
			end
			c.from, c.turnAt, c.lane = across(c, beat), beat, lane
			sound(1, "turn", beat, nil)
		elseif key == "A" then
			if down then
				if beat < c.down then
					c.brace = true
				else
					c.load = beat
				end
			elseif c.load then
				local plate = board(1, beat)
				if plate and beat - c.load >= 0.5 and across(c, beat) * plate.lane >= 0.7 then
					plate.armed = true
					c.load = nil
				else
					jump(1, beat, false)
				end
			else
				c.brace = false
			end
		end
	end
	local function view(beat: number)
		local ahead = {}
		for i = cursor, #course do
			local s = course[i]
			if s.beat - beat > Map.sight then
				break
			end
			table.insert(ahead, { id = i, kind = s.kind, side = s.side, lane = s.lane, distance = s.beat - beat })
		end
		local vehicles = {}
		for _, c in cars do
			table.insert(vehicles, {
				x = across(c, beat),
				height = above(c, beat),
				airborne = beat < c.down,
				boosted = beat < c.down and c.height > Map.fence and not c.plunge,
				charging = c.load ~= nil,
				braced = c.brace,
			})
		end
		return { obstacles = ahead, cars = vehicles }
	end
	local function result()
		return {
			mode = mode,
			song = clock.song,
			elapsed = clock.duration,
			clear = true,
			chart = Map.revisions[mode],
			score = stats.points,
			maxScore = maximum,
			scoreRate = stats.points / maximum,
			links = stats.links,
			burst = stats.burst,
			cheese = stats.cheese,
			passed = stats.cleared,
			bumps = stats.collisions,
			launched = stats.tosses,
			lowSaves = stats.recoveries,
			underpasses = stats.tunnels,
			softLandings = stats.cushions,
			contacts = history,
		}
	end
	return {
		mode = mode,
		clock = clock,
		cars = cars,
		course = course,
		split = split,
		stats = stats,
		bars = bars,
		advance = advance,
		control = control,
		view = view,
		result = result,
		across = across,
		above = above,
	}
end
export type Round = typeof(new("G-1X", Transport("g1")))
export type Scene = typeof(new("G-1X", Transport("g1")).view(0))
return new
