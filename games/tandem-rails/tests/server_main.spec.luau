--!strict

local fs = require("@lune/fs")
local luau = require("@lune/luau")

local Round = require("../src/shared/Round")
local Lobby = require("../src/server/Lobby")
local InputJournal = require("../../../packages/action-bus/src/InputJournal")

type Test = (name: string, body: () -> ()) -> ()

local function signal()
	local callbacks: { (...any) -> () } = {}
	local instance = {}
	function instance:Connect(callback: (...any) -> ())
		table.insert(callbacks, callback)
	end
	return {
		instance = instance,
		fire = function(...)
			for _, callback in callbacks do
				callback(...)
			end
		end,
	}
end

local function loadServerMain(studio: boolean)
	local roundToken = {}
	local networkToken = {}
	local lobbyToken = {}
	local agentToken = {}
	local liveToken = {}

	local inputHandler: ((any, string) -> ())? = nil
	local snapshots: { { player: any, values: { any } } } = {}
	local instances: { any } = {}
	local network = {
		Input = {
			On = function(callback: (any, string) -> ())
				inputHandler = callback
			end,
		},
		Snapshot = {
			Fire = function(player: any, ...)
				table.insert(snapshots, { player = player, values = { ... } })
			end,
		},
	}

	local agent = {
		starts = {},
		pendingInput = false,
	}
	function agent.start(mode: Round.Mode, opponent: Round.Opponent): Round.State
		local state = Round.new(mode, opponent)
		agent.pendingInput = true
		table.insert(agent.starts, { mode = mode, opponent = opponent, state = state })
		return state
	end
	function agent.prepareStep(state: Round.State)
		if agent.pendingInput then
			agent.pendingInput = false
			Round.input(state, "Rear", "Right", nil)
		end
	end
	function agent.finishStep(_state: Round.State, _livesBefore: number) end

	local live = {
		starts = {},
		phase = "connecting",
		realtime = false,
	}
	function live.start(mode: Round.Mode, opponent: Round.Opponent): Round.State
		local state = Round.new(mode, opponent)
		live.phase = "connecting"
		live.realtime = false
		table.insert(live.starts, { mode = mode, opponent = opponent, state = state })
		return state
	end
	function live.prepareStep(_state: Round.State) end
	function live.finishStep(_state: Round.State, _livesBefore: number) end
	function live.heartbeatEnabled(state: Round.State): boolean
		if state.status ~= "Running" then
			return false
		end
		if live.phase == "failed" then
			return true
		end
		return live.realtime and live.phase ~= "connecting"
	end
	function live.status(_state: Round.State): string
		return live.phase
	end

	local serverFolder = {
		Lobby = lobbyToken,
	}
	function serverFolder:FindFirstChild(name: string)
		if name == "AgentMatch" then
			return agentToken
		end
		if name == "LiveMatch" then
			return liveToken
		end
		return nil
	end

	local replicatedStorage = {
		ActionBus = { InputJournal = InputJournal },
		Shared = {
			Round = roundToken,
			generated = {
				TandemNetworkServer = networkToken,
			},
		},
	}
	local playerAdded = signal()
	local playerRemoving = signal()
	local heartbeat = signal()
	local playersList: { any } = {}
	local players = {
		PlayerAdded = playerAdded.instance,
		PlayerRemoving = playerRemoving.instance,
	}
	function players:GetPlayers()
		return playersList
	end
	local runService = {
		Heartbeat = heartbeat.instance,
	}
	function runService:IsStudio(): boolean
		return studio
	end
	local gameService = {}
	function gameService:GetService(name: string)
		if name == "Players" then
			return players
		end
		if name == "ReplicatedStorage" then
			return replicatedStorage
		end
		if name == "RunService" then
			return runService
		end
		return nil
	end

	local function localRequire(target: any)
		if target == InputJournal then
			return InputJournal
		end
		if target == roundToken then
			return Round
		end
		if target == networkToken then
			return network
		end
		if target == lobbyToken then
			return Lobby
		end
		if target == agentToken then
			return agent
		end
		if target == liveToken then
			return live
		end
		error(`unexpected require {tostring(target)}`)
	end

	local enum = {
		DevTouchMovementMode = { Scriptable = "TouchScriptable" },
		DevComputerMovementMode = { Scriptable = "ComputerScriptable" },
	}
	local source = fs.readFile("games/tandem-rails/src/server/main.server.luau")
	local chunk = luau.load(source, {
		debugName = "TandemRailsServerMain",
		environment = {
			game = gameService,
			Instance = {
				new = function(className: string)
					local instance = {
						ClassName = className,
						destroyed = false,
					}
					function instance:Invoke(...: any)
						if self.OnInvoke ~= nil then
							return self.OnInvoke(...)
						end
					end
					function instance:Destroy()
						self.destroyed = true
					end
					table.insert(instances, instance)
					return instance
				end,
			},
			require = localRequire,
			script = { Parent = serverFolder },
			Enum = enum,
		},
	})
	chunk()

	local rig = {
		players = playersList,
		snapshots = snapshots,
		agent = agent,
		live = live,
	}
	function rig.addPlayer(): any
		local player = {}
		table.insert(playersList, player)
		return player
	end
	function rig.input(player: any, action: string)
		local handler = inputHandler
		assert(handler ~= nil, "server input handler is registered")
		handler(player, action)
	end
	function rig.pump(dt: number)
		heartbeat.fire(dt)
	end
	function rig.removePlayer(player: any)
		local index = table.find(playersList, player)
		if index ~= nil then
			table.remove(playersList, index)
		end
		playerRemoving.fire(player)
	end
	function rig.latest(player: any): { any }
		for index = #snapshots, 1, -1 do
			local snapshot = snapshots[index]
			if snapshot.player == player then
				return snapshot.values
			end
		end
		error("expected a snapshot for the player")
	end
	function rig.seat(...: any): any
		for _, instance in instances do
			if instance.Name == "TestSeat" then
				return instance:Invoke(...)
			end
		end
		error("missing test seat")
	end
	function rig.readInputs(): { any }
		for _, instance in instances do
			if instance.Name == "ReadInputs" and not instance.destroyed then
				return instance:Invoke()
			end
		end
		error("expected the server input journal reader")
	end
	return rig
