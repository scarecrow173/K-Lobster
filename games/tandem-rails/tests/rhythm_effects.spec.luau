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
	test("Action pickups answer within two beats even when the fourth cheese lands on a downbeat", function()
		for _, song in { "g1", "g2", "common" } do
			local clock = transport(song)
			local beat, clicks, answers = 0, 0, 0
			local audio = {
				immediate = function()
					clicks += 1
					return true
				end,
				position = function()
					return clock.time(beat) + 0.02
				end,
			}
			local effects = Effects.new(clock, audio, function(key, impact, _, requested)
				answers += 1
				local untilBar = 4 - beat % 4
				local kind = if untilBar <= 2 then "burst" else "cooperation"
				local goal = beat + (if untilBar <= 2 then untilBar else 1)
				local palette = Music.tracks[clock.section(impact).song]
				assert(key == palette[kind] and clicks == answers, "wrong response or no instant pickup")
				assert(
					math.abs(impact - clock.time(goal)) < 1e-6 and requested == impact,
					"late echo after the landing"
				)
			end)
			for _, b in { 40, 41, 42, 43, 62, 63, 64, 120 } do
				beat = b
				effects.action(1, "cheese", b, "burst")
			end
			assert(answers == 8, "missing response")
		end
	end)
	test("cooperation schedules the impact at the next playable beat or bar, including on a tempo edge", function()
		local clock = transport("g2")
		for _, kind in { "relay", "cooperation", "burst" } do
			for _, slot in { 62, 126, 127, 128, 189, 191, 192, 446 } do
				for _, lag in { 0, 0.1, 0.42 } do
					local now = clock.slot(slot) + lag
					local at, intended, rate, key = Effects.reply(clock, kind, slot, now)
					assert(key == Music.tracks.g2[kind], "wrong song voice")
					local clip = Music.effects[key]
					local beat = clock.at(at)
					assert(math.abs(beat - math.round(beat / clip.grid) * clip.grid) < 1e-7, "impact off grid")
					assert(beat + 1e-7 >= slot / 2 + clip.minLeadBeats, "missing lead beat")
					local expectedRate = if kind == "relay" and beat > 64 and beat <= 96 then 1.25 else 1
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
		assert(Effects.reply(clock, "cooperation", 126, 27.7) == 28.16, "expected an accent on the crest")
		assert(Effects.reply(clock, "burst", 446, 89.26) == clock.duration, "expected a closing downbeat")
	end)
	test("the chase can answer a relay on the next beat without cutting off the pickup", function()
		local clock = transport("g2", "boss")
		for beat = 144, 223 do
			local now = clock.time(beat) + 0.1
			local at, requested, rate, key = Effects.reply(clock, "relay", beat * 2, now)
			assert(key == Music.tracks.boss.relay, "wrong boss relay")
			assert(at == requested and at == clock.time(beat + 1) and rate == 1.25, "unexpected deferral")
			local start = R.plan(now, at, Music.effects[key].impact, rate, nil)
			assert(start and math.abs(at - start - 0.1464) < 1e-7, "wrong relay attack")
			local late = Effects.reply(clock, "relay", beat * 2, clock.time(beat + 1) - 0.07)
			assert(late == clock.time(beat + 2), "missed reservation should defer")
		end
	end)
	test("all songs leave room for the full hit window and answer with the destination sound", function()
		for _, song in { "g1", "g2", "common" } do
			for _, route in { "boss", "cupboard" } do
				local clock = transport(song, route)
				for beat = 0, clock.beats - 1 do
					for _, kind in { "relay", "cooperation" } do
						local now = clock.time(beat) + 0.1
						local at, requested, rate, key = Effects.reply(clock, kind, beat * 2, now)
						local target = clock.time(beat + 1)
						local destination = if beat + 1 >= 128 and beat + 1 < 256 then route else song
						assert(at == requested and at == target, song .. " lost the next beat at " .. beat)
						assert(Music.tracks[destination][kind] == key, "wrong answer across section boundary")
						local start = R.plan(now, at, Music.effects[key].impact, rate, nil)
						assert(start and start >= now + R.lead, "missed pickup")
					end
				end
				for _, cut in { 128, 256 } do
					local destination = Music.tracks[if cut == 128 then route else song]
					for _, kind in { "relay", "cooperation", "burst" } do
						local at, _, _, key, level = Effects.reply(clock, kind, (cut - 1) * 2, clock.time(cut - 1))
						assert(at == clock.time(cut) and key == destination[kind], "wrong sound on splice")
						if kind ~= "burst" then
							assert(
								level and math.abs(level - 0.6 * 10 ^ (destination.cooperationGainDb / 20)) < 1e-7,
								"stale gain"
							)
						end
					end
					local at, intended, _, key =
						Effects.reply(clock, "relay", (cut - 2) * 2, clock.time(cut - 1) - 0.06)
					assert(
						intended == clock.time(cut - 1) and at == clock.time(cut) and key == destination.relay,
						"deferred into wrong song"
					)
				end
			end
		end
	end)
	test("a song preloads only its playable gestures, including both sides of a cut", function()
		for _, song in { "g1", "g2", "common" } do
			for _, mode in { "G-1", "G-2" } do
				if (song == "g1" and mode == "G-2") or (song == "g2" and mode == "G-1") then
					continue
				end
				for _, route in { "boss", "cupboard" } do
					local clock = transport(song, route)
					local bank = Effects.bank(clock.track, mode)
					for id, palette in Music.tracks do
						for _, role in
							{
								"tapA",
								"tapB",
								"cooperation",
								"relay",
								"burst",
								"miss",
								"hold",
								"release",
								"switch",
								"retrigger",
							}
						do
							local key = palette[role]
							if key then
								local gesture = role == "hold"
									or role == "release"
									or role == "switch"
									or role == "retrigger"
								local wanted = (id == song or id == route) and (not gesture or mode == "G-2")
								assert((bank[key] ~= nil) == wanted, mode .. " preload " .. key)
							end
						end
					end
				end
			end
		end
	end)
	test("turns, releases, fast repeats and errors keep the voice of the scored note", function()
		for _, song in { "g2", "common" } do
			for _, route in { "boss", "cupboard" } do
				local clock = transport(song, route)
				local now = 0
				local hits = {}
				local fx = Effects.new(clock, {
					immediate = function(key)
						table.insert(hits, key)
						return true
					end,
					sustain = function(side, key)
						assert(side == 2, "wrong hold seat")
						table.insert(hits, key or "off")
					end,
					position = function()
						return now
					end,
				}, function()
					error("unearned reply")
				end)
				for _, slot in { 0, 256, 512 } do
					local prefix = if slot == 256 then route else song
					table.clear(hits)
					now = clock.slot(slot) - 0.05
					fx.hit(2, "down", { slot = slot, result = "PERFECT", finish = slot + 2 } :: any, nil)
					fx.hit(2, "turn", { slot = slot + 1, result = "PERFECT" } :: any, nil)
					fx.hit(2, "up", { slot = slot + 2, result = "GREAT" } :: any, nil)
					fx.hit(2, "down", { slot = slot + 3, result = "GOOD" } :: any, nil)
					fx.miss({ slot = slot, side = 1 } :: any)
					for i, suffix in { "right", "hold", "turn", "off", "lift", "repeat", "miss" } do
						assert(
							hits[i] == (if suffix == "off" then suffix else prefix .. "-" .. suffix),
							prefix .. " " .. suffix
						)
					end
				end
			end
		end
	end)
	test("a missed first Spool pair still lets the partners pass, refill and burst", function()
		local clock = transport("g1")
		local sounds: { [string]: number } = {}
		local now = 0
		local fx = Effects.new(clock, {
			position = function()
				return now
			end,
			immediate = function(key)
				sounds[key] = (sounds[key] or 0) + 1
				return true
			end,
			mix = function() end,
		}, function(key, at)
			assert(at > now, "team reply without time for the pickup")
			sounds[key] = (sounds[key] or 0) + 1
		end)
		local round = Chart.run("G-1", R, "g1", fx.miss)
		for _, note in round.notes do
			now = clock.slot(note.slot)
			local bar = math.floor(note.slot / 8) + 1
			if bar == 4 and note.link == "sync" and note.side == 2 then
				continue
			end
			local hit, kind = round.input(note.side, "down", "", now)
			assert(hit, "lost the following attack")
			fx.hit(note.side, "down", hit, kind)
			if bar == 5 and note.slot % 8 == 6 then
				assert(kind == "relay" and sounds["g1-pass"] == 1, "next bar should still answer")
			elseif bar == 16 and note.link == "burst" and note.side == 2 then
				assert(round.stats.gauge == 95 and not sounds["g1-burst"], "unearned first burst")
			end
		end
		assert(
			sounds["g1-left"] == 132 and sounds["g1-right"] == 131 and sounds["g1-miss"] == 1,
			"wrong feedback for missed pair"
		)
		assert(
			sounds["g1-together"] == 28 and sounds["g1-pass"] == 20 and sounds["g1-burst"] == 3,
			"wrong response after recovery"
		)
		assert(round.stats.points == round.maximum - 500, "lost more than a hit, a sync and the first burst")
	end)
	test("rolling audio follows each score and the lift lands on its authored quarters", function()
		for _, song in { "g1", "g2", "common" } do
			local clock = transport(song)
			local bank = Effects.bank(clock.track, if song == "g1" then "G-1" else "G-2")
			local gains, rates, sampled = {}, {}, {}
			local jointEnds = {}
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
				-- A delayed Studio frame can leave IsPlaying true after the
				-- mixer has finished the sound. Allow one lift beat to catch up.
				local previous = jointEnds[count + 1 - clip.voices]
				assert(not previous or now >= previous + clock.section(at).period, "lift joint pool exhausted")
				table.insert(jointEnds, start + clip.duration / clip.rate)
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
				sampled[63].wind < 0.01
					and sampled[64].metal < 0.01
					and bank.wind.gain * sampled[65].wind > 0.3
					and sampled[65].wind > 2 * sampled[76].wind
					and sampled[65].wheel > 10 * sampled[63].wheel,
				"the lift should breathe for one beat and roar on the next"
			)
			assert(
				sampled[76].wind > 3 * sampled[52].wind and sampled[52].metal > sampled[2].metal,
				"wind and turn mix"
			)
		end
	end)
	test("scene attacks follow the note across both cuts and cat cues land once on their downbeats", function()
		for _, choice in { "boss", "cupboard" } do
			local clock = transport("g2", choice)
			local bank = Effects.bank(clock.track, "G-2")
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
			assert(
				table.concat(hits, ",") == "g2-left," .. choice .. "-left," .. choice .. "-left,g2-left",
				"wrong sound palette"
			)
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
			sustain = function(side: number, key: string?)
				assert(not key or key == "g2-hold", "wrong sustain sound")
				active[side] = key ~= nil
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
			attacks[1].key == "g2-left" and attacks[1].gain > attacks[2].gain and attacks[2].gain > attacks[3].gain,
			"graded contacts must have distinct energy"
		)
		edge(1, "down", "L", 72, 0)
		edge(2, "down", "", 72, 0)
		assert(active[1] and active[2], "two holds should coexist")
		time += 0.12
		round.direction(1, "", time)
		assert(
			not active[1] and active[2] and attacks[#attacks].key == "g2-miss",
			"one broken hold should only silence its owner"
		)
		edge(2, "up", "", 78, 0)
		assert(not active[2] and attacks[#attacks].key == "g2-lift", "missing release sound")
	end)
end
