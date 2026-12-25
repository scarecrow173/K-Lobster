--!strict
-- Local presentation of the shared arc. The track, the ribbons and the note
-- models sample the same moving frame, including the offsets on the outer rails.
local shared = game:GetService("ReplicatedStorage").Shared
local Transport = require(shared.RhythmTransport)
local Course = require(shared.RhythmCourse)
local Rhythm = require(shared.Rhythm)
local Motion = require(shared.RhythmMotion)
local Spring = require(game:GetService("ReplicatedStorage").Packages.FractalitySpring)
local cf, angles, v = CFrame.new, CFrame.Angles, Vector3.new
local horizon = Rhythm.horizon

local function smooth(x: number)
	local u = math.clamp(x, 0, 1)
	return u * u * (3 - 2 * u)
end

local function path(clock: Transport.Clock)
	local course = Course(clock)
	local beat, anchor, toLocal = 0, cf(), cf()
	local x0, y0, z0 = 0, 0, 0
	local sample = Motion(clock, course)
	local ride = { motion = sample(0), ahead = Vector3.zero, lag = 0 }
	local reduced = false
	local spring = Spring.new(1, 2, 0, 0)
	local previous: number? = nil
	-- At coasting speed two consecutive hits can overlap in projection.
	-- Give the whole track more depth there. Raising just the crest puts
	-- a second hill under the notes as the last few sleepers reach the line.
	local tolerance = course.studsPerBeat / 4
	local function projectedDepth(s: number, arc: number): number
		local deficit = s * course.studsPerBeat - arc
		if deficit <= tolerance or s >= 2 * horizon then
			return arc
		end
		-- Ease in beyond a quarter beat of lost spacing, with zero slope
		-- at the threshold. Leave the wheels and distant valley on the arc.
		local weight = smooth(s / 3) * (1 - smooth((s - horizon) / horizon))
		return arc + weight * (deficit - tolerance) ^ 2 / deficit
	end
	local function position(s: number)
		-- Offsets are musical beats so the reading window never shrinks.
		-- Both ends of every rail span and hold use the same arc map, even
		-- behind the line while the cart is crossing a change of speed.
		local arc = course.atBeat(beat + s) - ride.motion.distance
		if s <= 0 then
			return v(0, 0, -arc)
		end
		local depth = projectedDepth(s, arc)
		local z, y, _, x = course.point(beat + s)
		local p = toLocal * v(x - x0, y - y0, z0 - z)
		-- Flatten vertical curvature only in the playable window. At a sharp
		-- crest the real track can turn down faster than the line of sight.
		-- Restore the silhouettes of the hills beyond the last readable cue.
		local bend = 0.31 + 0.69 * smooth((s - 3.7) / 7.5)
		local relief = 0.025 + 0.82 * smooth((s - horizon) / 7)
		local m = ride.motion
		local pitch = if reduced then 0.08 else 0.075 - 0.055 * m.climb + 0.03 * m.dive
		-- Keep some of the world-space drop in the distance so the pull-out
		-- can be seen below the crest before the cart itself pitches over.
		local plunge = math.min(y - y0, 0) * 0.24 * smooth((s - horizon) / 7)
		local rise = p.Y * relief + plunge
		local limit = 0.30 * depth
		if not reduced then
			-- Open the far side of the valley below the reading window.
			-- Let the bend rise into view again as the lens catches up.
			local reveal = smooth((s - 3.75 - (horizon - 3.75) * m.peek) / 5.85)
			rise += reveal * (0.53 * math.min(0, y - y0) * (1 - 0.92 * m.chase) * (1 - 0.84 * m.load) + p.Y * 0.16)
			local bankAhead = m.chase * (1 - 0.88 * m.load) * smooth((s - 4.02) / 4.7) * math.exp(-((s - 9) / 10.5) ^ 2)
			rise += depth * 0.165 * bankAhead
			limit = depth * (0.30 + 0.22 * m.peek + 0.04 * m.chase)
			pitch += 0.17 * m.peek - 0.026 * m.chase + 0.032 * m.load
		end
		local fall = pitch * (depth - 11 * (1 - math.exp(-depth / 11)))
		local swing = if reduced
			then 0
			else (1.68 * m.peek + 0.56 * m.chase) * (1 - 0.68 * m.load) * smooth((s - horizon) / 7.8)
		local foreshortening = (arc + p.Z) * bend * 0.85
		return v(p.X * bend * (1 + swing), rise / (1 + math.abs(rise) / limit) - fall, -depth + foreshortening)
	end
	-- Ties, guards, lights and notes often ask for the same section.
	-- A pose is valid only until the next sample, even at the same time
	-- (the anchor or the motion setting may have changed).
	local poses: { [number]: CFrame } = {}
	local function update(seconds: number, line: CFrame, still: boolean?, burstAt: number?)
		table.clear(poses)
		local m = sample(seconds, burstAt)
		ride.motion = m
		beat, anchor, reduced = m.beat, line, still == true
		x0, y0, z0 = m.x, m.height, m.z
		toLocal = (angles(0, -m.yaw, 0) * angles(m.pitch, 0, 0)):Inverse()
		ride.ahead = position(m.lookBeats)
		local dt = if previous then seconds - previous else 0
		previous = seconds
		if dt < 0 or dt > 0.5 or (reduced and ride.lag ~= 0) then
			spring = Spring.new(1, 2, 0, 0)
			ride.lag = 0
		elseif not reduced and dt > 0 then
			spring:setGoal(math.clamp(m.acceleration / 18, -2.2, 2.2))
			ride.lag = spring:step(dt)
		end
		return beat
	end
	local function plane(s: number): CFrame
		if s <= 0 then
			return anchor * cf(position(s))
		end
		local p = position(s)
		local tangent = position(s + 0.025) - position(s - 0.025)
		local bank = if reduced or s <= horizon
			then 0
			else -math.rad(14) * course.turn(beat + s) * smooth((s - horizon) / 4)
		return anchor * CFrame.lookAt(p, p + tangent) * angles(0, 0, bank)
	end
	local function at(s: number): CFrame
		local pose = poses[s]
		if not pose then
			pose = plane(s)
			poses[s] = pose
		end
		return pose
	end
	return { course = course, update = update, at = at, ride = ride }
end
export type Ride = typeof(path(Transport(nil)).ride)
return path
