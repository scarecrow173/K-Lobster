--!strict
-- A read-only consumer of the song and rail. Sampling is absolute, so a
-- seek, display offset, replay or skipped video frame cannot retime a note.
local Transport = require("./RhythmTransport")
local Course = require("./RhythmCourse")

local function smooth(x: number)
	local u = math.clamp(x, 0, 1)
	return u * u * (3 - 2 * u)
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
		local crest = smooth((before - after - math.rad(22)) / math.rad(30))
		local climb = smooth(pitch / math.rad(32))
		local dive = smooth(-pitch / math.rad(43))
		local turn = course.turn(beat)
		-- Pull-out pressure increases with speed squared and upward curvature.
		local curvature = (after - before) / (course.atBeat(beat + 4) - course.atBeat(beat - 4))
		local load = smooth(speed * speed * curvature / 12)
		local age = if burstAt then seconds - burstAt else math.huge
		local burst = smooth(age / 0.18) * (1 - smooth((age - 0.18) / 0.58))
		local tempoEnergy = smooth((speed / course.studsPerBeat - 2) / 1.125)
		-- Fade the section cue instead of stepping the running sounds on a key change.
		local prior = previous.energy or 2
		local cue = prior + ((section.energy or 2) - prior) * smooth(u)
		local energy = 0.8 * tempoEnergy + 0.2 * (cue - 1) / 3
		local nextId, left = course.warning(seconds)
		local tension = if (nextId == "Drop" or nextId == "Pounce") and left
			then smooth((8 - left) / 4) * smooth((left - 1) / 2)
			else 0
		local fade = smooth(seconds / 0.75) * smooth((clock.duration - seconds) / 0.8)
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
			load = load,
			speed = speed,
			acceleration = acceleration,
			burst = burst,
			tension = tension,
			-- Weight the next three-dimensional centerline sample more at speed.
			lookBeats = 1.75 + 1.25 * energy + 0.5 * math.abs(turn) + 0.5 * crest,
			air = fade * (0.035 + 0.20 * energy + 0.61 * dive + 0.14 * burst) * (1 - 0.65 * crest),
			roll = fade * (0.42 + 0.30 * energy + 0.24 * load) * (1 - 0.73 * crest),
			friction = fade * math.abs(turn) * (0.5 + 0.32 * energy + 0.18 * load),
		}
	end
	return sample
end

export type State = typeof(new(Transport(nil), Course(Transport(nil)))(0))
return new
