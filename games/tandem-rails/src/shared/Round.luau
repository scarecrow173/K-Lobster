--!strict

local Config = require("./GameConfig")

export type Role = "Front" | "Rear"
export type Status = "Running" | "Clear" | "Failed"
export type Row = {
	time: number,
	targetLane: number,
	blocked: { number },
	coinLane: number,
}
export type Ping = {
	id: number,
	text: string,
	at: number,
}
export type PingBoxes = {
	Front: Ping,
	Rear: Ping,
}
export type State = {
	elapsed: number,
	lane: number,
	lanePosition: number,
	transitionFrom: number,
	transitionElapsed: number,
	lives: number,
	coins: number,
	status: Status,
	jumpUntil: number,
	guardUntil: number,
	cooldownUntil: number,
	invulnerableUntil: number,
	attackKind: string,
	attackIndex: number,
	attackTelegraphAt: number,
	attackImpactAt: number,
	attackResolved: boolean,
	rows: { Row },
	nextRow: number,
	pingSerial: number,
	pings: PingBoxes,
	botLaneTarget: number?,
	botLaneDue: number,
	botDefenseAction: string?,
	botDefenseDue: number,
	botCueRow: number,
	botCueAttack: number,
	finishReason: string,
}

local Round = {}

local function clampLane(lane: number): number
	return math.clamp(lane, -1, 1)
end

local function rows(): { Row }
	local result = {}
	local index = 0
	for time = Config.RowInterval, Config.Duration - 1, Config.RowInterval do
		index += 1
		local targetLane = ((index * 2) % 3) - 1
		local blocked = {}
		for lane = -1, 1 do
			if lane ~= targetLane then
				table.insert(blocked, lane)
			end
		end
		table.insert(result, {
			time = time,
			targetLane = targetLane,
			blocked = blocked,
			coinLane = targetLane,
		})
	end
	return result
end

local function attackAt(index: number): (string, number, number)
	local impact = Config.FirstAttackImpact + (index - 1) * Config.AttackInterval
	return if index % 2 == 1 then "Tackle" else "Punch", impact - Config.TelegraphDuration, impact
end

local function emptyPing(): Ping
	return { id = 0, text = "", at = 0 }
end

local function lanePingText(lane: number): string
	if lane < 0 then
		return "← 左"
	end
	if lane > 0 then
		return "→ 右"
	end
	return "↑ 中央"
end

local function defensePingText(action: string): string
	return if action == "Jump" then "ジャンプ！" else "ガード！"
end

function Round.new(): State
	local kind, telegraphAt, impactAt = attackAt(1)
	return {
		elapsed = 0,
		lane = 0,
		lanePosition = 0,
		transitionFrom = 0,
		transitionElapsed = Config.LaneTime,
		lives = Config.Lives,
		coins = 0,
		status = "Running",
		jumpUntil = 0,
		guardUntil = 0,
		cooldownUntil = 0,
		invulnerableUntil = 0,
		attackKind = kind,
		attackIndex = 1,
		attackTelegraphAt = telegraphAt,
		attackImpactAt = impactAt,
		attackResolved = false,
		rows = rows(),
		nextRow = 1,
		pingSerial = 0,
		pings = {
			Front = emptyPing(),
			Rear = emptyPing(),
		},
		botLaneTarget = nil,
		botLaneDue = 0,
		botDefenseAction = nil,
		botDefenseDue = 0,
		botCueRow = 0,
		botCueAttack = 0,
		finishReason = "",
	}
end

local function emitPing(state: State, recipient: Role, text: string)
	state.pingSerial += 1
	local ping = {
		id = state.pingSerial,
		text = text,
		at = state.elapsed,
	}
	if recipient == "Front" then
		state.pings.Front = ping
	else
		state.pings.Rear = ping
	end
end

local function beginLane(state: State, target: number)
	target = clampLane(target)
	if target == state.lane then
		return
	end
	state.transitionFrom = state.lanePosition
	state.transitionElapsed = 0
	state.lane = target
end

local function defenseDuration(action: string): number
	return if action == "Jump" then Config.JumpDuration else Config.GuardDuration
end

local function defend(state: State, action: string)
	if state.elapsed < state.cooldownUntil then
		return
	end
	if action == "Jump" then
		state.jumpUntil = state.elapsed + Config.JumpDuration
		state.guardUntil = 0
	elseif action == "Guard" then
		state.guardUntil = state.elapsed + Config.GuardDuration
		state.jumpUntil = 0
	end
	state.cooldownUntil = state.elapsed + Config.Cooldown
end

local function scheduleBotPingResponse(state: State, recipient: Role, action: string, lane: number?, bot: Role?)
	if bot ~= recipient then
		return
	end
	if bot == "Rear" and lane ~= nil then
		state.botLaneTarget = clampLane(lane)
		state.botLaneDue = state.elapsed + Config.BotDelay
	elseif bot == "Front" and (action == "Jump" or action == "Guard") then
		local duration = defenseDuration(action)
		state.botDefenseAction = action
		state.botDefenseDue = math.max(state.elapsed + Config.BotDelay, state.attackImpactAt - duration + 0.08)
	end
end

