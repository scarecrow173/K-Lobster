--!strict

local HttpService = game:GetService("HttpService")
local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local ActionBus = require(ReplicatedStorage.ActionBus)
local HumanAdapter = require(ReplicatedStorage.ActionBus.HumanAdapter)
local StudioAdapter = require(ReplicatedStorage.AgentBridge.StudioAdapter)

local ACTION_SEED = 1337
local MOVE_DEADZONE_SQUARED = 0.0001

local function inputBinding(name: string, parent: Instance): InputBinding
	local binding = Instance.new("InputBinding") :: InputBinding
	binding.Name = name
	binding.Parent = parent
	return binding
end

local GameClientRuntime = {}

function GameClientRuntime.start(owner: Instance, gameId: string, progress: number?)
	assert(typeof(owner) == "Instance", "GameClientRuntime.start requires an owner Instance")
	assert(type(gameId) == "string" and gameId:match("%S") ~= nil, "GameClientRuntime.start requires a nonempty gameId")
	if progress ~= nil then
		assert(type(progress) == "number", "GameClientRuntime.start progress must be a number")
	end

	local player = Players.LocalPlayer
	local renderStepName = `{gameId}ActionBusMovement`
	local bus = ActionBus.new({ Move = "axis", Jump = "button" }, ACTION_SEED)

	local context = Instance.new("InputContext") :: InputContext
	context.Name = `{gameId}PlayContext`
	context.Enabled = true
	context.Sink = false

	local moveAction = Instance.new("InputAction") :: InputAction
	moveAction.Name = "Move"
	moveAction.Type = Enum.InputActionType.Direction2D
	moveAction.Parent = context

	local wasd = inputBinding("WASD", moveAction)
	wasd.Up = Enum.KeyCode.W
	wasd.Down = Enum.KeyCode.S
	wasd.Left = Enum.KeyCode.A
	wasd.Right = Enum.KeyCode.D

	local thumbstick = inputBinding("Thumbstick", moveAction)
	thumbstick.KeyCode = Enum.KeyCode.Thumbstick1

	local jumpAction = Instance.new("InputAction") :: InputAction
	jumpAction.Name = "Jump"
	jumpAction.Type = Enum.InputActionType.Bool
	jumpAction.Parent = context

	local space = inputBinding("Space", jumpAction)
	space.KeyCode = Enum.KeyCode.Space

	local buttonA = inputBinding("ButtonA", jumpAction)
	buttonA.KeyCode = Enum.KeyCode.ButtonA

	context.Parent = ReplicatedStorage

	local unbindHuman = HumanAdapter.bind(context, bus)

	local move = Vector3.zero
	local jumpQueued = false

	local unsubscribeMove = bus.subscribe("Move", function(value, _)
		if type(value) == "table" then
			move = Vector3.new(value.x, 0, -value.y)
		end
	end)

	local unsubscribeJump = bus.subscribe("Jump", function(value, _)
		if value == true then
			jumpQueued = true
		end
	end)

	local function currentHumanoid()
		local character = player.Character
		if not character then
			return nil
		end
		return character:FindFirstChildOfClass("Humanoid")
	end

	RunService:BindToRenderStep(renderStepName, Enum.RenderPriority.Character.Value + 1, function(dt)
		bus.step(dt)

		local queuedJump = jumpQueued
		jumpQueued = false

		local humanoid = currentHumanoid()
		if not humanoid or humanoid.Health <= 0 then
			return
		end
		if move.X * move.X + move.Z * move.Z > MOVE_DEADZONE_SQUARED then
			humanoid:Move(move, true)
		end
		if queuedJump then
			humanoid.Jump = true
		end
	end)

	local captureScene: ((sceneId: string) -> any)? = nil
	if RunService:IsStudio() then
		local CaptureNetworkClient = require(ReplicatedStorage.Shared.generated.CaptureNetworkClient)
		local CaptureClientController = require(script.CaptureClientController)
		local StudioCapture = require(ReplicatedStorage.ReplayDirector.StudioCapture)

		local function loadCaptureScenes()
			local entries = {}
			local shared = ReplicatedStorage:FindFirstChild("Shared")
			local captures = if shared then shared:FindFirstChild("captures") else nil
			if captures == nil then
				return entries
			end

			for _, module in captures:GetChildren() do
				if module:IsA("ModuleScript") then
					local requireOk, data = pcall(function()
						return require(module)
					end)
					if not requireOk then
						warn(`capture scene failed to load: {module:GetFullName()}: {tostring(data)}`)
					elseif type(data) ~= "table" then
						warn(`capture scene did not return a table: {module:GetFullName()}`)
					elseif data.sceneId ~= module.Name then
						warn(`capture scene id does not match module name: {module:GetFullName()}`)
					else
						table.insert(entries, { name = module.Name, scene = data })
					end
				end
			end
			return entries
		end

		local captureController = CaptureClientController.new({
			loadScenes = loadCaptureScenes,
			invoke = function(starting: boolean, sceneId: string): string
				return CaptureNetworkClient.CaptureScene.Invoke(starting, sceneId)
			end,
			decodeJson = function(encoded: string)
				return HttpService:JSONDecode(encoded)
			end,
			runScene = function(scene, transport)
				return StudioCapture.run(scene, transport)
			end,
		})
		captureScene = captureController.captureScene
	end

	local bridge, destroyAgentBridge = StudioAdapter.expose(bus, nil, captureScene)
	bridge.registerProvider("player", function()
		local humanoid = currentHumanoid()
		local root = if humanoid then humanoid.RootPart else nil
		return {
			position = if root then { x = root.Position.X, y = root.Position.Y, z = root.Position.Z } else nil,
			health = if humanoid then humanoid.Health else 0,
			maxHealth = if humanoid then humanoid.MaxHealth else 0,
			progress = progress,
		}
	end)

	local destroyingConnection: RBXScriptConnection? = nil
	local cleanedUp = false
	local function cleanup()
		if cleanedUp then
			return
		end
		cleanedUp = true
		if destroyingConnection then
			destroyingConnection:Disconnect()
		end
		destroyAgentBridge()
		unbindHuman()
		unsubscribeMove()
		unsubscribeJump()
		RunService:UnbindFromRenderStep(renderStepName)
		context:Destroy()
	end
	destroyingConnection = owner.Destroying:Connect(cleanup)

	if progress ~= nil then
		print(`{gameId} ready ({progress * 100}%)`)
	else
		print(`{gameId} ready`)
	end
end

return table.freeze(GameClientRuntime)
