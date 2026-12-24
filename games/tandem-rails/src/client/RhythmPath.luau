--!strict
-- Local presentation of the shared arc. The track, the ribbons and the note
-- models sample the same moving frame, including the offsets on the outer rails.
local shared = game:GetService("ReplicatedStorage").Shared
local Transport = require(shared.RhythmTransport)
local Course = require(shared.RhythmCourse)
local Rhythm = require(shared.Rhythm)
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
	local ride = { beat = 0, pitch = 0, yaw = 0, height = 0, climb = 0, dive = 0, turn = 0, crest = 0 }
	local reduced = false
	local function turn(t: number)
		local _, _, _, _, before = course.point(t - 1.5)
		local _, _, _, _, after = course.point(t + 1.5)
		return math.clamp((after - before) / math.rad(21), -1, 1)
	end
	local function update(seconds: number, line: CFrame, still: boolean?)
		beat = clock.at(seconds)
		ride.beat = beat
		anchor, reduced = line, still == true
		local z, y, pitch, x, yaw = course.point(beat)
		x0, y0, z0 = x, y, z
		toLocal = (angles(0, -yaw, 0) * angles(pitch, 0, 0)):Inverse()
		ride.pitch, ride.yaw, ride.height = pitch, yaw, y
		ride.turn = if reduced then 0 else turn(beat + 0.5)
		ride.climb = smooth(pitch / math.rad(32))
		ride.dive = smooth(-pitch / math.rad(43))
		-- Look over a steep crest just before the change of tempo. This is
		-- independent of frame duration and survives a seek or a replay.
		local _, _, nextGrade = course.point(beat + 4)
		local _, _, previousGrade = course.point(beat - 4)
		ride.crest = smooth((previousGrade - nextGrade - math.rad(22)) / math.rad(30))
		return beat, pitch
	end
	local function position(s: number)
		if s <= 0 then
			return v(0, 0, -s * course.studsPerBeat)
		end
		local z, y, _, x = course.point(beat + s)
		local p = toLocal * v(x - x0, y - y0, z0 - z)
		local depth = s * course.studsPerBeat
		-- Flatten vertical curvature only in the playable window. At a sharp
		-- crest the real track can turn down faster than the line of sight.
		-- Restore the silhouettes of the hills beyond the last readable cue.
		local bend = 0.31 + 0.69 * smooth((s - 3.7) / 7.5)
		local relief = 0.025 + 0.82 * smooth((s - horizon) / 7)
		local pitch = if reduced then 0.08 else 0.075 - 0.055 * ride.climb + 0.03 * ride.dive
		-- Keep some of the world-space drop in the distance so the pull-out
		-- can be seen below the crest before the cart itself pitches over.
		local plunge = math.min(y - y0, 0) * 0.24 * smooth((s - horizon) / 7)
		local rise = p.Y * relief + plunge
		local limit = 0.30 * depth
		local fall = pitch * (depth - 11 * (1 - math.exp(-2 * s)))
		return v(p.X * bend, rise / (1 + math.abs(rise) / limit) - fall, -depth + (depth + p.Z) * bend * 0.85)
	end
	local function at(s: number): CFrame
		if s <= 0 then
			return anchor * cf(0, 0, -s * course.studsPerBeat)
		end
		local p = position(s)
		local tangent = position(s + 0.025) - position(s - 0.025)
		local bank = if reduced then 0 else -math.rad(14) * turn(beat + s) * smooth((s - horizon) / 4)
		return anchor * CFrame.lookAt(p, p + tangent) * angles(0, 0, bank)
	end
	return { course = course, update = update, at = at, ride = ride }
end
export type Ride = typeof(path(Transport(nil)).ride)
return path
