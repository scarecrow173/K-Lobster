--!strict
local Transport = require("../src/shared/RhythmTransport")
local Course = require("../src/shared/RhythmCourse")
local Motion = require("../src/shared/RhythmMotion")
local chart = require("../src/shared/RhythmChart")
local Rail = require("../src/shared/RhythmRailFrame")

local function near(a: number, b: number)
	assert(math.abs(a - b) < 1e-7, tostring(a) .. " vs " .. tostring(b))
end

local function segment(course: Course.Course, beat: number)
	local z, y, pitch, x, yaw = course.point(beat)
	local nextZ, nextY, nextPitch, nextX, nextYaw = course.point(beat + 1 / 16)
	local length = course.atBeat(beat + 1 / 16) - course.atBeat(beat)
	near(math.sqrt((nextZ - z) ^ 2 + (nextY - y) ^ 2 + (nextX - x) ^ 2), length)
	assert(length > 0 and nextZ > z, "track reversed")
	-- Bound curvature per 22 studs, including the double-speed dive.
	assert(math.abs(nextPitch - pitch) < math.rad(11) * length / course.studsPerBeat, "pitch changed too abruptly")
	assert(math.abs(nextYaw - yaw) < math.rad(9) * length / course.studsPerBeat, "heading changed too abruptly")
	return y, pitch, yaw
end

