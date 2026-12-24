--!strict
local Transport = require("../src/shared/RhythmTransport")
local Chart = require("../src/shared/RhythmChart")
local Session = require("../src/shared/RhythmSession")
local Bus = require("../../../packages/action-bus/src")
local Journal = require("../../../packages/action-bus/src/InputJournal")
local function near(a: number, b: number)
	assert(math.abs(a - b) < 1e-7, tostring(a) .. " expected " .. tostring(b))
end

return function(test: (string, () -> ()) -> ())
	for _, scene in { "boss", "cupboard" } do
		local resume = if scene == "boss" then 96 else 107.52
		local finish = if scene == "boss" then 134.4 else 145.92
		test(scene .. " inserts exactly one scene without replaying the start of the main song", function()
			for _, source in { "g1", "g2", "common" } do
				local direct, branch = Transport(source), Transport(source, scene)
				local legs = branch.track.legs
				assert(#legs == 3 and legs[3].offset == 51.2 and legs[2].offset == 0, "wrong source position")
				assert(legs[1].finish == 51.2 and legs[2].finish == resume and legs[3].finish == finish, "cut time")
				assert(branch.track.beats == 352 and direct.beats == 224 and #direct.track.legs == 1, "mutated song")
				assert(
					branch.section(51.2 - 1 / 48000).song == source and branch.section(51.2).song == scene,
					"entrance"
				)
				assert(
					branch.section(resume - 1 / 48000).song == scene and branch.section(resume).id == "Resume",
					"exit"
				)
				near(branch.time(128), 51.2)
				near(branch.time(256), resume)
				near(branch.duration, finish)
				for slot = -16, branch.beats * 2 do
					local t = branch.slot(slot)
					near(branch.at(t), slot / 2)
					if slot > -16 then
						assert(t > branch.slot(slot - 1), "reversed beat clock")
					end
					if slot < 256 then
						near(t, direct.slot(slot))
					elseif slot >= 512 then
						near(t, direct.slot(slot - 256) + resume - 51.2)
					end
				end
			end
		end)
		for _, mode in { "G-1", "G-2" } do
			test(mode .. " / " .. scene .. " keeps main prompts and clears both seams in a coarse replay", function()
				local song = if mode == "G-2" then "g2" else "g1"
				local original = Chart.make(mode, song)
				local s = Session(
					Bus,
					Journal,
					{ variant = mode, song = song, route = scene, controllers = { Front = "fixed-policy", Rear = "cpu" } }
				)
				local i = 1
				for _, note in s.round.notes do
					if note.slot < 256 or note.slot >= 512 then
						local n = original[i]
						local shift = if note.slot < 256 then 0 else 256
						assert(
							n.side == note.side
								and n.key == note.key
								and n.link == note.link
								and n.slot + shift == note.slot,
							"wrong main prompt"
						)
						if n.finish then
							assert(n.finish + shift == note.finish, "wrong release")
						end
						i += 1
					end
					if note.finish then
						assert(math.floor(note.slot / 8) == math.floor(note.finish / 8), "hold straddled a boundary")
					end
				end
				assert(i == #original + 1, "dropped notes")
				for tick = 0, math.ceil(finish * 60) do
					s.step(tick / 60)
				end
				local out = s.result()
				assert(
					out.route == scene and out.scoreRate == 1 and out.FrontMiss == 0 and out.RearMiss == 0,
					"reference failed"
				)
				local replay = Session(
					Bus,
					Journal,
					{
						variant = mode,
						song = song,
						route = scene,
						controllers = { Front = "recorded", Rear = "recorded" },
						recording = out.acceptedInputs,
					}
				)
				for tick = 0, math.ceil(finish * 3) do
					replay.step(tick / 3)
				end
				local copy = replay.result()
				assert(
					out.score == copy.score and out.maxScore == copy.maxScore and #copy.arrangement == 22,
					"replay drift"
				)
				for _, idx in { 9, 17 } do
					assert(
						copy.arrangement[idx].layers == 3
							and copy.arrangement[idx].at == out.legs[if idx == 9 then 2 else 3].seconds,
						"mix reset"
					)
				end
			end)
		end
	end
	test("only a compatible main song can accept a declared detour", function()
		assert(not pcall(Transport, nil, "boss"), "exercise selected a scene")
		assert(not pcall(Transport, "cupboard", "boss"), "nested scene")
		assert(not pcall(Transport, "g1", "g2"), "main song used as a scene")
	end)
end
