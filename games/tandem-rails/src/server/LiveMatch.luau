--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Round = require(ReplicatedStorage.Shared.Round)
local Decisions = require(ReplicatedStorage.Shared.SeatDecisions)
local FIXED_DT = Decisions.dt
local TIME_EPSILON = Decisions.epsilon
type Question = Decisions.Question
type Status = "connecting" | "failed" | "live"

type Controller = {
	realtime: boolean,
	expired: { string },
	serial: number,
	phase: Status,
	accumulator: number,
	tracker: Decisions.Tracker,
	events: { any },
	hits: number,
	heals: number,
	pendingQuestions: { Question },
	questionById: { [string]: Question },
}

local controllers: { [Round.State]: Controller } = {}
setmetatable(controllers, { __mode = "k" })

local controllerSerial = 0

local LiveMatch = {}

local function round3(value: number): number
	return math.floor(value * 1000 + 0.5) / 1000
end

local function fail(controller: Controller, reason: string?)
	if controller.phase ~= "failed" then
		warn(`[LiveMatch] {reason or "unknown live match failure"}`)
	end
	controller.phase = "failed"
end

local function applyDueInputs(controller: Controller, state: Round.State)
	while
		#controller.tracker.pendingInputs > 0
		and controller.tracker.pendingInputs[1].at <= state.elapsed + TIME_EPSILON
	do
		local input = table.remove(controller.tracker.pendingInputs, 1)
		if state.status == "Running" then
			table.insert(
				controller.events,
				{ at = state.elapsed, role = input.seat, kind = "input", value = input.action }
			)
			if input.seat == "Cat" then
				Round.catInput(state, input.action)
			else
				Round.input(state, input.seat :: Round.Role, input.action, nil)
			end
		end
	end
end

local function publicQuestion(question: Question): Question
	return {
		id = question.id,
		deadline = question.deadline,
		seat = question.seat,
		event = question.event,
		actions = table.clone(question.actions),
		opportunity = table.clone(question.opportunity),
		view = table.clone(question.view),
	}
end

local function waitingForDriver(controller: Controller): boolean
	return not controller.realtime and controller.phase ~= "failed" and #controller.pendingQuestions > 0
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

local function queueQuestions(controller: Controller, questions: { Question })
	for _, question in questions do
		controller.questionById[question.id] = question
		table.insert(controller.pendingQuestions, question)
	end
end

local function findQuestion(questionId: string): (Round.State?, Controller?, Question?)
	for state, controller in controllers do
		local question = controller.questionById[questionId]
		if question ~= nil then
			return state, controller, question
		end
	end
	return nil, nil, nil
end

local function removeQuestion(controller: Controller, question: Question)
	controller.questionById[question.id] = nil
	for index, candidate in controller.pendingQuestions do
		if candidate.id == question.id then
			table.remove(controller.pendingQuestions, index)
			return
		end
	end
end

function LiveMatch.pendingQuestions(state: Round.State?, realtime: boolean?): { [string]: any }
	local target, controller = resolveController(state)
	if target == nil or controller == nil then
		return {
			active = false,
			status = "connecting",
			roundStatus = "",
			elapsed = 0,
			questions = {},
		}
	end
	if realtime and controller.phase == "connecting" then
		controller.realtime = true
		controller.phase = "live"
	end
	local questions: { Question } = {}
	for _, question in controller.pendingQuestions do
		table.insert(questions, publicQuestion(question))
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
		questions = questions,
	}
end

function LiveMatch.submitAction(questionId: string, action: string): (boolean, string?)
	if type(questionId) ~= "string" or type(action) ~= "string" then
		return false, "question id and action must be strings"
	end
	local state, controller, question = findQuestion(questionId)
	if state == nil or controller == nil or question == nil then
		return false, "unknown pending question"
	end
	if state.status ~= "Running" then
		return false, "the round is not running"
	end
	if controller.phase == "failed" then
		return false, "the live match has failed"
	end
	if table.find(question.actions, action) == nil then
		return false, `action {action} is not available for {question.id}`
	end
	local scheduleOk, scheduleError = pcall(function()
		Decisions.schedule(controller.tracker, state, question, action)
	end)
	if not scheduleOk then
		fail(controller, `live input scheduling failed: {tostring(scheduleError)}`)
		return false, "live input scheduling failed"
	end
	removeQuestion(controller, question)
	if controller.phase == "connecting" then
		controller.phase = "live"
	end
	return true, nil
end

local function contractAvailable(state: Round.State): boolean
	return type(Round.input) == "function"
		and type(Round.catInput) == "function"
		and type((state :: any).cat) == "table"
end

local function updateLiveSeats(controller: Controller, state: Round.State)
	applyDueInputs(controller, state)
	if controller.realtime then
		for index = #controller.pendingQuestions, 1, -1 do
			local question = controller.pendingQuestions[index]
			if state.elapsed + TIME_EPSILON >= question.deadline then
				table.insert(controller.expired, question.id)
				removeQuestion(controller, question)
			end
		end
	end
	if controller.phase == "failed" or waitingForDriver(controller) or state.status ~= "Running" then
		return
	end
	if not contractAvailable(state) then
		fail(controller, "Round live three-seat contract is unavailable")
		return
	end
	local collectOk, questions = pcall(function()
		return Decisions.collect(controller.tracker, state)
	end)
	if not collectOk then
		fail(controller, `public observation failed: {tostring(questions)}`)
		return
	end
	if #questions > 0 then
		queueQuestions(controller, questions)
	end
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
		phase = phase,
		accumulator = 0,
		tracker = Decisions.new(),
		events = {},
		hits = 0,
		heals = 0,
		pendingQuestions = {},
		questionById = {},
	}
	return state
end

function LiveMatch.step(state: Round.State, dt: number)
	local controller = controllers[state]
	if controller == nil or state.status ~= "Running" or dt <= 0 then
		return
	end
	updateLiveSeats(controller, state)
	if waitingForDriver(controller) then
		return
	end
	controller.accumulator += dt
	while controller.accumulator >= FIXED_DT and state.status == "Running" do
		controller.accumulator -= FIXED_DT
		local lives = state.lives
		Round.step(state, FIXED_DT, nil)
		local delta = state.lives - lives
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
		updateLiveSeats(controller, state)
		if waitingForDriver(controller) then
			break
		end
	end
end

function LiveMatch.status(state: Round.State): string
	local controller = controllers[state]
	if controller == nil then
		return "failed"
	end
	return controller.phase
end

return LiveMatch
