--!strict

export type CaptureResult = {
	ok: boolean,
	error: string?,
	outputPath: string?,
	duration: number?,
	sizeBytes: number?,
	dryRun: boolean?,
}

export type ValidationIssue = {
	code: string?,
	reason: string?,
	expect: string?,
	fix: string?,
}

type AdapterDeps = {
	hideHud: ({ any }) -> (),
	restoreHud: () -> (),
	hideCoreGui: () -> (),
	restoreCoreGui: () -> (),
	attachCamera: () -> (),
	restoreCamera: () -> (),
	applyCamera: (any) -> (),
	applyPivots: (any, any) -> (),
}

export type CaptureDeps = {
	isStudio: () -> boolean,
	validateScene: (any) -> { ValidationIssue },
	sceneDuration: (any) -> number,
	sceneKeys: (any) -> { any },
	cameraRigNew: ({ any }) -> any,
	adapter: AdapterDeps,
	hideCursor: () -> () -> (),
	hudRoots: { any }?,
	getAssetQueueSize: () -> number,
	waitSeconds: (number) -> number?,
	waitFrame: () -> number,
	assetTimeoutSeconds: number?,
	assetPollIntervalSeconds: number?,
}

local DEFAULT_PREROLL_SECONDS = 0.2
local DEFAULT_POSTROLL_SECONDS = 0.5
local DEFAULT_ASSET_TIMEOUT_SECONDS = 5
local DEFAULT_ASSET_POLL_SECONDS = 0.1

local captureActive = false

local CaptureSequence = {}

local function finite(value: any): boolean
	return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function fail(message: string)
	error({ captureError = message }, 0)
end

local function errorMessage(reason: unknown): string
	if type(reason) == "table" and (reason :: any).captureError ~= nil then
		return tostring((reason :: any).captureError)
	end
	return tostring(reason)
end

local function failure(message: string): CaptureResult
	return { ok = false, error = message }
end

local function validateFinite(value: any, name: string, minimum: number): number
	if not finite(value) or value < minimum then
		fail(`{name} must be a finite number >= {minimum}`)
	end
	return value
end

local function validateScene(scene: any, deps: CaptureDeps)
	local issues = deps.validateScene(scene)
	if #issues > 0 then
		local first = issues[1]
		local code = if type(first) == "table" and first.code ~= nil then `[{first.code}] ` else ""
		local reason = if type(first) == "table" and first.reason ~= nil
			then tostring(first.reason)
			else "invalid scene"
		fail(`invalid capture scene: {code}{reason}`)
	end
end

local function validatePlayback(playback: any, replaySource: string)
	if type(playback) ~= "table" then
		fail(`replaySource "{replaySource}" did not resolve to a playback`)
	end
	for _, method in { "sample", "update", "seek", "setSpeed", "resume" } do
		if type(playback[method]) ~= "function" then
			fail(`replaySource "{replaySource}" playback is missing {method}`)
		end
	end
end

local function resolveReplay(scene: any, replayResolver: ((string) -> any)?): any?
	local replaySource = scene.replaySource
	if replaySource == nil then
		return nil
	end
	if type(replaySource) ~= "string" or replaySource == "" or type(replayResolver) ~= "function" then
		fail(`unknown replaySource "{tostring(replaySource)}"`)
	end

	local ok, resolved = pcall(replayResolver, replaySource)
	if not ok then
		fail(`replaySource "{replaySource}" failed to resolve: {tostring(resolved)}`)
	end
	if type(resolved) ~= "table" then
		fail(`unknown replaySource "{replaySource}"`)
	end
	validatePlayback(resolved.playback, replaySource)
	if resolved.bindings ~= nil then
		if type(resolved.bindings) ~= "table" then
			fail(`replaySource "{replaySource}" bindings must be an array`)
		end
		for index, binding in resolved.bindings do
			if type(binding) ~= "table" or type(binding.id) ~= "string" or binding.instance == nil then
				fail(`replaySource "{replaySource}" bindings[{index}] must contain id and instance`)
			end
		end
	end
	if resolved.onEvents ~= nil and type(resolved.onEvents) ~= "function" then
		fail(`replaySource "{replaySource}" onEvents must be a function`)
	end
	return resolved
end

local function responseProblem(response: any): string?
	if type(response) ~= "table" then
		return "endpoint did not return a result table"
	end
	if response.ok ~= true then
		if type(response.error) == "string" and response.error ~= "" then
			return response.error
		end
		return "endpoint reported failure"
	end
	return nil
end

local function copySavedFields(result: CaptureResult, response: any)
	result.outputPath = response.outputPath
	if finite(response.duration) then
		result.duration = response.duration
	end
	if finite(response.sizeBytes) then
		result.sizeBytes = response.sizeBytes
	end
	if type(response.dryRun) == "boolean" then
		result.dryRun = response.dryRun
	end
end