end

return function(test: Test)
	test("Studio server seat shares human inputs, role visibility and lifecycle", function()
		assert(
			not pcall(loadServerMain(false).seat, "run", "Rear", "claim"),
			"test bridge must be absent outside Studio"
		)
		local rig = loadServerMain(true)
		local human = rig.addPlayer()
		rig.input(human, "JoinRider")
		rig.seat("run", "Rear", "claim")
		assert(not pcall(rig.seat, "other", "Rear", "input", "JoinRider"), "another run cannot control this seat")
		rig.seat("run", "Rear", "input", "JoinRider")
		rig.input(human, "StartHybrid")
		rig.pump(0.1)
		local view = rig.seat("run", "Rear", "observe")
		assert(
			view.role == "Rear" and view.elapsed > 0 and view.nextLane == nil,
			"Rear sees its own running state without Front route cues"
		)
		rig.seat("run", "Rear", "input", "Right")
		local rows = rig.readInputs()
		assert(
			rows[#rows].role == "Rear" and rows[#rows].action == "Right",
			"server seat actions must reach the shared journal"
		)
		rig.seat("run", "Rear", "release")
		assert(not pcall(rig.seat, "run", "Rear", "observe"), "released seats cannot observe")
	end)
	test("live spectator snapshots distinguish inference status from round status", function()
		local rig = loadServerMain(true)
		local owner = rig.addPlayer()
		rig.input(owner, "WatchLive")
		assert(#rig.live.starts == 1, "WatchLive starts the live match module")
		assert(rig.live.starts[1].mode == "Classic", "live inference preserves the selected mode")
		assert(rig.live.starts[1].opponent == "Attacker", "live inference replaces only the inert CPU opponent")
		rig.pump(0.1)
		local snapshot = rig.latest(owner)
		assert(snapshot[5] == "Running", "the simulated round is running")
		assert(snapshot[6] == "Spectator", "the live match is spectator-only")
		assert(snapshot[31] == "live", "snapshot identifies the live stream")
		assert(snapshot[32] == "connecting", "snapshot carries the inference connection state")
		assert(snapshot[1] == 0, "an unarmed live inference clock stays paused")

		rig.live.phase = "live"
		rig.live.realtime = true
		rig.pump(0.1)
		snapshot = rig.latest(owner)
		assert(snapshot[1] > 0, "an armed realtime live match uses the server heartbeat")

		rig.live.phase = "failed"
		rig.pump(0.1)
		snapshot = rig.latest(owner)
		assert(snapshot[5] == "Running", "inference failure does not turn the round into a loss")
		assert(snapshot[32] == "failed", "inference failure remains separate spectator metadata")
	end)

	test("replay spectator snapshots stay distinct from live spectator snapshots", function()
		local rig = loadServerMain(true)
		local owner = rig.addPlayer()
		rig.input(owner, "WatchAI")
		assert(#rig.agent.starts == 1, "WatchAI starts the replay module")
		assert(#rig.live.starts == 0, "WatchAI does not start live inference")
		rig.pump(0.1)
		local snapshot = rig.latest(owner)
		assert(snapshot[31] == "replay", "snapshot identifies the replay stream")
		assert(snapshot[32] == "", "replay has no live connection state")
		assert(snapshot[1] > 0, "the replay advances through the server heartbeat")
		assert(snapshot[2] == 3, "the replay input stream changes the observed match state")
		local inputs = rig.readInputs()
		assert(#inputs == 1, "the replay round attaches the server input journal")
		assert(inputs[1].role == "Rear" and inputs[1].action == "Right", "the journal records the replay input")

		rig.input(owner, "WatchAI")
		assert(#rig.agent.starts == 1, "a running replay is not restarted accidentally")
		rig.agent.starts[1].state.status = "Failed"
		rig.input(owner, "WatchAI")
		assert(#rig.agent.starts == 2, "the owner can rewatch after the replay ends")
		rig.pump(0.1)
		snapshot = rig.latest(owner)
		assert(snapshot[5] == "Running", "the replacement replay becomes the observed round")
		assert(#rig.readInputs() == 1, "the replacement replay starts a fresh input journal")
	end)

	test("live spectator is Studio only while replay remains available", function()
		local rig = loadServerMain(false)
		local owner = rig.addPlayer()
		rig.input(owner, "WatchLive")
		assert(#rig.live.starts == 0, "production servers never start live inference")
		rig.input(owner, "WatchAI")
		assert(#rig.agent.starts == 1, "the recorded replay remains separate")
	end)

	test("spectator stream controls cannot replace an ongoing human match", function()
		local rig = loadServerMain(true)
		local front = rig.addPlayer()
		local watcher = rig.addPlayer()
		rig.input(front, "JoinRider")
		rig.input(front, "StartClassic")
		rig.pump(0.1)
		local before = rig.latest(front)
		assert(before[5] == "Running", "the human match is running")

		rig.input(watcher, "WatchAI")
		rig.input(watcher, "WatchLive")
		rig.input(watcher, "ExitSpectator")
		rig.input(watcher, "Right")
		rig.pump(0.1)
		local after = rig.latest(front)
		assert(#rig.agent.starts == 0, "a spectator cannot start replay over a human match")
		assert(#rig.live.starts == 0, "a spectator cannot start live inference over a human match")
		assert(after[1] > before[1], "the human match keeps stepping")
		assert(after[17] == before[17] and after[24] == before[24], "the human mode and opponent are unchanged")
		assert(after[31] == "", "the human match does not become a spectator stream")
	end)

	test("live retry and exit belong to the owner and extra ready or spectator input cannot hijack", function()
		local rig = loadServerMain(true)
		local owner = rig.addPlayer()
		local other = rig.addPlayer()
		rig.input(owner, "WatchLive")
		assert(#rig.live.starts == 1, "owner starts the first live match")

		rig.input(other, "Ready")
		rig.input(other, "JoinRider")
		rig.input(other, "WatchLive")
		rig.input(other, "WatchAI")
		rig.input(owner, "Ready")
		rig.input(other, "ExitSpectator")
		rig.pump(0.1)
		local snapshot = rig.latest(owner)
		assert(snapshot[6] == "Spectator", "Ready does not pull anyone out of the live spectator stream")
		assert(snapshot[31] == "live", "another spectator cannot stop or replace the stream")
		assert(#rig.live.starts == 1, "extra input does not restart the live match")
		assert(#rig.agent.starts == 0, "another spectator cannot replace live inference with replay")

		rig.input(owner, "WatchLive")
		assert(#rig.live.starts == 1, "an active live match is not restarted accidentally")
		rig.live.phase = "failed"
		rig.input(owner, "WatchLive")
		assert(#rig.live.starts == 2, "the owner can retry after live inference fails")

		rig.input(owner, "ExitSpectator")
		rig.pump(0.1)
		snapshot = rig.latest(owner)
		assert(snapshot[31] == "", "the owner can exit the spectator stream")
		rig.input(owner, "Ready")
		rig.pump(0.1)
		snapshot = rig.latest(owner)
		assert(snapshot[6] == "Front", "ready works again after an explicit spectator exit")
	end)

	test("cat seat cannot enter a running CPU rider match as an inactive opponent", function()
		local rig = loadServerMain(true)
		local front = rig.addPlayer()
		local cat = rig.addPlayer()
		rig.input(front, "JoinRider")
		rig.input(front, "StartClassic")
		rig.pump(0.1)
		rig.input(cat, "JoinCat")
		rig.pump(0.1)
		assert(rig.latest(cat)[6] == "Spectator", "a late cat join does not enter the running CPU round")
		assert(rig.latest(front)[24] == "CPU", "the running opponent contract is not swapped mid-match")
	end)

	test("a vacant controlled cat seat can be refilled without changing the running opponent", function()
		local rig = loadServerMain(true)
		local front = rig.addPlayer()
		local cat = rig.addPlayer()
		rig.input(front, "JoinRider")
		rig.input(cat, "JoinCat")
		rig.input(front, "StartClassic")
		rig.pump(0.1)
		rig.input(cat, "Watch")
		rig.pump(0.1)
		assert(rig.latest(cat)[6] == "Spectator", "the cat can temporarily leave the seat")
		rig.input(cat, "JoinCat")
		rig.pump(0.1)
		assert(rig.latest(cat)[6] == "Cat", "the controlled cat seat can be refilled")
		assert(rig.latest(cat)[24] == "Attacker", "refilling the seat does not swap the running opponent")
	end)

	test("results keep the played seat until the next round rotates all three players", function()
		local rig = loadServerMain(true)
		local first, second, third = rig.addPlayer(), rig.addPlayer(), rig.addPlayer()
		rig.input(first, "JoinRider")
		rig.input(second, "JoinRider")
		rig.input(third, "JoinCat")
		rig.input(first, "ToggleRotation")
		rig.input(first, "StartClassic")
		for index, role in { "Front", "Rear", "Cat" } do
			rig.pump(76)
			local result = rig.latest(first)
			assert(result[5] == "Failed" or result[5] == "Clear", "round ended")
			assert(result[6] == role and result[30] == index, "results keep the playing role")
			rig.input(first, "Restart")
		end
		rig.pump(0.2)
		assert(rig.latest(first)[6] == "Front" and rig.latest(first)[30] == 1, "cycle restarts after three rounds")
	end)

	test("solo cat starts controlled and opposing cat cannot restart or swap the match", function()
		local rig = loadServerMain(true)
		local front = rig.addPlayer()
		local cat = rig.addPlayer()
		rig.input(front, "JoinRider")
		rig.input(cat, "JoinCat")
		rig.input(front, "StartClassic")
		rig.pump(0.5)
		local snapshot = rig.latest(front)
		assert(snapshot[5] == "Running", "the versus round starts")
		assert(snapshot[24] == "Attacker", "a seated cat switches CPU to Attacker")
		local elapsedBefore = snapshot[1]

		rig.input(cat, "NextOpponent")
		rig.input(cat, "Restart")
		rig.pump(0.1)
		snapshot = rig.latest(front)
		assert(snapshot[1] > elapsedBefore, "the opposing cat cannot restart a running match")
		assert(snapshot[24] == "Attacker", "the opposing cat cannot swap the running opponent")

		rig.input(front, "Restart")
		rig.pump(0.1)
		snapshot = rig.latest(front)
		assert(snapshot[1] > elapsedBefore, "a rider cannot reset an opponent's match")

		local soloRig = loadServerMain(true)
		local soloCat = soloRig.addPlayer()
		soloRig.input(soloCat, "JoinCat")
		soloRig.input(soloCat, "StartClassic")
		soloRig.pump(0.1)
		local soloSnapshot = soloRig.latest(soloCat)
		assert(soloSnapshot[24] == "Attacker", "solo JoinCat also avoids the inert CPU contract")
		assert(soloSnapshot[7] == true, "solo JoinCat keeps bot-filled riders active")
	end)
end
