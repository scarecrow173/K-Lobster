--!strict

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local GameServerRuntime = {}

function GameServerRuntime.start(owner: Instance, gameId: string)
	assert(typeof(owner) == "Instance", "GameServerRuntime.start requires an owner Instance")
	assert(type(gameId) == "string" and gameId:match("%S") ~= nil, "GameServerRuntime.start requires a nonempty gameId")

	if RunService:IsStudio() then
		local CaptureNetworkServer = require(ReplicatedStorage.Shared.generated.CaptureNetworkServer)
		local CaptureScene = require(ReplicatedStorage.ReplayDirector.CaptureScene)
		local CaptureSessionService = require(script.CaptureSessionService)

		local function loadScene(sceneId: string): (any?, string?)
			local shared = ReplicatedStorage:FindFirstChild("Shared")
			local captures = if shared then shared:FindFirstChild("captures") else nil
			if captures == nil then
				return nil, "capture scene library is unavailable"
			end

			local module = captures:FindFirstChild(sceneId)
			if module == nil or module.Name ~= sceneId or not module:IsA("ModuleScript") then
				return nil, `unknown capture scene: {sceneId}`
			end

			local requireOk, data = pcall(function()
				return require(module)
			end)
			if not requireOk then
				return nil, `capture scene failed to load: {tostring(data)}`
			end
			if type(data) ~= "table" then
				return nil, `capture scene did not return a table: {sceneId}`
			end
			if data.sceneId ~= sceneId then
				return nil, `capture scene data does not match sceneId: {sceneId}`
			end
			return data, nil
		end

		local configuredPort = owner:GetAttribute("CaptureBridgePort")
		local bridgePortOverride = if type(configuredPort) == "number" then configuredPort else nil
		local captureSessions = CaptureSessionService.new({
			encodeJson = function(value)
				return HttpService:JSONEncode(value)
			end,
			decodeJson = function(encoded)
				return HttpService:JSONDecode(encoded)
			end,
			requestAsync = function(request)
				return HttpService:RequestAsync(request)
			end,
			generateRequestId = function()
				return HttpService:GenerateGUID(false)
			end,
			loadScene = loadScene,
			durationOf = function(scene)
				return CaptureScene.duration(scene)
			end,
			schedule = function(delaySeconds, callback)
				return task.delay(delaySeconds, callback)
			end,
			cancel = function(handle)
				task.cancel(handle)
			end,
			gameId = gameId,
			port = bridgePortOverride,
		})

		CaptureNetworkServer.CaptureScene.On(function(player: Player, starting: boolean, sceneId: string): string
			return captureSessions.handle(player, starting, sceneId)
		end)

		Players.PlayerRemoving:Connect(function(player: Player)
			task.spawn(function()
				captureSessions.playerRemoving(player)
			end)
		end)

		game:BindToClose(function()
			captureSessions.shutdown()
		end)
	end
end

return table.freeze(GameServerRuntime)