function CaptureSequence.run(
	scene: any,
	respond: (boolean) -> any,
	replayResolver: ((string) -> any)?,
	deps: CaptureDeps
): CaptureResult
	if not deps.isStudio() then
		return failure("capture is only available in Studio")
	end
	if captureActive then
		return failure("capture is already running")
	end
	captureActive = true

	local recordingStarted = false
	local stopAttempted = false
	local cleanupSteps: { () -> () } = {}

	local function addCleanup(step: () -> ())
		table.insert(cleanupSteps, step)
	end

	local function cleanup()
		for index = #cleanupSteps, 1, -1 do
			pcall(cleanupSteps[index])
		end
	end

	local function stopRecording(): any?
		if not recordingStarted or stopAttempted then
			return nil
		end
		stopAttempted = true
		local ok, response = pcall(respond, false)
		if not ok then
			fail(`record stop request failed: {tostring(response)}`)
		end
		local problem = responseProblem(response)
		if problem ~= nil then
			fail(`record stop failed: {problem}`)
		end
		if type(response.outputPath) ~= "string" or response.outputPath == "" then
			fail("record stop failed: endpoint did not return a nonempty outputPath")
		end
		return response
	end

	local ok, outcome = xpcall(function()
		validateScene(scene, deps)

		local speed = scene.playbackSpeed or 1
		local prerollSeconds = scene.prerollSeconds or DEFAULT_PREROLL_SECONDS
		local postrollSeconds = scene.postrollSeconds or DEFAULT_POSTROLL_SECONDS
		local duration = deps.sceneDuration(scene)
		local cameraKeys = deps.sceneKeys(scene)
		local cameraRig = deps.cameraRigNew(cameraKeys)
		local cameraStartTime = cameraKeys[1].time
		local resolvedReplay = resolveReplay(scene, replayResolver)

		local function sampleCamera(timeline: number)
			if timeline < cameraStartTime then
				return cameraRig:sample(0)
			end
			return cameraRig:sample(timeline - cameraStartTime)
		end

		local adapter = deps.adapter
		local hudRoots = deps.hudRoots or {}
		if scene.mode ~= "debug" then
			addCleanup(function()
				adapter.restoreHud()
			end)
			adapter.hideHud(hudRoots)
			addCleanup(function()
				adapter.restoreCoreGui()
			end)
			adapter.hideCoreGui()
			local restoreCursor = deps.hideCursor()
			if type(restoreCursor) ~= "function" then
				fail("hideCursor must return a restore function")
			end
			addCleanup(restoreCursor)
		end
		addCleanup(function()
			adapter.restoreCamera()
		end)
		adapter.attachCamera()

		local playback = if resolvedReplay ~= nil then resolvedReplay.playback else nil
		if playback ~= nil then
			playback:setSpeed(speed)
			playback:seek(0, false)
			playback:resume()
			if resolvedReplay.bindings ~= nil then
				adapter.applyPivots(playback:sample(0), resolvedReplay.bindings)
			end
		end
		adapter.applyCamera(sampleCamera(0))

		local assetTimeout = deps.assetTimeoutSeconds or DEFAULT_ASSET_TIMEOUT_SECONDS
		local assetPoll = deps.assetPollIntervalSeconds or DEFAULT_ASSET_POLL_SECONDS
		validateFinite(assetTimeout, "assetTimeoutSeconds", 0)
		validateFinite(assetPoll, "assetPollIntervalSeconds", 1e-9)
		local assetElapsed = 0
		while deps.getAssetQueueSize() > 0 and assetElapsed < assetTimeout do
			local requested = math.min(assetPoll, assetTimeout - assetElapsed)
			local waited = deps.waitSeconds(requested)
			if not finite(waited) or (waited :: number) <= 0 then
				waited = requested
			end
			assetElapsed += waited :: number
		end
		if deps.getAssetQueueSize() > 0 then
			fail(`asset wait timed out after {assetTimeout} seconds`)
		end

		if prerollSeconds > 0 then
			deps.waitSeconds(prerollSeconds)
		end

		local startOk, startResponse = pcall(respond, true)
		if not startOk then
			fail(`record start request failed: {tostring(startResponse)}`)
		end
		local startProblem = responseProblem(startResponse)
		if startProblem ~= nil then
			fail(`record start failed: {startProblem}`)
		end
		recordingStarted = true

		if playback ~= nil then
			local poses, events = playback:update(0)
			if resolvedReplay.bindings ~= nil then
				adapter.applyPivots(poses, resolvedReplay.bindings)
			end
			if resolvedReplay.onEvents ~= nil and #events > 0 then
				resolvedReplay.onEvents(events)
			end
		end

		local timeline = 0
		while timeline < duration do
			local dt = deps.waitFrame()
			if not finite(dt) or dt < 0 then
				fail("RenderStepped delta must be a nonnegative finite number")
			end
			local frameAdvance = dt * speed
			local nextTimeline = math.min(duration, timeline + frameAdvance)
			local playbackDt = dt
			if frameAdvance > 0 then
				playbackDt = dt * ((nextTimeline - timeline) / frameAdvance)
			end
			timeline = nextTimeline

			if playback ~= nil then
				local poses, events = playback:update(playbackDt)
				if resolvedReplay.bindings ~= nil then
					adapter.applyPivots(poses, resolvedReplay.bindings)
				end
				if resolvedReplay.onEvents ~= nil and #events > 0 then
					resolvedReplay.onEvents(events)
				end
			end
			adapter.applyCamera(sampleCamera(timeline))
		end

		local postrollRemaining = postrollSeconds
		while postrollRemaining > 0 do
			local dt = deps.waitFrame()
			if not finite(dt) or dt < 0 then
				fail("RenderStepped delta must be a nonnegative finite number")
			end
			postrollRemaining -= dt
		end

		local stopResponse = stopRecording()
		local result: CaptureResult = {
			ok = true,
		}
		copySavedFields(result, stopResponse)
		return result
	end, function(reason)
		return reason
	end)

	if not ok then
		pcall(function()
			stopRecording()
		end)
	end
	cleanup()
	captureActive = false

	if ok then
		return outcome
	end
	return failure(errorMessage(outcome))
end

return table.freeze(CaptureSequence)
