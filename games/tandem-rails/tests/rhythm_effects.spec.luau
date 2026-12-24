--!strict
local Effects = require("../src/shared/RhythmEffects")
local Chart = require("../src/shared/RhythmChart")
local Music = require("../src/shared/RhythmMusic")
local R = require("../src/shared/Rhythm")
local transport = require("../src/shared/RhythmTransport")

return function(test: (string, () -> ()) -> ())
	test("a song is only playable with a compatible operation chart", function()
		assert(not pcall(Chart.run, "G-1", R, "g2"), "independent vehicles accepted Paws")
		assert(not pcall(Chart.run, "G-2", R, "g1"), "shared cart accepted Relay")
		assert(not pcall(Chart.run, "G-2", R, "boss"), "branch without a chart was playable")
	end)
	test("cooperation schedules the impact at the next playable beat or bar, including on a tempo edge", function()
		local clock = transport("g2")
		for _, key in { "relay", "link", "burst" } do
			local clip = Music.effects[key]
			for _, slot in { 62, 126, 127, 128, 189, 191, 192, 446 } do
				for _, lag in { 0, 0.1, 0.42 } do
					local now = clock.slot(slot) + lag
					local at, intended = Effects.reply(clock, key, slot, now)
					local beat = clock.at(at)
					assert(math.abs(beat - math.round(beat / clip.grid) * clip.grid) < 1e-7, "impact off grid")
					assert(beat + 1e-7 >= slot / 2 + clip.minLeadBeats, "missing lead beat")
					local start = R.plan(now, at, clip.impact, 1, nil)
					assert(
						start and start >= now + R.lead and math.abs(at - start - clip.impact) < 1e-8,
						"incorrect attack compensation"
					)
					assert(
						at == intended or clock.time(beat - clip.grid) - clip.impact < now + R.lead + 0.001,
						"skipped a schedulable beat"
					)
				end
			end
		end
		assert(Effects.reply(clock, "link", 126, 27.7) == 28.16, "expected an accent on the crest")
		assert(Effects.reply(clock, "burst", 446, 89.26) == clock.duration, "expected a closing downbeat")
	end)
	test("unquantized attacks, separate sustain voices and no reward for a dropped hold", function()
		local clock = transport("g2")
		local active = { false, false }
		local attacks = {}
		local time = 0
		local audio = {
			immediate = function(key: string, gain: number, rate: number)
				table.insert(attacks, { key = key, gain = gain, rate = rate })
				return true
			end,
			sustain = function(side: number, on: boolean)
				active[side] = on
			end,
			position = function()
				return time
			end,
		}
		local fx = Effects.new(clock, audio, function()
			error("unearned award")
		end)
		local round = Chart.run("G-2", R, "g2", fx.miss)
		local function edge(side: number, action: string, key: string, slot: number, lag: number)
			time = clock.slot(slot) + lag
			local note, kind = round.input(side, action, key, time)
			assert(note, "expected a valid chart edge")
			fx.hit(side, action, note, kind)
		end
		edge(1, "down", "L", 0, 0)
		edge(1, "down", "R", 4, 0.05)
		edge(1, "down", "R", 8, 0.08)
		assert(
			attacks[1].key == "tap-felt" and attacks[1].gain > attacks[2].gain and attacks[2].gain > attacks[3].gain,
			"graded contacts must have distinct energy"
		)
		edge(1, "down", "L", 72, 0)
		edge(2, "down", "", 72, 0)
		assert(active[1] and active[2], "two holds should coexist")
		time += 0.12
		round.direction(1, "", time)
		assert(
			not active[1] and active[2] and attacks[#attacks].key == "miss",
			"one broken hold should only silence its owner"
		)
		edge(2, "up", "", 78, 0)
		assert(not active[2] and attacks[#attacks].key == "release", "missing release sound")
	end)
end
