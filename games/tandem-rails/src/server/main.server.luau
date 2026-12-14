--!strict

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Round = require(ReplicatedStorage.Shared.Round)
local Network = require(ReplicatedStorage.Shared.generated.TandemNetworkServer)

Players.CharacterAutoLoads = false

local function lobby(): Round.State
	local nextState = Round.new()
	nextState.status = "Choosing"
	return nextState
end

local state = lobby()
local occupants: { [Round.Role]: Player? } = {}
local roles: { [Player]: Round.Role } = {}
local ready: { [Player]: boolean } = {}
local accumulator = 0
local snapshotClock = 0

local startModes: { [string]: Round.Mode } = {
	StartClassic = "Classic",
	StartRoutes = "Routes",
	StartPurpose = "Purpose",
	StartDifficulty = "Difficulty",
	StartHybrid = "Hybrid",
}

local function configureInput(player: Player)
	player.DevTouchMovementMode = Enum.DevTouchMovementMode.Scriptable
	player.DevComputerMovementMode = Enum.DevComputerMovementMode.Scriptable
end

local function occupantCount(): number
	local count = 0
	for _, player in occupants do
		if player ~= nil then
			count += 1
		end
	end
	return count
end

local function currentBot(): Round.Role?
	if occupantCount() ~= 1 then
		return nil
	end
	if occupants.Front == nil then
		return "Front"
	end
	return "Rear"
end

local function clearPartnerState()
	Round.clearPartner(state)
end

local function restart(mode: Round.Mode?)
	state = Round.new(mode or state.mode)
end

local function assign(player: Player)
	if occupants.Front == player or occupants.Rear == player or roles[player] ~= nil then
		return
	end
	if occupants.Front == nil then
		occupants.Front = player
		roles[player] = "Front"
	elseif occupants.Rear == nil then
		occupants.Rear = player
		roles[player] = "Rear"
	end
	clearPartnerState()
end

local function removePlayer(player: Player)
	ready[player] = nil
	roles[player] = nil
	for role, occupant in occupants do
		if occupant == player then
			occupants[role] = nil
		end
	end
	clearPartnerState()
	if occupantCount() == 0 then
		state = lobby()
	end
end

local function telegraphing(): boolean
	return state.status == "Running" and state.elapsed >= state.attackTelegraphAt and not state.attackResolved
end

local function attackName(): string
	return if telegraphing() then state.attackKind else ""
end

local function timeToImpact(): number
	if not telegraphing() then
		return 0
	end
	return math.max(0, state.attackImpactAt - state.elapsed)
end

local function emptyPing()
	return { id = 0, text = "" }
end

local function sendSnapshot(player: Player)
	local role = roles[player]
	local ping = emptyPing()
	if role == "Front" then
		ping = state.pings.Front
	elseif role == "Rear" then
		ping = state.pings.Rear
	end
	Network.Snapshot.Fire(
		player,
		state.elapsed,
		state.lane + 2,
		state.lives,
		state.coins,
		state.status,
		role or "Spectator",
		currentBot() ~= nil,
		attackName(),
		timeToImpact(),
		state.lanePosition,
		math.max(0, state.jumpUntil - state.elapsed),
		math.max(0, state.guardUntil - state.elapsed),
		math.max(0, state.cooldownUntil - state.elapsed),
		ping.id,
		ping.text,
		Round.score(state),
		state.mode,
		state.combo,
		state.bonusScore,
		state.returnAt or 0,
		state.history,
		state.selection,
		state.preference
	)
end

Network.Input.On(function(player, action)
	if type(action) ~= "string" or #action > 32 then
		return
	end
	if action == "Ready" then
		if not ready[player] then
			ready[player] = true
			assign(player)
		end
		return
	end
	local role = roles[player]
	if role == nil then
		return
	end
	if action == "Restart" then
		if state.status ~= "Choosing" then
			restart()
		end
		return
	end
	if action == "ModeMenu" then
		if state.status ~= "Running" and state.status ~= "Choosing" and (role == "Front" or currentBot() ~= nil) then
			state = lobby()
		end
		return
	end
	local startMode = startModes[action]
	if startMode ~= nil then
		if state.status ~= "Running" and (role == "Front" or currentBot() ~= nil) then
			restart(startMode)
		end
		return
	end
	if action == "Swap" then
		if currentBot() ~= nil then
			local nextRole: Round.Role = if role == "Front" then "Rear" else "Front"
			occupants.Front = nil
			occupants.Rear = nil
			occupants[nextRole] = player
			roles[player] = nextRole
			clearPartnerState()
		end
		return
	end
	Round.input(state, role, action, currentBot())
end)

Players.PlayerAdded:Connect(configureInput)
for _, player in Players:GetPlayers() do
	configureInput(player)
end
Players.PlayerRemoving:Connect(removePlayer)

RunService.Heartbeat:Connect(function(dt)
	if occupantCount() > 0 then
		accumulator += dt
		local fixed = 1 / 30
		while accumulator >= fixed do
			accumulator -= fixed
			Round.step(state, fixed, currentBot())
		end
	else
		accumulator = 0
	end
	snapshotClock += dt
	if snapshotClock >= 1 / 15 then
		snapshotClock = 0
		for _, player in Players:GetPlayers() do
			sendSnapshot(player)
		end
	end
end)
