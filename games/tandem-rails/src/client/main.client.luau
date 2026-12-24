--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")
local SoundService = game:GetService("SoundService")
local StarterGui = game:GetService("StarterGui")
local GuiService = game:GetService("GuiService")
local UserInputService = game:GetService("UserInputService")

local ActionBus = require(ReplicatedStorage.ActionBus)
local StudioAdapter = require(ReplicatedStorage.AgentBridge.StudioAdapter)
local Network = require(ReplicatedStorage.Shared.generated.TandemNetworkClient)
local Config = require(ReplicatedStorage.Shared.GameConfig)
local Round = require(ReplicatedStorage.Shared.Round)
local ClientLogic = require(script.Parent.ClientLogic)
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
	StartG1 = "button",
	StartG2 = "button",
	ModeMenu = "button",
	ChooseRisk = "button",
	ChooseSteady = "button",
	ChooseRecover = "button",
	PreferRisk = "button",
	PreferSteady = "button",
	PreferRecover = "button",
	JoinCat = "button",
	Watch = "button",
	JoinRider = "button",
	NextOpponent = "button",
	ToggleRotation = "button",
	WatchAI = "button",
	WatchLive = "button",
	ExitSpectator = "button",
	CatLeft = "button",
	CatRight = "button",
	CatDash = "button",
	CatTackle = "button",
	CatPunch = "button",
	CatTrap = "button",
}
local actionNames = {}
for name in schema do
	table.insert(actionNames, name)
end
table.sort(actionNames)

-- Composition controls are local to Studio. Do not offer them as game moves.
if RunService:IsStudio() then
	schema.StartG2Ride = "button"
	schema.CycleRhythmRoute = "button"
	schema.PreviewG2 = "button"
	schema.StopRhythm = "button"
end
local bus = ActionBus.new(schema, 173)

local observationTarget = "cart"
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
	opponent = "CPU",
	catLane = 0,
	catCooldown = 0,
	trapLane = 0,
	trapAt = 0,
	catEnergy = 0,
	rotation = 0,
	hasCatState = false,
	spectatorKind = "",
	spectatorStatus = "",
	observationTarget = observationTarget,
}

StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.PlayerList, false)

local function dispatchAction(name: string)
	bus.dispatch("human", name, true)
	bus.dispatch("human", name, false)
end

local function cycleObservation()
	observationTarget = ClientLogic.observationAfter(observationTarget)
	snapshot.observationTarget = observationTarget
end

local hud = HudModule.new(dispatchAction)
local world = WorldModule.new()
local camera = workspace.CurrentCamera

local function updateRouteCue()
	snapshot.nextLane = nil
	snapshot.bonusLane = nil
	snapshot.recoveryLane = nil
	snapshot.nextRowAt = nil
	if snapshot.role ~= "Front" then
		return
	end
	local nextRow = nil
	for _, row in world.rows do
		if row.time > snapshot.elapsed then
			nextRow = row
			break
		end
	end
	snapshot.nextLane, snapshot.bonusLane, snapshot.recoveryLane, snapshot.nextRowAt =
		Round.routeCue(nextRow, snapshot.elapsed, snapshot.lives, snapshot.returnAt)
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

