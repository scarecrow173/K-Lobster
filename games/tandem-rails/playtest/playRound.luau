--!nonstrict

local serde = require("@lune/serde")
local stdio = require("@lune/stdio")
local Round = require("../src/shared/Round")
local Config = require("../src/shared/GameConfig")
local policy = require("./policy")

local DT = 1 / 30
local TIME_EPSILON = 1e-9
local ROLE_ORDER = { "Front", "Rear", "Cat" }

return function(trial)
	local players, offset = trial.players, trial.offset
	local controllers = trial.controllers or { Front = "agent", Rear = "agent" }
	local recording = trial.recording or {}
	local opponent = trial.opponent
	local controlledCat = controllers.Cat ~= nil and controllers.Cat ~= "cpu"
	local state = Round.new(trial.variant, if controlledCat then opponent else nil)
	local events, pending = {}, {}
	local hazards = 0
	local hits, heals = 0, 0
	local lanes = { [-1] = "Left", [0] = "Center", [1] = "Right" }

	if trial.intro == "intro" then
		local view = {
			elapsed = state.elapsed,
			lives = state.lives,
			score = Round.score(state),
			combo = state.combo,
			lane = lanes[state.lane],
			level = state.level,
		}
		print(serde.encode("json", { event = "start", view = view }))
		assert(string.gsub(stdio.readLine(), "%s+$", "") == "Ready", "expected initial plans")
	end

	local function record(role, kind, value)
		table.insert(events, { role = role, at = state.elapsed, kind = kind, value = value })
	end

	local cpuFront = controllers.Front == "cpu"
	local cpuRear = controllers.Rear == "cpu"
	local bothCpu = cpuFront and cpuRear
	local cpuBot = if cpuFront then "Front" elseif cpuRear then "Rear" else nil

	state.recordInput = function(_, seat, action)
		record(seat, "input", action)
	end

	local function input(seat, action)
		if seat == "Cat" then
			Round.catInput(state, action)
		else
			Round.input(state, seat, action, cpuBot)
		end
	end

	local agentRoles = {}
	local fixedPlayers = {}
	for _, role in ROLE_ORDER do
		if controllers[role] == "agent" then
			table.insert(agentRoles, role)
		elseif controllers[role] == "fixed-policy" then
			fixedPlayers[role] = policy(role, players[role], offset, function(kind, value)
				record(role, kind, value)
			end)
		end
	end

	local function policyView(role)
		if role == "Cat" then
			return Round.catView(state)
		end
		local view = Round.riderView(state, role)
		local ping = state.pings[role]
		local warning = Round.attackName(state) ~= ""
		view.ping = ""
		local impact = if role == "Front" and warning then state.attackImpactAt - ping.at else 0
		if ping.id > 0 and state.elapsed - ping.at < Config.pingDuration(impact) then
			view.ping = ping.text
			if role == "Front" and warning then
				view.ping ..= string.format(" %.1f", state.attackImpactAt - state.elapsed)
			end
		end
		return view
	end

	local function applyPending()
		for i = #pending, 1, -1 do
			local item = pending[i]
			if item.at <= state.elapsed then
				input(item.role, item.action)
				table.remove(pending, i)
			end
		end
	end

	local recordingIndex = 1
	local function applyRecording()
		while recordingIndex <= #recording do
			local item = recording[recordingIndex]
			if item.at > state.elapsed + TIME_EPSILON then
				break
			end
			input(item.seat, item.action)
			recordingIndex += 1
		end
	end

	local function runFixedPolicies(tick)
		if tick % 2 ~= 0 then
			return
		end
		local views = {}
		for role in fixedPlayers do
			views[role] = policyView(role)
		end
		for _, role in ROLE_ORDER do
			local fixed = fixedPlayers[role]
			if fixed then
				fixed(views[role], function(action)
					input(role, action)
				end)
			end
		end
	end

	local function observe()
		if #agentRoles == 0 then
			return
		end
		local seats = {}
		for _, role in agentRoles do
			seats[role] = if role == "Cat" then Round.catView(state) else Round.riderView(state, role)
		end
		print(serde.encode("json", { seats = seats }))
		local line = stdio.readLine()
		assert(type(line) == "string" and line ~= "", "expected seat commands")
		local commands = serde.decode("json", line)
		assert(type(commands) == "table", "seat commands must be a list")
		for _, command in commands do
			assert(
				type(command) == "table" and controllers[command.role] == "agent",
				"seat command for an uncontrolled seat"
			)
			if command.read then
				record(command.role, "read", command.read)
			end
			assert(type(command.action) == "string", "seat command action must be a string")
			record(command.role, "decisionInput", command.action)
			assert(type(command.inputs) == "table", "seat command inputs must be a list")
			for _, item in command.inputs do
				assert(
					type(item) == "table" and type(item[1]) == "number" and type(item[2]) == "string",
					"scheduled inputs must be delay/action pairs"
				)
				table.insert(pending, { at = state.elapsed + item[1], role = command.role, action = item[2] })
			end
		end
	end

	local tick = 0

	while state.status == "Running" do
		applyPending()
		applyRecording()
		runFixedPolicies(tick)
		observe()
		local lives, segment, preference = state.lives, state.segment, state.preference
		local row, attack, coins, pendingReturn = state.nextRow, state.attackIndex, state.coins, state.returnAt
		Round.step(state, DT, cpuBot, bothCpu)
		local returned = pendingReturn and not state.returnAt
		if row ~= state.nextRow or attack ~= state.attackIndex or returned then
			local damage = math.max(0, lives - state.lives)
			hazards += 1
			record("team", if returned then "return" elseif row ~= state.nextRow then "row" else "attack", damage)
			if state.mode ~= "Classic" then
				record("team", "combo", state.combo)
				if row ~= state.nextRow and state.rows[row].bonusLane ~= nil then
					record("team", "forkCoins", state.coins - coins)
					if state.returnAt then
						record("team", "challenge", state.returnAt)
					end
				end
			end
		end

		if state.segment ~= segment then
			record("team", "partnerVote", preference)
			record("team", "course", state.course)
			record("team", "level", state.level)
		end
		if state.lives < lives then
			hits += lives - state.lives
			record("team", "damage", lives - state.lives)
		elseif state.lives > lives then
			heals += state.lives - lives
			record("team", "heal", state.lives - lives)
		end
		tick += 1
		assert(tick <= Config.Duration * 30 + 2, "round exceeded duration")
	end

	return {
		id = trial.id,
		initialLives = Config.Lives,
		hazards = hazards,
		clear = state.status == "Clear",
		status = state.status,
		finishReason = state.finishReason,
		mode = state.mode,
		opponent = state.opponent,
		elapsed = state.elapsed,
		lives = state.lives,
		coins = state.coins,
		score = Round.score(state),
		bonusScore = state.bonusScore,
		hits = hits,
		heals = heals,
		events = events,
	}
end
