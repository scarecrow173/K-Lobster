--!nonstrict

local serde = require("@lune/serde")
local stdio = require("@lune/stdio")
local Round = require("../src/shared/Round")
local Config = require("../src/shared/GameConfig")

local state = nil

local function pingCopy(ping)
	if type(ping) ~= "table" then
		return { id = 0, text = "", at = 0 }
	end
	return {
		id = ping.id or 0,
		text = ping.text or "",
		at = ping.at or 0,
	}
end

local function catCopy(cat)
	if type(cat) ~= "table" then
		return nil
	end
	return {
		lane = cat.lane,
		cooldown = cat.cooldown,
		trapLane = cat.trapLane,
		trapAt = cat.trapAt,
		energy = cat.energy,
	}
end

local function rowCopy(row)
	return {
		time = row.time,
		targetLane = row.targetLane,
		blocked = row.blocked,
		coinLane = row.coinLane,
		bonusLane = row.bonusLane,
		window = row.window,
		reward = row.reward,
		heal = row.heal,
		segment = row.segment,
		course = row.course,
	}
end

local function offers()
	local index = Round.decision(state)
	if index == 0 or not Round.isCourseMode(state.mode) then
		return {}
	end
	local result = {}
	for _, choice in { "Risk", "Steady", "Recover" } do
		local difficulty, reward = Round.projectedLevel(state.mode, state.level, choice)
		table.insert(result, {
			choice = choice,
			level = difficulty,
			rewardLevel = reward,
			coinsPerNormalRow = Config.SegmentRewards[reward],
			healingRows = Config.SegmentHealRows[reward],
		})
	end
	return result
end

local function snapshot()
	local rows = {}
	for index, row in state.rows do
		rows[index] = rowCopy(row)
	end
	local decision = Round.decision(state)
	return {
		mode = state.mode,
		opponent = state.opponent,
		elapsed = state.elapsed,
		status = state.status,
		finishReason = state.finishReason,
		lane = state.lane,
		lanePosition = state.lanePosition,
		lives = state.lives,
		coins = state.coins,
		combo = state.combo,
		bonusScore = state.bonusScore,
		score = Round.score(state),
		segment = state.segment,
		level = state.level,
		course = state.course,
		history = state.history,
		selection = state.selection,
		preference = state.preference,
		jumpUntil = state.jumpUntil,
		guardUntil = state.guardUntil,
		cooldownUntil = state.cooldownUntil,
		attackKind = state.attackKind,
		attackIndex = state.attackIndex,
		attackTelegraphAt = state.attackTelegraphAt,
		attackImpactAt = state.attackImpactAt,
		attackResolved = state.attackResolved,
		returnAt = state.returnAt,
		rows = rows,
		nextRow = state.nextRow,
		pings = {
			Front = pingCopy(state.pings and state.pings.Front),
			Rear = pingCopy(state.pings and state.pings.Rear),
		},
		cat = catCopy(state.cat),
		decision = decision,
		decisionEnd = if decision > 0 then Round.decisionEnd(decision) else 0,
		offers = offers(),
		contract = {
			hasCatInput = type(Round.catInput) == "function",
			hasOpponent = state.opponent ~= nil,
		},
	}
end

local function execute(command)
	if command.op == "new" then
		state = Round.new(command.mode, command.opponent)
		return snapshot()
	end
	assert(type(state) == "table", "bridge has no round; send op=new first")
	if command.op == "step" then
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
