--!strict

local Players = game:GetService("Players")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local RunService = game:GetService("RunService")

local Round = require(ReplicatedStorage.Shared.Round)
local InputJournal = require(ReplicatedStorage.ActionBus.InputJournal)
local Network = require(ReplicatedStorage.Shared.generated.TandemNetworkServer)
local Lobby = require(script.Parent.Lobby)

Players.CharacterAutoLoads = false

local session = Lobby.new()
local selectedMode: Round.Mode = "Classic"
local state: Round.State
local journal = InputJournal.new()
if RunService:IsStudio() then
	local reader = Instance.new("BindableFunction")
	reader.Name = "ReadInputs"
	reader.OnInvoke = function()
		return journal.snapshot()
	end
	reader.Parent = script
end

type SpectatorKind = "replay" | "live"
type SpectatorMatch = {
	kind: SpectatorKind,
	owner: Player,
	prepareStep: (Round.State) -> (),
	finishStep: (Round.State, number) -> (),
	heartbeatEnabled: ((Round.State) -> boolean)?,
	status: ((Round.State) -> string)?,
	driver: BindableFunction?,
}

local spectatorMatch: SpectatorMatch? = nil
local accumulator = 0
local snapshotClock = 0

local startModes: { [string]: Round.Mode } = {
	StartClassic = "Classic",
	StartRoutes = "Routes",
	StartPurpose = "Purpose",
	StartDifficulty = "Difficulty",
	StartHybrid = "Hybrid",
}

local catActions = table.freeze({
	CatLeft = true,
	CatRight = true,
	CatDash = true,
	CatTackle = true,
	CatPunch = true,
	CatTrap = true,
})

local function makeLobby(): Round.State
	local nextState = Round.new(selectedMode, session.opponent)
	nextState.status = "Choosing"
	return nextState
end

state = makeLobby()

local function attachJournal(targetState: Round.State)
	if RunService:IsStudio() then
		journal = InputJournal.new()
		targetState.recordInput = journal.record
	end
end

local function configureInput(player: Player)
	player.DevTouchMovementMode = Enum.DevTouchMovementMode.Scriptable
	player.DevComputerMovementMode = Enum.DevComputerMovementMode.Scriptable
end

local function clearPartnerState()
	Round.clearPartner(state)
end

local function stopSpectatorMatch()
	if spectatorMatch and spectatorMatch.driver then
		spectatorMatch.driver:Destroy()
	end
	spectatorMatch = nil
end

local function rotationFinishedRound(): boolean
	if state.status ~= "Clear" and state.status ~= "Failed" then
		return false
	end
	return Lobby.finishRound(session)
end

local function completeRotationIfFinished()
	if rotationFinishedRound() then
		clearPartnerState()
	end
end

local function startRound(mode: Round.Mode?)
	completeRotationIfFinished()
	stopSpectatorMatch()
	if mode ~= nil then
		selectedMode = mode
	end
	state = Round.new(selectedMode, Lobby.roundOpponent(session))
	attachJournal(state)
	Lobby.beginRound(session)
end

local function showLobby()
	stopSpectatorMatch()
	state = makeLobby()
end

local function loadSpectatorModule(moduleName: string, needsStatus: boolean): any?
	local child = script.Parent:FindFirstChild(moduleName)
	if child == nil then
		return nil
	end
	local ok, result = pcall(function()
		return require(child)
	end)
	if not ok then
		warn(`Tandem Rails {moduleName} failed to load: {tostring(result)}`)
		return nil
	end
	if
		type(result) ~= "table"
		or type(result.start) ~= "function"
		or type(result.prepareStep) ~= "function"
		or type(result.finishStep) ~= "function"
		or (needsStatus and type(result.status) ~= "function")
		or (needsStatus and type(result.heartbeatEnabled) ~= "function")
	then
		return nil
	end
	return result
end

