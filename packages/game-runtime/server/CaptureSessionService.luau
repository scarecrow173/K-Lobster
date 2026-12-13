--!strict

export type HttpRequest = {
	Url: string,
	Method: string,
	Headers: { [string]: string },
	Body: string,
	Timeout: number?,
}

export type HttpResponse = {
	StatusCode: number?,
	StatusMessage: string?,
	Body: string?,
}

export type Config = {
	encodeJson: (value: any) -> string,
	decodeJson: (encoded: string) -> any,
	requestAsync: (request: HttpRequest) -> HttpResponse,
	generateRequestId: () -> string,
	loadScene: (sceneId: string) -> (any?, string?),
	durationOf: (scene: any) -> number,
	schedule: (delaySeconds: number, callback: () -> ()) -> any,
	cancel: (handle: any) -> (),
	gameId: string,
	port: number?,
}

local DEFAULT_BRIDGE_PORT = 18765
local REQUEST_TIMEOUT_SECONDS = 10
local CLEANUP_MARGIN_SECONDS = 5
local STOP_RETRY_SECONDS = 5
local MAX_SCENE_ID_LENGTH = 128

local CaptureSessionService = {}

local function finite(value: any): boolean
	return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function nonempty(value: any): boolean
	return type(value) == "string" and value:match("%S") ~= nil
end

local function failure(message: string): { [string]: any }
	return { ok = false, error = message }
end

local function requestFailureMessage(reason: unknown): string
	local detail = tostring(reason)
	local lower = string.lower(detail)
	local httpDisabled = lower:find("httpenabled", 1, true) ~= nil
		or (
			lower:find("http", 1, true) ~= nil
			and (lower:find("disabled", 1, true) ~= nil or lower:find("not enabled", 1, true) ~= nil)
		)
	if httpDisabled then
		return `capture bridge request failed: {detail}. Enable HTTP requests in Studio (File > Experience Settings > Security > Allow HTTP Requests). For an unpublished local test, set HttpService.HttpEnabled = true from the Studio command bar. Keep tree.HttpService.$properties.HttpEnabled = true in default.project.json.`
	end
	return `capture bridge request failed: {detail}`
end

local function post(config: Config, port: number, path: string, body: { [string]: any }): ({ [string]: any }, boolean)
	local request: HttpRequest = {
		Url = `http://127.0.0.1:{port}{path}`,
		Method = "POST",
		Headers = { ["Content-Type"] = "application/json" },
		Body = config.encodeJson(body),
		Timeout = REQUEST_TIMEOUT_SECONDS,
	}

	local requestOk, response = pcall(config.requestAsync, request)
	if not requestOk then
		return failure(requestFailureMessage(response)), true
	end
	if type(response) ~= "table" then
		return failure("capture bridge returned an invalid response"), true
	end

	local encoded = response.Body
	if type(encoded) ~= "string" then
		return failure("capture bridge returned malformed JSON"), true
	end
	local decodeOk, decoded = pcall(config.decodeJson, encoded)
	if not decodeOk or type(decoded) ~= "table" then
		return failure("capture bridge returned malformed JSON"), true
	end

	local result: { [string]: any } = { ok = decoded.ok == true }
	for _, key in { "error", "outputPath" } do
		if type(decoded[key]) == "string" then
			result[key] = decoded[key]
		end
	end
	for _, key in { "sizeBytes", "duration" } do
		if finite(decoded[key]) then
			result[key] = decoded[key]
		end
	end
	if type(decoded.dryRun) == "boolean" then
		result.dryRun = decoded.dryRun
	end

	if response.StatusCode ~= 200 or decoded.ok ~= true then
		result.ok = false
		if result.error == nil then
			local fallback = "capture bridge did not confirm success"
			if response.StatusCode ~= 200 then
				fallback = if nonempty(response.StatusMessage)
					then response.StatusMessage
					else `capture bridge HTTP {tostring(response.StatusCode)}`
			end
			result.error = fallback
		end
		return result, decoded.ok ~= false
	end
	return result, false
end

local function watchdogDelay(config: Config, scene: any): (number?, string?)
	local duration = config.durationOf(scene)
	if not finite(duration) or duration <= 0 then
		return nil, "capture scene duration is invalid"
	end

	local playbackSpeed = scene.playbackSpeed or 1
	local preroll = scene.prerollSeconds or 0.2
	local postroll = scene.postrollSeconds or 0.5
	if not finite(playbackSpeed) or playbackSpeed <= 0 then
		return nil, "capture scene playbackSpeed must be positive"
	end
	if not finite(preroll) or preroll < 0 or not finite(postroll) or postroll < 0 then
		return nil, "capture scene prerollSeconds and postrollSeconds must be nonnegative"
	end

	return duration / playbackSpeed + preroll + postroll + CLEANUP_MARGIN_SECONDS, nil
