--!strict
local Stems = require("../src/client/RhythmStems")
local Transport = require("../src/shared/RhythmTransport")

return function(test: (string, () -> ()) -> ())
	test("the mixer schedules all layers before play and resumes the original at its cut", function()
		local clock = Transport("g2", "cupboard")
		local legs = clock.track.legs
		local voices = {}
		for i = 1, 3 do
			local group = {}
			for _, name in { "core", "body", "spark" } do
				local player: any = { IsPlaying = false }
				function player:Play(t: number)
					assert(not self.start, "restarted a layer")
					self.start = t
				end
				function player:Stop(t: number)
					self.stop = t
				end
				group[name] = player
			end
			voices[i] = group
		end
		local mixer = Stems(legs, voices, {}, {
			gains = function(at: number)
				return math.clamp(at / 2, 0, 1), math.clamp(at / 4, 0, 1)
			end,
		})
		mixer.start(300)
		for i, group in voices do
			for name, a in group do
				assert(a.start == 300 + legs[i].seconds, "late start: " .. name)
				if i < 3 then
					assert(a.stop == 300 + legs[i + 1].seconds, "cut gap")
				else
					assert(not a.stop, "ended the main song early")
				end
				assert(a.TimePosition == (if i == 3 then 51.2 else 0), "wrong seek")
			end
			assert(group.core.Volume > 0 and group.body.Volume == 0 and group.spark.Volume == 0, "initial volume")
		end
		mixer.arrange(2)
		assert(voices[2].spark.Volume == voices[3].body.Volume / 2, "different gain across cuts")
		for _, t in { 51.19, 51.2, 51.21, 107.51, 107.52, 107.53, 145 } do
			for i, group in voices do
				local leg = legs[i]
				for _, a in group do
					a.IsPlaying = t >= leg.seconds and t < leg.finish
					a.TimePosition = if a.IsPlaying then t - leg.seconds + leg.offset else 0
				end
			end
			mixer.measure(t)
		end
		local report = mixer.report()
		assert(report.missing == 0 and report.maxDriftMs == 0 and #report.cuts == 2, "played a wrong source")
		for _, cut in report.cuts do
			assert(cut.samples == 2 and cut.outgoingOverrunMs == 0 and cut.incomingDuringFlagMs == 0, "cut samples")
			assert(cut.missing == 0 and cut.overlap == 0 and cut.peakDriftMs == 0, "cut mismatch")
		end
	end)
	test("cut telemetry separates a queued playback flag from advancing beyond the cut", function()
		local legs = Transport("g2", "boss").track.legs
		local old = { TimePosition = 51.19, IsPlaying = true }
		local new = { TimePosition = 0, IsPlaying = true }
		local mixer = Stems(legs, { { core = old }, { core = new } }, {}, nil)
		mixer.measure(51.201)
		local cut = mixer.report().cuts[1]
		assert(cut.overlap == 1 and cut.outgoingOverrunMs == 0 and cut.incomingDuringFlagMs == 0, "queued flag")
		old.TimePosition, new.TimePosition = 51.209, 0.01
		mixer.measure(51.21)
		assert(cut.overlap == 2 and cut.outgoingOverrunMs == 9 and cut.incomingDuringFlagMs == 10, "missed overrun")
	end)
end