function Round.input(state: State, role: Role, action: string, bot: Role?)
	if state.status ~= "Running" then
		return
	end
	if role ~= "Front" and role ~= "Rear" then
		return
	end
	if bot == role then
		return
	end

	if role == "Front" then
		if action == "Jump" or action == "Guard" then
			defend(state, action)
		elseif action == "PingLeft" or action == "PingCenter" or action == "PingRight" then
			local lane = if action == "PingLeft" then -1 elseif action == "PingRight" then 1 else 0
			emitPing(state, "Rear", lanePingText(lane))
			scheduleBotPingResponse(state, "Rear", "Lane", lane, bot)
		end
	else
		if action == "Left" then
			beginLane(state, state.lane - 1)
		elseif action == "Right" then
			beginLane(state, state.lane + 1)
		elseif action == "PingJump" or action == "PingGuard" then
			local defense = if action == "PingJump" then "Jump" else "Guard"
			emitPing(state, "Front", defensePingText(defense))
			scheduleBotPingResponse(state, "Front", defense, nil, bot)
		end
	end
end

local function damage(state: State)
	if state.elapsed < state.invulnerableUntil or state.lives <= 0 then
		return
	end
	state.lives -= 1
	state.invulnerableUntil = state.elapsed + Config.Invulnerability
	if state.lives <= 0 then
		state.status = "Failed"
		state.finishReason = "lives"
	end
end

local function currentLane(state: State): number
	return math.clamp(math.round(state.lanePosition), -1, 1)
end

local function resolveRow(state: State, row: Row)
	if currentLane(state) == row.coinLane then
		state.coins += 1
	else
		damage(state)
	end
	state.nextRow += 1
end

local function resolveAttack(state: State)
	local defended = false
	if state.attackKind == "Tackle" then
		defended = state.elapsed < state.jumpUntil
	else
		defended = state.elapsed < state.guardUntil
	end
	if not defended then
		damage(state)
	end
	state.attackResolved = true
	state.pings.Front = emptyPing()
end

local function advanceAttack(state: State)
	local nextIndex = state.attackIndex + 1
	local kind, telegraphAt, impactAt = attackAt(nextIndex)
	state.attackIndex = nextIndex
	state.attackKind = kind
	state.attackTelegraphAt = telegraphAt
	state.attackImpactAt = impactAt
	state.attackResolved = false
end

local function updateLane(state: State, dt: number)
	if state.transitionElapsed >= Config.LaneTime then
		state.lanePosition = state.lane
		return
	end
	state.transitionElapsed = math.min(Config.LaneTime, state.transitionElapsed + dt)
	local alpha = state.transitionElapsed / Config.LaneTime
	state.lanePosition = state.transitionFrom + (state.lane - state.transitionFrom) * alpha
end

local function botCues(state: State, bot: Role)
	if bot == "Front" then
		local row = state.rows[state.nextRow]
		if row ~= nil and state.botCueRow < state.nextRow and row.time - state.elapsed <= 1.5 then
			state.botCueRow = state.nextRow
			emitPing(state, "Rear", lanePingText(row.targetLane))
		end
	elseif state.botCueAttack < state.attackIndex and state.attackImpactAt - state.elapsed <= 0.65 then
		state.botCueAttack = state.attackIndex
		local action = if state.attackKind == "Tackle" then "Jump" else "Guard"
		emitPing(state, "Front", defensePingText(action))
	end
end

local function runQueuedBot(state: State, bot: Role)
	if bot == "Rear" and state.botLaneTarget ~= nil and state.elapsed >= state.botLaneDue then
		beginLane(state, state.botLaneTarget :: number)
		state.botLaneTarget = nil
	end
	if bot == "Front" and state.botDefenseAction ~= nil and state.elapsed >= state.botDefenseDue then
		local action = state.botDefenseAction :: string
		state.botDefenseAction = nil
		if state.elapsed >= state.cooldownUntil then
			defend(state, action)
		else
			state.botDefenseAction = action
			state.botDefenseDue = state.cooldownUntil
		end
	end
end

function Round.clearPartner(state: State)
	state.botLaneTarget = nil
	state.botDefenseAction = nil
	state.botCueRow = 0
	state.botCueAttack = 0
	state.pings.Front = emptyPing()
	state.pings.Rear = emptyPing()
end

function Round.step(state: State, dt: number, bot: Role?)
	if state.status ~= "Running" or dt <= 0 then
		return
	end
	if bot ~= "Front" and bot ~= "Rear" then
		state.botLaneTarget = nil
		state.botDefenseAction = nil
	else
		botCues(state, bot)
		runQueuedBot(state, bot)
	end

	state.elapsed = math.min(Config.Duration, state.elapsed + dt)
	updateLane(state, dt)

	while state.status == "Running" and state.nextRow <= #state.rows do
		local row = state.rows[state.nextRow]
		if row.time > state.elapsed then
			break
		end
		resolveRow(state, row)
	end

	if state.status == "Running" and not state.attackResolved and state.elapsed >= state.attackImpactAt then
		resolveAttack(state)
	end
	if state.attackResolved and state.attackImpactAt < Config.Duration then
		advanceAttack(state)
	end

	if state.status == "Running" and state.elapsed >= Config.Duration then
		state.status = "Clear"
		state.finishReason = "finish"
	end

	if bot == "Front" or bot == "Rear" then
		runQueuedBot(state, bot)
	end
end

function Round.score(state: State): number
	return state.coins * Config.CoinScore + state.lives * Config.LifeScore
end

return table.freeze(Round)
