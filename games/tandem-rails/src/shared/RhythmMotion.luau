--!strict
-- A read-only consumer of the song and rail. Sampling is absolute, so a
-- seek, display offset, replay or skipped video frame cannot retime a note.
local Transport = require("./RhythmTransport")
local Course = require("./RhythmCourse")

local function smooth(x: number)
	local u = math.clamp(x, 0, 1)
	return u * u * (3 - 2 * u)
end

-- Beat-relative anticipation follows the score. The body, lens and short
-- landing pulse use seconds so their phase difference survives a BPM change.
local function rollover(
	clock: Transport.Clock,
	course: Course.Course,
	beat: number,
	seconds: number,
	crest: number,
	dive: number
)
	local hang, airtime, chase, compression = 0, 0, dive, 0
	for i, drop in course.drops do
		local offset = beat - drop
		if offset >= -7 and offset <= 9 then
			local age = seconds - clock.time(drop)
			local approach = smooth((offset + 3) / 2)
			local depart = smooth((age - 0.15) / 0.87)
			local window = smooth((offset + 7) / 3) * (1 - smooth((offset - 6) / 3))
			crest = crest * (1 - window) + approach * (1 - smooth((offset - 3) / 1.5))
			hang = approach * (1 - smooth(age / 0.23))
			airtime = approach * (0.33 + 0.67 * smooth(age / 0.18)) * (1 - smooth((age - 0.22) / 0.55))
			local blend = approach * (1 - smooth((offset - 3.25) / 2))
			chase = dive + (depart - dive) * blend
		end
		local bottom = seconds - course.valleys[i]
		compression = math.max(compression, smooth((bottom + 0.045) / 0.07) * (1 - smooth((bottom - 0.025) / 0.11)))
	end
	return crest, hang, airtime, chase, compression
end

local function new(clock: Transport.Clock, course: Course.Course)
	local function sample(seconds: number, burstAt: number?)
		local beat = clock.at(seconds)
		local z, y, pitch, x, yaw = course.point(beat)
		local section = clock.section(seconds)
		local distance, multiplier, slope = course.atBeat(beat)
		local previous = clock.section(section.seconds - 0.001)
		local speed = multiplier * course.studsPerBeat / section.period
		-- A tempo step itself is instantaneous. Spread its acceleration cue
		-- across the following 0.8 s, with zero displacement on the beat.
		local u = math.clamp((seconds - section.seconds) / 0.8, 0, 1)
		local change = course.studsPerBeat * (1 / section.period - 1 / previous.period)
		local acceleration = course.studsPerBeat * slope / section.period ^ 2
			+ change * multiplier * 6 * u * (1 - u) / 0.8
		local _, _, before = course.point(beat - 4)
		local _, _, after = course.point(beat + 4)
		local curvatureCue = smooth((before - after - math.rad(22)) / math.rad(30))
		local climb = smooth(pitch / math.rad(32))
		local dive = smooth(-pitch / math.rad(43))
		local crest, hang, airtime, chase, compression = rollover(clock, course, beat, seconds, curvatureCue, dive)
		local turn = course.turn(beat)
		-- Ease the perceived tempo step so the view does not snap at the
		-- valley. Only the actual (unsmoothed) speed drives wheel rotation.
		local felt = speed - change * multiplier * (1 - smooth((seconds - section.seconds) / 0.60))
		local curvature = (after - before) / (course.atBeat(beat + 4) - course.atBeat(beat - 4))
		local load = smooth(felt * felt * curvature / 12)
		local age = if burstAt then seconds - burstAt else math.huge
		local burst = smooth(age / 0.18) * (1 - smooth((age - 0.18) / 0.58))
		local tempoEnergy = smooth((felt / course.studsPerBeat - 2) / 1.125)
		-- Fade the section cue instead of stepping the running sounds on a key change.
		local prior = previous.energy or 2
		local cue = prior + ((section.energy or 2) - prior) * smooth(u)
		local energy = 0.8 * tempoEnergy + 0.2 * (cue - 1) / 3
		local nextId, left = course.warning(seconds)
		local tension = if (nextId == "Drop" or nextId == "Pounce") and left
			then smooth((8 - left) / 4) * smooth((left - 1) / 2)
			else 0
		local fade = smooth(seconds / 0.75) * smooth((clock.duration - seconds) / 0.8)
		-- The camera can still be floating when the wind hits. Keep a faint
		-- wheel bed through the hold and let the air follow the first rush
		-- of speed, then the slope. Never duck the player's hit or the score.
		local surge = math.clamp(multiplier - 1, 0, 1)
		local wind = 0.035 + 0.20 * energy + 0.61 * math.max(surge, dive) + 0.14 * burst
		local wheel = 0.42 + 0.30 * energy + 0.24 * load + 0.04 * compression
		local flange = math.abs(turn) * (0.5 + 0.32 * energy + 0.18 * load)
		return {
			beat = beat,
			distance = distance,
			section = section.id,
			song = section.song,
			energy = energy,
			x = x,
			height = y,
			z = z,
			pitch = pitch,
			yaw = yaw,
			turn = turn,
			climb = climb,
			dive = dive,
			crest = crest,
			hang = hang,
			airtime = airtime,
			chase = chase,
			peek = crest * (1 - chase),
			compression = compression,
			load = load,
			speed = speed,
			surge = surge,
			acceleration = acceleration,
			burst = burst,
			tension = tension,
			-- Weight the next three-dimensional centerline sample more at speed.
			lookBeats = 1.75 + 1.25 * energy + 0.5 * math.abs(turn) + 0.5 * crest,
			air = fade * wind * (1 - 0.98 * hang),
			roll = fade * wheel * (1 - 0.93 * hang),
			friction = fade * flange * (1 - 0.98 * hang),
		}
	end
	return sample
end

export type State = typeof(new(Transport(nil), Course(Transport(nil)))(0))
return new
