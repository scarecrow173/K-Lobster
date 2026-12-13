--!strict

local serde = require("@lune/serde")

local CaptureSessionService = require("./CaptureSessionService")

type Test = (name: string, body: () -> ()) -> ()

local GAME_ID = "other-project"

local function decode(encoded: string): any
	return serde.decode("json", encoded)
end

local function createHarness(port: number?)
	local scene = {
		sceneId = "pv_cut01",
		sceneName = "PV Scene",
		playbackSpeed = 1,
		prerollSeconds = 0,
		postrollSeconds = 0,
	}
	local requests = {}
	local timers = {}
	local nextRequestId = 0
	local hook: ((any) -> ())? = nil
	local startResponse: any = { ok = true, dryRun = true }
	local startRawBody: string? = nil
	local startStatusCode = 200
	local stopResponse: any = {
		ok = true,
		outputPath = "captures/sandbox/pv_cut01.mp4",
		sizeBytes = 1234,
		duration = 4,
		dryRun = true,
	}

	local config
	local service
	config = {
		encodeJson = function(value)
			return serde.encode("json", value)
		end,
		decodeJson = function(encoded)
			return serde.decode("json", encoded)
		end,
		requestAsync = function(request)
			table.insert(requests, request)
			if hook then
				hook(request)
			end
			local isStart = request.Url:find("/record/start", 1, true) ~= nil
			return {
				Success = true,
				StatusCode = if isStart then startStatusCode else 200,
				StatusMessage = "OK",
				Body = if isStart and startRawBody ~= nil
					then startRawBody
					else serde.encode("json", if isStart then startResponse else stopResponse),
			}
		end,
		generateRequestId = function()
			nextRequestId += 1
			return `request-{nextRequestId}`
		end,
		loadScene = function(sceneId)
			if sceneId == "pv_cut01" then
				return scene, nil
			end
			return nil, `unknown capture scene: {sceneId}`
		end,
		durationOf = function()
			return 4
		end,
		schedule = function(delaySeconds, callback)
			local timer = { delaySeconds = delaySeconds, callback = callback, cancelled = false }
			table.insert(timers, timer)
			return timer
		end,
		cancel = function(timer)
			timer.cancelled = true
		end,
		gameId = GAME_ID,
		port = port,
	}
	service = CaptureSessionService.new(config)

	return {
		service = service,
		scene = scene,
		requests = requests,
		timers = timers,
		setHook = function(callback)
			hook = callback
		end,
		setStartResponse = function(response)
			startResponse = response
		end,
		setStartRawBody = function(body)
			startRawBody = body
		end,
		setStartStatusCode = function(statusCode)
			startStatusCode = statusCode
		end,
		setStopResponse = function(response)
			stopResponse = response
		end,
		decodeBody = function(request)
			return serde.decode("json", request.Body)
		end,
	}
end

