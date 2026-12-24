--!strict
-- The mixer consumes these events. Judgment and recording never wait on a voice.
local R = require("./Rhythm")
local Transport = require("./RhythmTransport")
local Chart = require("./RhythmChart")
local clips: { [string]: any } = require("./RhythmMusic").effects
local grades = {
	PERFECT = { 1, 1 },
	GREAT = { 0.75, 0.91 },
	GOOD = { 0.48, 0.78 },
}
local Effects = {}

function Effects.bank(track: any)
	local bank = {}
	local function add(key: string, voices: number, gain: number)
		local row = clips[key]
		bank[key] =
			{ asset = row.asset, impact = row.impact, duration = row.duration, rate = 1, voices = voices, gain = gain }
	end
	add(track.tapA, 4, 0.52)
	add(track.tapB, 4, 0.47)
	add("hold", 2, 0.18)
	add("switch", 3, 0.57)
	add("release", 4, 0.39)
	add("retrigger", 4, 0.49)
	add("miss", 6, 0.24)
	local gain = 0.6 * 10 ^ (track.cooperationGainDb / 20)
	add(track.cooperation, 3, gain)
	add("relay", 3, gain)
	add("burst", 2, 0.51)
	return bank
end

function Effects.reply(clock: Transport.Clock, key: string, slot: number, now: number)
	local c = clips[key]
	local requested = clock.nextGrid(clock.time(slot / 2 + c.minLeadBeats), c.grid)
	-- One extra millisecond covers crossing from policy to the playback call.
	local earliest = now + R.lead + c.impact + 0.001
	local impact = clock.nextGrid(math.max(requested, earliest), c.grid)
	return impact, requested
end

function Effects.new(clock: Transport.Clock, audio: any, cue: (string, number, number?, number?) -> ())
	local track = clock.track
	local lastRelease = { -2, -2 }
	local lastMiss = { -math.huge, -math.huge }
	local stats = { immediate = 0, busy = 0, replies = 0, holds = 0, coalesced = 0 }
	local function play(key: string, gain: number, rate: number)
		if audio.immediate(key, gain, rate) then
			stats.immediate += 1
		else
			stats.busy += 1
		end
	end
	local function hit(side: number, action: string, note: Chart.Note, link: string?)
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
		play(key, grade[1], grade[2])
		if note.finish then
			audio.sustain(side, true)
			stats.holds += 1
		end
		if link then
			local reply = if link == "burst" then "burst" elseif link == "relay" then "relay" else track.cooperation
			local target, requested = Effects.reply(clock, reply, note.slot, audio.position())
			cue(reply, target, nil, requested)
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
	return { hit = hit, miss = miss, stats = stats }
end

return Effects
