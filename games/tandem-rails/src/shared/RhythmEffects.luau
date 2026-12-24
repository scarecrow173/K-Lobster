--!strict
-- The mixer consumes these events. Judgment and recording never wait on a voice.
local R = require("./Rhythm")
local Transport = require("./RhythmTransport")
local Course = require("./RhythmCourse")
local Motion = require("./RhythmMotion")
local Chart = require("./RhythmChart")
local music = require("./RhythmMusic")
local clips: { [string]: any } = music.effects
local tracks: { [string]: any } = music.tracks
local grades = {
	PERFECT = { 1, 1 },
	GREAT = { 0.75, 0.91 },
	GOOD = { 0.48, 0.78 },
}
local Effects = {}
export type Voice = { gain: number?, rate: number }

function Effects.bank(track: any)
	local bank = {}
	local function add(key: string, voices: number, gain: number)
		local row = clips[key]
		bank[key] =
			{ asset = row.asset, impact = row.impact, duration = row.duration, rate = 1, voices = voices, gain = gain }
	end
	for _, leg in track.legs do
		local palette = tracks[leg.song]
		-- A shared sound can belong to either seat. Apply seat and phrase
		-- gains to each voice when it is used, independent of preload order.
		add(palette.tapA, 4, 1)
		add(palette.tapB, 4, 1)
		add(palette.cooperation, 3, 0.6)
		if leg.song == "boss" then
			add("cat", 1, 0.31)
		end
	end
	add("hold", 2, 0.18)
	add("switch", 3, 0.57)
	add("release", 4, 0.39)
	add("retrigger", 4, 0.49)
	add("miss", 6, 0.24)
	add("relay", 3, 0.6)
	add("burst", 2, 0.51)
	add("joint", 2, 0.29)
	for name, level in { wind = 0.19, wheel = 0.13, flange = 0.04 } do
		add(name, 1, level)
		bank[name].continuous = true
	end
	return bank
end

function Effects.reply(clock: Transport.Clock, key: string, slot: number, now: number)
	local c = clips[key]
	local requested = clock.nextGrid(clock.time(slot / 2 + c.minLeadBeats), c.grid)
	-- One extra millisecond covers crossing from policy to the playback call.
	-- A relay has a long pickup. Follow the authored tempo at the hit,
	-- even for a late press, so the same note always has the same timbre.
	local rate = 1
	if c.speedUpFromBpm then
		local bpm = 60 / clock.section(clock.slot(slot)).period
		rate = math.clamp(bpm / c.speedUpFromBpm, 1, 1.25)
	end
	local earliest = now + R.lead + c.impact / rate + 0.001
	local impact = clock.nextGrid(math.max(requested, earliest), c.grid)
	return impact, requested, rate
end

function Effects.new(
	clock: Transport.Clock,
	audio: any,
	cue: (string, number, number?, number?, Voice?) -> (),
	path: Course.Course?
)
	local lastRelease = { -2, -2 }
	local lastMiss = { -math.huge, -math.huge }
	local stats = { immediate = 0, busy = 0, replies = 0, holds = 0, coalesced = 0, liftJoints = 0, catCues = 0 }
	local rail = path or Course(clock)
	local motion = Motion(clock, rail)
	local burstAt: number? = nil
	local beat = 0
	local function step(t: number)
		-- Schedule from the mixer clock, independent of display calibration.
		-- Each lift joint belongs to exactly one beat. Never defer it to a
		-- different sleeper if a slow frame misses the scheduling window.
		-- Include the 386 ms pickup of the longest cue while leaving a
		-- pair of voices enough time to alternate on the 480 ms lift.
		while beat < clock.beats and clock.time(beat) <= t + 0.65 do
			local target = clock.time(beat)
			local section = clock.section(target)
			if
				section.song == "boss"
				and beat == section.beat
				and (section.id == "Entrance" or section.id == "Pounce" or section.id == "Claws")
			then
				cue("cat", target, nil, nil, nil)
				stats.catCues += 1
			elseif section.id == "Climb" then
				cue("joint", target, nil, nil, nil)
				stats.liftJoints += 1
			end
			beat += 1
		end
		local m = motion(t, burstAt)
		audio.mix("wind", m.air, 0.88 + 0.24 * m.air)
		audio.mix("wheel", m.roll, m.speed / (rail.studsPerBeat / R.beat))
		audio.mix("flange", m.friction, 0.86 + 0.12 * m.load + 0.15 * math.abs(m.turn))
	end
	local function play(key: string, gain: number, rate: number)
		if audio.immediate(key, gain, rate) then
			stats.immediate += 1
		else
			stats.busy += 1
		end
	end
	local function hit(side: number, action: string, note: Chart.Note, link: string?)
		-- Even an early hit on the first beat belongs to the incoming phrase.
		local track = tracks[clock.section(clock.slot(note.slot)).song :: string]
		local key = if side == 1 then track.tapA else track.tapB
		if action == "up" then
			audio.sustain(side, false)
			lastRelease[side] = note.slot
			key = "release"
		elseif action == "turn" then
			key = "switch"
		elseif note.slot == lastRelease[side] + 1 then
			key = "retrigger"
		end
		local grade = grades[note.result :: string]
		local gain = if key == track.tapA then 0.52 elseif key == track.tapB then 0.47 else 1
		play(key, gain * grade[1], grade[2])
		if note.finish then
			audio.sustain(side, true)
			stats.holds += 1
		end
		if link == "burst" then
			burstAt = note.stamp or audio.position()
		end
		if link then
			local reply = if link == "burst" then "burst" elseif link == "relay" then "relay" else track.cooperation
			local target, requested, rate = Effects.reply(clock, reply, note.slot, audio.position())
			local level = if reply == "burst" then nil else 0.6 * 10 ^ (track.cooperationGainDb / 20)
			cue(reply, target, nil, requested, { gain = level, rate = rate })
			stats.replies += 1
		end
	end
	local function miss(note: Chart.Note)
		local side = note.side
		if note.finish then
			audio.sustain(side, false)
		end
		-- A broken hold and its missing release can be resolved together.
		local now = audio.position()
		if now - lastMiss[side] < 0.09 then
			stats.coalesced += 1
			return
		end
		lastMiss[side] = now
		play("miss", 1, 1)
	end
	return { hit = hit, miss = miss, step = step, stats = stats }
end

return Effects