return function(test: Test)
	test("start and stop use the configured game id, default loopback bridge and one requestId", function()
		local harness = createHarness()
		local player = { name = "owner" }

		local started = decode(harness.service.handle(player, true, "pv_cut01"))
		assert(started.ok == true, "start should succeed")
		assert(#harness.requests == 1, "start should send one bridge request")
		assert(
			harness.requests[1].Url == "http://127.0.0.1:18765/record/start",
			"start URL must use the default loopback bridge"
		)
		assert(type(harness.requests[1].Timeout) == "number", "start must set a RequestAsync timeout")
		assert(harness.requests[1].Timeout > 0, "start timeout must be positive")

		local startBody = harness.decodeBody(harness.requests[1])
		assert(startBody.game == GAME_ID, "start body must use the configured game id")
		assert(startBody.sceneId == "pv_cut01", "start body must include sceneId")
		assert(startBody.sceneName == "PV Scene", "start body must include sceneName")
		assert(startBody.mode == "cinematic", "start body must default missing scene mode to cinematic")
		assert(startBody.requestId == "request-1", "start body must include requestId")

		local stopped = decode(harness.service.handle(player, false, "pv_cut01"))
		assert(stopped.ok == true, "stop should succeed")
		assert(stopped.outputPath == "captures/sandbox/pv_cut01.mp4", "stop must preserve outputPath")
		assert(stopped.sizeBytes == 1234, "stop must preserve sizeBytes")
		assert(stopped.duration == 4, "stop must preserve duration")
		assert(stopped.dryRun == true, "stop must preserve dryRun")
		assert(#harness.requests == 2, "stop should send one bridge request")
		assert(
			harness.requests[2].Url == "http://127.0.0.1:18765/record/stop",
			"stop URL must use the default loopback bridge"
		)

		local stopBody = harness.decodeBody(harness.requests[2])
		assert(stopBody.game == GAME_ID, "stop body must use the configured game id")
		assert(stopBody.sceneId == "pv_cut01", "stop body must include sceneId")
		assert(stopBody.sceneName == "PV Scene", "stop body must include sceneName")
		assert(stopBody.requestId == startBody.requestId, "stop must reuse the start requestId")
		assert(harness.timers[1].cancelled == true, "successful stop must cancel the cleanup timer")
	end)

	test("start mode comes from the whitelisted scene rather than client input", function()
		local harness = createHarness()
		harness.scene.mode = "debug"
		local handleAny: any = harness.service.handle

		local started = decode(handleAny({ name = "owner" }, true, "pv_cut01", "cinematic"))
		assert(started.ok == true, "scene-backed start should succeed")
		local startBody = harness.decodeBody(harness.requests[1])
		assert(startBody.mode == "debug", "start body must use the scene mode instead of the client-supplied mode")
	end)

	test("game id comes from server config rather than client input", function()
		local harness = createHarness()
		local handleAny: any = harness.service.handle

		local started = decode(handleAny({ name = "owner" }, true, "pv_cut01", "client-override"))
		assert(started.ok == true, "configured start should succeed")
		local startBody = harness.decodeBody(harness.requests[1])
		assert(startBody.game == GAME_ID, "start body must ignore any client-supplied game id")
	end)

	test("game id is required", function()
		local harness = createHarness()
		local configAny: any = {
			encodeJson = function(value)
				return serde.encode("json", value)
			end,
			decodeJson = function(encoded)
				return serde.decode("json", encoded)
			end,
			requestAsync = function()
				return { StatusCode = 200, StatusMessage = "OK", Body = "{}" }
			end,
			generateRequestId = function()
				return "request"
			end,
			loadScene = function()
				return harness.scene, nil
			end,
			durationOf = function()
				return 4
			end,
			schedule = function()
				return {}
			end,
			cancel = function() end,
		}

		local missingOk = pcall(CaptureSessionService.new, configAny)
		assert(missingOk == false, "a missing game id must be rejected")
		configAny.gameId = " "
		local blankOk = pcall(CaptureSessionService.new, configAny)
		assert(blankOk == false, "a blank game id must be rejected")
	end)

	test("unknown scenes fail before any HTTP request", function()
		local harness = createHarness()
		local result = decode(harness.service.handle({}, true, "evil_url"))

		assert(result.ok == false, "unknown scenes must fail")
		assert(result.error:match("unknown capture scene") ~= nil, "unknown scenes must explain the failure")
		assert(#harness.requests == 0, "unknown scenes must not reach HTTP")
	end)

	test("only the owning player can stop the active scene", function()
		local harness = createHarness()
		local owner = { name = "owner" }
		local other = { name = "other" }
		decode(harness.service.handle(owner, true, "pv_cut01"))

		local wrongOwner = decode(harness.service.handle(other, false, "pv_cut01"))
		assert(wrongOwner.ok == false, "another player must not stop the session")
		local wrongScene = decode(harness.service.handle(owner, false, "other_scene"))
		assert(wrongScene.ok == false, "another scene id must not stop the session")
		assert(#harness.requests == 1, "unauthorized stops must not reach HTTP")

		local stopped = decode(harness.service.handle(owner, false, "pv_cut01"))
		assert(stopped.ok == true, "the owning player and scene can stop")
		assert(#harness.requests == 2, "only the authorized stop reaches HTTP")
	end)

	test("the active session is reserved before the start request can yield", function()
		local harness = createHarness()
		local player = { name = "owner" }
		local reentrant
		harness.setHook(function(request)
			if request.Url:find("/record/start", 1, true) and reentrant == nil then
				reentrant = decode(harness.service.handle(player, true, "pv_cut01"))
			end
		end)

		local started = decode(harness.service.handle(player, true, "pv_cut01"))
		assert(started.ok == true, "the original start should succeed")
		assert(reentrant ~= nil, "the test must exercise reentrant entry")
		assert(reentrant.ok == false, "a concurrent start must be rejected")
		assert(reentrant.error:match("already active") ~= nil, "the concurrent start must hit the active-session guard")
	end)

	test("a failed start releases the session so a later start can proceed", function()
		local harness = createHarness()
		local player = { name = "owner" }
		harness.setStartResponse({ ok = false, error = "obs busy" })
		harness.setStartStatusCode(409)

		local failed = decode(harness.service.handle(player, true, "pv_cut01"))
		assert(failed.ok == false, "bridge failure must be returned")
		assert(failed.error == "obs busy", "bridge failure must preserve the error")
		assert(#harness.requests == 1, "an explicit rejection must not trigger a cleanup stop")

		harness.setStartResponse({ ok = true, dryRun = true })
		harness.setStartStatusCode(200)
		local retry = decode(harness.service.handle(player, true, "pv_cut01"))
		assert(retry.ok == true, "a later start should be accepted after failed start cleanup")
		assert(#harness.requests == 2, "both starts should be independent bridge requests")
	end)

	test("owner disconnect stops only that owned recording with the same requestId", function()
		local harness = createHarness()
		local owner = { name = "owner" }
		decode(harness.service.handle(owner, true, "pv_cut01"))
		local startBody = harness.decodeBody(harness.requests[1])

		harness.service.playerRemoving(owner)
		assert(#harness.requests == 2, "disconnect should issue one cleanup stop")
		assert(harness.requests[2].Url == "http://127.0.0.1:18765/record/stop", "disconnect cleanup must call stop")
		local stopBody = harness.decodeBody(harness.requests[2])
		assert(stopBody.requestId == startBody.requestId, "disconnect cleanup must reuse the owned requestId")
		assert(stopBody.sceneId == "pv_cut01", "disconnect cleanup must keep the owned scene id")

		local restarted = decode(harness.service.handle({ name = "next" }, true, "pv_cut01"))
		assert(restarted.ok == true, "disconnect cleanup must release the active session")
	end)

	test("cleanup timeout scales unscaled scene duration and stops the owned session", function()
		local harness = createHarness()
		harness.scene.playbackSpeed = 0.5
		harness.scene.prerollSeconds = 0.2
		harness.scene.postrollSeconds = 0.3
		local player = { name = "owner" }
		decode(harness.service.handle(player, true, "pv_cut01"))

		assert(#harness.timers == 1, "a successful start must arm one cleanup timer")
		assert(
			math.abs(harness.timers[1].delaySeconds - 13.5) < 0.0001,
			"cleanup must use scaled scene length plus rolls and margin"
		)
		local startBody = harness.decodeBody(harness.requests[1])

		harness.timers[1].callback()
		assert(#harness.requests == 2, "timeout must issue a cleanup stop")
		assert(
			harness.requests[2].Url == "http://127.0.0.1:18765/record/stop",
			"timeout must call the loopback stop endpoint"
		)
		local stopBody = harness.decodeBody(harness.requests[2])
		assert(stopBody.requestId == startBody.requestId, "timeout cleanup must reuse the owned requestId")
	end)

	test("malformed start best-effort stops with the same server requestId", function()
		local harness = createHarness()
		local player = { name = "owner" }
		harness.setStartRawBody("{")

		local started = decode(harness.service.handle(player, true, "pv_cut01"))
		assert(started.ok == false, "malformed start JSON must fail")
		assert(started.error:match("malformed JSON") ~= nil, "malformed start JSON must explain the protocol failure")
		assert(#harness.requests == 2, "ambiguous malformed start must issue one best-effort stop")
		assert(
			harness.requests[2].Url == "http://127.0.0.1:18765/record/stop",
			"malformed start cleanup must call stop"
		)

		local startBody = harness.decodeBody(harness.requests[1])
		local stopBody = harness.decodeBody(harness.requests[2])
		assert(stopBody.requestId == startBody.requestId, "malformed start cleanup must reuse the server requestId")
		assert(stopBody.sceneId == startBody.sceneId, "malformed start cleanup must reuse the same scene id")
	end)

	test("start without ok true is malformed and cleaned up", function()
		local harness = createHarness()
		harness.setStartResponse({})

		local started = decode(harness.service.handle({}, true, "pv_cut01"))
		assert(started.ok == false, "start without ok true must fail")
		assert(#harness.requests == 2, "start without ok true is ambiguous and must be cleaned up")
		assert(harness.requests[2].Url == "http://127.0.0.1:18765/record/stop", "missing ok start must be stopped")
	end)

	test("only HTTP 200 can succeed even when the body says ok", function()
		local harness = createHarness()
		harness.setStartStatusCode(201)

		local started = decode(harness.service.handle({}, true, "pv_cut01"))
		assert(started.ok == false, "non-200 start must not succeed")
		assert(#harness.requests == 2, "non-200 start with ok true is ambiguous and must be cleaned up")
		assert(
			harness.requests[2].Url == "http://127.0.0.1:18765/record/stop",
			"ambiguous non-200 start must be stopped"
		)
	end)

	test("http disabled start failure names the Studio enablement action", function()
		local harness = createHarness()
		local blocked = false
		harness.setHook(function(request)
			if not blocked and request.Url:find("/record/start", 1, true) ~= nil then
				blocked = true
				error("HttpService.HttpEnabled is false", 0)
			end
		end)

		local started = decode(harness.service.handle({ name = "owner" }, true, "pv_cut01"))
		assert(started.ok == false, "HTTP-disabled start must fail")
		assert(blocked == true, "the test must exercise a disabled HTTP request")
		assert(
			started.error:find("HttpService.HttpEnabled is false", 1, true) ~= nil,
			"the original HTTP-disabled failure should be preserved"
		)
		assert(
			started.error:find("File > Experience Settings > Security > Allow HTTP Requests", 1, true) ~= nil,
			"the failure should explain how to enable HTTP requests in Studio"
		)
		assert(
			started.error:find("HttpService.HttpEnabled = true", 1, true) ~= nil,
			"the failure should include the unpublished local test action"
		)
		assert(
			started.error:find("tree.HttpService.$properties.HttpEnabled = true", 1, true) ~= nil,
			"the failure should point at the project setting"
		)
	end)

	test("timed out start best-effort stops with the same server requestId", function()
		local harness = createHarness()
		local player = { name = "owner" }
		local timedOut = false
		harness.setHook(function(request)
			if not timedOut and request.Url:find("/record/start", 1, true) ~= nil then
				timedOut = true
				error("timeout")
			end
		end)

		local started = decode(harness.service.handle(player, true, "pv_cut01"))
		assert(started.ok == false, "timed out start must fail")
		assert(timedOut == true, "the test must exercise a start request error")
		assert(#harness.requests == 2, "ambiguous timed out start must issue one best-effort stop")

		local startBody = harness.decodeBody(harness.requests[1])
		local stopBody = harness.decodeBody(harness.requests[2])
		assert(stopBody.requestId == startBody.requestId, "timed out start cleanup must reuse the server requestId")
	end)

	test("successful stop without outputPath is not a success", function()
		local harness = createHarness()
		local player = { name = "owner" }
		decode(harness.service.handle(player, true, "pv_cut01"))
		harness.setStopResponse({ ok = true })

		local stopped = decode(harness.service.handle(player, false, "pv_cut01"))
		assert(stopped.ok == false, "stop without outputPath must fail")
		assert(stopped.error:match("outputPath") ~= nil, "stop without outputPath must explain the contract failure")
	end)

	test("scene data must match the requested module id before HTTP", function()
		local harness = createHarness()
		harness.scene.sceneId = "other_scene"

		local result = decode(harness.service.handle({}, true, "pv_cut01"))
		assert(result.ok == false, "mismatched scene data must fail")
		assert(result.error:match("does not match") ~= nil, "mismatched scene data must explain the failure")
		assert(#harness.requests == 0, "mismatched scene data must not reach HTTP")
	end)

	test("configured bridge port remains on fixed loopback", function()
		local harness = createHarness(19065)
		decode(harness.service.handle({}, true, "pv_cut01"))
		assert(
			harness.requests[1].Url == "http://127.0.0.1:19065/record/start",
			"configured port must use fixed loopback"
		)
	end)

	test("shutdown stops the active recording with the same server requestId", function()
		local harness = createHarness()
		local owner = { name = "owner" }
		decode(harness.service.handle(owner, true, "pv_cut01"))
		local startBody = harness.decodeBody(harness.requests[1])

		harness.service.shutdown()
		assert(#harness.requests == 2, "shutdown should issue one cleanup stop")
		local stopBody = harness.decodeBody(harness.requests[2])
		assert(stopBody.requestId == startBody.requestId, "shutdown cleanup must reuse the server requestId")
	end)
end
