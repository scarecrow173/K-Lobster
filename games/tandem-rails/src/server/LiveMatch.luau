--!strict

-- Solo live spectator match. The module transports per-seat public snapshots and
-- applies validated primitive inputs at their scheduled round times. Decision
-- opportunities, deadlines and input chains are owned by the Python driver
-- (seat_protocol); this module enforces only the input contract and the clock.
--
-- Clock modes: a paused match advances exactly one fixed tick per driver poll,
-- so round time freezes while the driver is answering. A realtime match follows
-- the server heartbeat and rejects input batches whose decision deadline passed.

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Round = require(ReplicatedStorage.Shared.Round)
local Decisions = require(ReplicatedStorage.Shared.SeatDecisions)
local FIXED_DT = Decisions.dt
local TIME_EPSILON = Decisions.epsilon
type Status = "connecting" | "failed" | "live"
type Seat = "Front" | "Rear" | "Cat"

type TimedInput = {
	at: number,
	seat: Seat,
	action: string,
}

type Controller = {
	realtime: boolean,
	expired: { string },
	answered: { [string]: boolean },
	serial: number,
	phase: Status,
	accumulator: number,
	events: { any },
	hits: number,
	heals: number,
	inputs: { TimedInput },
}

local controllers: { [Round.State]: Controller } = {}
setmetatable(controllers, { __mode = "k" })

local controllerSerial = 0

local LiveMatch = {}

local function round3(value: number): number
	return math.floor(value * 1000 + 0.5) / 1000
end

local function applyDue(controller: Controller, state: Round.State)
	while #controller.inputs > 0 and controller.inputs[1].at <= state.elapsed + TIME_EPSILON do
		local input = table.remove(controller.inputs, 1)
		if state.status == "Running" then
			table.insert(
				controller.events,
				{ at = state.elapsed, role = input.seat, kind = "input", value = input.action }
			)
			Decisions.apply(state, input.seat, input.action)
		end
	end
end

local function prepareControllerStep(controller: Controller, state: Round.State)
	applyDue(controller, state)
end

local function finishControllerStep(controller: Controller, state: Round.State, livesBefore: number)
	local delta = state.lives - livesBefore
	if delta ~= 0 then
		controller.hits += math.max(0, -delta)
		controller.heals += math.max(0, delta)
		table.insert(controller.events, {
			at = state.elapsed,
			role = "team",
			kind = if delta > 0 then "heal" else "damage",
			value = math.abs(delta),
		})
	end
	applyDue(controller, state)
end

local function stepTick(controller: Controller, state: Round.State)
	prepareControllerStep(controller, state)
	local livesBefore = state.lives
	Round.step(state, FIXED_DT, nil)
	finishControllerStep(controller, state, livesBefore)
end

local function advance(controller: Controller, state: Round.State, dt: number)
	controller.accumulator += dt
	while controller.accumulator >= FIXED_DT and state.status == "Running" do
		controller.accumulator -= FIXED_DT
		stepTick(controller, state)
	end
end

local function latestController(): (Round.State?, Controller?)
	local latestState: Round.State? = nil
	local latest: Controller? = nil
	local latestSerial = 0
	for state, controller in controllers do
		if controller.serial > latestSerial then
			latestState = state
			latest = controller
			latestSerial = controller.serial
		end
	end
	return latestState, latest
end

local function resolveController(state: Round.State?): (Round.State?, Controller?)
	if state ~= nil then
		return state, controllers[state]
	end
	return latestController()
end

local function inactivePacket()
	return {
		active = false,
		status = "connecting",
		roundStatus = "",
		elapsed = 0,
		seats = {},
	}
end

function LiveMatch.pendingQuestions(state: Round.State?, realtime: boolean?): { [string]: any }
	local target, controller = resolveController(state)
	if target == nil or controller == nil then
		return inactivePacket()
	end
	if realtime and controller.phase == "connecting" then
		controller.realtime = true
		controller.phase = "live"
	end
	if not realtime and not controller.realtime and target.status == "Running" then
		-- Paused matches advance exactly one fixed tick per driver poll. Round
		-- time cannot pass while the driver is answering a question.
		stepTick(controller, target)
	end
	return {
		active = true,
		mode = target.mode,
		opponent = target.opponent,
		result = if target.status == "Running"
			then nil
			else {
				clear = target.status == "Clear",
				mode = target.mode,
				elapsed = target.elapsed,
				score = Round.score(target),
				lives = target.lives,
				coins = target.coins,
				bonusScore = target.bonusScore,
				hits = controller.hits,
				heals = controller.heals,
				events = controller.events,
			},
		matchId = controller.serial,
		realtime = controller.realtime,
		expired = controller.expired,
		status = controller.phase,
		roundStatus = target.status,
		elapsed = round3(target.elapsed),
		seats = {
			Front = Decisions.snapshot(target, "Front"),
			Rear = Decisions.snapshot(target, "Rear"),
			Cat = Decisions.snapshot(target, "Cat"),
		},
	}