local rhythm = require(script.Parent.RhythmHost)(function()
	return RunService:IsStudio() and snapshot.status == "Choosing"
end, function(trial, port)
	local selected = GuiService.SelectedObject
	if selected and selected:IsDescendantOf(hud.gui) then
		GuiService.SelectedObject = nil
	end
	hud.gui.Enabled = false
	task.spawn(function()
		local ok, err = pcall(function()
			if port.preview then
				require(script.Parent.RhythmRide.Preview)(port, world.folder, camera, dispatchAction)
			else
				require(script.Parent.RhythmTrial)(trial, port, world.folder, camera, dispatchAction)
			end
		end)
		if port.close then
			port.close()
		end
		hud.gui.Enabled = true
		if selected and selected:IsDescendantOf(hud.gui) and selected.Visible then
			GuiService.SelectedObject = selected
		end
		port.active = false
		if not ok then
			port.error = tostring(err)
			warn(err)
		end
	end)
end)
for name in schema do
	bus.subscribe(name, function(value, source)
		if value ~= true or (source ~= "human" and source ~= "agent") then
			return
		end
		if name == "PreviewG2" then
			rhythm.preview()
			return
		elseif name == "StopRhythm" then
			if source == "human" then
				rhythm.stop()
			end
			return
		end
		if rhythm.active() then
			return
		end
		if name == "CycleRhythmRoute" then
			hud:setRhythmRoute(rhythm.cycle())
			return
		end
		if name == "StartG2Ride" then
			rhythm.menu("G-2", source, "3d", UserInputService:GetGamepadConnected(Enum.UserInputType.Gamepad2))
			return
		end
		if name == "StartG1" or name == "StartG2" then
			if snapshot.status == "Choosing" then
				rhythm.menu(if name == "StartG1" then "G-1" else "G-2", source)
			end
			return
		end
		if name == "Watch" and snapshot.role == "Spectator" then
			cycleObservation()
			return
		end
		Network.Input.Fire(name)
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
	Cat = {
		[Enum.KeyCode.A] = "CatLeft",
		[Enum.KeyCode.Left] = "CatLeft",
		[Enum.KeyCode.D] = "CatRight",
		[Enum.KeyCode.Right] = "CatRight",
		[Enum.KeyCode.Space] = "CatDash",
		[Enum.KeyCode.LeftShift] = "CatDash",
		[Enum.KeyCode.Q] = "CatTackle",
		[Enum.KeyCode.E] = "CatPunch",
		[Enum.KeyCode.F] = "CatTrap",
	},
}

UserInputService.InputBegan:Connect(function(input, gameProcessed)
	if UserInputService:GetFocusedTextBox() ~= nil then
		return
	end
	if RunService:IsStudio() and not gameProcessed then
		if
			snapshot.status == "Choosing"
			and not rhythm.active()
			and (input.KeyCode == Enum.KeyCode.Zero or input.KeyCode == Enum.KeyCode.ButtonR1)
		then
			dispatchAction("CycleRhythmRoute")
			return
		elseif input.KeyCode == Enum.KeyCode.Eight and not rhythm.active() then
			dispatchAction("PreviewG2")
			return
		elseif input.KeyCode == Enum.KeyCode.Nine and not rhythm.active() then
			dispatchAction("StartG2Ride")
			return
		elseif input.KeyCode == Enum.KeyCode.Backspace and rhythm.active() then
			dispatchAction("StopRhythm")
			return
		end
	end
	if rhythm.active() then
		return
	end
	if input.KeyCode == Enum.KeyCode.Tab then
		if snapshot.solo and (snapshot.role == "Front" or snapshot.role == "Rear") then
			dispatchAction("Swap")
		end
		return
	end
	if input.KeyCode == Enum.KeyCode.R then
		if snapshot.role ~= "Spectator" and snapshot.status ~= "Choosing" then
			dispatchAction("Restart")
		end
		return
	end
	if input.KeyCode == Enum.KeyCode.M then
		if snapshot.role ~= "Spectator" and snapshot.status ~= "Running" and snapshot.status ~= "Choosing" then
			dispatchAction("ModeMenu")
		end
		return
	end
	if input.KeyCode == Enum.KeyCode.J and snapshot.role == "Spectator" and snapshot.spectatorKind == "" then
		dispatchAction("JoinRider")
		return
	end
	if
		input.KeyCode == Enum.KeyCode.C
		and snapshot.role == "Spectator"
		and snapshot.spectatorKind == ""
		and ClientLogic.catJoinAllowed(snapshot.status, snapshot.opponent)
	then
		dispatchAction("JoinCat")
		return
	end
	if input.KeyCode == Enum.KeyCode.V then
		dispatchAction("Watch")
		return
	end
	if input.KeyCode == Enum.KeyCode.X and snapshot.spectatorKind ~= "" then
		dispatchAction("ExitSpectator")
		return
	end
	if input.KeyCode == Enum.KeyCode.T then
		if snapshot.status == "Choosing" and snapshot.role ~= "Spectator" then
			dispatchAction("ToggleRotation")
		end
		return
	end
	if input.KeyCode == Enum.KeyCode.P then
		if snapshot.status == "Choosing" or snapshot.spectatorKind == "replay" then
			dispatchAction("WatchAI")
		end
		return
	end
	if input.KeyCode == Enum.KeyCode.L then
		if RunService:IsStudio() and (snapshot.status == "Choosing" or snapshot.spectatorKind == "live") then
			dispatchAction("WatchLive")
		end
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
			[Enum.KeyCode.Six] = "StartG1",
			[Enum.KeyCode.Seven] = "StartG2",
			[Enum.KeyCode.J] = "JoinRider",
			[Enum.KeyCode.C] = "JoinCat",
			[Enum.KeyCode.N] = "NextOpponent",
		}
		local menuAction = menuBinds[input.KeyCode]
		if
			menuAction
			and (
				snapshot.role ~= "Spectator"
				or menuAction == "JoinRider"
				or menuAction == "JoinCat"
				or menuAction == "StartG1"
				or menuAction == "StartG2"
			)
		then
			dispatchAction(menuAction)
		end
		return
	end
	local roleBinds = keybinds[snapshot.role]
	local action = if roleBinds then roleBinds[input.KeyCode] else nil
	if snapshot.decision > 0 and (snapshot.role == "Front" or snapshot.role == "Rear") then
		if snapshot.role == "Front" then
			local frontDecisions = {
				[Enum.KeyCode.Q] = "ChooseRisk",
				[Enum.KeyCode.W] = "ChooseSteady",
				[Enum.KeyCode.E] = "ChooseRecover",
			}
			action = frontDecisions[input.KeyCode] or action
		else
			local rearDecisions = {
				[Enum.KeyCode.One] = "PreferRisk",
				[Enum.KeyCode.Two] = "PreferSteady",
				[Enum.KeyCode.Three] = "PreferRecover",
				[Enum.KeyCode.Q] = "PingJump",
				[Enum.KeyCode.E] = "PingGuard",
			}
			action = rearDecisions[input.KeyCode] or action
		end
	end
	if action and snapshot.status == "Running" then
		if snapshot.role ~= "Cat" or Round.catActionAllowed(action, snapshot.opponent) then
			dispatchAction(action)
		end
	end
