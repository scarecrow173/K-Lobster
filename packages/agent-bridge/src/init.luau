--!strict

export type JsonEncoder = (value: any) -> string
export type Scheduler = (delaySeconds: number, callback: () -> ()) -> any
export type Canceler = (handle: any) -> ()
export type CaptureSceneHandler = (sceneId: string) -> any

export type Config = {
	isStudio: () -> boolean,
	bus: any?,
	encodeJson: JsonEncoder?,
	now: (() -> number)?,
	schedule: Scheduler?,
	cancel: Canceler?,
	captureScene: CaptureSceneHandler?,
}

local DEFAULT_MAX_DEPTH = 6
local DEFAULT_MAX_ENTRIES = 128

local AgentBridge = {}

local function finite(value: any): boolean
	return type(value) == "number" and value == value and math.abs(value) < math.huge
end

local function clampAxis(value: number): number
	return math.clamp(value, -1, 1)
end

local function sanitize(value: any, depth: number, seen: { [any]: boolean }): any
	local valueType = type(value)
	if valueType == "nil" or valueType == "boolean" or valueType == "string" then
		return value
	end
	if valueType == "number" then
		if finite(value) then
			return value
		end
		return tostring(value)
	end
	if valueType ~= "table" then
		return tostring(value)
	end
	if seen[value] then
		return "[cycle]"
	end
	if depth >= DEFAULT_MAX_DEPTH then
		return "[truncated]"
	end

	seen[value] = true
	local copy: { [any]: any } = {}
	local count = 0
	for key, item in value do
		count += 1
		if count > DEFAULT_MAX_ENTRIES then
			copy.__truncated = true
			break
		end
		local outputKey = key
		if type(key) ~= "string" and type(key) ~= "number" then
			outputKey = tostring(key)
		end
		copy[outputKey] = sanitize(item, depth + 1, seen)
	end
	seen[value] = nil
	return copy
end

local function neutralAxis(): { x: number, y: number }
	return { x = 0, y = 0 }
end

function AgentBridge.new(config: Config)
	assert(type(config) == "table", "AgentBridge.new requires a config table")
	assert(type(config.isStudio) == "function", "AgentBridge.new requires isStudio")

	local providers: { [string]: () -> any } = {}
	local destroyed = false
	local moveTimer: any = nil
	local moveGeneration = 0

	local function enabled(): boolean
		return not destroyed and config.isStudio() == true
	end

	local function cancelMoveTimer()
		moveGeneration += 1
		if moveTimer ~= nil then
			if config.cancel then
				pcall(config.cancel, moveTimer)
			end
			moveTimer = nil
		end
	end

	local function registerProvider(name: string, provider: () -> any): () -> ()
		assert(type(name) == "string" and name:match("%S") ~= nil, "provider name must be a nonempty string")
		assert(type(provider) == "function", "provider must be a function")
		if not enabled() then
			return function() end
		end
		providers[name] = provider
		local active = true
		return function()
			if active and providers[name] == provider then
				providers[name] = nil
			end
			active = false
		end
	end

	local function observe(): { [string]: any }
		local result: { [string]: any } = {
			version = 1,
			studio = enabled(),
			timestamp = if config.now then config.now() else os.clock(),
			states = {},
		}
		if not enabled() then
			return result
		end
		local states = result.states
		for name, provider in providers do
			local ok, value = pcall(provider)
			if ok then
				states[name] = sanitize(value, 0, {})
			else
				states[name] = { error = tostring(value) }
			end
		end
		return result
	end

	local function observeJSON(): string
		if not enabled() or type(config.encodeJson) ~= "function" then
			return "{}"
		end
		local ok, encoded = pcall(config.encodeJson, observe())
		if ok and type(encoded) == "string" then
			return encoded
		end
		return "{}"
	end

	local function dispatchWithTimerOrigin(name: string, value: any, fromMoveTimer: boolean): boolean
		if not enabled() or type(name) ~= "string" or name:match("%S") == nil then
			return false
		end
		local bus = config.bus
		if type(bus) ~= "table" or type(bus.dispatch) ~= "function" then
			return false
		end
		local ok, accepted = pcall(bus.dispatch, "agent", name, value)
		local succeeded = ok and accepted == true
		if succeeded and name == "Move" and not fromMoveTimer then
			cancelMoveTimer()
		end
		return succeeded
	end

	local function dispatch(name: string, value: any): boolean
		return dispatchWithTimerOrigin(name, value, false)
	end

	local function moveAxes(x: number, y: number, duration: number?): boolean
		if not finite(x) or not finite(y) then
			return false
		end
		if duration ~= nil and (not finite(duration) or duration < 0) then
			return false
		end
		if duration ~= nil and duration > 0 and config.schedule == nil then
			return false
		end

		local accepted = dispatch("Move", { x = clampAxis(x), y = clampAxis(y) })
		if not accepted then
			return false
		end

		if duration == nil then
			return true
		end
		if duration == 0 then
			dispatch("Move", neutralAxis())
			return true
		end

		moveGeneration += 1
		local generation = moveGeneration
		moveTimer = config.schedule(duration, function()
			if generation == moveGeneration and enabled() then
				dispatchWithTimerOrigin("Move", neutralAxis(), true)
			end
			if generation == moveGeneration then
				moveTimer = nil
			end
		end)
		return true
	end

	local function stopAxes(): boolean
		cancelMoveTimer()
		return dispatch("Move", neutralAxis())
	end

	local function captureFailure(message: string): { [string]: any }
		return { ok = false, error = message }
	end

	local function captureScene(sceneId: any): any
		if not enabled() then
			return captureFailure("captureScene is only available in Studio")
		end
		if type(sceneId) ~= "string" or sceneId:match("%S") == nil then
			return captureFailure("captureScene requires a nonempty sceneId")
		end
		local handler = config.captureScene
		if type(handler) ~= "function" then
			return captureFailure("captureScene is not registered")
		end

		local ok, result = pcall(handler, sceneId)
		if not ok then
			return captureFailure(tostring(result))
		end
		if type(result) ~= "table" then
			return captureFailure("captureScene did not return a structured result")
		end
		return result
	end

	local function isEnabled(): boolean
		return enabled()
	end

	local function destroy()
		if destroyed then
			return
		end
		cancelMoveTimer()
		dispatch("Move", neutralAxis())
		destroyed = true
		table.clear(providers)
	end

	return table.freeze({
		isEnabled = isEnabled,
		registerProvider = registerProvider,
		observe = observe,
		observeJSON = observeJSON,
		dispatch = dispatch,
		moveAxes = moveAxes,
		stopAxes = stopAxes,
		captureScene = captureScene,
		destroy = destroy,
	})
end

return table.freeze(AgentBridge)