end

local function finiteNumber(value: any): boolean
	return type(value) == "number" and value == value and math.abs(value) ~= math.huge
end

function LiveMatch.submitAction(seat: any, payload: any): (boolean, string?)
	if type(seat) ~= "string" or type(payload) ~= "string" then
		return false, "seat and input payload must be strings"
	end
	if seat ~= "Front" and seat ~= "Rear" and seat ~= "Cat" then
		return false, `unknown live seat {seat}`
	end
	local state, controller = latestController()
	if state == nil or controller == nil then
		return false, "no live match is running"
	end
	if state.status ~= "Running" then
		return false, "the round is not running"
	end
	if controller.phase == "failed" then
		return false, "the live match has failed"
	end
	local decoded: any = nil
	local parseOk = pcall(function()
		decoded = game:GetService("HttpService"):JSONDecode(payload)
	end)
	if not parseOk or type(decoded) ~= "table" then
		return false, "input payload is not a JSON object"
	end
	local batch = decoded :: any
	local inputs = batch.inputs
	if type(inputs) ~= "table" then
		return false, "input payload lacks an inputs array"
	end
	local deadline = batch.deadline
	if not finiteNumber(deadline) then
		return false, "input batch deadline must be a finite number"
	end
	local label = batch.label
	if batch.matchId ~= controller.serial or type(label) ~= "string" or label == "" or controller.answered[label] then
		return false, "stale or duplicate decision"
	end
	local staged: { TimedInput } = {}
	for index, item in inputs do
		if type(item) ~= "table" or not finiteNumber(item.at) or type(item.action) ~= "string" then
			return false, `input {index} lacks a finite time and action`
		end
		if not Decisions.validInput(state, seat :: Seat, item.action) then
			return false, `input {item.action} is not available for {seat}`
		end
		table.insert(staged, { at = item.at, seat = seat :: Seat, action = item.action })
	end
	controller.answered[label] = true
	if state.elapsed + TIME_EPSILON > deadline then
		table.insert(controller.expired, label)
		return false, "decision deadline expired"
	end
	for _, input in staged do
		table.insert(controller.inputs, input)
	end
	table.sort(controller.inputs, function(left, right)
		return left.at < right.at
	end)
	if controller.phase == "connecting" then
		controller.phase = "live"
	end
	return true, nil
end

function LiveMatch.start(mode: Round.Mode, opponent: Round.Opponent): Round.State
	local state = Round.new(mode, opponent)
	local phase: Status = "connecting"
	if state.opponent == "CPU" then
		phase = "failed"
		warn("[LiveMatch] LiveMatch requires a controlled cat opponent")
	end
	controllerSerial += 1
	controllers[state] = {
		serial = controllerSerial,
		realtime = false,
		expired = {},
		answered = {},
		phase = phase,
		accumulator = 0,
		events = {},
		hits = 0,
		heals = 0,
		inputs = {},
	}
	return state
end

function LiveMatch.prepareStep(state: Round.State)
	local controller = controllers[state]
	if controller ~= nil then
		prepareControllerStep(controller, state)
	end
end

function LiveMatch.finishStep(state: Round.State, livesBefore: number)
	local controller = controllers[state]
	if controller ~= nil then
		finishControllerStep(controller, state, livesBefore)
	end
end

function LiveMatch.heartbeatEnabled(state: Round.State): boolean
	local controller = controllers[state]
	if controller == nil or state.status ~= "Running" then
		return false
	end
	if controller.phase == "failed" then
		-- A failed match never waits for its driver.
		return true
	end
	-- Paused matches follow driver polls; unarmed matches stay frozen.
	return controller.phase ~= "connecting" and controller.realtime
end

function LiveMatch.step(state: Round.State, dt: number)
	local controller = controllers[state]
	if controller == nil or dt <= 0 or not LiveMatch.heartbeatEnabled(state) then
		return
	end
	advance(controller, state, dt)
end

function LiveMatch.status(state: Round.State): string
	local controller = controllers[state]
	if controller == nil then
		return "failed"
	end
	return controller.phase
end

return LiveMatch
