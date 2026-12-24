--!strict
local transport = require("../src/shared/RhythmTransport")
local R = require("../src/shared/Rhythm")
local function near(a: number, b: number)
	assert(math.abs(a - b) < 1e-7, tostring(a) .. " vs " .. tostring(b))
end
return function(test: (string, () -> ()) -> ())
	test("G clocks invert every eighth through pre-roll and MIDI tempo boundaries", function()
		for _, song in { "g1", "g2", "common", "boss", "cupboard" } do
			local c = transport(song)
			for slot = -16, c.beats * 2 do
				near(c.at(c.slot(slot)), slot / 2)
			end
			near(c.duration, c.track.stems.core.duration)
		end
		local c = transport("g2")
		for i, t in { 0, 12.8, 28.16, 38.4, 51.2, 64, 76.8, 89.6 } do
			near(c.time((i - 1) * 32), t)
		end
		near(c.slot(127), 27.92)
		near(c.slot(129), 28.32)
		near(c.nextGrid(28.161, 0.5), 28.32)
		near(c.nextGrid(28.16, 4), 28.16)
		near(c.arrival(c.position(130, 27.5), 27.5), 28.48)
		assert(c.section(64).key == "F" and c.section(64).period == c.section(63).period, "modulation alone")
	end)
	test("fixed reference clock stays independent of simultaneous variable runs", function()
		local fixed = transport(nil)
		local variable = transport("g2")
		for i = 0, 447 do
			near(fixed.slot(i), i / 5)
			near(fixed.position(i, 12.34), R.position(i, 12.34))
		end
		assert(variable.slot(128) ~= fixed.slot(128), "variable chart still uses the straight tempo")
	end)
end
