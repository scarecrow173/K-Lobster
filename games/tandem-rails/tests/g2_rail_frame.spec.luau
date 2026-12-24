--!strict
local Rhythm = require("../src/shared/Rhythm")
local Chart = require("../src/shared/RhythmChart")
local frame = require("../src/shared/G2RailFrame")

local function near(a: number, b: number): boolean
	return math.abs(a - b) < 1e-7
end

return function(test: (string, () -> ()) -> ())
	local notes = Chart.make("G-2")
	test("G-2 preview clips the active right hold and connects only the designated pair", function()
		local preview = frame(notes, Rhythm.time(33, 5))
		local first, second = preview.bands[1], preview.bands[2]
		assert(first.lane == 1 and first.start == 0 and near(first.stop, 0.2), "right until beat four")
		assert(second.lane == -1 and near(second.start, 0.2) and near(second.stop, 0.4), "left until release")
		local linked = {}
		for _, marker in preview.markers do
			if marker.note.link then
				assert(marker.note.link == "sync" and near(marker.seconds, 0.2), "only beat four")
				linked[marker.lane] = marker.note.key
			end
		end
		assert(linked[-1] == "<" and linked[0] == "x" and not linked[1], "switch plus strike")
		local release = preview.markers[3]
		assert(release.note.key == "u" and release.lane == -1 and near(release.seconds, 0.4), "left release")
	end)
	test("G-2 simultaneous holds stay separate and the far edge clips a band", function()
		local view = frame(notes, Rhythm.time(10, 3))
		local right, left, middle = view.bands[1], view.bands[2], view.bands[3]
		assert(right.lane == 1 and right.start == 0 and near(right.stop, 0.2), "switch before the frame")
		assert(left.lane == -1 and near(left.start, 0.2) and near(left.stop, 0.6), "second switch")
		assert(middle.lane == 0 and middle.start == 0 and near(middle.stop, 0.6), "independent strike hold")
		local far = view.bands[4]
		assert(
			far.lane == 1 and near(far.start, 1) and near(far.stop * Rhythm.scroll + Rhythm.line, 1),
			"stop at the flat chart horizon"
		)
	end)
	test("every chart marker reaches the rail line at its original time without judging the chart", function()
		for _, note in notes do
			local bar, eighth = math.floor(note.slot / 8) + 1, note.slot % 8
			local view = frame(notes, Rhythm.time(bar, eighth))
			local found = 0
			for _, marker in view.markers do
				if marker.note == note then
					assert(marker.seconds == 0 and (marker.lane == 0) == (note.side == 2), "hit time or seat changed")
					found += 1
				end
			end
			assert(found == 1 and note.result == nil, "each marker once, without judgment")
		end
		local after = frame(notes, Rhythm.duration)
		assert(#after.markers == 0 and #after.bands == 0, "nothing past the end")
	end)
end
