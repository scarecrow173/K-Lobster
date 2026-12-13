--!strict

local CaptureSequence = require("./CaptureSequence")

type Test = (name: string, body: () -> ()) -> ()

local function contains(text: string, needle: string): boolean
	return string.find(text, needle, 1, true) ~= nil
end

local function indexOf(log: { string }, value: string): number
	for index, entry in log do
		if entry == value then
			return index
		end
	end
	error(`missing log entry {value}`, 2)
end

local function assertBefore(log: { string }, left: string, right: string)
	assert(indexOf(log, left) < indexOf(log, right), `{left} should happen before {right}`)
end

local function near(actual: number, expected: number, label: string)
	assert(math.abs(actual - expected) < 1e-6, `{label}: expected {expected}, got {actual}`)
end

local function createHarness(options: any?)
	local settings = options or {}
	local harness = {
		log = {},
		frames = 0,
		cameraSamples = {},
		queueSize = settings.queueSize or 0,
		startCalls = 0,
		stopCalls = 0,
	}
	local scene = {
		sceneId = "test_scene",
		mode = settings.mode,
		playbackSpeed = settings.speed or 1,
		prerollSeconds = settings.prerollSeconds or 0,
		postrollSeconds = settings.postrollSeconds or 0,
		replaySource = "replay_one",
	}
	local keyStartTime = settings.keyStartTime or 0
	local keys = {
		{
			time = keyStartTime,
			position = { x = 0, y = 2, z = 0 },
			target = { x = 0, y = 2, z = -1 },
			fov = 50,
		},
		{
			time = keyStartTime + 1,
			position = { x = 1, y = 2, z = 0 },
			target = { x = 1, y = 2, z = -1 },
			fov = 50,
		},
	}

	local function note(value: string)
		table.insert(harness.log, value)
	end

	local playback = {
		time = 0,
		speed = 1,
		updates = 0,
		startEmitted = false,
		paused = settings.paused == true,
	}
	function playback:setSpeed(speed: number)
		self.speed = speed
		note(`speed:{speed}`)
	end
	function playback:seek(time: number)
		self.time = time
		self.startEmitted = false
		note(`seek:{time}`)
		return time, {}
	end
	function playback:resume()
		self.paused = false
		note("resume")
	end
	function playback:sample(time: number)
		return {
			hero = {
				position = { x = time, y = 0, z = 0 },
				rotation = { x = 0, y = 0, z = 0 },
			},
		}
	end
	function playback:update(dt: number)
		self.updates += 1
		if not self.paused then
			self.time = math.min(1, self.time + dt * self.speed)
		end
		note(`update:{dt}`)
		local events = {}
		if not self.startEmitted then
			self.startEmitted = true
			table.insert(events, { frame = 0, time = 0, tag = "start" })
		end
		return self:sample(self.time), events
	end

	local adapter = {}
	function adapter.hideHud()
		note("hideHud")
	end
	function adapter.restoreHud()
		note("restoreHud")
	end
	function adapter.hideCoreGui()
		note("hideCoreGui")
		if settings.failCoreGuiHide then
			error("core gui failure", 0)
		end
	end
	function adapter.restoreCoreGui()
		note("restoreCoreGui")
	end
	function adapter.attachCamera()
		note("attachCamera")
	end
	function adapter.restoreCamera()
		note("restoreCamera")
	end
	function adapter.applyCamera()
		note("camera")
	end
	function adapter.applyPivots()
		note("pivots")
	end

	local function cameraRigNew(receivedKeys: { any })
		assert(receivedKeys == keys, "scene keys should reach the camera rig unchanged")
		note("cameraRig")
		local rig = {}
		function rig:sample(time: number)
			table.insert(harness.cameraSamples, time)
			note(string.format("rig:%.3f", time))
			return {
				position = { x = time, y = 2, z = 0 },
				target = { x = time, y = 2, z = -1 },
				fov = 50,
			}
		end
		return rig
	end

	local function respond(starting: boolean)
		if starting then
			harness.startCalls += 1
			note("start")
			if settings.startError then
				error(settings.startError, 0)
			end
			if settings.startResponse ~= nil then
				return settings.startResponse
			end
			return { ok = true }
		end
		harness.stopCalls += 1
		note("stop")
		if settings.stopError then
			error(settings.stopError, 0)
		end
		if settings.stopResponse ~= nil then
			return settings.stopResponse
		end
		return {
			ok = true,
			outputPath = "captures/sandbox/test_scene.mp4",
			duration = 9.5,
			sizeBytes = 12345,
			dryRun = true,
		}
	end

	local function replayResolver(id: string)
		note(`resolve:{id}`)
		if settings.unknownReplay then
			return nil
		end
		return {
			playback = playback,
			bindings = { { id = "hero", instance = {} } },
			onEvents = function(events: { any })
				note(`events:{#events}`)
			end,
		}
	end

	local deps = {
		isStudio = function()
			return settings.studio ~= false
		end,
		validateScene = function()
			note("validate")
			return settings.issues or {}
		end,
		sceneDuration = function()
			note("duration")
			return settings.duration or 0.5
		end,
		sceneKeys = function()
			note("keys")
			return keys
		end,
		cameraRigNew = cameraRigNew,
		adapter = adapter,
		hideCursor = function()
			note("hideCursor")
			return function()
				note("restoreCursor")
			end
		end,
		hudRoots = { "playerGui" },
		getAssetQueueSize = function()
			note("assets")
			return harness.queueSize
		end,
		waitSeconds = function(seconds: number)
			note(string.format("wait:%.3f", seconds))
			return seconds
		end,
		waitFrame = function()
			harness.frames += 1
			note(`frame:{harness.frames}`)
			if settings.failOnFrame == harness.frames then
				error("render failure", 0)
			end
			return settings.dt or 0.25
		end,
		assetTimeoutSeconds = settings.assetTimeoutSeconds or 1,
		assetPollIntervalSeconds = settings.assetPollIntervalSeconds or 0.1,
	}

	harness.scene = scene
	harness.playback = playback
	harness.deps = deps
	harness.respond = respond
	harness.replayResolver = replayResolver
	return harness
