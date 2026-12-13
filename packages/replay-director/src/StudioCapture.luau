--!strict

local ContentProvider = game:GetService("ContentProvider")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local ReplayDirector = require(script.Parent)
local CaptureScene = require(script.Parent.CaptureScene)
local CaptureSequence = require(script.Parent.CaptureSequence)
local RobloxAdapter = require(script.Parent.RobloxAdapter)

local StudioCapture = {}

local function playerGuiLayers(): { Instance }
	local player = Players.LocalPlayer
	if player == nil then
		return {}
	end
	local playerGui = player:FindFirstChild("PlayerGui")
	if playerGui == nil then
		return {}
	end
	local layers = {}
	for _, descendant in playerGui:GetDescendants() do
		if descendant:IsA("LayerCollector") then
			table.insert(layers, descendant)
		end
	end
	return layers
end

function StudioCapture.run(
	scene: CaptureScene.CaptureSceneDefinition,
	respond: (boolean) -> any,
	replayResolver: ((string) -> any)?
)
	local adapter = RobloxAdapter.new()
	return CaptureSequence.run(scene, respond, replayResolver, {
		isStudio = function()
			return RunService:IsStudio() and RunService:IsClient()
		end,
		validateScene = CaptureScene.validate,
		sceneDuration = CaptureScene.duration,
		sceneKeys = CaptureScene.keys,
		cameraRigNew = ReplayDirector.CameraRig.new,
		adapter = {
			hideHud = function(roots)
				local allRoots = table.clone(roots)
				for _, layer in playerGuiLayers() do
					table.insert(allRoots, layer)
				end
				adapter:hideHud(allRoots)
			end,
			restoreHud = function()
				adapter:restoreHud()
			end,
			hideCoreGui = function()
				adapter:hideCoreGui()
			end,
			restoreCoreGui = function()
				adapter:restoreCoreGui()
			end,
			attachCamera = function()
				adapter:attachCamera()
			end,
			restoreCamera = function()
				adapter:restoreCamera()
			end,
			applyCamera = function(sample)
				adapter:applyCamera(sample)
			end,
			applyPivots = function(poses, bindings)
				adapter:applyPivots(poses, bindings)
			end,
		},
		hideCursor = function()
			local Cursor = require(ReplicatedStorage.ActionBus.Cursor)
			return Cursor.hide()
		end,
		hudRoots = {},
		getAssetQueueSize = function()
			return ContentProvider.RequestQueueSize
		end,
		waitSeconds = function(seconds)
			return task.wait(seconds)
		end,
		waitFrame = function()
			return RunService.RenderStepped:Wait()
		end,
	})
end

return table.freeze(StudioCapture)