local function spectatorStatus(match: SpectatorMatch): string
	if match.status == nil then
		return ""
	end
	local ok, status = pcall(match.status, state)
	if ok and (status == "connecting" or status == "live" or status == "failed") then
		return status
	end
	return "failed"
end

local function canRetrySpectator(match: SpectatorMatch, player: Player, kind: SpectatorKind): boolean
	if match.owner ~= player or match.kind ~= kind then
		return false
	end
	if state.status ~= "Running" then
		return true
	end
	return kind == "live" and spectatorStatus(match) == "failed"
end

local function spectatorStartAllowed(player: Player, kind: SpectatorKind): boolean
	local current = spectatorMatch
	if current ~= nil then
		return canRetrySpectator(current, player, kind)
	end
	local participants = Lobby.participantCount(session)
	if state.status ~= "Choosing" or participants > 1 then
		return false
	end
	return participants == 0 or Lobby.role(session, player) ~= "Spectator"
end

local function startSpectatorMatch(player: Player, kind: SpectatorKind, module: any)
	if not spectatorStartAllowed(player, kind) then
		return
	end
	local matchModeValue, matchOpponent
	if kind == "live" then
		matchModeValue, matchOpponent = Lobby.liveMatch(selectedMode, session.opponent)
	else
		matchModeValue, matchOpponent = Lobby.replayMatch(selectedMode, session.opponent)
	end
	local matchMode = matchModeValue :: Round.Mode
	local ok, matchState = pcall(function()
		return module.start(matchMode, matchOpponent)
	end)
	if not ok or matchState == nil then
		if not ok then
			warn(`Tandem Rails {kind} spectator failed to start: {tostring(matchState)}`)
		end
		return
	end
	Lobby.watch(session, player)
	stopSpectatorMatch()
	state = matchState
	attachJournal(state)
	-- Studio's command context has a separate module cache. Keep the queue in the running server.
	local driver: BindableFunction? = nil
	if kind == "live" and module.pendingQuestions then
		driver = Instance.new("BindableFunction")
		driver.Name = "LiveDriver"
		driver.OnInvoke = function(id: string?, action: string?)
			if id == nil then
				return module.pendingQuestions(matchState, action == "realtime")
			end
			return module.submitAction(id, action)
		end
		driver.Parent = script.Parent
	end
	spectatorMatch = {
		driver = driver,
		kind = kind,
		owner = player,
		prepareStep = module.prepareStep,
		finishStep = module.finishStep,
		heartbeatEnabled = module.heartbeatEnabled,
		status = if kind == "live" then module.status else nil,
	}
end

local function startWatch(player: Player, kind: SpectatorKind, moduleName: string, needsStatus: boolean)
	if not spectatorStartAllowed(player, kind) then
		return
	end
	local module = loadSpectatorModule(moduleName, needsStatus)
	if module ~= nil then
		startSpectatorMatch(player, kind, module)
	end
end

local function startWatchAI(player: Player)
	startWatch(player, "replay", "AgentMatch", false)
end

local function startWatchLive(player: Player)
	if RunService:IsStudio() then
		startWatch(player, "live", "LiveMatch", true)
	end
end

local function exitSpectatorMatch(player: Player)
	if spectatorMatch ~= nil and spectatorMatch.owner == player then
		stopSpectatorMatch()
		if Lobby.participantCount(session) == 0 then
			state = makeLobby()
		end
	end
end

local function emptyPing()
	return { id = 0, text = "" }
end

