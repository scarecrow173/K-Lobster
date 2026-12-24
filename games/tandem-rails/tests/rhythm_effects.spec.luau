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
					local at, intended, rate = Effects.reply(clock, key, slot, now)
					local beat = clock.at(at)
					assert(math.abs(beat - math.round(beat / clip.grid) * clip.grid) < 1e-7, "impact off grid")
					assert(beat + 1e-7 >= slot / 2 + clip.minLeadBeats, "missing lead beat")
					local expectedRate = if key == "relay" and slot >= 128 and slot < 192 then 1.25 else 1
					assert(rate == expectedRate, "wrong reply speed")
					local start = R.plan(now, at, clip.impact, rate, nil)
					assert(
						start and start >= now + R.lead and math.abs(at - start - clip.impact / expectedRate) < 1e-8,
						"incorrect attack compensation"
					)
					assert(
						at == intended
							or clock.time(beat - clip.grid) - clip.impact / expectedRate < now + R.lead + 0.001,
						"skipped a schedulable beat"
					)
				end
			end
		end
		assert(Effects.reply(clock, "link", 126, 27.7) == 28.16, "expected an accent on the crest")
		assert(Effects.reply(clock, "burst", 446, 89.26) == clock.duration, "expected a closing downbeat")
	end)
	test("the chase can answer a relay on the next beat without cutting off the pickup", function()
		local clock = transport("g2", "boss")
		for beat = 144, 223 do
			local now = clock.time(beat) + 0.02
			local at, requested, rate = Effects.reply(clock, "relay", beat * 2, now)
			assert(at == requested and at == clock.time(beat + 1) and rate == 1.25, "unexpected deferral")
			local start = R.plan(now, at, 0.299, rate, nil)
			assert(start and math.abs(at - start - 0.2392) < 1e-7, "wrong relay attack")
			local late = Effects.reply(clock, "relay", beat * 2, now + 0.075)
			assert(late == clock.time(beat + 2), "missed reservation should defer")
		end
	end)
	test("rolling audio follows each score and the lift lands on its authored quarters", function()
		for _, song in { "g1", "g2", "common" } do
			local clock = transport(song)
			local bank = Effects.bank(clock.track)
			local gains, rates, sampled = {}, {}, {}
			local count, now = 0, -R.countIn
			local audio = {
				mix = function(key: string, gain: number, rate: number)
					assert(
						bank[key].continuous and bank[key].voices == 1 and gain >= 0 and gain <= 1 and rate > 0,
						"loop mix"
					)
					gains[key], rates[key] = gain, rate
				end,
			}
			local fx = Effects.new(clock, audio, function(key, at, grid)
				assert(key == "joint" and at == clock.time(32 + count) and not grid, "off-grid or duplicate lift joint")
				local clip = bank[key]
				local start = R.plan(now, at, clip.impact, clip.rate, grid)
				assert(start and math.abs(at - start - 0.035) < 1e-7, "joint impact is off the wooden tie")
				count += 1
			end)
			for i = -32, clock.beats * 4 do
				now = clock.time(i / 4)
				fx.step(now)
				-- Drawing the same instant twice must not play a second cue.
				fx.step(now)
				if i % 4 == 0 then
					sampled[i / 4] =
						{ wind = gains.wind, wheel = gains.wheel, metal = gains.flange, speed = rates.wheel }
				end
			end
			assert(count == 32 and fx.stats.liftJoints == count, "incomplete chain lift")
			assert(sampled[0].wind == 0 and sampled[clock.beats].wheel == 0, "sound outside music")
			assert(
				sampled[4].speed == 1 and sampled[48].speed < 1 and sampled[76].speed > 1,
				"wheel rate must follow tempo"
			)
			assert(sampled[64].wheel < sampled[59].wheel and sampled[94].wheel > sampled[76].wheel, "missing pressure")
			assert(
				sampled[76].wind > 3 * sampled[52].wind and sampled[52].metal > sampled[2].metal,
				"wind and turn mix"
			)
		end
	end)
	test("scene attacks follow the note across both cuts and cat cues land once on their downbeats", function()
		for _, choice in { "boss", "cupboard" } do
			local clock = transport("g2", choice)
			local bank = Effects.bank(clock.track)
			local hits, cats = {}, {}
			local now = 0
			local fx = Effects.new(clock, {
				immediate = function(key, gain)
					assert(bank[key] and math.abs(gain - 0.52) < 1e-7, "missing seat gain or clip")
					table.insert(hits, key)
					return true
				end,
				mix = function() end,
			}, function(key, target)
				if key == "cat" then
					local start = R.plan(now, target, bank.cat.impact, 1, nil)
					assert(start and math.abs(start + 0.386 - target) < 1e-7, "late cat attack")
					table.insert(cats, clock.section(target).id)
				end
			end)
			for _, slot in { 254, 256, 510, 512 } do
				now = clock.slot(slot) - 0.045
				fx.hit(1, "down", { slot = slot, result = "PERFECT" } :: any, nil)
			end
			assert(table.concat(hits, ",") == "tap-felt,tap-wood,tap-wood,tap-felt", "wrong sound palette")
			for tick = 0, math.ceil(clock.duration * 10) do
				now = tick / 10
				fx.step(now)
				fx.step(now)
			end
			if choice == "boss" then
				assert(table.concat(cats, ",") == "Entrance,Pounce,Claws" and fx.stats.catCues == 3, "wrong cat cues")
			else
				assert(not bank.cat and #cats == 0, "cat leaked into the tea room")
			end
		end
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
