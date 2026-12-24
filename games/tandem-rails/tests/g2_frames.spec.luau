--!strict
local R = require("../src/shared/Rhythm")
local frames = require("../src/shared/G2FrameTimes")

return function(test: (string, () -> ()) -> ())
	test("G-2 profiles rendered intervals within the dense bar and the first two beats of an awarded burst", function()
		local sample = frames()
		sample.record(R.time(33, 0) - 0.01, 1, 0)
		for i = 1, 20 do
			sample.record(R.time(33, 0) + (i - 1) * 0.05, (21 - i) / 1000, 0)
		end
		sample.record(R.time(34, 0), 1, 0)
		local before = sample.summary()
		local dense = assert(before.bar33, "missing frames in bar 33")
		assert(
			dense.frames == 20 and dense.medianMs == 10.5 and dense.p95Ms == 19 and dense.maxMs == 20,
			"window or percentile"
		)
		assert(not before.burst, "no burst timing on a missed opportunity")
		local t = R.time(48, 6)
		sample.record(t, 0.017, 1)
		sample.record(t + 0.2, 0.010, 1)
		sample.record(t + 0.3, 0.015, 1)
		sample.record(t + 0.81, 1, 1)
		local rush = assert(sample.summary().burst, "missing burst time")
		assert(rush.frames == 3 and rush.medianMs == 15 and rush.maxMs == 17, "count each confirmed burst only once")
	end)
end
