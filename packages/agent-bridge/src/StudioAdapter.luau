--!strict

local HttpService = game:GetService("HttpService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local AgentBridge = require(script.Parent)

local BINDABLE_NAME = "__K_LOBSTER_AGENT"

local StudioAdapter = {}

local function invokeBridge(bridge: any, command: any, ...: any): any
	local arguments = { ... }
	if command == "observe" then
		return bridge.observe()
	elseif command == "observeJSON" then
		return bridge.observeJSON()
	elseif command == "dispatch" then
		return bridge.dispatch(arguments[1], arguments[2])
	elseif command == "moveAxes" then
		return bridge.moveAxes(arguments[1], arguments[2], arguments[3])
	elseif command == "captureScene" then
		return bridge.captureScene(arguments[1])
	end
	return false, `unknown agent command: {tostring(command)}`
end

function StudioAdapter.expose(bus: any, parent: Instance?, captureScene: ((sceneId: string) -> any)?): (any, () -> ())
	assert(bus ~= nil, "StudioAdapter.expose requires an action bus")

	local studio = RunService:IsStudio()
	local bridge = if studio
		then AgentBridge.new({
			isStudio = function()
				return RunService:IsStudio()
			end,
			bus = bus,
			encodeJson = function(value)
				return HttpService:JSONEncode(value)
			end,
			schedule = function(delaySeconds, callback)
				return task.delay(delaySeconds, callback)
			end,
			cancel = function(handle)
				task.cancel(handle)
			end,
			captureScene = captureScene,
		})
		else AgentBridge.new({
			isStudio = function()
				return false
			end,
		})

	local bindable: BindableFunction? = nil
	if studio then
		local instance = Instance.new("BindableFunction")
		instance.Name = BINDABLE_NAME
		instance.OnInvoke = function(command: any, ...: any): any
			return invokeBridge(bridge, command, ...)
		end
		instance.Parent = parent or ReplicatedStorage
		bindable = instance
	end

	local connected = true
	local function cleanup()
		if not connected then
			return
		end
		connected = false
		bridge.destroy()
		if bindable then
			bindable:Destroy()
		end
	end

	return bridge, cleanup
end

return table.freeze(StudioAdapter)
