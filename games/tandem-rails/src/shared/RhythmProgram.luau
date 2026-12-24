--!strict
-- A leg has two coordinates: the time from the start of the run, and
-- the offset into an existing recording. Only the latter resets at a cut.
local catalog = require("./RhythmMusic")
local tracks: { [string]: any } = catalog.tracks
local junction = catalog.junction
export type Leg = {
	song: string,
	beat: number,
	seconds: number,
	finish: number,
	sourceBeat: number,
	offset: number,
}

-- Compose offsets in integral PCM frames so 51.20 + 56.32 is exactly the
-- same boundary as the mixer timestamp for frame 5,160,960.
local function onFrame(seconds: number)
	return math.round(seconds * catalog.sampleRate) / catalog.sampleRate
end

-- Freeze the whole itinerary before any geometry, prompts or sound can
-- enter the lookahead window. No global RNG or platform-specific noise.
local function selectCourse(route: string?, seed: number?)
	local choice = route or junction.fallback
	local layout = { version = 1, seed = seed, mirror = false, decoration = 0 }
	assert(choice ~= "shuffle" or seed, "shuffle requires a rhythm seed")
	if seed ~= nil then
		local modulus = 2147483647
		assert(type(seed) == "number" and seed % 1 == 0 and seed >= 1 and seed < modulus, "invalid rhythm seed")
		-- Skip the correlated first draws for small consecutive seeds.
		local value = ((seed * 48271) % modulus * 48271) % modulus
		local function draw(count: number)
			value = (value * 48271) % modulus
			return math.floor(value / modulus * count)
		end
		local index = draw(1 + #junction.scenes)
		if choice == "shuffle" then
			choice = if index == 0 then junction.fallback else junction.scenes[index]
		end
		layout.mirror = draw(2) == 1
		layout.decoration = draw(12)
	end
	return choice, layout
end

local function program(song: string, route: string?, seed: number?)
	local main = assert(tracks[song], "unknown song")
	local track = table.clone(main)
	local legs: { Leg } = {}
	local sections = {}
	local beat, seconds = 0, 0
	local function append(id: string, first: number, last: number)
		local source = tracks[id]
		local all = source.sections
		local head = all[first]
		local tail = all[last + 1]
		local endTime = if tail then tail.seconds else source.stems.core.duration
		local endBeat = if tail then tail.beat else source.beats
		local finish = onFrame(seconds + endTime - head.seconds)
		table.insert(legs, {
			song = id,
			beat = beat,
			seconds = seconds,
			finish = finish,
			sourceBeat = head.beat,
			offset = head.seconds,
		})
		for i = first, last do
			local section = table.clone(all[i])
			section.seconds = onFrame(seconds + section.seconds - head.seconds)
			section.beat = beat + (section.beat - head.beat)
			section.song = id
			section.title = source.title
			table.insert(sections, section)
		end
		beat += endBeat - head.beat
		seconds = finish
	end
	local choice, layout = selectCourse(route, seed)
	track.layout = layout
	track.noticeBeats = (junction.insertBeforeBar - junction.lockAtBar) * 4
	if choice == junction.fallback then
		append(song, 1, #main.sections)
	else
		assert(table.find(junction.fromTracks, song), "expected a main track")
		assert(table.find(junction.scenes, choice), "unknown rhythm route")
		local splice = (junction.insertBeforeBar - 1) * 4
		local cut
		for index, section in main.sections do
			if section.beat == splice then
				cut = index
				break
			end
		end
		assert(cut and cut > 1, "junction must be a section boundary")
		append(song, 1, cut - 1)
		append(choice, 1, #tracks[choice].sections)
		append(song, cut, #main.sections)
	end
	track.beats, track.sections, track.legs, track.route = beat, sections, legs, choice
	return track
end

return program
