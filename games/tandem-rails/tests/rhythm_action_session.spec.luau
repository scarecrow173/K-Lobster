--!strict
local Session = require("../src/shared/RhythmActionSession")
local Map = require("../src/shared/RhythmActionCourse")
local Bus = require("../../../packages/action-bus/src")
local Journal = require("../../../packages/action-bus/src/InputJournal")

local function checkReplay(result: any, seed: number)
	local replay = Session(Bus, Journal, {
		variant = result.mode,
		song = result.song,
		route = result.route,
		seed = seed,
		controllers = { Front = "recorded", Rear = "recorded" },
		recording = result.acceptedInputs,
	})
	-- Exercise several simultaneous presses and musical boundaries in a single update.
	replay.step(41.17)
	local copy = replay.result()
	for k, v in result do
		if type(v) ~= "table" then
			assert(v == copy[k], "action replay changed " .. k)
		end
	end
	assert(
		table.concat(copy.contacts, ",") == table.concat(result.contacts, ","),
		"a different route through the obstacles"
	)
	for i, bar in result.arrangement do
		for key, value in bar do
			assert(value == copy.arrangement[i][key], "different music layer history")
		end
	end
	assert(#result.acceptedInputs == #copy.acceptedInputs, "lost edges")
	for i, row in result.acceptedInputs do
		for k, v in row do
			assert(v == copy.acceptedInputs[i][k], "action replay changed " .. k)
		end
	end
end

return function(test: (string, () -> ()) -> ())
	for mode, main in Map.songs do
		for _, song in { main, "common" } do
			test(mode .. "/" .. song .. " is traversable from visible props, including both inserts", function()
				for i, route in { "continue", "boss", "cupboard", "shuffle" } do
					local seed = if i % 2 == 0 then 3 else 1
					local session = Session(Bus, Journal, {
						variant = mode,
						song = song,
						route = route,
						seed = seed,
						controllers = { Front = "fixed-policy", Rear = "cpu" },
					})
					local hz = if song == "common" then 20 elseif route == "continue" then 60 else 23
					for tick = -hz, math.ceil(session.round.clock.duration * hz) do
						session.step(tick / hz)
					end
					local out = session.result()
					assert(
						out.chart == (if mode == "G-2X" then "workshop-v3" else "workshop-v2"),
						"wrong replay version"
					)
					assert(
						out.score == out.maxScore and out.bumps == 0 and out.cheese >= 20,
						route .. " missed a clearance"
					)
					checkReplay(out, seed)
				end
			end)
		end
	end
	test("A solo CPU jumps for itself when its human partner never uses the seesaw", function()
		local run = Session(Bus, Journal, { variant = "G-1X", controllers = { Front = "human", Rear = "cpu" } })
		for i = 0, 600 do
			run.step(i / 60)
		end
		local scene = run.view(10)
		assert(run.round.stats.recoveries >= 1 and scene.cheese >= 1, "missing fallback jump or return launch")
		assert(#scene.cars == 2 and not (scene :: any).lanes, "the motor received hidden symbols")
	end)
	test("The driver commits on the ground and can recover after a short leap", function()
		local function play(focus: string)
			local run = Session(Bus, Journal, {
				variant = "G-2X",
				controllers = { Front = "cpu", Rear = "agent" },
				players = { Rear = { reaction = 0.21 } },
			})
			run.focus.Rear = focus
			for i = 0, 470 do
				run.step(i / 60)
			end
			return run.view(470 / 60), run.round.stats
		end
		local high, boosted = play("Link")
		local low, safe = play("Steady")
		assert(boosted.cheese == 1 and high.cars[1].x < -0.9, "driver left the launch lane")
		assert(safe.tunnels == 1 and low.cars[1].x > 0.9, "missed the opening after landing")
		local _, idle = play("Wait")
		assert(idle.collisions > safe.collisions, "a waiting seat should not get automatic lifts")
	end)
	test("Calibrated two-pad edges are merged in simulation order, even on opposite sides of takeoff", function()
		local run = Session(Bus, Journal, {
			variant = "G-2X",
			seed = 1,
			controllers = { Front = "human", Rear = "human" },
		})
		run.step(5.9, { -30, 90 })
		local lane = if run.round.clock.track and run.round.clock.track.layout.mirror then "R" else "L"
		assert(run.send(2, "A", true, 6.1), "missing compression")
		assert(run.send(1, lane, true, 5.94), "stale steering edge")
		run.step(6.47, { -30, 90 })
		assert(run.round.stats.tosses == 0, "contact before the second pad could arrive")
		run.step(6.51, { -30, 90 })
		assert(run.round.stats.tosses == 1, "missed the ramp")
		local other = if lane == "L" then "R" else "L"
		local takeoff = run.view(6.51).cars[1].x
		assert(run.send(1, lane, false, 6.55))
		assert(run.send(1, other, true, 6.6))
		run.step(8.15, { -30, 90 })
		assert(run.view(8.15).cars[1].x == takeoff, "held input changed the lane on landing")
		assert(run.round.stats.cheese == 1, "an airborne turn forfeited the cheese")
		assert(run.send(1, other, false, 8.2))
		assert(run.send(1, other, true, 8.25))
		run.step(8.65, { -30, 90 })
		assert(run.view(8.65).cars[1].x == -takeoff, "fresh ground input was lost")
		local out = run.result()
		assert(out.acceptedInputs[1].seat == "Front", "incorrect timestamp order")
		checkReplay(out, 1)
	end)
end
