--!nonstrict

-- Offline recording bridge. The bridge transports per-seat public snapshots and
-- applies primitive inputs; decision opportunities and input timing are owned by
-- the Python seat_protocol module in llm_match.py.
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")
local Round = require("../src/shared/Round")
local Decisions = require("../src/shared/SeatDecisions")

local state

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

local function seats()
	return {
		Front = Decisions.snapshot(state, "Front"),
		Rear = Decisions.snapshot(state, "Rear"),
		Cat = Decisions.snapshot(state, "Cat"),
	}
end

local function execute(command)
	if command.op == "new" then
		state = Round.new(command.mode, command.opponent)
		local initial = snapshot()
		initial.contract = { hasCatInput = type(Round.catInput) == "function", hasOpponent = state.opponent ~= nil }
		return initial
	end
	assert(type(state) == "table", "bridge has no round; send op=new first")
	if command.op == "seats" then
		return { seats = seats() }
	elseif command.op == "step" then
		Round.step(state, tonumber(command.dt) or 1 / 30, nil)
	elseif command.op == "input" then
		assert(
			Decisions.validInput(state, command.seat, command.action),
			`input {tostring(command.action)} is not available for {tostring(command.seat)}`
		)
		Round.input(state, command.seat, command.action, nil)
	elseif command.op == "catInput" then
		assert(type(Round.catInput) == "function", "Round.catInput is unavailable")
		assert(
			Decisions.validInput(state, "Cat", command.action),
			`cat input {tostring(command.action)} is not available`
		)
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
