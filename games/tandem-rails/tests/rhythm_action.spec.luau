--!strict
local Action = require("../src/shared/RhythmActionRound")
local Map = require("../src/shared/RhythmActionCourse")
local Clock = require("../src/shared/RhythmTransport")

local function firstRelay(sender: boolean, receiver: boolean)
	local round = Action("G-1X", Clock("g1"))
	if sender then
		round.control(1, "A", true, 15.5)
	end
	if receiver then
		round.control(2, "A", true, 17)
	end
	round.advance(18)
	return round
end

local function gate(enter: string, charge: boolean, exit: string)
	local round = Action("G-2X", Clock("g2"))
	round.control(1, enter, true, 14)
	round.control(2, "A", true, if charge then 14.9 else 15.9)
	round.control(2, "A", false, 16.1)
	round.control(1, exit, true, 18)
	round.advance(19)
	return round
end

return function(test: (string, () -> ()) -> ())
	test("A seesaw changes the partner's best response on the same stretch of track", function()
		local assisted = firstRelay(true, false)
		assert(assisted.stats.cheese == 1 and assisted.stats.tosses == 1, "missing launch bonus")
		assert(assisted.above(assisted.cars[2], 18) > Map.fence, "blue should still be in flight")
		assert(
			firstRelay(true, true).stats.collisions == assisted.stats.collisions + 1,
			"diving into a spool must hit it"
		)
		assert(firstRelay(false, false).stats.collisions == assisted.stats.collisions + 1, "neither driver jumped")
		local recovery = firstRelay(false, true)
		assert(recovery.stats.recoveries == 1 and recovery.stats.cheese == 0, "small jump is still available")
		assisted.control(2, "A", true, 19.6)
		assisted.advance(22)
		assert(
			assisted.stats.cheese == 2 and assisted.above(assisted.cars[1], 22) > Map.fence,
			"the return stroke should lift red"
		)
	end)
	test("A seesaw needs both carts on its ends when the board kicks", function()
		local early = Action("G-1X", Clock("g1"))
		early.control(2, "A", true, 15.25)
		early.control(1, "A", true, 15.5)
		local expected = early.above(early.cars[2], 16)
		early.advance(16)
		assert(expected > 0 and early.above(early.cars[2], 16) == expected, "a missed launch snapped blue down")
		assert(early.stats.tosses == 0, "counted a launch with no passenger")
		local function dive(at: number)
			local round = Action("G-1X", Clock("g1"))
			round.control(1, "A", true, 14.9)
			round.control(1, "A", true, at)
			round.advance(16.5)
			return round.stats.tosses
		end
		assert(dive(15.45) == 1 and dive(15.92) == 0, "an airborne sender must actually reach the plank")
	end)
	test("Both the axle and spring load decide which side of the arch is traversable", function()
		local high = gate("L", true, "R")
		assert(high.stats.cheese == 1 and high.stats.tosses == 1, "charge and alignment should reach the cheese")
		assert(gate("L", true, "L").stats.collisions == high.stats.collisions + 1, "hit the lintel")
		local low = gate("L", false, "L")
		assert(low.stats.tunnels == 1 and low.stats.cheese == 0, "short jump should fit under the arch")
		assert(gate("L", false, "R").stats.collisions == low.stats.collisions + 1, "hit the fence")
		assert(gate("R", true, "L").stats.tunnels == 1, "a loaded car missing the ramp should still take the tunnel")
		high.control(2, "A", true, 19.5)
		high.advance(20)
		assert(high.stats.cushions == 1 and high.cars[1].cushioned, "holding on descent should cushion the landing")
	end)
	test("A clearance is a range of trajectories, and lateral motion cannot teleport", function()
		for _, start in { 3.55, 4, 4.48 } do
			local round = Action("G-1X", Clock("g1"))
			round.control(1, "A", true, start)
			round.advance(5.3)
			assert(round.stats.cleared == 1, "cleared geometry outside any narrow tap window")
		end
		local round = Action("G-2X", Clock("g2"))
		round.control(1, "L", true, 3.9)
		local x = round.across(round.cars[1], 4)
		round.control(1, "R", true, 4)
		assert(
			round.stats.collisions == 1 and x < 0 and x > -0.5 and x == round.across(round.cars[1], 4),
			"a last instant reversal must not teleport"
		)
	end)
	test("The visible playfield contains no input sequence, future contacts or unseen stations", function()
		local round = Action("G-2X", Clock("g2"))
		local scene = round.view(0)
		assert(
			#scene.obstacles == 1 and scene.obstacles[1].kind == "crate" and scene.obstacles[1].distance == 4,
			"sight should stop before the second crate"
		)
		assert(not (scene :: any).lanes and not (scene.obstacles[1] :: any).outcome, "private outcome in observation")
		scene.cars[1].x = 1
		assert(round.view(0).cars[1].x == 0, "mutated the live vehicle")
	end)
	test("Every itinerary leaves air at the drop and resolves the full course across a skipped frame", function()
		for mode, song in Map.songs do
			for _, route in { "continue", "boss", "cupboard", "shuffle" } do
				local clock = Clock(song, route, 99)
				local round = Action(mode, clock)
				local total = 0
				for _, s in round.course do
					if s.kind ~= "ramp" and s.kind ~= "rocker" then
						total += 1
					end
					assert(s.beat < 62 or s.beat > 66, "busy main crest")
					if clock.track and clock.track.route == "boss" then
						assert(s.beat < 142 or s.beat > 146, "busy pursuit crest")
					end
				end
				round.advance(clock.beats)
				assert(
					round.stats.collisions == total and round.stats.cleared == 0 and round.result().score == 0,
					"idle cars should collide at each station"
				)
			end
		end
	end)
end