end)

local lastPing = 0
Network.Snapshot.On(function(...)
	local values = { ... }
	local elapsed = values[1]
	local laneWire = values[2]
	local lives = values[3]
	local coins = values[4]
	local status = values[5]
	local role = values[6]
	local solo = values[7]
	local attack = values[8]
	local timeToImpact = values[9]
	local lanePosition = values[10]
	local jumpTimer = values[11]
	local guardTimer = values[12]
	local cooldownTimer = values[13]
	local pingId = values[14]
	local pingText = values[15]
	local score = values[16]
	local mode = values[17]
	local combo = values[18]
	local bonusScore = values[19]
	local returnAtWire = values[20]
	local history = values[21]
	local selection = values[22]
	local preference = values[23]
	local extended = ClientLogic.readExtended(values)

	snapshot.elapsed = elapsed
	snapshot.receivedAt = os.clock()
	snapshot.lane = laneWire - 2
	snapshot.lives = lives
	snapshot.coins = coins
	snapshot.status = status
	if status ~= "Choosing" and rhythm.active() then
		rhythm.stop()
	end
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
	snapshot.opponent = extended.opponent
	snapshot.catLane = extended.catLane
	snapshot.catCooldown = extended.catCooldown
	snapshot.trapLane = extended.trapLane
	snapshot.trapAt = extended.trapAt
	snapshot.catEnergy = extended.catEnergy
	snapshot.rotation = extended.rotation
	snapshot.hasCatState = extended.hasCatState
	snapshot.spectatorKind = extended.spectatorKind
	snapshot.spectatorStatus = extended.spectatorStatus
	snapshot.observationTarget = observationTarget
	updateRouteCue()
	if pingId ~= lastPing then
		lastPing = pingId
		hud:showPing(pingId, pingText, timeToImpact)
		if pingId ~= 0 then
			local sound = if pingText:find("ガード") then warningSound else pingSound
			sound:Play()
		end
	end
end)

