--!strict

local ReplayDirector = require("../src")
type Test = (name: string, body: () -> ()) -> ()

local function near(actual: number, expected: number, tolerance: number, label: string)
	assert(math.abs(actual - expected) <= tolerance, `{label}: expected {expected}, got {actual}`)
end

local function pose(x: number, rotationX: number?)
	return {
		position = { x = x, y = x * 2, z = -x },
		rotation = { x = rotationX or 0, y = rotationX and rotationX / 2 or 0, z = 0 },
	}
end

local function recordFrames(recorder: any, count: number, rotationStep: number?)
	for frame = 0, count - 1 do
		recorder:recordFrame({
			hero = pose(frame, (rotationStep or 0) * frame),
			npc = pose(100 + frame, 0),
		})
	end
end

return function(test: Test)
	test("serializes ordered entities and preserves f32 positions and quantized rotations", function()
		local recorder = ReplayDirector.Recorder.new({
			rate = 10,
			capacityFrames = 4,
			entityIds = { "hero", "npc" },
		})
		recorder:recordFrame({
			hero = {
				position = { x = 1.125, y = -2.5, z = 3.75 },
				rotation = { x = 0.5, y = -1.25, z = 2.25 },
			},
			npc = {
				position = { x = -8, y = 9.25, z = 10.5 },
				rotation = { x = -0.25, y = 0.75, z = -1.5 },
			},
		})
		recorder:recordFrame({
			hero = pose(2, 0.75),
			npc = pose(102, 0),
		})

		local playback = ReplayDirector.Playback.new(recorder:snapshot())
		assert(playback:getEntityIds()[1] == "hero", "first entity id should remain first")
		assert(playback:getEntityIds()[2] == "npc", "second entity id should remain second")
		local sample = playback:sample(0)
		near(sample.hero.position.x, 1.125, 1e-6, "hero x")
		near(sample.hero.position.y, -2.5, 1e-6, "hero y")
		near(sample.hero.rotation.x, 0.5, 2e-4, "hero rx")
		near(sample.hero.rotation.y, -1.25, 2e-4, "hero ry")
		near(sample.hero.rotation.z, 2.25, 2e-4, "hero rz")
		near(sample.npc.position.z, 10.5, 1e-5, "npc z")
	end)

	test("wraps Euler radians and interpolates across the pi boundary on the shortest path", function()
		local recorder = ReplayDirector.Recorder.new({
			rate = 10,
			capacityFrames = 4,
			entityIds = { "hero", "npc" },
		})
		recorder:recordFrame({
			hero = pose(0, math.pi - 0.1),
			npc = pose(0, 3 * math.pi),
		})
		recorder:recordFrame({
			hero = pose(1, -math.pi + 0.1),
			npc = pose(1, -4 * math.pi),
		})

		local playback = ReplayDirector.Playback.new(recorder:snapshot())
		local first = playback:sample(0)
		near(first.npc.rotation.x, ReplayDirector.wrapAngle(3 * math.pi), 2e-4, "positive wrapped x")
		near(first.npc.rotation.y, ReplayDirector.wrapAngle(1.5 * math.pi), 2e-4, "positive wrapped y")
		local second = playback:sample(0.1)
		near(second.npc.rotation.x, 0, 2e-4, "negative full rotations x")
		assert(math.abs(first.npc.rotation.x) <= math.pi + 2e-4, "wrapped angle should be inside [-pi, pi]")

		local middle = playback:sample(0.05)
		assert(
			math.abs(math.abs(middle.hero.rotation.x) - math.pi) < 0.02,
			`midpoint should stay near pi instead of crossing zero, got {middle.hero.rotation.x}`
		)
	end)

	test("keeps only the bounded ring window and makes snapshots independent", function()
		local recorder = ReplayDirector.Recorder.new({
			rate = 10,
			capacityFrames = 3,
			entityIds = { "hero", "npc" },
		})
		recordFrames(recorder, 5)
		local snapshot = recorder:snapshot()
		local playback = ReplayDirector.Playback.new(snapshot)

		near(playback:getDuration(), 0.2, 1e-6, "duration")
		near(playback:sample(0).hero.position.x, 2, 1e-6, "oldest retained frame")
		near(playback:sample(0.2).hero.position.x, 4, 1e-6, "newest retained frame")
		near(playback:sample(0.1).hero.position.x, 3, 1e-6, "middle frame")

		recordFrames(recorder, 2)
		near(playback:getDuration(), 0.2, 1e-6, "snapshot duration after recorder advances")
		near(playback:sample(0).hero.position.x, 2, 1e-6, "snapshot start after recorder advances")
	end)

	test("clamps seek endpoints and samples exact endpoints", function()
		local recorder = ReplayDirector.Recorder.new({
			rate = 20,
			capacityFrames = 4,
			entityIds = { "hero", "npc" },
		})
		recordFrames(recorder, 3)
		local playback = ReplayDirector.Playback.new(recorder:snapshot())
		near(playback:getDuration(), 0.1, 1e-6, "duration")

		local negative = playback:seek(-10)
		near(negative, 0, 1e-9, "negative seek")
		near(playback:sample(playback:getTime()).hero.position.x, 0, 1e-6, "start pose")
		local beyond = playback:seek(10)
		near(beyond, 0.1, 1e-6, "overflow seek")
		near(playback:sample(playback:getTime()).hero.position.x, 2, 1e-6, "end pose")
	end)

	test("interpolates transforms linearly between fixed-rate frames", function()
		local recorder = ReplayDirector.Recorder.new({
			rate = 10,
			capacityFrames = 4,
			entityIds = { "hero", "npc" },
		})
		recordFrames(recorder, 2)
		local playback = ReplayDirector.Playback.new(recorder:snapshot())
		local middle = playback:sample(0.05)
		near(middle.hero.position.x, 0.5, 1e-6, "interpolated x")
		near(middle.hero.position.y, 1, 1e-6, "interpolated y")
		near(middle.hero.position.z, -0.5, 1e-6, "interpolated z")
		near(middle.npc.position.x, 100.5, 1e-5, "npc interpolated x")
	end)

	test("emits binary frame tags once when crossed and rearms them after backward seek", function()
		local recorder = ReplayDirector.Recorder.new({
			rate = 10,
			capacityFrames = 4,
			entityIds = { "hero", "npc" },
		})
		recordFrames(recorder, 3)
		recorder:recordEvent("start", 0)
		recorder:recordEvent("hit", 1)
		recorder:recordEvent("end", 2)
		local playback = ReplayDirector.Playback.new(recorder:snapshot())

		local events = playback:getEvents()
		assert(events[1].tag == "start" and events[1].frame == 0, "events should decode frame and tag")
		assert(events[2].tag == "hit" and events[2].frame == 1, "events should stay frame ordered")

		local _, first = playback:update(0.05)
		assert(#first == 1 and first[1].tag == "start", "first update should emit the initial frame event")
		local _, second = playback:update(0.05)
		assert(#second == 1 and second[1].tag == "hit", "crossing frame one should emit hit")
		local _, third = playback:update(0.1)
		assert(#third == 1 and third[1].tag == "end", "crossing the end should emit end once")
		local _, fourth = playback:update(0.1)
		assert(#fourth == 0, "staying at the end must not re-emit events")

		playback:seek(0)
		local _, replayed = playback:update(0.05)
		assert(#replayed == 1 and replayed[1].tag == "start", "backward seek should rearm future events")
	end)

	test("keeps duplicate frame tags as distinct simultaneous events", function()
		local recorder = ReplayDirector.Recorder.new({
			rate = 10,
			capacityFrames = 2,
			entityIds = { "hero", "npc" },
		})
		recordFrames(recorder, 1)
		recorder:recordEvent("sfx", 0)
		recorder:recordEvent("sfx", 0)
		local playback = ReplayDirector.Playback.new(recorder:snapshot())

		local _, events = playback:update(0)
		assert(#events == 2, "two identical tags in one frame should both survive")
		assert(events[1].tag == "sfx" and events[2].tag == "sfx", "both events should keep their tag")
	end)

	test("applies playback speed, pause and resume deterministically", function()
		local recorder = ReplayDirector.Recorder.new({
			rate = 10,
			capacityFrames = 5,
			entityIds = { "hero", "npc" },
		})
		recordFrames(recorder, 5)
		local playback = ReplayDirector.Playback.new(recorder:snapshot())
		playback:setSpeed(2)
		local state = playback:update(0.05)
		near(playback:getTime(), 0.1, 1e-6, "double speed time")
		near(state.hero.position.x, 1, 1e-6, "double speed pose")

		playback:pause()
		local pausedState = playback:update(1)
		near(playback:getTime(), 0.1, 1e-6, "paused time")
		near(pausedState.hero.position.x, 1, 1e-6, "paused pose")
		assert(playback:isPaused(), "playback should report paused")
		playback:resume()
		assert(not playback:isPaused(), "resume should clear paused state")
		playback:setSpeed(0.5)
		playback:update(0.1)
		near(playback:getTime(), 0.15, 1e-6, "half speed time")
	end)

	test("time-aware Catmull-Rom rig passes through position target and fov keys", function()
		local rig = ReplayDirector.CameraRig.new({
			{
				time = 2,
				position = { x = 20, y = 2, z = 0 },
				target = { x = 0, y = 0, z = 0 },
				fov = 70,
			},
			{
				time = 0,
				position = { x = 0, y = 0, z = 0 },
				target = { x = 10, y = 0, z = 0 },
				fov = 50,
			},
			{
				time = 0.5,
				position = { x = 5, y = 3, z = -2 },
				target = { x = 5, y = 1, z = 0 },
				fov = 60,
			},
			{
				time = 4,
				position = { x = 30, y = 0, z = 5 },
				target = { x = 0, y = 0, z = 10 },
				fov = 40,
			},
		})

		for _, keyTime in { 0, 0.5, 2, 4 } do
			local sample = rig:sample(keyTime)
			local expectedPositions = {
				[0] = { 0, 0, 0 },
				[0.5] = { 5, 3, -2 },
				[2] = { 20, 2, 0 },
				[4] = { 30, 0, 5 },
			}
			local expected = expectedPositions[keyTime]
			near(sample.position.x, expected[1], 1e-5, `position x at {keyTime}`)
			near(sample.position.y, expected[2], 1e-5, `position y at {keyTime}`)
			near(sample.position.z, expected[3], 1e-5, `position z at {keyTime}`)
		end
		near(rig:sample(0).target.x, 10, 1e-5, "first target x")
		near(rig:sample(0).fov, 50, 1e-5, "first fov")
		near(rig:sample(0.5).target.y, 1, 1e-5, "middle target y")
		near(rig:sample(0.5).fov, 60, 1e-5, "middle fov")
		near(rig:sample(99).position.x, 30, 1e-5, "clamped final x")
		near(rig:getDuration(), 4, 1e-6, "rig duration")
	end)

	test("advance records exact frame times identically for coarse and fine steps", function()
		local function newRecorder()
			return ReplayDirector.Recorder.new({
				rate = 10,
				capacityFrames = 20,
				entityIds = { "hero", "npc" },
			})
		end
		local function sample(time: number)
			return {
				hero = pose(time, 0),
				npc = pose(100 + time, 0),
			}
		end

		local coarse = newRecorder()
		assert(coarse:advance(1, sample) == 11, "coarse advance should include frame zero through frame ten")
		local fine = newRecorder()
		for _ = 1, 10 do
			fine:advance(0.1, sample)
		end

		local coarsePlayback = ReplayDirector.Playback.new(coarse:snapshot())
		local finePlayback = ReplayDirector.Playback.new(fine:snapshot())
		assert(coarse:getFrameCount() == 11, "coarse advance frame count")
		assert(fine:getFrameCount() == 11, "fine advance frame count")
		near(coarsePlayback:getDuration(), 1, 1e-6, "coarse duration")
		near(finePlayback:getDuration(), 1, 1e-6, "fine duration")
		for index = 0, 10 do
			local time = index / 10
			near(coarsePlayback:sample(time).hero.position.x, time, 1e-6, `coarse frame time {index}`)
			near(finePlayback:sample(time).hero.position.x, time, 1e-6, `fine frame time {index}`)
		end

		local bounded = ReplayDirector.Recorder.new({
			rate = 10,
			capacityFrames = 5,
			entityIds = { "hero", "npc" },
		})
		assert(bounded:advance(10, sample) == 5, "catchup should be bounded by ring capacity")
		local boundedPlayback = ReplayDirector.Playback.new(bounded:snapshot())
		near(boundedPlayback:getDuration(), 0.4, 1e-6, "bounded catchup duration")
		near(boundedPlayback:sample(0).hero.position.x, 9.6, 1e-6, "bounded catchup first retained time")
		near(boundedPlayback:sample(0.4).hero.position.x, 10, 1e-6, "bounded catchup final time")
	end)

	test("validates all entities before writing a ring slot", function()
		local recorder = ReplayDirector.Recorder.new({
			rate = 10,
			capacityFrames = 1,
			entityIds = { "hero", "npc" },
		})
		recorder:recordFrame({
			hero = pose(0, 0),
			npc = pose(100, 0),
		})
		local ok = pcall(function()
			recorder:recordFrame({
				hero = pose(1, 0),
			})
		end)
		assert(not ok, "missing entity should fail validation")
		local playback = ReplayDirector.Playback.new(recorder:snapshot())
		near(playback:sample(0).hero.position.x, 0, 1e-6, "previous ring slot should remain intact")
	end)

	test("emits and rearms a frame-zero event for a single-frame clip", function()
		local recorder = ReplayDirector.Recorder.new({
			rate = 10,
			capacityFrames = 2,
			entityIds = { "hero", "npc" },
		})
		recordFrames(recorder, 1)
		recorder:recordEvent("start", 0)
		local playback = ReplayDirector.Playback.new(recorder:snapshot())
		assert(playback:getDuration() == 0, "single-frame clip duration")

		local _, first = playback:update(1)
		assert(#first == 1 and first[1].tag == "start", "single-frame clip should emit its frame-zero event")
		local _, repeated = playback:update(1)
		assert(#repeated == 0, "single-frame event should not repeat without rewinding")
		playback:seek(0)
		local _, rewound = playback:update(1)
		assert(#rewound == 1 and rewound[1].tag == "start", "seeking back to frame zero should rearm the event")
	end)

	test("time-aware Catmull-Rom keeps tangents continuous across uneven keys", function()
		local function key(time: number, x: number)
			return {
				time = time,
				position = { x = x, y = 0, z = 0 },
				target = { x = 0, y = 0, z = 0 },
				fov = 50,
			}
		end
		local rig = ReplayDirector.CameraRig.new({
			key(0, 0),
			key(0.5, 1),
			key(2, 4),
			key(4, 2),
		})
		local shared = 0.5
		local epsilon = 1e-4
		local before = (rig:sample(shared).position.x - rig:sample(shared - epsilon).position.x) / epsilon
		local after = (rig:sample(shared + epsilon).position.x - rig:sample(shared).position.x) / epsilon
		near(before, after, 2e-2, "position tangent continuity")
	end)
end
