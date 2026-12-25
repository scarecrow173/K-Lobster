--!strict
local Transport = require("../src/shared/RhythmTransport")
local Course = require("../src/shared/RhythmCourse")
local Chart = require("../src/shared/RhythmChart")
local Rail = require("../src/shared/RhythmRailFrame")

local function near(a: number, b: number)
	assert(math.abs(a - b) < 1e-6, tostring(a) .. " vs " .. tostring(b))
end

return function(test: (string, () -> ()) -> ())
	test("the lip coasts for one beat, then covers four beats of rail in two", function()
		local clock = Transport("g1")
		local c = Course(clock)
		local d = c.studsPerBeat
		local function travel(a: number, b: number, length: number)
			near(c.distance(clock.time(b)) - c.distance(clock.time(a)), length * d)
		end
		travel(-8, 61, 69)
		travel(61, 63, 1.3)
		travel(63, 64, 0.3)
		travel(64, 65, 1.15)
		travel(65, 67, 4)
		travel(67, 69, 3)
		travel(69, 224, 155)
		near(c.speed(clock.time(62)), 0.65 * d / 0.48)
		near(c.speed(clock.time(63.5)), 0.30 * d / 0.48)
		near(c.speed(clock.time(64.5)), 1.15 * d / 0.32)
		local _, _, lip = c.point(63)
		local _, _, drop = c.point(68)
		assert(lip > 0 and lip < math.rad(1) and drop < -math.rad(40), "no rounded ledge or plunge")
	end)
	test("the rail velocity is the derivative of the absolute position on every route", function()
		for _, route in { "continue", "boss", "cupboard" } do
			local clock = Transport("g2", route)
			local c = Course(clock)
			local count = if route == "boss" then 2 else 1
			assert(#c.drops == count, "wrong number of crest profiles")
			near(c.distance(clock.duration), (clock.beats + 1.75 * count) * c.studsPerBeat)
			for n = -128, clock.beats * 16 do
				local beat = (n + 0.31) / 16
				local t = clock.time(beat)
				local h = 0.00001
				local v = (c.distance(t + h) - c.distance(t - h)) / (2 * h)
				assert(v > 0, "a cart stalled")
				near(v, c.speed(t))
				local onMain = beat > 61 and beat < 69
				local onDetour = route == "boss" and beat > 141 and beat < 149
				if not onMain and not onDetour then
					near(v, c.studsPerBeat / clock.section(t).period)
				end
			end
		end
	end)
	test("the reference rail stays linear and the detour never moves the shared approach", function()
		local fixed = Course(Transport(nil))
		local g1 = Course(Transport("g1", "boss"))
		local g2 = Course(Transport("g2", "cupboard"))
		local common = Course(Transport("common"))
		for i = 128 * 16, -8 * 16, -1 do
			local beat = i / 16
			near(fixed.atBeat(beat), beat * fixed.studsPerBeat)
			near(g1.atBeat(beat), g2.atBeat(beat))
			near(common.atBeat(beat), g2.atBeat(beat))
		end
		near(g1.atBeat(144) - g1.atBeat(143), 0.3 * g1.studsPerBeat)
		near(g2.atBeat(144) - g2.atBeat(143), g2.studsPerBeat)
	end)
	test("all note edges retain their reading window and land at zero distance", function()
		for _, mode in { "G-1", "G-2" } do
			for _, song in { if mode == "G-1" then "g1" else "g2", "common" } do
				local clock = Transport(song, "boss")
				local c = Course(clock)
				local notes = Chart.make(mode, song, "boss")
				local rail = Rail(mode, notes, clock)
				for _, note in notes do
					local beat = note.slot / 2
					local lead = beat - rail.horizon + 0.0001
					local first = rail.sample(clock.time(lead))
					local found = false
					for _, marker in first.markers do
						if marker.note == note then
							found = true
							near(c.atBeat(lead + marker.beats), c.atBeat(beat))
						end
					end
					assert(found, "previews must not get shorter at speed")
					near(c.distance(clock.slot(note.slot)), c.atBeat(beat))
				end
			end
		end
	end)
end
