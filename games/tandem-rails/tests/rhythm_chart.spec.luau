--!strict
local Chart = require("../src/shared/RhythmChart")
local R = require("../src/shared/Rhythm")
return function(test: (string, () -> ()) -> ())
	for _, mode in { "G-1", "G-2" } do
		test(mode .. " complete chart awards each link once", function()
			local r = Chart.run(mode, R)
			local seen = {}
			for _, n in r.notes do
				local k = n.key
				local action = if k == "u" then "up" elseif k == "<" or k == ">" then "turn" else "down"
				local dir = if k == "<" then "L" elseif k == ">" then "R" else k:upper()
				local note, link = r.input(n.side, action, dir, n.slot / 5)
				assert(note == n and n.result == "PERFECT", "unplayable event " .. n.slot)
				if link then
					local bar = math.floor(n.slot / 8)
					assert(not seen[bar], "duplicate award")
					seen[bar] = true
				end
			end
			assert(r.stats.burst > 0 and r.stats.links == 45, "expected all non-burst groups")
			assert(r.stats.points == 100 * (#r.notes + r.stats.links) + 300 * r.stats.burst, "incorrect score")
		end)
	end
	test("direction loss invalidates hold, not partner", function()
		local r = Chart.run("G-2", R)
		local t = R.time(9, 0)
		local h = r.input(1, "down", "R", t)
		r.direction(1, "", t + 0.12)
		local b = r.input(2, "down", "", t + 0.2)
		assert(h and h.result == "MISS" and b and b.result == "PERFECT", "independent result")
	end)
	test("same hit cannot score twice or expire other calibrated pad", function()
		local r = Chart.run("G-1", R)
		local t = R.time(33, 6)
		r.advance(t + 0.13, 1)
		local b = r.input(2, "down", "", t + 0.06)
		assert(b and b.result == "GREAT", "independent offsets")
		assert(not r.input(2, "down", "", t + 0.06), "double count")
	end)
end
