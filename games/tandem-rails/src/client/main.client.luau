--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local StarterGui = game:GetService("StarterGui")
local UserInputService = game:GetService("UserInputService")

local ActionBus = require(ReplicatedStorage.ActionBus)
local StudioAdapter = require(ReplicatedStorage.AgentBridge.StudioAdapter)
local Network = require(ReplicatedStorage.Shared.generated.TandemNetworkClient)
local Config = require(ReplicatedStorage.Shared.GameConfig)
local Round = require(ReplicatedStorage.Shared.Round)
local WorldModule = require(script.Parent.World)
local HudModule = require(script.Parent.Hud)

local schema = {
	Jump = "button",
	Guard = "button",
	PingLeft = "button",
	PingCenter = "button",
	PingRight = "button",
	Left = "button",
	Right = "button",
	PingJump = "button",
	PingGuard = "button",
	Swap = "button",
	Restart = "button",
	StartRoutes = "button",
	StartClassic = "button",
	StartPurpose = "button",
	StartDifficulty = "button",
	StartHybrid = "button",
	ModeMenu = "button",
	ChooseRisk = "button",
	ChooseSteady = "button",
	ChooseRecover = "button",
	PreferRisk = "button",
	PreferSteady = "button",
	PreferRecover = "button",
}
local bus = ActionBus.new(schema, 173)

local snapshot = {
	elapsed = 0,
	receivedAt = os.clock(),
	lane = 0,
	lives = Config.Lives,
	coins = 0,
	status = "Choosing",
	role = "Spectator",
	solo = true,
	attack = "",
	timeToImpact = 0,
	lanePosition = 0,
	jumpTimer = 0,
	guardTimer = 0,
	cooldownTimer = 0,
	pingId = 0,
	pingText = "",
	score = 0,
	mode = "Classic" :: Round.Mode,
	combo = 0,
	bonusScore = 0,
	segment = 0,
	level = 3,
	course = "",
	preference = "",
	selection = "",
	decision = 0,
	history = "",
	nextLane = nil :: number?,
	bonusLane = nil :: number?,
	recoveryLane = nil :: number?,
	returnAt = nil :: number?,
}

StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.PlayerList, false)

local function dispatchAction(name: string)
	bus.dispatch("human", name, true)
	bus.dispatch("human", name, false)
end

local hud = HudModule.new(dispatchAction)
local world = WorldModule.new()
local camera = workspace.CurrentCamera

local function updateRouteCue()
	snapshot.nextLane = nil
	snapshot.bonusLane = nil
	snapshot.recoveryLane = nil
	if snapshot.role ~= "Front" then
		return
	end
	if snapshot.returnAt ~= nil then
		snapshot.nextLane = 0
		return
	end
	for _, row in world.rows do
		local remaining = row.time - snapshot.elapsed
		if remaining > 0 then
			if remaining <= Round.window(row) then
				snapshot.nextLane = row.targetLane
				snapshot.bonusLane = row.bonusLane
				snapshot.recoveryLane = Round.recoveryLane(row, snapshot.lives)
			end
			break
		end
	end
end
camera.CameraType = Enum.CameraType.Scriptable

local pingSound = Instance.new("Sound")
pingSound.Name = "TandemPingHigh"
pingSound.SoundId = "rbxasset://sounds/electronicpingshort.wav"
pingSound.PlaybackSpeed = 1.45
pingSound.Volume = 0.55
pingSound.Parent = SoundService
local warningSound = Instance.new("Sound")
warningSound.Name = "TandemPingLow"
warningSound.SoundId = "rbxasset://sounds/electronicpingshort.wav"
warningSound.PlaybackSpeed = 0.75
warningSound.Volume = 0.7
warningSound.Parent = SoundService

for name in schema do
	bus.subscribe(name, function(value, source)
		if value == true and (source == "human" or source == "agent") then
			Network.Input.Fire(name)
		end
	end)
end

local keybinds = {
	Front = {
		[Enum.KeyCode.Space] = "Jump",
		[Enum.KeyCode.F] = "Guard",
		[Enum.KeyCode.LeftShift] = "Guard",
		[Enum.KeyCode.Q] = "PingLeft",
		[Enum.KeyCode.W] = "PingCenter",
		[Enum.KeyCode.E] = "PingRight",
	},
	Rear = {
		[Enum.KeyCode.A] = "Left",
		[Enum.KeyCode.Left] = "Left",
		[Enum.KeyCode.D] = "Right",
		[Enum.KeyCode.Right] = "Right",
		[Enum.KeyCode.One] = "PingJump",
		[Enum.KeyCode.Two] = "PingGuard",
	},
}

UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if UserInputService:GetFocusedTextBox() ~= nil then
		return
	end
	if input.KeyCode == Enum.KeyCode.Tab then
		dispatchAction("Swap")
		return
	end
	if input.KeyCode == Enum.KeyCode.R then
		dispatchAction("Restart")
		return
	end
	if input.KeyCode == Enum.KeyCode.M then
		dispatchAction("ModeMenu")
		return
	end
	if gameProcessed then
		return
	end
	if snapshot.status == "Choosing" then
		local menuBinds = {
			[Enum.KeyCode.One] = "StartClassic",
			[Enum.KeyCode.Two] = "StartRoutes",
			[Enum.KeyCode.Three] = "StartPurpose",
			[Enum.KeyCode.Four] = "StartDifficulty",
			[Enum.KeyCode.Five] = "StartHybrid",
		}
		local menuAction = menuBinds[input.KeyCode]
		if menuAction then
			dispatchAction(menuAction)
		end
		return
	end
	local action = nil
	if snapshot.decision > 0 then
		if snapshot.role == "Front" then
			local frontDecisions = {
				[Enum.KeyCode.Q] = "ChooseRisk",
				[Enum.KeyCode.W] = "ChooseSteady",
				[Enum.KeyCode.E] = "ChooseRecover",
			}
			action = frontDecisions[input.KeyCode]
		elseif snapshot.role == "Rear" then
			local rearDecisions = {
				[Enum.KeyCode.One] = "PreferRisk",
				[Enum.KeyCode.Two] = "PreferSteady",
				[Enum.KeyCode.Three] = "PreferRecover",
			}
			action = rearDecisions[input.KeyCode]
		end
	else
		local roleBinds = keybinds[snapshot.role]
		action = if roleBinds then roleBinds[input.KeyCode] else nil
	end
	if action and snapshot.status == "Running" then
		dispatchAction(action)
	end
end)

local sentReady = false
local lastPing = 0
Network.Snapshot.On(
	function(
		elapsed,
		laneWire,
		lives,
		coins,
		status,
		role,
		solo,
		attack,
		timeToImpact,
		lanePosition,
		jumpTimer,
		guardTimer,
		cooldownTimer,
		pingId,
		pingText,
		score,
		mode,
		combo,
		bonusScore,
		returnAtWire,
		history,
		selection,
		preference
	)
		if not sentReady then
			sentReady = true
			Network.Input.Fire("Ready")
		end
		snapshot.elapsed = elapsed
		snapshot.receivedAt = os.clock()
		snapshot.lane = laneWire - 2
		snapshot.lives = lives
		snapshot.coins = coins
		snapshot.status = status
		snapshot.role = role
		snapshot.solo = solo
		snapshot.attack = attack
		snapshot.timeToImpact = timeToImpact
		snapshot.lanePosition = lanePosition
		snapshot.jumpTimer = jumpTimer
		snapshot.guardTimer = guardTimer
		snapshot.cooldownTimer = cooldownTimer
		if status ~= "Running" then
			pingId = 0
			pingText = ""
		end
		snapshot.pingId = pingId
		snapshot.pingText = pingText
		snapshot.score = score
		local roundMode: Round.Mode = if mode == "Routes"
			then "Routes"
			elseif mode == "Purpose" then "Purpose"
			elseif mode == "Difficulty" then "Difficulty"
			elseif mode == "Hybrid" then "Hybrid"
			else "Classic"
		if snapshot.mode ~= roundMode or snapshot.history ~= history then
			world:setCourse(roundMode, history)
		end
		snapshot.mode = roundMode
		snapshot.history = history
		snapshot.selection = selection
		snapshot.preference = preference
		local info = Round.courseInfo(roundMode, history)
		snapshot.segment = info.segment
		snapshot.level = info.level
		snapshot.course = info.course
		snapshot.combo = combo
		snapshot.bonusScore = bonusScore
		snapshot.returnAt = if returnAtWire > 0 then returnAtWire else nil
		snapshot.decision = Round.decision(snapshot :: any)
		updateRouteCue()
		if pingId ~= lastPing then
			lastPing = pingId
			hud:showPing(pingId, pingText, timeToImpact)
			if pingId ~= 0 then
				local sound = if pingText:find("ガード") then warningSound else pingSound
				sound:Play()
			end
		end
	end
)

local _, cleanupBridge = StudioAdapter.expose(bus)
if RunService:IsStudio() then
	local view = Instance.new("BindableFunction")
	view.Name = "TandemView"
	view.OnInvoke = function()
		return {
			role = snapshot.role,
			solo = snapshot.solo,
			status = snapshot.status,
			elapsed = snapshot.elapsed,
			lives = snapshot.lives,
			coins = snapshot.coins,
			score = snapshot.score,
			mode = snapshot.mode,
			combo = snapshot.combo,
			bonusScore = snapshot.bonusScore,
			segment = snapshot.segment,
			level = snapshot.level,
			course = snapshot.course,
			preference = snapshot.preference,
			selection = snapshot.selection,
			decision = snapshot.decision,
			lane = snapshot.lane,
			nextLane = snapshot.nextLane,
			bonusLane = snapshot.bonusLane,
			recoveryLane = snapshot.recoveryLane,
			returnAt = if snapshot.role == "Front" then snapshot.returnAt else nil,
			attack = if snapshot.role == "Rear" then snapshot.attack else "",
			ping = if hud.ping.Visible then hud.ping.Text else "",
		}
	end
	view.Parent = ReplicatedStorage
	script.Destroying:Connect(function()
		view:Destroy()
	end)
end
script.Destroying:Connect(cleanupBridge)

RunService.RenderStepped:Connect(function(dt)
	world:update(snapshot, dt, camera)
	hud:update(snapshot)
end)
