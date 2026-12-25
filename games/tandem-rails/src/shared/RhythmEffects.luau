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
local cruiseWind, rushWind = 0.19, 0.45
export type Voice = { gain: number?, rate: number }

function Effects.bank(track: any, mode: string)
	local bank = {}
	local function add(key: string, voices: number, gain: number)
		local row = clips[key]
		bank[key] =
			{ asset = row.asset, impact = row.impact, duration = row.duration, rate = 1, voices = voices, gain = gain }
	end
	for _, leg in track.legs do
		local palette = tracks[leg.song]
		-- The return leg reuses the pool. Both seats can still play together.
		add(palette.tapA, 4, 1)
		add(palette.tapB, 4, 1)
		add(palette.cooperation, 3, 0.6)
		add(palette.relay, 3, 0.6)
		add(palette.burst, 2, 0.51)
		add(palette.miss, 6, 0.24)
		if mode == "G-2" then
			add(palette.hold, 2, 0.18)
			add(palette.switch, 3, 0.57)
			add(palette.release, 4, 0.39)
			add(palette.retrigger, 4, 0.49)
		end
		if leg.song == "boss" then
			add("cat", 1, 0.31)
		end
	end
	-- Two reservations can overlap on the lift. Keep a third voice for
	-- the beat during which a late frame still reports the previous sound.
	add("joint", 3, 0.29)
	for name, level in { wind = rushWind, wheel = 0.13, flange = 0.04 } do
		add(name, 1, level)
		bank[name].continuous = true
	end
	return bank
end

local function paletteAt(clock: Transport.Clock, t: number)
	return tracks[clock.section(t).song :: string]
end

function Effects.reply(clock: Transport.Clock, kind: string, slot: number, now: number)
	-- Each role has the same grid in every song. Select the sound and gain
	-- at the impact, even if it was pushed across a cut.
	local policy = clips[paletteAt(clock, clock.slot(slot))[kind]]
	local requested = clock.nextGrid(clock.time(slot / 2 + policy.minLeadBeats), policy.grid)
	local ready = now + R.lead + 0.001
	local impact = clock.nextGrid(math.max(requested, ready), policy.grid)
	while true do
		local section = clock.section(impact)
		local palette = tracks[section.song :: string]
		local key = palette[kind]
		local c = clips[key]
		-- The pickup plays *before* the impact. Keep it short right up
		-- to the last fast beat, even if the next section slows down.
		local rate = 1
		if c.speedUpFromBpm then
			local period = clock.section(impact - c.impact).period
			rate = math.clamp(60 / period / c.speedUpFromBpm, 1, 1.25)
		end
		if impact - c.impact / rate >= ready then
			local level = if kind == "burst" then nil else 0.6 * 10 ^ (palette.cooperationGainDb / 20)
			return impact, requested, rate, key, level
		end
		-- Advance a whole beat or bar exactly, so the next lookup cannot
		-- fall just before a section boundary after a seconds round trip.
		impact = clock.time(math.round(clock.at(impact)) + policy.grid)
	end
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
		-- Include the 386 ms pickup of the longest cue.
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
		-- A short gust as the car accelerates. The long descent keeps its
		-- original level and pitch so the next phrase stays audible.
		local wind = cruiseWind + (rushWind - cruiseWind) * m.surge
		audio.mix("wind", m.air * wind / rushWind, 0.88 + 0.24 * m.air)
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
	local function reply(link: string, slot: number, stamp: number?)
		if link == "burst" then
			burstAt = stamp or audio.position()
		end
		local kind = if link == "burst" or link == "relay" then link else "cooperation"
		local target, requested, rate, key, level = Effects.reply(clock, kind, slot, audio.position())
		cue(key, target, nil, requested, { gain = level, rate = rate })
		stats.replies += 1
	end
	-- Immediate mechanical response belongs to the wheel or pad. The ringing
	-- answer is reserved ahead of time so its impact lands on the music grid.
	local function rideAction(side: number, kind: string, beatAt: number, link: string?)
		local at = clock.time(beatAt)
		local track = paletteAt(clock, at)
		local sound = if side == 1 then track.tapA else track.tapB
		if kind == "bump" then
			play(track.miss, 1, 1)
		elseif kind == "turn" then
			play(track.switch, 0.76, 1)
		elseif kind == "land" or kind == "soft" then
			play(sound, if kind == "land" then 0.37 else 0.22, if kind == "land" then 0.84 else 1.19)
		else
			play(sound, if kind == "jump" then 0.56 else 0.41, if kind == "cheese" then 1.15 else 1)
		end
		if link then
			-- Contact is known only after the axle crosses the obstacle. If
			-- the next downbeat is over half a bar away, answer with the
			-- next-beat chord while the pair is still completing this jump.
			if link == "burst" and beatAt % 4 < 2 then
				burstAt = at
				reply("cooperation", beatAt * 2, at)
			else
				reply(link, beatAt * 2, at)
			end
		end
	end
	local function hit(side: number, action: string, note: Chart.Note, link: string?)
		-- Even an early hit on the first beat belongs to the incoming phrase.
		local track = paletteAt(clock, clock.slot(note.slot))
		local key = if side == 1 then track.tapA else track.tapB
		if action == "up" then
			audio.sustain(side, nil)
			lastRelease[side] = note.slot
			key = track.release
		elseif action == "turn" then
			key = track.switch
		elseif note.slot == lastRelease[side] + 1 then
			key = track.retrigger
		end
		local grade = grades[note.result :: string]
		local gain = if key == track.tapA then 0.52 elseif key == track.tapB then 0.47 else 1
		play(key, gain * grade[1], grade[2])
		if note.finish then
			audio.sustain(side, track.hold)
			stats.holds += 1
		end
		if link then
			reply(link, note.slot, note.stamp)
		end
	end
	local function miss(note: Chart.Note)
		local side = note.side
		if note.finish then
			audio.sustain(side, nil)
		end
		-- A broken hold and its missing release can be resolved together.
		local now = audio.position()
		if now - lastMiss[side] < 0.09 then
			stats.coalesced += 1
			return
		end
		lastMiss[side] = now
		play(paletteAt(clock, clock.slot(note.slot)).miss, 1, 1)
	end
	return { hit = hit, action = rideAction, miss = miss, step = step, stats = stats }
end

return Effects