end

return function(test: Test)
	test("orders validation setup start frames postroll stop and restoration deterministically", function()
		local harness = createHarness({
			duration = 0.5,
			postrollSeconds = 0.5,
			prerollSeconds = 0.1,
			dt = 0.25,
		})
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

		assert(result.ok == true, `capture should succeed: {tostring(result.error)}`)
		assert(result.outputPath == "captures/sandbox/test_scene.mp4", "the saved output path should be returned")
		assert(result.duration == 9.5, "the saved response duration should be returned")
		assert(result.sizeBytes == 12345, "the saved size should be returned")
		assert(result.dryRun == true, "the saved dry-run flag should be returned")

		local log = harness.log
		assertBefore(log, "validate", "hideHud")
		assertBefore(log, "hideHud", "hideCoreGui")
		assertBefore(log, "hideCoreGui", "hideCursor")
		assertBefore(log, "hideCursor", "attachCamera")
		assertBefore(log, "rig:0.000", "assets")
		assertBefore(log, "assets", "wait:0.100")
		assertBefore(log, "wait:0.100", "start")
		assertBefore(log, "start", "update:0")
		assert(
			indexOf(log, "update:0") > indexOf(log, "start"),
			"no replay frame may advance before start acknowledgment"
		)
		assertBefore(log, "frame:4", "stop")
		assertBefore(log, "stop", "restoreCamera")
		assertBefore(log, "restoreCamera", "restoreCursor")
		assertBefore(log, "restoreCursor", "restoreCoreGui")
		assertBefore(log, "restoreCoreGui", "restoreHud")

		assert(harness.frames == 4, "two active frames and two postroll frames should elapse")
		assert(harness.playback.updates == 3, "postroll must not advance the replay after the final pose")
		assert(#harness.cameraSamples == 3, "postroll must not resample the camera")
		near(harness.cameraSamples[1], 0, "initial camera time")
		near(harness.cameraSamples[2], 0.25, "first advanced camera time")
		near(harness.cameraSamples[3], 0.5, "final camera time")
	end)

	test("explicit cinematic mode keeps the clean hud core gui and cursor capture setup", function()
		local harness = createHarness({ duration = 0.5, dt = 0.25, mode = "cinematic" })
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

		assert(result.ok == true, `cinematic capture should succeed: {tostring(result.error)}`)
		assertBefore(harness.log, "hideHud", "hideCoreGui")
		assertBefore(harness.log, "hideCoreGui", "hideCursor")
		assertBefore(harness.log, "hideCursor", "attachCamera")
		assertBefore(harness.log, "restoreCamera", "restoreCursor")
		assertBefore(harness.log, "restoreCursor", "restoreCoreGui")
		assertBefore(harness.log, "restoreCoreGui", "restoreHud")
	end)

	test("debug mode preserves hud core gui and cursor while keeping the same camera timeline", function()
		local harness = createHarness({ duration = 0.5, dt = 0.25, mode = "debug" })
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

		assert(result.ok == true, `debug capture should succeed: {tostring(result.error)}`)
		for _, entry in harness.log do
			assert(entry ~= "hideHud", "debug mode must not hide the HUD")
			assert(entry ~= "restoreHud", "debug mode must not restore an untouched HUD")
			assert(entry ~= "hideCoreGui", "debug mode must not hide CoreGui")
			assert(entry ~= "restoreCoreGui", "debug mode must not restore untouched CoreGui")
			assert(entry ~= "hideCursor", "debug mode must not hide the cursor")
			assert(entry ~= "restoreCursor", "debug mode must not restore an untouched cursor")
		end
		assertBefore(harness.log, "attachCamera", "rig:0.000")
		assertBefore(harness.log, "stop", "restoreCamera")
		assert(harness.frames == 2, "debug mode should use the same active timeline")
		assert(#harness.cameraSamples == 3, "debug mode should keep the same camera samples")
		near(harness.cameraSamples[1], 0, "debug initial camera time")
		near(harness.cameraSamples[2], 0.25, "debug first advanced camera time")
		near(harness.cameraSamples[3], 0.5, "debug final camera time")
	end)

	test("uses the default pre-roll and post-roll when scene fields are omitted", function()
		local harness = createHarness({ duration = 0, dt = 0.25 })
		harness.scene.prerollSeconds = nil
		harness.scene.postrollSeconds = nil
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

		assert(result.ok == true, `default-roll capture should succeed: {tostring(result.error)}`)
		assertBefore(harness.log, "wait:0.200", "start")
		assert(harness.frames == 2, "the default half-second postroll should consume two quarter-second frames")
		assertBefore(harness.log, "frame:2", "stop")
	end)

	test("scales RenderStepped time by playbackSpeed", function()
		local harness = createHarness({
			duration = 1,
			speed = 2,
			dt = 0.25,
		})
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

		assert(result.ok == true, `capture should succeed: {tostring(result.error)}`)
		assert(harness.frames == 2, "double speed should finish a one-second timeline in two quarter-second frames")
		assert(harness.playback.speed == 2, "the resolved playback should receive the scene speed")
		near(harness.playback.time, 1, "playback timeline")
		assert(#harness.cameraSamples == 3, "camera should contain initial pose and two advanced poses")
		near(harness.cameraSamples[2], 0.5, "first scaled camera time")
		near(harness.cameraSamples[3], 1, "scaled final camera time")
	end)

	test("stops recording and restores camera hud core gui and cursor after a frame failure", function()
		local harness = createHarness({
			duration = 1,
			postrollSeconds = 0.5,
			failOnFrame = 2,
		})
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

		assert(result.ok == false, "a frame failure should fail the capture")
		assert(contains(result.error or "", "render failure"), "the original failure should be returned")
		assert(harness.startCalls == 1, "the failure happens after recording starts")
		assert(harness.stopCalls == 1, "a started recording should still be stopped")
		assertBefore(harness.log, "stop", "restoreCamera")
		assertBefore(harness.log, "restoreCamera", "restoreCursor")
		assertBefore(harness.log, "restoreCursor", "restoreCoreGui")
		assertBefore(harness.log, "restoreCoreGui", "restoreHud")
	end)

	test("clamps the final replay pose instead of overshooting the scene timeline", function()
		local harness = createHarness({ duration = 0.5, dt = 0.4 })
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

		assert(result.ok == true, `overshoot capture should succeed: {tostring(result.error)}`)
		assert(harness.frames == 2, "two coarse frames should cover the timeline")
		near(harness.playback.time, 0.5, "clamped playback time")
		near(harness.cameraSamples[#harness.cameraSamples], 0.5, "clamped final camera time")
	end)

	test("runs a camera-only scene without a replay resolver", function()
		local harness = createHarness({ duration = 0.5, dt = 0.25 })
		harness.scene.replaySource = nil
		local result = CaptureSequence.run(harness.scene, harness.respond, nil, harness.deps)

		assert(result.ok == true, `camera-only capture should succeed: {tostring(result.error)}`)
		assert(harness.startCalls == 1 and harness.stopCalls == 1, "camera-only capture should start and stop once")
		assert(harness.frames == 2, "camera-only capture should advance the scene timeline")
		assert(#harness.cameraSamples == 3, "camera-only capture should still sample initial and advanced camera poses")
	end)

	test("unknown replay sources fail before hud changes or recording start", function()
		local harness = createHarness({ unknownReplay = true })
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

		assert(result.ok == false, "unknown replay sources should fail")
		assert(contains(result.error or "", 'unknown replaySource "replay_one"'), "the unknown source should be named")
		assert(indexOf(harness.log, "resolve:replay_one") > 0, "the resolver should have been consulted")
		assert(harness.startCalls == 0, "recording must not start for an unknown replay source")
		for _, entry in harness.log do
			assert(entry ~= "hideHud", "hud must not be hidden for an unknown replay source")
			assert(entry ~= "attachCamera", "camera must not be captured for an unknown replay source")
		end
	end)

	test("rejects a concurrent run and releases the lock after completion", function()
		local harness = createHarness({ prerollSeconds = 0.1 })
		local nested: any = nil
		local waitSeconds = harness.deps.waitSeconds
		harness.deps.waitSeconds = function(seconds: number)
			if nested == nil then
				nested = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)
			end
			return waitSeconds(seconds)
		end

		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)
		assert(result.ok == true, `outer capture should succeed: {tostring(result.error)}`)
		assert(nested ~= nil and nested.ok == false, "the nested capture should be rejected")
		assert(contains(nested.error or "", "already running"), "the rejection should explain the active capture")

		local followupHarness = createHarness()
		local followup = CaptureSequence.run(
			followupHarness.scene,
			followupHarness.respond,
			followupHarness.replayResolver,
			followupHarness.deps
		)
		assert(followup.ok == true, `a later capture should run after cleanup: {tostring(followup.error)}`)
	end)

	test("restores partially hidden ui when clean hud setup fails", function()
		local harness = createHarness({ failCoreGuiHide = true })
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

		assert(result.ok == false, "a setup failure should fail the capture")
		assert(contains(result.error or "", "core gui failure"), "the setup failure should be returned")
		assert(harness.startCalls == 0, "recording must not start when setup fails")
		assertBefore(harness.log, "hideHud", "hideCoreGui")
		assertBefore(harness.log, "hideCoreGui", "restoreCoreGui")
		assertBefore(harness.log, "restoreCoreGui", "restoreHud")
	end)

	test("is a production no-op before validation resolution effects or network calls", function()
		local harness = createHarness({ studio = false })
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

		assert(result.ok == false, "production capture should not report success")
		assert(
			contains(result.error or "", "only available in Studio"),
			"production failure should explain the Studio guard"
		)
		assert(#harness.log == 0, "production must not validate, resolve, mutate UI, or wait")
		assert(harness.startCalls == 0 and harness.stopCalls == 0, "production must not call the recording endpoints")
	end)

	test("bounded asset waits fail before recording start and still clean up", function()
		local harness = createHarness({
			queueSize = 3,
			assetTimeoutSeconds = 0.2,
			assetPollIntervalSeconds = 0.1,
		})
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

		assert(result.ok == false, "an asset backlog should fail the capture")
		assert(contains(result.error or "", "asset wait timed out"), "the timeout should be returned")
		assert(harness.startCalls == 0, "recording must not start while assets are pending")
		assert(harness.stopCalls == 0, "an unstarted recording must not be stopped")
		assertBefore(harness.log, "restoreCamera", "restoreCursor")
		assertBefore(harness.log, "restoreCursor", "restoreCoreGui")
		assertBefore(harness.log, "restoreCoreGui", "restoreHud")
	end)
	test("malformed start responses fail before any frame advances", function()
		for _, badStart in { "not a table", {}, { ok = false }, { ok = false, error = "obs offline" } } do
			local harness = createHarness({ startResponse = badStart, duration = 0.5, dt = 0.25 })
			local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

			assert(result.ok == false, "a malformed start response should fail the capture")
			assert(contains(result.error or "", "record start failed"), "the start failure should be explained")
			assert(harness.frames == 0, "no frame may advance after a malformed start")
			assert(harness.playback.updates == 0, "the replay must not advance after a malformed start")
			assert(harness.stopCalls == 0, "an unstarted recording must not be stopped")
			for _, entry in harness.log do
				assert(not contains(entry, "frame:"), "no render frame may be consumed")
			end
		end

		local harness = createHarness({ startResponse = { ok = false, error = "obs offline" } })
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)
		assert(contains(result.error or "", "obs offline"), "the endpoint error text should be propagated")
	end)

	test("malformed stop responses must not succeed", function()
		for _, badStop in { "not a table", {}, { ok = false }, { ok = true }, { ok = true, outputPath = "" } } do
			local harness = createHarness({ stopResponse = badStop, duration = 0, dt = 0.25 })
			harness.scene.postrollSeconds = 0
			local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

			assert(result.ok == false, "a malformed stop must not report success")
			assert(contains(result.error or "", "record stop failed"), "the stop failure should be explained")
			assert(result.outputPath == nil, "a malformed stop must not produce an output path")
			assert(harness.startCalls == 1 and harness.stopCalls == 1, "start and stop should each be attempted once")
			assertBefore(harness.log, "stop", "restoreCamera")
		end
	end)

	test("successful stop fields are copied into the result", function()
		local harness = createHarness({ duration = 0, dt = 0.25 })
		harness.scene.postrollSeconds = 0
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

		assert(result.ok == true, `capture should succeed: {tostring(result.error)}`)
		assert(
			result.outputPath == "captures/sandbox/test_scene.mp4",
			"the output path should come from the stop response"
		)
	end)

	test("holds the initial camera pose until the first key time then samples the shifted spline", function()
		local harness = createHarness({
			duration = 1.5,
			dt = 0.25,
			keyStartTime = 0.5,
		})
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

		assert(result.ok == true, `shifted capture should succeed: {tostring(result.error)}`)
		local samples = harness.cameraSamples
		near(samples[1], 0, "initial pose sample")
		near(samples[2], 0, "pre-key frame holds the initial pose")
		near(samples[3], 0, "the first key time samples the spline origin")
		near(samples[4], 0.25, "post-key frames sample the shifted spline")
		near(samples[#samples], 1, "the final frame reaches the shifted spline end")
	end)

	test("resumes a paused replay source before recording starts", function()
		local harness = createHarness({ duration = 0.5, dt = 0.25, paused = true })
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

		assert(result.ok == true, `paused-source capture should succeed: {tostring(result.error)}`)
		assertBefore(harness.log, "resume", "start")
		assert(harness.playback.paused == false, "the source should be resumed")
		assert(harness.playback.time > 0, "a resumed source should advance during the capture")
	end)

	test("invalid scenes fail validation before resolution effects or network calls", function()
		local harness = createHarness({
			issues = { { code = "CAPTURE_02", reason = "cameraSpline has 1 keyframe(s)" } },
		})
		local result = CaptureSequence.run(harness.scene, harness.respond, harness.replayResolver, harness.deps)

		assert(result.ok == false, "an invalid scene should fail")
		assert(contains(result.error or "", "invalid capture scene"), "the failure should explain the invalid scene")
		assert(contains(result.error or "", "CAPTURE_02"), "the first diagnostic code should be included")
		assert(
			contains(result.error or "", "cameraSpline has 1 keyframe(s)"),
			"the first diagnostic reason should be included"
		)
		assert(harness.startCalls == 0 and harness.stopCalls == 0, "an invalid scene must not reach the endpoints")
		for _, entry in harness.log do
			assert(entry ~= "hideHud", "hud must not be hidden for an invalid scene")
			assert(not contains(entry, "resolve:"), "the replay resolver must not run for an invalid scene")
		end
	end)
end
