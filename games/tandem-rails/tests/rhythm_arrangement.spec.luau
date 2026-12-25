--!strict
local Clock = require("../src/shared/RhythmTransport")
local Arrangement = require("../src/shared/RhythmArrangement")
local Chart = require("../src/shared/RhythmChart")
local R = require("../src/shared/Rhythm")
local Session = require("../src/shared/RhythmSession")
local Bus = require("../../../packages/action-bus/src")
local Journal = require("../../../packages/action-bus/src/InputJournal")

return function(test: (string, () -> ()) -> ())
	test("arrangement advances on four-bar boundaries with hysteresis, silence and end caps", function()
		local clock = Clock("g2")
		local bars = {}
		for _, score in { 84, 85, 100, 100, 60, 59, -1, 40, 0, 95 } do
			for _ = 1, 4 do
				table.insert(bars, { possible = if score < 0 then 0 else 100, earned = math.max(score, 0) })
			end
		end
		local mix = Arrangement(clock, bars, "adaptive")
		mix.advance(6.399)
		assert(#mix.events == 1, "early transition")
		mix.advance(6.4)
		assert(#mix.events == 2 and mix.events[2].layers == 1, "84% promoted")
		mix.advance(12.8)
		local body, spark = mix.gains(12.82)
		assert(math.abs(body - 0.5) < 1e-6 and spark == 0, "40 ms fade into the climb")
		mix.advance(clock.duration)
		mix.advance(clock.duration + 1)
		assert(#mix.events == 10, "skipped frame or spurious last boundary")
		for i, layers in { 1, 1, 2, 3, 3, 3, 2, 2, 1, 1 } do
			local row = mix.events[i]
			assert(row.layers == layers and row.at == clock.time(16 * (i - 1)), "wrong change at " .. i)
		end
		local backing, decoration = mix.gains(clock.time(96) + 0.03)
		assert(backing == 1 and math.abs(decoration - 0.25) < 1e-6, "fade after tempo change")
	end)
	test("hitting the new phrase early does not increase the previous phrase's rate", function()
		local round = Chart.run("G-2", R, "g2")
		local mix = Arrangement(round.clock, round.bars, "adaptive")
		local start = round.clock.time(16)
		local note = round.input(1, "steer", "L", start - 0.06)
		assert(note and note.points == 70 and round.bars[5].earned == 70, "early hit not scored in bar five")
		mix.advance(start)
		assert(mix.events[2].earned == 0, "early hit leaked into first four bars")
	end)
	test("pad calibration does not move the mix when the previous phrase has settled", function()
		local live = Session(Bus, Journal, {
			variant = "G-1",
			song = "g1",
			controllers = { Front = "human", Rear = "human" },
		})
		local clock = live.round.clock
		local boundary = clock.time(16)
		for _, note in live.round.notes do
			if note.slot >= 32 then
				break
			end
			-- send receives the calibrated timestamp, just as it does from RhythmTrial.
			local at = clock.slot(note.slot)
			live.send(note.side, "A", true, at)
			live.send(note.side, "A", false, at + 0.03)
		end
		local offsets = { 50, 0 }
		live.step(boundary - 0.001, offsets)
		assert(live.view(boundary).layers == 1, "premature mix")
		live.step(boundary, offsets)
		assert(live.view(boundary).layers == 2, "pad correction delayed the downbeat")
		live.step(boundary + 0.020, offsets)
		local mix = assert(live.arrangement, "song has no arrangement")
		local gain = mix.gains(boundary + 0.020)
		assert(math.abs(gain - 0.5) < 1e-6, "pad correction skipped the fade")
	end)
	test("a calibrated final eighth can still score before the mix commits", function()
		local live = Session(Bus, Journal, {
			variant = "G-1",
			song = "common",
			controllers = { Front = "human", Rear = "human" },
		})
		local clock = live.round.clock
		local boundary = clock.time(80)
		-- The shared exercise ends bar 20 on P2 at 187.5 BPM. Leave the last eighth for the
		-- second player, whose pad timestamp is corrected by 100 ms.
		for _, note in live.round.notes do
			if note.slot >= 128 and note.slot < 159 then
				local at = clock.slot(note.slot)
				live.send(note.side, "A", true, at)
				live.send(note.side, "A", false, at + 0.03)
			end
		end
		local offsets = { 0, 100 }
		live.step(boundary, offsets)
		local mix = assert(live.arrangement, "song has no arrangement")
		assert(#mix.events == 5, "committed before P2's window closed")
		local at = clock.slot(159) + 0.08
		assert(live.send(2, "A", true, at), "late hit not accepted")
		live.step(boundary + 0.02, offsets)
		local row = mix.events[6]
		assert(row.at == boundary and row.layers == 2, "missed phrase or moved the journal time")
		local gain = mix.gains(boundary + 0.04)
		assert(math.abs(gain - 0.5) < 1e-6, "late result clipped the fade")
		live.send(2, "A", false, at + 0.03)
		local result = live.result()
		local copy = Session(Bus, Journal, {
			variant = "G-1",
			song = "common",
			controllers = { Front = "recorded", Rear = "recorded" },
			recording = result.acceptedInputs,
		}).result()
		local replay = copy.arrangement[6]
		assert(row.earned == replay.earned and row.at == replay.at and row.layers == replay.layers, "replay drift")
	end)
	test("the full and adaptive mixes share every scoring rule including holds and burst", function()
		for _, mode in { "G-1", "G-2" } do
			local song = if mode == "G-2" then "g2" else "g1"
			local live =
				Session(Bus, Journal, { variant = mode, song = song, controllers = { Front = "cpu", Rear = "cpu" } })
			for i = 0, math.ceil(live.round.clock.duration * 60) do
				live.step(i / 60)
			end
			local result = live.result()
			local replay = Session(Bus, Journal, {
				variant = mode,
				song = song,
				mix = "full",
				controllers = { Front = "recorded", Rear = "recorded" },
				recording = result.acceptedInputs,
			})
			local other = replay.result()
			assert(
				result.scoreRate == 1 and result.score == other.score and result.burst == other.burst,
				"mix affected score"
			)
			local sum, maximum = 0, 0
			for _, bar in live.round.bars do
				sum += bar.earned
				maximum += bar.possible
			end
			assert(sum == result.score and maximum == result.maxScore, "bar ledger disagrees with score")
			for i, row in result.arrangement do
				local fixed = other.arrangement[i]
				assert(row.layers == math.min(i, 3) and fixed.layers == 3, "wrong layer count")
				assert(
					row.earned == fixed.earned and row.possible == fixed.possible and row.earned == row.possible,
					"lost bonus"
				)
			end
		end
	end)
end