local function sendSnapshot(player: Player)
	local source = state
	local role = Lobby.role(session, player)
	local botActive = Lobby.riderBot(session) ~= nil or Lobby.bothBots(session)
	local rotation = session.rotation
	local streamKind = ""
	local streamStatus = ""
	local currentSpectator = spectatorMatch
	if currentSpectator ~= nil then
		role = "Spectator"
		botActive = false
		rotation = 0
		streamKind = currentSpectator.kind
		if currentSpectator.kind == "live" then
			streamStatus = spectatorStatus(currentSpectator)
		end
	end
	local ping = emptyPing()
	if currentSpectator == nil then
		if role == "Front" then
			ping = source.pings.Front
		elseif role == "Rear" then
			ping = source.pings.Rear
		end
	end
	Network.Snapshot.Fire(
		player,
		source.elapsed,
		source.lane + 2,
		source.lives,
		source.coins,
		source.status,
		role,
		botActive,
		if role == "Front" then "" else Round.attackName(source),
		Round.timeToImpact(source),
		source.lanePosition,
		math.max(0, source.jumpUntil - source.elapsed),
		math.max(0, source.guardUntil - source.elapsed),
		math.max(0, source.cooldownUntil - source.elapsed),
		ping.id,
		ping.text,
		Round.score(source),
		source.mode,
		source.combo,
		source.bonusScore,
		source.returnAt or 0,
		source.history,
		if role == "Cat" then "" else source.selection,
		if role == "Cat" then "" else source.preference,
		source.opponent,
		if source.opponent == "CPU" then source.lanePosition else source.cat.lane,
		if role == "Cat" or role == "Spectator" then source.cat.cooldown else 0,
		source.cat.trapLane,
		source.cat.trapAt,
		if role == "Cat" or role == "Spectator" then source.cat.energy else 0,
		rotation,
		streamKind,
		streamStatus
	)
end

local function canJoin(player: Player): boolean
	return Lobby.role(session, player) == "Spectator" or state.status ~= "Running"
end

local function joinRider(player: Player)
	if canJoin(player) and Lobby.joinRider(session, player) then
		stopSpectatorMatch()
		clearPartnerState()
		if state.status == "Choosing" then
			state = makeLobby()
		end
	end
end

local function joinCat(player: Player)
	if state.status == "Running" and state.opponent == "CPU" then
		return
	end
	if canJoin(player) and Lobby.joinCat(session, player) then
		stopSpectatorMatch()
		clearPartnerState()
		if state.status == "Choosing" then
			state = makeLobby()
		end
	end
end

local function watch(player: Player)
	if Lobby.watch(session, player) then
		clearPartnerState()
	end
	if Lobby.participantCount(session) == 0 and spectatorMatch == nil then
		state = makeLobby()
	end
end

local function handleInput(player: Player, action: string)
	if type(action) ~= "string" or #action > 32 then
		return
	end
	if action == "WatchAI" then
		startWatchAI(player)
		return
	end
	if action == "WatchLive" then
		startWatchLive(player)
		return
	end
	if action == "ExitSpectator" then
		exitSpectatorMatch(player)
		return
	end
	if spectatorMatch ~= nil then
		return
	end
	if action == "Ready" or action == "JoinRider" then
		joinRider(player)
		return
	end
	if action == "JoinCat" then
		joinCat(player)
		return
	end
	if action == "Watch" then
		watch(player)
		return
	end

	local role = Lobby.role(session, player)
	if role == "Spectator" then
		return
	end

	if action == "NextOpponent" then
		if state.status == "Choosing" then
			Lobby.nextOpponent(session)
			state = makeLobby()
		end
		return
	end
	if action == "ToggleRotation" then
		if state.status == "Choosing" then
			Lobby.toggleRotation(session)
		end
		return
	end
	if action == "Restart" then
		if state.status ~= "Choosing" and Lobby.restartAllowed(session, player, state.status) then
			startRound()
		end
		return
	end
	if action == "ModeMenu" then
		if state.status ~= "Running" and state.status ~= "Choosing" then
			completeRotationIfFinished()
			showLobby()
		end
		return
	end
	local startMode = startModes[action]
	if startMode ~= nil then
		if state.status ~= "Running" then
			startRound(startMode)
		end
		return
	end
	if action == "Swap" then
		if Lobby.swapSoloRider(session, player) then
			clearPartnerState()
		end
		return
	end
	if catActions[action] == true then
		if role == "Cat" then
			Round.catInput(state, action)
		end
		return
	end
	if role == "Front" or role == "Rear" then
		Round.input(state, role :: Round.Role, action, Lobby.riderBot(session))
	end
