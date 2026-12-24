--!strict
local Transport = require("../src/shared/RhythmTransport")
local Course = require("../src/shared/RhythmCourse")
local chart = require("../src/shared/RhythmChart")
local Rail = require("../src/shared/G2RailFrame")

local function near(a: number, b: number)
	assert(math.abs(a - b) < 1e-7, tostring(a) .. " vs " .. tostring(b))
end

return function(test: (string, () -> ()) -> ())
	for _, song in { "g1", "g2", "common" } do
		test(song .. " measures the climb and descent along the rail, in either direction", function()
			local clock = Transport(song)
			local course = Course(clock)
			local d = course.studsPerBeat
			near(course.speed(0), d * 150 / 60)
			near(course.speed(12.8), d * 125 / 60)
			near(course.speed(28.16), d * 187.5 / 60)
			near(course.speed(38.4), d * 150 / 60)
			local _, peak, tangent = course.point(64)
			near(tangent, 0)
			assert(peak > 0, "missing hill")
			local _, valley, flat = course.point(96)
			near(flat, 0)
			for i = clock.beats * 16, -8 * 16, -1 do
				local beat = i / 16
				local z, y, pitch, x, yaw = course.point(beat)
				local nextZ, nextY, nextPitch, nextX, nextYaw = course.point(beat + 1 / 16)
				near(math.sqrt((nextZ - z) ^ 2 + (nextY - y) ^ 2 + (nextX - x) ^ 2), d / 16)
				near(course.distance(clock.time(beat)), d * beat)
				assert(y <= peak and y >= valley and nextZ > z, "route overshot a turning point or reversed")
				-- The steepest roll-over is 42 degrees in six beats with cubic easing.
				assert(math.abs(nextPitch - pitch) < math.rad(11 / 16), "pitch changed too abruptly")
				assert(math.abs(nextYaw - yaw) < math.rad(9 / 16), "heading changed too abruptly")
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
		local rail = Rail(notes, clock)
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
