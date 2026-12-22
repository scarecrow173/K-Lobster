--!nonstrict

local serde = require("@lune/serde")
local stdio = require("@lune/stdio")
local Round = require("../src/shared/Round")
local Decisions = require("../src/shared/SeatDecisions")

local state, tracker
local questions = {}

local function snapshot()
	return {
		status = state.status,
		finishReason = state.finishReason,
		elapsed = state.elapsed,
		lives = state.lives,
		coins = state.coins,
		score = Round.score(state),
		combo = state.combo,
		bonusScore = state.bonusScore,
		cat = state.cat,
		attackKind = state.attackKind,
		attackIndex = state.attackIndex,
		attackResolved = state.attackResolved,
	}
end

local function execute(command)
	if command.op == "new" then
		state = Round.new(command.mode, command.opponent)
		tracker = Decisions.new()
		questions = {}
		local initial = snapshot()
		initial.contract = { hasCatInput = type(Round.catInput) == "function", hasOpponent = state.opponent ~= nil }
		initial.timing = { catInterval = Decisions.catInterval, reaction = Decisions.reaction }
		return initial
	end
	assert(type(state) == "table", "bridge has no round; send op=new first")
	if command.op == "collect" then
		local batch = Decisions.collect(tracker, state)
		questions = {}
		for _, question in batch do
			questions[question.id] = question
		end
		return { questions = batch }
	elseif command.op == "schedule" then
		local question = questions[command.id]
		assert(question and table.find(question.actions, command.action), "unknown question or unavailable action")
		questions[command.id] = nil
		Decisions.schedule(tracker, state, question, command.action)
		local inputs = tracker.pendingInputs
		tracker.pendingInputs = {}
		return { inputs = inputs }
	elseif command.op == "step" then
		questions = {}
		Round.step(state, tonumber(command.dt) or 1 / 30, nil)
	elseif command.op == "input" then
		Round.input(state, command.seat, command.action, nil)
	elseif command.op == "catInput" then
		assert(type(Round.catInput) == "function", "Round.catInput is unavailable")
		Round.catInput(state, command.action)
	elseif command.op ~= "snapshot" then
		error(`unknown bridge op: {tostring(command.op)}`)
	end
	return snapshot()
end

while true do
	local line = stdio.readLine()
	if line == nil or line == "" then
		break
	end
	local ok, result = xpcall(function()
		return execute(serde.decode("json", line))
	end, debug.traceback)
	if ok then
		print(serde.encode("json", { ok = true, state = result }))
	else
		print(serde.encode("json", { ok = false, error = tostring(result) }))
	end
end
