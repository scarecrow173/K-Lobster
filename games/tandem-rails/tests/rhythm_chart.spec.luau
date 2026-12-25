--!strict
local Chart = require("../src/shared/RhythmChart")
local R = require("../src/shared/Rhythm")
return function(test: (string, () -> ()) -> ())
	test("authored lanes reject impossible inputs before running", function()
		for _, row in
			{
				{ "u.......", "........" },
				{ "l...x.u.", "........" },
				{ "l.<...u.", "........" },
				{ "........", "L......." },
				{ "l.......", "........" },
				{ "x", "........" },
				{ "........", "........", "sync" },
			}
		do
			assert(not pcall(Chart.validateRow, "G-2", row[1], row[2], row[3]), "accepted an impossible lane")
		end
	end)
	test("Spool alternates leaders, leaves room on the drop, and finishes on the two recorded accents", function()
		local round = Chart.run("G-1", R, "g1")
		local count, previous = { 0, 0 }, { -1, -1 }
		local phrase, leader, handoffs = 0, 0, 0
		local leaders, jumps, pairs = {}, {}, {}
		local fast, climb = 0, 0
		local last = {}
		for _, note in round.notes do
			local side = note.side
			local bar = math.floor(note.slot / 8) + 1
			local t = round.clock.slot(note.slot)
			assert(note.key == "x" and not note.finish, "both carts use single taps")
			assert(t - previous[side] >= 0.32 - 1e-7, "too little time to reset one thumb")
			assert(t - previous[side] <= 1.82, "one hand is idle for too long")
			previous[side] = t
			count[side] += 1
			if bar >= 9 and bar <= 16 then
				climb += 1
			elseif bar == 17 or bar == 18 then
				fast += 1
			end
			assert(note.slot ~= 255, "leave the splice free")
			if note.link == "relay" then
				if bar ~= phrase then
					phrase, leader, handoffs = bar, side, 0
					leaders[side] = true
				elseif side ~= leader then
					leader = side
					handoffs += 1
					assert(handoffs <= 3, "no more than three passes per phrase")
				end
			elseif note.link == "sync" or note.link == "burst" then
				pairs[note.slot] = (pairs[note.slot] or 0) + 1
			end
			if bar == 56 then
				table.insert(last, note.slot % 8)
			end
			local hit, award = round.input(side, "down", "", t)
			assert(hit == note and note.result == "PERFECT", "on-time tap did not hit its own prompt")
			if award == "burst" then
				table.insert(jumps, bar)
			end
		end
		assert(count[1] == count[2] and count[1] == 132 and leaders[1] and leaders[2], "unbalanced roles")
		assert(fast / 2 < climb / 8, "leave space to read the crest")
		for _, total in pairs do
			assert(total == 2, "missing partner marker")
		end
		assert(table.concat(last, ",") == "0,4,4" and pairs[444] == 2, "end together on beat three")
		assert(table.concat(jumps, ",") == "16,32,44,56", "unreachable burst or misplaced reward")
		assert(round.stats.points == round.maximum, "perfect route missed an award")
	end)
	test("Paws uses all five cooperative patterns with a free branch boundary", function()
		local found = {}
		local notes = Chart.make("G-2", "g2")
		for _, n in notes do
			if n.link then
				found[n.link] = true
			end
			assert(n.slot ~= 255 and (not n.finish or n.slot >= 256 or n.finish < 256), "branch boundary must be free")
		end
		assert(
			found.sync and found.overlap and found.burst and found.interlock and found.relay,
			"missing cooperative gesture"
		)
	end)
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
