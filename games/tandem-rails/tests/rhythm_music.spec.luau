--!strict
-- Readable without a Studio install or the LFS payloads. compile_music.py
-- additionally checks the MIDI and every decoded sample before staging.
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local transport = require("../src/shared/RhythmTransport")
local music = require("../src/shared/RhythmMusic")
local root = "games/tandem-rails/audio/greybox/"
local rebuild = " — review the source and run uv run " .. root .. "interactive/compile_music.py --write"

return function(test: (string, () -> ()) -> ())
	test("the G clock reaches the frame and key of every authored section without gaps", function()
		local data = serde.decode("json", fs.readFile(root .. "interactive/music.json"))
		assert(music.sampleRate == data.sampleRate, "sample rate" .. rebuild)
		for key, value in data.vertical do
			assert(music.vertical[key] == value, "mix rule: " .. key .. rebuild)
		end
		for i, layer in data.layers do
			assert(music.layers[i] == layer.id, "mix order" .. rebuild)
		end
		for key, value in data.junction do
			if type(value) == "table" then
				assert(table.concat(music.junction[key], ",") == table.concat(value, ","), key .. rebuild)
			else
				assert(music.junction[key] == value, key .. rebuild)
			end
		end
		for song, source in data.tracks do
			local clock = transport(song)
			local track = clock.track
			assert(track.title == source.title and #track.sections == #source.sections, song .. rebuild)
			assert(math.round(clock.duration * data.sampleRate) == source.frames, song .. rebuild)
			for layer in source.stems do
				assert(
					math.round(track.stems[layer].duration * data.sampleRate) == source.frames,
					song .. "/" .. layer .. rebuild
				)
			end
			local nextFrame = 0
			for i, section in source.sections do
				local pos = song .. " bar " .. section.bar .. rebuild
				local seconds = section.frame / data.sampleRate
				local event = clock.section(seconds)
				assert(
					event == track.sections[i]
						and event.id == section.id
						and event.key == section.key
						and event.energy == section.energy,
					pos
				)
				assert(math.abs(60 / event.period - section.bpm) < 1e-6, pos)
				assert(math.abs(clock.time((section.bar - 1) * 4) - seconds) * data.sampleRate < 0.5, pos)
				assert(math.round(nextFrame) == section.frame, pos)
				local after = track.sections[i + 1]
				local beats = (if after then after.beat else clock.beats) - event.beat
				nextFrame += beats * event.period * data.sampleRate
			end
			assert(math.round(nextFrame) == source.frames, song .. rebuild)
		end
	end)
	test("song voices and scheduled impact points match the authored effects", function()
		local fx = serde.decode("json", fs.readFile(root .. "sfx.json"))
		for song, voices in fx.tracks do
			local track = music.tracks[song]
			for key, value in voices do
				assert(track[key] == value, song .. "/" .. key .. rebuild)
			end
			assert(track.tapA ~= track.tapB and music.effects[track.cooperation].grid, song .. rebuild)
		end
		for id, spec in fx.effects do
			local c = music.effects[id]
			assert(c.speedUpFromBpm == spec.speedUpFromBpm, id .. rebuild)
			assert(c.policy == spec.policy and math.round(c.duration * 1000) == spec.durationMs, id .. rebuild)
			assert(math.round(c.impact * 1000) == (spec.impactMs or 0), id .. rebuild)
			if c.policy == "beat" or c.policy == "bar" then
				assert(
					c.grid == (if c.policy == "beat" then 1 else 4) and c.minLeadBeats == (spec.minLeadBeats or 0),
					id .. rebuild
				)
			end
		end
	end)
end