end

function CaptureSessionService.new(config: Config)
	assert(nonempty(config.gameId), "CaptureSessionService.new requires a nonempty gameId")

	local gameId = config.gameId
	local port = config.port or DEFAULT_BRIDGE_PORT
	local active: any = nil
	local closing = false

	local function requestBody(session: any): { [string]: any }
		local body: { [string]: any } = {
			game = gameId,
			sceneId = session.sceneId,
			requestId = session.requestId,
		}
		if nonempty(session.sceneName) then
			body.sceneName = session.sceneName
		end
		return body
	end

	local function requestStop(session: any): { [string]: any }
		local result = post(config, port, "/record/stop", requestBody(session))
		if result.ok == true and not nonempty(result.outputPath) then
			return failure("capture bridge stop did not return a valid outputPath")
		end
		return result
	end

	local function cleanupActive(session: any)
		if session.state ~= "active" then
			return
		end
		session.state = "cleaning"
		requestStop(session)
		active = nil
	end

	local function armWatchdog(session: any, delaySeconds: number)
		session.timer = config.schedule(delaySeconds, function()
			if active == session then
				cleanupActive(session)
			end
		end)
	end

	local function startCapture(player: any, sceneId: string): { [string]: any }
		if closing or active ~= nil then
			return failure("a capture session is already active")
		end

		local scene, loadError = config.loadScene(sceneId)
		if type(scene) ~= "table" then
			return failure(if type(loadError) == "string" then loadError else `unknown capture scene: {sceneId}`)
		end
		if scene.sceneId ~= sceneId then
			return failure(`capture scene data does not match sceneId: {sceneId}`)
		end

		local delaySeconds, delayError = watchdogDelay(config, scene)
		if delaySeconds == nil then
			return failure(delayError or "capture scene duration is invalid")
		end

		local session = {
			owner = player,
			sceneId = sceneId,
			sceneName = scene.sceneName,
			mode = scene.mode or "cinematic",
			requestId = config.generateRequestId(),
			state = "starting",
			abandoned = false,
			timer = nil,
		}
		active = session

		local startBody = requestBody(session)
		startBody.mode = session.mode
		local result, ambiguous = post(config, port, "/record/start", startBody)
		if ambiguous or ((session.abandoned or closing) and result.ok == true) then
			requestStop(session)
		end

		if session.abandoned or closing then
			active = nil
			return failure("capture session ended before recording started")
		end
		if result.ok ~= true then
			active = nil
			return result
		end

		session.state = "active"
		armWatchdog(session, delaySeconds)
		return result
	end

	local function stopCapture(player: any, sceneId: string): { [string]: any }
		local session = active
		if session == nil or session.owner ~= player or session.sceneId ~= sceneId then
			return failure("no matching active capture session")
		end
		if session.state ~= "active" then
			return failure("capture session is not ready to stop")
		end

		session.state = "stopping"
		if session.timer ~= nil then
			pcall(config.cancel, session.timer)
			session.timer = nil
		end
		local result = requestStop(session)
		if result.ok == true then
			active = nil
			session.state = "stopped"
			return result
		end

		session.state = "active"
		armWatchdog(session, STOP_RETRY_SECONDS)
		return result
	end

	local function handle(player: any, starting: any, sceneId: any): string
		local result
		if type(starting) ~= "boolean" then
			result = failure("capture starting flag must be a boolean")
		elseif type(sceneId) ~= "string" or sceneId:match("%S") == nil or #sceneId > MAX_SCENE_ID_LENGTH then
			result = failure("capture sceneId is invalid")
		elseif starting then
			result = startCapture(player, sceneId)
		else
			result = stopCapture(player, sceneId)
		end
		return config.encodeJson(result)
	end

	local function playerRemoving(player: any)
		local session = active
		if session == nil or session.owner ~= player then
			return
		end
		session.abandoned = true
		cleanupActive(session)
	end

	local function shutdown()
		closing = true
		if active ~= nil then
			cleanupActive(active)
		end
	end

	return table.freeze({
		handle = handle,
		playerRemoving = playerRemoving,
		shutdown = shutdown,
	})
end

return table.freeze(CaptureSessionService)