local function clientState()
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
		decisionEndsIn = if snapshot.decision > 0
			then math.max(0, Round.decisionEnd(snapshot.decision) - snapshot.elapsed)
			else 0,
		lane = snapshot.lane,
		lanePosition = snapshot.lanePosition,
		nextLane = snapshot.nextLane,
		nextRowAt = if snapshot.role == "Front" then snapshot.nextRowAt else nil,
		bonusLane = snapshot.bonusLane,
		recoveryLane = snapshot.recoveryLane,
		returnAt = if snapshot.role == "Front" then snapshot.returnAt else nil,
		attack = if snapshot.role == "Front" then "" else snapshot.attack,
		opponent = snapshot.opponent,
		catLane = snapshot.catLane,
		catCooldown = snapshot.catCooldown,
		trapLane = snapshot.trapLane,
		trapAt = snapshot.trapAt,
		catEnergy = snapshot.catEnergy,
		rotation = snapshot.rotation,
		spectatorKind = snapshot.spectatorKind,
		spectatorStatus = snapshot.spectatorStatus,
		observationTarget = observationTarget,
		availableActions = actionNames,
		ping = if hud.ping.Visible then hud.ping.Text else "",
		pingId = snapshot.pingId,
		pingText = snapshot.pingText,
		timeToImpact = snapshot.timeToImpact,
		jumpDuration = Config.JumpDuration,
		guardDuration = Config.GuardDuration,
		jumping = snapshot.jumpTimer > 0,
		guarding = snapshot.guardTimer > 0,
		offers = if snapshot.decision > 0
			then Round.offerMap(snapshot.mode, snapshot.level, snapshot.decision)
			else nil,
		catActions = if snapshot.role == "Cat"
			then Round.catActions(snapshot.opponent, {
				lane = snapshot.catLane,
				energy = snapshot.catEnergy,
				cooldown = snapshot.catCooldown,
				trapLane = snapshot.trapLane,
				trapAt = snapshot.trapAt,
			}, snapshot.attack)
			else nil,
		snapshotAge = math.max(0, os.clock() - snapshot.receivedAt),
	}
end

local bridge, cleanupBridge = StudioAdapter.expose({
	dispatch = function(source, name, value)
		if name == "StopRhythm" and not rhythm.active() then
			return false
		end
		if
			not rhythm.active()
			or (
				value == false
				and (name == "StartG1" or name == "StartG2" or name == "StartG2Ride" or name == "PreviewG2")
			)
		then
			return bus.dispatch(source, name, value)
		end
		return rhythm.dispatch(name, value)
	end,
})
bridge.registerProvider("rhythm", rhythm.view)
if RunService:IsStudio() then
	local endpoint = Instance.new("BindableFunction")
	endpoint.Name = "RhythmSession"
	endpoint.OnInvoke = rhythm.invoke
	endpoint.Parent = ReplicatedStorage
	script.Destroying:Connect(function()
		endpoint:Destroy()
	end)
end
bridge.registerProvider("tandem", function()
	if rhythm.active() then
		return { status = "Rhythm" }
	end
	return clientState()
end)
if RunService:IsStudio() then
	local view = Instance.new("BindableFunction")
	view.Name = "TandemView"
	view.OnInvoke = clientState
	view.Parent = ReplicatedStorage
	script.Destroying:Connect(function()
		view:Destroy()
	end)
end
script.Destroying:Connect(cleanupBridge)

RunService.RenderStepped:Connect(function(dt)
	if rhythm.active() then
		return
	end
	snapshot.observationTarget = observationTarget
	world:update(snapshot, dt, camera)
	hud:update(snapshot)
end)

local trial = workspace:GetAttribute("RhythmTrial")
if trial == "G-1" or trial == "G-2" then
	rhythm.menu(trial, "human")
end