end

Network.Input.On(handleInput)

-- Studio test seats have lobby identities but no Player or client replication.
if RunService:IsStudio() then
	local bridge = Instance.new("BindableFunction")
	bridge.Name = "TestSeat"
	local owners: { [string]: { token: string, key: any } } = {}
	bridge.OnInvoke = function(token: string, seat: string, command: string, action: string?)
		assert(seat == "Front" or seat == "Rear" or seat == "Cat", "unknown test seat")
		local owner = owners[seat]
		if command == "claim" then
			assert(owner == nil and spectatorMatch == nil and state.status ~= "Running", "seat unavailable")
			owners[seat] = { token = token, key = {} }
			return true
		end
		assert(owner and owner.token == token, "inactive seat session")
		local key = owner.key
		if command == "release" then
			watch(key)
			owners[seat] = nil
			return true
		end
		assert(spectatorMatch == nil, "spectator round active")
		if command == "input" then
			assert(
				action and action ~= "WatchLive" and action ~= "WatchAI" and action ~= "ExitSpectator",
				"test seats require a gameplay or lobby action"
			)
			handleInput(key, action)
			return true
		end
		assert(command == "observe", "unknown seat operation")
		local role = Lobby.role(session, key)
		local view: { [string]: any } = {}
		if role == "Front" or role == "Rear" then
			view = Round.riderView(state, role)
		elseif role == "Cat" then
			view = Round.catView(state)
		end
		view.role = role
		view.elapsed = state.elapsed
		view.status = state.status
		view.mode = state.mode
		view.rotation = session.rotation
		view.opponent = state.opponent
		view.score = Round.score(state)
		view.lives = state.lives
		view.coins = state.coins
		view.bonusScore = state.bonusScore
		return view
	end
	bridge.Parent = script
end

Players.PlayerAdded:Connect(configureInput)
for _, player in Players:GetPlayers() do
	configureInput(player)
end
Players.PlayerRemoving:Connect(function(player)
	Lobby.remove(session, player)
	clearPartnerState()
	if spectatorMatch ~= nil and spectatorMatch.owner == player then
		stopSpectatorMatch()
	end
	if Lobby.participantCount(session) == 0 and spectatorMatch == nil then
		state = makeLobby()
	end
end)

local function stepActiveMatch(dt: number, stream: SpectatorMatch?)
	local stepping = true
	if stream ~= nil and stream.heartbeatEnabled ~= nil then
		stepping = stream.heartbeatEnabled(state)
	end
	if not stepping then
		return
	end
	if stream ~= nil then
		stream.prepareStep(state)
	end
	local livesBefore = state.lives
	Round.step(state, dt, Lobby.riderBot(session), Lobby.bothBots(session))
	if stream ~= nil then
		stream.finishStep(state, livesBefore)
	end
end

RunService.Heartbeat:Connect(function(dt)
	local active = spectatorMatch ~= nil or Lobby.participantCount(session) > 0
	if active then
		accumulator += dt
		local fixed = 1 / 30
		while accumulator >= fixed do
			accumulator -= fixed
			local currentSpectator = spectatorMatch
			if currentSpectator ~= nil then
				local ok, reason = pcall(function()
					stepActiveMatch(fixed, currentSpectator)
				end)
				if not ok then
					warn(`Tandem Rails {currentSpectator.kind} spectator stopped: {tostring(reason)}`)
					stopSpectatorMatch()
					if Lobby.participantCount(session) == 0 then
						state = makeLobby()
					end
				end
			else
				stepActiveMatch(fixed, nil)
			end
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
