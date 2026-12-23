--!strict
local R = require("../src/shared/Rhythm")
local Clips = require("../src/client/RhythmClips")
return function(test: (string, () -> ()) -> ())
	test("rhythm grid has no accumulated drift", function()
		assert(R.time(0, 0) == -1.6 and R.time(57, 0) == R.duration, "count-in or end drift")
		assert(R.time(56, 7) == 89.4, "final eighth drift")
	end)
	test("impact is the anchor at different speeds", function()
		local start = R.plan(0, 1.6, 0.1, 2, nil)
		assert(start and math.abs(start - 1.55) < 1e-9, "rate compensation")
		assert(R.plan(1.46, 1.6, 0.1, 1, nil) == nil, "late backing cue")
	end)
	test("both personal hits and shared replies fit the next eighth for a late GOOD", function()
		local now = 0.1
		assert(R.judge(now, 0) == "GOOD", "last accepted instant")
		for _, clip in { Clips.left, Clips.right, Clips.echo } do
			local start, impact = R.plan(now, R.beat / 2, clip.impact, clip.rate, R.beat / 2)
			assert(start and start >= now + R.lead and impact == R.beat / 2, "valid hit deferred: " .. clip.asset)
			assert(math.abs(start + clip.impact / clip.rate - impact) < 1e-9, "unaligned transient")
		end
	end)
	test("late response moves to a global subdivision or bar", function()
		local start, hit = R.plan(1.61, 1.6, 0.1, 1, 0.2)
		assert(start and math.abs(start - 1.7) < 1e-9 and hit == 1.8, "wrong eighth")
		local _, bar = R.plan(1.61, 1.6, 0.1, 1, R.bar)
		assert(bar == 3.2, "wrong bar")
		assert(R.plan(1.45, 1.6, 0.1, 1, 0.2) == 1.5, "exact scheduling boundary")
	end)
	test("judge raw timestamps including both edges and pair limits", function()
		for _, sign in { -1, 1 } do
			for ms, points in { [30] = 100, [65] = 70, [100] = 40, [101] = 0 } do
				local _, p = R.judge(89 + sign * ms / 1000, 89)
				assert(p == points, "incorrect grade")
			end
		end
		assert(R.sync(1.58, 1.62, 1.6), "sync boundary")
		assert(not R.sync(1.58, 1.621, 1.6), "outside sync window")
		assert(not R.sync(1.67, 1.68, 1.6), "GOOD cannot sync")
	end)
end
