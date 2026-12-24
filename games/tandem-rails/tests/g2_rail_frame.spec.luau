--!strict
local Rhythm = require("../src/shared/Rhythm")
local Chart = require("../src/shared/RhythmChart")
local compile = require("../src/shared/RhythmRailFrame")

local function near(a: number, b: number): boolean
	return math.abs(a - b) < 1e-7
end

return function(test: (string, () -> ()) -> ())
	local notes = Chart.make("G-2")
	local rail = compile("G-2", notes)
	local frame = rail.sample
	test("G-2 preview clips the active right hold and connects only the designated pair", function()
		local preview = frame(Rhythm.time(33, 5))
		local first, second = preview.bands[1], preview.bands[2]
		assert(first.lane == 1 and first.start == 0 and near(first.stop, 0.5), "right until beat four")
		assert(second.lane == -1 and near(second.start, 0.5) and near(second.stop, 1.0), "left until release")
		local linked = {}
		for _, marker in preview.markers do
			if marker.note.link then
				assert(marker.note.link == "sync" and near(marker.beats, 0.5), "only beat four")
				linked[marker.lane] = marker.note.key
			end
		end
		assert(linked[-1] == "<" and linked[0] == "x" and not linked[1], "switch plus strike")
		local release = preview.markers[3]
		assert(release.note.key == "u" and release.lane == -1 and near(release.beats, 1.0), "left release")
	end)
	test("G-2 simultaneous holds stay separate and the far edge clips a band", function()
		local view = frame(Rhythm.time(10, 3))
		local right, left, middle = view.bands[1], view.bands[2], view.bands[3]
		assert(right.lane == 1 and right.start == 0 and near(right.stop, 0.5), "switch before the frame")
		assert(left.lane == -1 and near(left.start, 0.5) and near(left.stop, 1.5), "second switch")
		assert(middle.lane == 0 and middle.start == 0 and near(middle.stop, 1.5), "independent strike hold")
		local far = view.bands[4]
		assert(
			far.lane == 1 and near(far.start, 2.5) and near(far.stop * Rhythm.beat * Rhythm.scroll + Rhythm.line, 1),
			"stop at the flat chart horizon"
		)
	end)
	test("every chart marker reaches the rail line at its original time without judging the chart", function()
		for _, note in notes do
			local bar, eighth = math.floor(note.slot / 8) + 1, note.slot % 8
			local view = frame(Rhythm.time(bar, eighth))
			local found = 0
			for _, marker in view.markers do
				if marker.note == note then
					assert(marker.beats == 0 and (marker.lane == 0) == (note.side == 2), "hit time or seat changed")
					found += 1
				end
			end
			assert(found == 1 and note.result == nil, "each marker once, without judgment")
		end
		local after = frame(Rhythm.duration)
		assert(#after.markers == 0 and #after.bands == 0, "nothing past the end")
	end)
	test("G-2 switches, repeated presses and neutral shots have distinct silhouettes", function()
		local function glyphs(bar: number)
			local sequence = {}
			for _, m in rail.markers do
				if math.floor(m.note.slot / 8) == bar - 1 and m.note.side == 1 then
					table.insert(sequence, m.glyph .. m.lane)
				end
			end
			return table.concat(sequence, " ")
		end
		assert(
			glyphs(33) == "Direction-1 Switch1 Release1 Repeat1 Switch-1 Release-1",
			"repeat after release on the same side"
		)
		assert(glyphs(10) == "Direction-1 Switch1 Switch-1 Release-1", "continuous hold through both switches")
		for _, bar in { 48, 52, 56 } do
			assert(glyphs(bar) == "Button-1 Button-1", "the outside button requires no direction")
		end
	end)
	test("G-2 draws each sustain without a gap, overlap or a change of hand", function()
		local holds = 0
		for _, head in notes do
			if not head.finish then
				continue
			end
			holds += 1
			local cursor = head.slot
			local lane = if head.key == "l" then -1 elseif head.key == "r" then 1 else 0
			for _, segment in rail.bands do
				if segment.note ~= head then
					continue
				end
				assert(
					segment.lane == lane and segment.first == cursor and segment.last > cursor,
					"hold segment changed hand or skipped an interval"
				)
				cursor = segment.last
				lane = -lane
			end
			assert(cursor == head.finish, "sustain stops on its release")
		end
		assert(#rail.markers == 380 and holds == 54, "expected the complete G-2 practice score")
		local sample = compile("G-2", Chart.make("G-2")).sample
		local held = sample(Rhythm.time(9, 2)).bands[1].note
		held.result = "MISS"
		for _, band in sample(Rhythm.time(9, 3)).bands do
			assert(band.note ~= held, "stop drawing broken holds")
		end
	end)
	test("G-2 traverses the count-in and the full song at different cadences and display offsets", function()
		for _, fps in { 30, 60, 120 } do
			local offset = if fps == 30 then -0.043 elseif fps == 60 then 0 else 0.061
			local passed = 0
			for tick = -math.ceil(Rhythm.countIn * fps), math.ceil((Rhythm.duration + 1) * fps) do
				local song = tick / fps + offset
				local view = frame(song)
				for _, m in view.markers do
					assert(m.beats >= 0 and m.beats < rail.horizon, "head outside the read window")
					assert(near(m.beats * Rhythm.beat + song, m.note.slot * 0.2))
					if m.beats * Rhythm.beat < 1 / fps - 1e-8 then
						passed += 1
						assert(m.note == notes[passed], "skipped or repeated an edge")
					end
				end
				for _, b in view.bands do
					assert(b.start >= 0 and b.stop > b.start and b.stop <= rail.horizon, "empty or unclipped sustain")
				end
			end
			assert(passed == #notes, "all markers reached the line")
		end
	end)
end