return function(test: (string, () -> ()) -> ())
	for _, song in { "g1", "g2", "common" } do
		test(song .. " measures the climb and descent along the rail, in either direction", function()
			local clock = Transport(song)
			local course = Course(clock)
			local d = course.studsPerBeat
			near(course.speed(0), d * 150 / 60)
			near(course.speed(12.8), d * 125 / 60)
			near(course.speed(28.16), 0.3 * d * 187.5 / 60)
			near(course.speed(28.48), 2 * d * 187.5 / 60)
			near(course.speed(38.4), d * 150 / 60)
			local _, peak, tangent = course.point(64)
			near(tangent, 0)
			assert(peak > 0, "missing hill")
			local _, valley, flat = course.point(96)
			near(flat, 0)
			for i = clock.beats * 16, -8 * 16, -1 do
				local beat = i / 16
				local y = segment(course, beat)
				near(course.distance(clock.time(beat)), course.atBeat(beat))
				assert(y <= peak and y >= valley, "route overshot a turning point")
			end
		end)
	end
	test("a slow winding lift crosses the crest on the downbeat and falls into a sweeping turn", function()
		local clock = Transport("g2")
		local course = Course(clock)
		local _, entry, _, _, start = course.point(clock.at(12.8))
		local _, _, climb = course.point(48)
		local _, top, pitch, _, right = course.point(clock.at(28.16))
		local _, _, dive = course.point(76)
		local _, valley, _, _, left = course.point(clock.at(38.4))
		assert(
			top - entry > 220 and top - valley > 300 and math.abs(pitch) < 1e-6,
			"climb and drop need a visible crest"
		)
		assert(climb > math.rad(24) and dive < math.rad(-38), "missing lift or plunge")
		assert(right - start > math.rad(55) and right - left > math.rad(60), "S turn")
		local _, _, _, x = course.point(16)
		assert(x > 50, "first curve should be visible before the first tempo change")
		for _, beat in { -8, 0, 32, 64, 96, 112, 128, 160, 192, 224 } do
			local _, _, p, _, h = course.point(beat)
			near(p, 0)
			local _, _, again, _, heading = course.point(clock.at(clock.time(beat)))
			near(again, p)
			near(heading, h)
		end
	end)
	test("Bézier spans meet on their three-dimensional tangent even at a tempo change", function()
		local clock = Transport("g2")
		local c = Course(clock)
		local h = 0.0001
		for i = 0, clock.beats * 16 do
			local b = i / 16
			local z, y, pitch, x, yaw = c.point(b)
			for _, step in { -h, h } do
				local z1, y1, _, x1 = c.point(b + step)
				local d = c.atBeat(b + step) - c.atBeat(b)
				assert(math.abs((y1 - y) / d - math.sin(pitch)) < 0.00002, "grade discontinuity")
				assert(math.abs((x1 - x) / d - math.cos(pitch) * math.sin(yaw)) < 0.00002, "turn discontinuity")
				assert(math.abs((z1 - z) / d - math.cos(pitch) * math.cos(yaw)) < 0.00002, "track reversed")
			end
		end
	end)
	for _, scene in { "boss", "cupboard" } do
		test(scene .. " route follows the main tangent and announces both tempo changes", function()
			local clock = Transport("g2", scene)
			local path = Course(clock)
			local base = Course(Transport("g2"))
			local turn = if scene == "boss" then 144 else 160
			local expected = if scene == "boss" then "Pounce" else "Tea cups"
			local id = path.warning(clock.time(turn - 8))
			assert(id == expected, "missing scene warning")
			for i = 0, clock.beats * 16 do
				local beat = i / 16
				local _, p, a = segment(path, beat)
				if beat <= 128 or beat >= 256 then
					local _, _, expectedP, _, expectedA = base.point(if beat <= 128 then beat else beat - 128)
					near(p, expectedP)
					near(a, expectedA)
				end
			end
			local _, _, pitch = path.point(136)
			if scene == "boss" then
				assert(pitch > math.rad(25), "missing springboard")
			else
				near(pitch, 0)
			end
		end)
	end
	test("the lift, weightless lip, dive and pull-out have distinct, replayable cues", function()
		local clock = Transport("g2")
		local c = Course(clock)
		local sample = Motion(clock, c)
		local lift, lip, plunge, base =
			sample(clock.time(59)), sample(28.16), sample(clock.time(76)), sample(clock.time(94))
		assert(lift.climb > 0.8 and lift.tension > 0.8, "no build before drop")
		assert(lip.crest > 0.8 and lip.roll < lift.roll, "no relief on crest")
		assert(plunge.dive > 0.95 and plunge.air > lift.air * 3, "wind must grow on the way down")
		assert(base.load > 0.5 and base.roll > plunge.roll, "no pressure on pull-out")
		assert(sample(28.56).acceleration > 0 and sample(38.8).acceleration < 0, "tempo response reversed")
		assert(sample(64.4).acceleration == 0, "key change accelerated the car")
		for b = -8, clock.beats do
			local t = clock.time(b)
			local a, power, replay = sample(t), sample(t, t - 0.18), sample(t)
			assert(
				a.lookBeats >= 1 and a.lookBeats <= 4 and a.speed == power.speed and a.beat == power.beat,
				"lookahead or burst moved a target"
			)
			assert(
				power.burst > 0.99 and a.burst == 0 and sample(t, t - 0.85).burst == 0,
				"burst envelope did not recover"
			)
			for key, value in a do
				assert(value == replay[key], "sample leaked state: " .. key)
			end
			for _, gain in { a.roll, a.air, a.friction, power.air } do
				assert(gain >= 0 and gain <= 1 and (t > 0 and t < clock.duration or gain == 0), "unbounded motion mix")
			end
		end
	end)
	test("a rider leads the lens over the edge, then settles at the actual valley", function()
		local clock = Transport("g1", "boss")
		local course = Course(clock)
		local sample = Motion(clock, course)
		near(course.valleys[1], clock.time(96))
		for i, drop in course.drops do
			local lip, bottom = clock.time(drop), course.valleys[i]
			local pair = clock.time(drop - 1)
			local quiet = sample(pair + 0.18, pair)
			assert(quiet.air < 0.01 and quiet.friction < 0.01, "a crest reward drowned out the hold")
			assert(quiet.roll > 0 and quiet.roll < 0.06, "keep a trace of movement at the lip")
			local rush = sample(clock.time(drop + 1))
			assert(rush.air > 0.75 and rush.roll > 0.6 and rush.chase < 0.5, "wind waited for the camera")
			for _, t in { pair, pair + 0.18, lip, lip + 0.14 } do
				local frame = sample(t, pair)
				near(frame.peek, 1)
				near(frame.chase, 0)
				assert(frame.airtime > 0.3 and frame.compression == 0, "no float over the edge")
			end
			near(sample(lip + 0.18).airtime, 1)
			assert(sample(lip + 0.55).chase > 0.4 and sample(lip + 1).chase > 0.99, "camera did not catch up")
			near(sample(lip + 1).airtime, 0)
			near(sample(bottom - 0.05).compression, 0)
			near(sample(bottom + 0.025).compression, 1)
			near(sample(bottom + 0.14).compression, 0)
			local _, _, pitch = course.point(clock.at(bottom))
			near(pitch, 0)
			for _, t in { lip, bottom } do
				local a, b = sample(t - 1e-7), sample(t + 1e-7)
				for _, key in { "peek", "chase", "load", "lookBeats", "energy" } do
					assert(math.abs(a[key] - b[key]) < 1e-5, "camera snapped at " .. key)
				end
			end
		end
	end)
	test("incoming lights anticipate just the tempo changes by two bars", function()
		local clock = Transport("g2")
		local course = Course(clock)
		assert(not course.warning(clock.time(55.9)), "warning appeared before the two-bar window")
		local id, left, phase = course.warning(clock.time(56))
		assert(id == "Drop" and left and phase, "missing drop countdown")
		near(left, 8)
		near(phase % 1, 0)
		local _, _, after = course.warning(clock.time(56) + 0.16)
		near(assert(after, "no pulse phase"), 0.5)
		assert(not course.warning(clock.time(64)), "stale warning at crest")
		assert(not course.warning(clock.time(159)), "a new key is not a new speed")
	end)
	test("all Paws prompts reach their receivers on the authored beat across speed changes", function()
		local clock = Transport("g2")
		local notes = chart.make("G-2", "g2")
		local rail = Rail("G-2", notes, clock)
		local early = rail.sample(28.16 - 0.48)
		for _, m in early.markers do
			near(m.beats, m.note.slot / 2 - 63)
		end
		for _, n in notes do
			local frame = rail.sample(clock.slot(n.slot))
			local found = 0
			for _, m in frame.markers do
				if m.note == n and m.beats == 0 then
					found += 1
				end
			end
			assert(found == 1, "prompt did not reach its receiver exactly once")
		end
	end)
end
