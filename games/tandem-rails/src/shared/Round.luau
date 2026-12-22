--!strict

local Config = require("./GameConfig")

export type Role = "Front" | "Rear"
export type Opponent = "CPU" | "Attacker" | "Chaser" | "Director" | "HybridCat"
export type Mode = "Classic" | "Routes" | "Purpose" | "Difficulty" | "Hybrid"
export type Status = "Choosing" | "Running" | "Clear" | "Failed"
export type Cat = {
	lane: number,
	cooldown: number,
	trapLane: number,
	trapAt: number,
	energy: number,
}
export type Row = {
	time: number,
	targetLane: number,
	blocked: { number },
	coinLane: number,
	bonusLane: number?,
	window: number?,
	reward: number?,
	heal: boolean?,
	segment: number?,
	course: string?,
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
	recordInput: ((number, string, string) -> ())?,
	mode: Mode,
	opponent: Opponent,
	cat: Cat,
	combo: number,
	bonusScore: number,
	returnAt: number?,
	botReturnAt: number?,
	segment: number,
	level: number,
	course: string,
	preference: string,
	selection: string,
	history: string,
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

local noAttackImpact = 1000

local function clampLane(lane: number): number
	return math.clamp(lane, -1, 1)
end

local function normalizeOpponent(opponent: Opponent?): Opponent
	if opponent == "Attacker" or opponent == "Chaser" or opponent == "Director" or opponent == "HybridCat" then
		return opponent
	end
	return "CPU"
end

function Round.isCourseMode(mode: Mode): boolean
	return mode == "Purpose" or mode == "Difficulty" or mode == "Hybrid"
end

local routeSides = { 1, -1, -1, 1, -1, 1, 1, 1, -1, -1, 1, -1 }

local function blockedExcept(targetLane: number, extraOpen: number?): { number }
	local blocked = {}
	for lane = -1, 1 do
		if lane ~= targetLane and lane ~= extraOpen then
			table.insert(blocked, lane)
		end
	end
	return blocked
end

local function legacyRows(mode: Mode): { Row }
	local result = {}
	local index = 0
	for time = Config.RowInterval, Config.Duration - 1, Config.RowInterval do
		index += 1
		local side = routeSides[math.ceil(index / 2)]
		local fork = mode == "Routes" and index % 2 == 0
		local targetLane = if mode == "Classic" then ((index * 2) % 3) - 1 elseif fork then 0 else side
		local bonusLane = if fork then -side else nil
		table.insert(result, {
			time = time,
			targetLane = targetLane,
			blocked = blockedExcept(targetLane, bonusLane),
			coinLane = targetLane,
			bonusLane = bonusLane,
		})
	end
	return result
end

local function validChoice(choice: string): boolean
	return choice == "Risk" or choice == "Steady" or choice == "Recover"
end

local function purposeLevel(choice: string): number
	if choice == "Risk" then
		return Config.PurposeLevels.Risk
	end
	if choice == "Recover" then
		return Config.PurposeLevels.Recover
	end
	return Config.PurposeLevels.Steady
end

local function courseDelta(choice: string): number
	if choice == "Risk" then
		return Config.CourseDeltas.Risk
	end
	if choice == "Recover" then
		return Config.CourseDeltas.Recover
	end
	return Config.CourseDeltas.Steady
end

function Round.projectedLevel(mode: Mode, currentLevel: number, choice: string): (number, number)
	if mode == "Purpose" then
		local level = purposeLevel(choice)
		return level, level
	end
	local difficultyLevel = math.clamp(currentLevel + courseDelta(choice), 1, 5)
	local rewardLevel = difficultyLevel
	if mode == "Hybrid" then
		rewardLevel = purposeLevel(choice)
	end
	return difficultyLevel, rewardLevel
end

local function decodeChoice(token: string): string?
	if token == "R" then
		return "Risk"
	end
	if token == "S" then
		return "Steady"
	end
	if token == "H" then
		return "Recover"
	end
	return nil
end

local function choiceLetter(choice: string): string
	if choice == "Risk" then
		return "R"
	end
	if choice == "Recover" then
		return "H"
	end
	return "S"
end

type CourseStage = {
	index: number,
	choice: string,
	level: number,
	rewardLevel: number,
}

local function courseStages(mode: Mode, history: string): { CourseStage }
	local stages = {}
	local level = 3
	for token in string.gmatch(history, ".") do
		local choice = decodeChoice(token)
		if choice ~= nil then
			local difficultyLevel, rewardLevel = Round.projectedLevel(mode, level, choice)
			level = difficultyLevel
			table.insert(stages, {
				index = #stages + 1,
				choice = choice,
				level = difficultyLevel,
				rewardLevel = rewardLevel,
			})
		end
	end
	return stages
end

function Round.courseOffer(mode: Mode, level: number, choice: string)
	local difficulty, reward = Round.projectedLevel(mode, level, choice)
	return {
		choice = choice,
		level = difficulty,
		rewardLevel = reward,
		coinsPerNormalRow = Config.SegmentRewards[reward],
		healingRows = Config.SegmentHealRows[reward],
	}
end

function Round.courseOffers(mode: Mode, level: number, decision: number): { any }
	if decision <= 0 or not Round.isCourseMode(mode) then
		return {}
	end
	local result = {}
	for _, choice in { "Risk", "Steady", "Recover" } do
		table.insert(result, Round.courseOffer(mode, level, choice))
	end
	return result
end

function Round.offerMap(mode: Mode, level: number, decision: number): { [string]: any }
	local result = {}
	for _, offer in Round.courseOffers(mode, level, decision) do
		result[offer.choice] = offer
	end
	return result
end

function Round.courseInfo(mode: Mode, history: string): { segment: number, level: number, course: string }
	local stages = courseStages(mode, history)
	local last = stages[#stages]
	return {
		segment = #stages,
		level = if last then last.level else 3,
		course = if last then last.choice else "",
	}
end

local lanePatterns = {
	{ 0, 0, 0, 1, 0, 0, -1, 0 },
	{ 0, 1, 0, 0, -1, 0, 1, 0 },
	{ 0, 1, 0, -1, 0, 1, 0, -1 },
	{ 1, 0, -1, 1, 0, -1, 1, 0 },
	{ 1, -1, 1, -1, 1, -1, 1, -1 },
}

function Round.courseRows(mode: Mode, history: string): { Row }
	if not Round.isCourseMode(mode) then
		return legacyRows(mode)
	end
	local result = {}
	local previousLane: number? = nil
	local function targetFor(level: number, segment: number, index: number): number
		local pattern = lanePatterns[level]
		local target = pattern[((index - 1) % #pattern) + 1]
		if target ~= 0 and segment % 2 == 0 then
			target = -target
		end
		if target == previousLane then
			if target == 0 then
				target = if segment % 2 == 0 then -1 else 1
			else
				target = -target
			end
		end
		previousLane = target
		return target
	end
	local function addRow(
		time: number,
		level: number,
		rewardLevel: number,
		segment: number,
		course: string,
		index: number
	)
		local targetLane = targetFor(level, segment, index)
		local healCount = Config.SegmentHealRows[rewardLevel]
		table.insert(result, {
			time = time,
			targetLane = targetLane,
			blocked = blockedExcept(targetLane, nil),
			coinLane = targetLane,
			bonusLane = nil,
			window = Config.SegmentPreviewWindows[level],
			reward = Config.SegmentRewards[rewardLevel],
			heal = index <= healCount,
			segment = segment,
			course = course,
		})
	end
	for index, time in { 3, 6, 9 } do
		addRow(time, 3, 3, 0, "", index)
	end
	for _, stage in courseStages(mode, history) do
		local count = Config.SegmentRowCounts[stage.level]
		for index = 1, count do
			local offset = 2.5 + (index - 1) * (12.5 / (count - 1))
			local time = math.floor((Config.SegmentLocks[stage.index] + offset) * 100 + 0.5) / 100
			addRow(time, stage.level, stage.rewardLevel, stage.index, stage.choice, index)
		end
	end
	table.sort(result, function(left, right)
		return left.time < right.time
	end)
	return result
end

function Round.decision(state: State): number
	if not Round.isCourseMode(state.mode) then
		return 0
	end
	for index, lockTime in Config.SegmentLocks do
		if state.elapsed >= lockTime - 4 and state.elapsed < lockTime then
			return index
		end
	end
	return 0
end

function Round.decisionEnd(index: number): number
	return Config.SegmentLocks[index] or 0
end

function Round.window(row: Row): number
	return row.window or 1.5
end

function Round.recoveryLane(row: Row, lives: number): number?
	return if row.bonusLane ~= nil and lives < Config.Lives then -row.bonusLane else nil
end

local function telegraphing(source: State): boolean
	return source.status == "Running" and source.elapsed >= source.attackTelegraphAt and not source.attackResolved
end

function Round.attackName(source: State): string
	return if telegraphing(source) then source.attackKind else ""
end

function Round.timeToImpact(source: State): number
	if not telegraphing(source) then
		return 0
	end
	return math.max(0, source.attackImpactAt - source.elapsed)
end

function Round.routeCue(
	row: Row?,
	elapsed: number,
	lives: number,
	returnAt: number?
): (number?, number?, number?, number?)
	if returnAt then
		return 0, nil, nil, nil
	end
	if row and row.time >= elapsed and row.time - elapsed <= Round.window(row) then
		return row.targetLane, row.bonusLane, Round.recoveryLane(row, lives), row.time
	end
	return nil, nil, nil, nil
end

local function attackAt(mode: Mode, index: number): (string, number, number)
	local impact = if Round.isCourseMode(mode)
		then Config.SegmentAttackImpacts[index] or 1000
		else Config.FirstAttackImpact + (index - 1) * Config.AttackInterval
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

local function sync(state: State, matched: boolean)
	if state.mode == "Classic" then
		return
	end
	state.combo = if matched then state.combo + 1 else 0
	if state.combo > 0 and state.combo % 3 == 0 then
		state.bonusScore += 100
	end
end

local function refreshCourse(state: State)
	local info = Round.courseInfo(state.mode, state.history)
	state.segment = info.segment
	state.level = info.level
	state.course = info.course
	state.rows = Round.courseRows(state.mode, state.history)
end

function Round.new(mode: Mode?, opponent: Opponent?): State
	local roundMode: Mode = mode or "Classic"
	local roundOpponent = normalizeOpponent(opponent)
	local kind = ""
	local telegraphAt = noAttackImpact
	local impactAt = noAttackImpact
	local attackIndex = 0
	local attackResolved = true
	if roundOpponent == "CPU" then
		kind, telegraphAt, impactAt = attackAt(roundMode, 1)
		attackIndex = 1
		attackResolved = false
	end
	return {
		mode = roundMode,
		opponent = roundOpponent,
		cat = {
			lane = 0,
			cooldown = 0,
			trapLane = Config.CatNoLane,
			trapAt = 0,
			energy = Config.CatEnergyMax,
		},
		combo = 0,
		bonusScore = 0,
		returnAt = nil,
		botReturnAt = nil,
		segment = 0,
		level = 3,
		course = "",
		preference = "",
		selection = "",
		history = "",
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
		attackIndex = attackIndex,
		attackTelegraphAt = telegraphAt,
		attackImpactAt = impactAt,
		attackResolved = attackResolved,
		rows = Round.courseRows(roundMode, ""),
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

local function accepted(state: State, role: string, action: string)
	if state.recordInput then
		state.recordInput(state.elapsed, role, action)
	end
end

local function beginLane(state: State, target: number)
	target = clampLane(target)
	if target == state.lane then
		return
	end
	-- A bot can cross two lanes in one tick. Replay uses relative moves.
	for _ = 1, math.abs(target - state.lane) do
		accepted(state, "Rear", if target < state.lane then "Left" else "Right")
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
	accepted(state, "Front", action)
end

local function queueBotLaneResponse(state: State, lane: number)
	state.botLaneTarget = clampLane(lane)
	state.botLaneDue = state.elapsed + Config.BotDelay
end

local function queueBotDefenseResponse(state: State, action: string)
	local duration = defenseDuration(action)
	state.botDefenseAction = action
	state.botDefenseDue = math.max(state.elapsed + Config.BotDelay, state.attackImpactAt - duration + 0.08)
end

local function scheduleBotPingResponse(state: State, recipient: Role, action: string, lane: number?, bot: Role?)
	if bot ~= recipient then
		return
	end
	if bot == "Rear" and lane ~= nil then
		queueBotLaneResponse(state, lane)
	elseif bot == "Front" and (action == "Jump" or action == "Guard") then
		queueBotDefenseResponse(state, action)
	end
end

local function choiceAction(action: string): string?
	if action == "ChooseRisk" then
		return "Risk"
	end
	if action == "ChooseSteady" then
		return "Steady"
	end
	if action == "ChooseRecover" then
		return "Recover"
	end
	return nil
end

local function preferenceAction(action: string): string?
	if action == "PreferRisk" then
		return "Risk"
	end
	if action == "PreferSteady" then
		return "Steady"
	end
	if action == "PreferRecover" then
		return "Recover"
	end
	return nil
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

	local choice = choiceAction(action)
	local preference = preferenceAction(action)
	if choice ~= nil or preference ~= nil then
		if Round.decision(state) > 0 then
			if role == "Front" and choice ~= nil then
				state.selection = choice
				accepted(state, role, action)
			elseif role == "Rear" and preference ~= nil then
				state.preference = preference
				accepted(state, role, action)
			end
		end
		return
	end

	if role == "Front" then
		if action == "Jump" or action == "Guard" then
			defend(state, action)
		elseif action == "PingLeft" or action == "PingCenter" or action == "PingRight" then
			local lane = if action == "PingLeft" then -1 elseif action == "PingRight" then 1 else 0
			emitPing(state, "Rear", lanePingText(lane))
			accepted(state, role, action)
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
			accepted(state, role, action)
			scheduleBotPingResponse(state, "Front", defense, nil, bot)
		end
	end
end

local function manualCat(state: State): boolean
	return state.opponent ~= "CPU"
end

local catAbilities = {
	CatTackle = { variant = "Attacker", cost = Config.CatAttackCost, cooldown = Config.CatAttackCooldown },
	CatPunch = { variant = "Attacker", cost = Config.CatAttackCost, cooldown = Config.CatAttackCooldown },
	CatDash = { variant = "Chaser", cost = Config.CatDashCost, cooldown = Config.CatDashCooldown },
	CatTrap = { variant = "Director", cost = Config.CatTrapCost, cooldown = Config.CatTrapCooldown },
}

local catControls = { "CatLeft", "CatRight", "CatDash", "CatTackle", "CatPunch", "CatTrap" }

function Round.catActionAllowed(action: string, opponent: string): boolean
	if opponent == "CPU" then
		return false
	end
	if action == "CatLeft" or action == "CatRight" then
		return true
	end
	local ability = catAbilities[action]
	return ability ~= nil and (opponent == "HybridCat" or opponent == ability.variant)
end

function Round.catControls(opponent: string): { string }
	local actions = {}
	for _, action in catControls do
		if Round.catActionAllowed(action, opponent) then
			table.insert(actions, action)
		end
	end
	return actions
end

local function canUseCat(opponent: string, cat: Cat, attack: string, action: string): boolean
	if not Round.catActionAllowed(action, opponent) then
		return false
	end
	if action == "CatLeft" or action == "CatRight" then
		return attack ~= "Dash" and (if action == "CatLeft" then cat.lane > -1 else cat.lane < 1)
	end
	local ability = catAbilities[action]
	if cat.cooldown > 0 or cat.energy < ability.cost then
		return false
	end
	return if action == "CatTrap" then cat.trapLane == Config.CatNoLane else attack == ""
end

function Round.catActions(opponent: string, cat: Cat, attack: string): { string }
	local actions = {}
	for _, action in catControls do
		if canUseCat(opponent, cat, attack, action) then
			table.insert(actions, action)
		end
	end
	table.insert(actions, "Wait")
	return actions
end

local function scheduleCatAttack(state: State, kind: string, telegraph: number)
	state.attackIndex += 1
	state.attackKind = kind
	state.attackTelegraphAt = state.elapsed
	state.attackImpactAt = state.elapsed + telegraph
	state.attackResolved = false
end

function Round.catInput(state: State, action: string)
	local attack = if state.attackResolved then "" else state.attackKind
	local cat = state.cat
	if state.status ~= "Running" or not canUseCat(state.opponent, cat, attack, action) then
		return
	end
	accepted(state, "Cat", action)
	if action == "CatLeft" or action == "CatRight" then
		cat.lane += if action == "CatLeft" then -1 else 1
		return
	end
	local ability = catAbilities[action]
	cat.energy -= ability.cost
	cat.cooldown = ability.cooldown
	if action == "CatTrap" then
		cat.trapLane = cat.lane
		cat.trapAt = state.elapsed + Config.CatTrapTelegraph
	elseif action == "CatDash" then
		scheduleCatAttack(state, "Dash", Config.CatDashTelegraph)
	else
		scheduleCatAttack(state, if action == "CatTackle" then "Tackle" else "Punch", Config.TelegraphDuration)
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
	local actual = currentLane(state)
	local ping = state.pings.Rear
	local windowStart = row.time - Config.RowInterval
	if Round.isCourseMode(state.mode) then
		windowStart = row.time - Round.window(row)
	end
	local timely = if windowStart <= 0 then ping.at >= 0 else ping.at > windowStart
	if Round.isCourseMode(state.mode) then
		timely = ping.at >= windowStart
	end
	local matched = ping.id > 0 and ping.text == lanePingText(actual) and timely
	if Round.isCourseMode(state.mode) then
		if actual == row.coinLane then
			if row.heal == true then
				if matched then
					state.lives = math.min(Config.Lives, state.lives + 1)
				end
			else
				state.coins += row.reward or 1
			end
			sync(state, matched)
		else
			damage(state)
			sync(state, false)
		end
		state.nextRow += 1
		return
	end
	local recoveryLane = Round.recoveryLane(row, state.lives)
	if recoveryLane ~= nil and actual == recoveryLane then
		if matched then
			state.lives = math.min(Config.Lives, state.lives + 1)
		end
		sync(state, matched)
	elseif actual == row.coinLane then
		state.coins += 1
		sync(state, matched)
	elseif row.bonusLane ~= nil and actual == row.bonusLane then
		state.coins += 1
		state.returnAt = row.time + Config.ReturnDelay
		sync(state, matched)
	else
		damage(state)
		sync(state, false)
	end
	state.nextRow += 1
end

local function resolveAttack(state: State)
	if state.attackKind == "Dash" then
		if currentLane(state) == state.cat.lane then
			damage(state)
		end
		state.attackResolved = true
		state.pings.Front = emptyPing()
		return
	end

	local defended = false
	if state.attackKind == "Tackle" then
		defended = state.elapsed < state.jumpUntil
	else
		defended = state.elapsed < state.guardUntil
	end
	if not defended then
		damage(state)
	end
	local required = if state.attackKind == "Tackle" then "Jump" else "Guard"
	local ping = state.pings.Front
	sync(
		state,
		defended and ping.id > 0 and ping.text == defensePingText(required) and ping.at >= state.attackTelegraphAt
	)
	state.attackResolved = true
	state.pings.Front = emptyPing()
end

local function resolveCatTrap(state: State)
	if state.cat.trapLane == Config.CatNoLane or state.elapsed < state.cat.trapAt then
		return
	end
	if currentLane(state) == state.cat.trapLane then
		damage(state)
	end
	state.cat.trapLane = Config.CatNoLane
	state.cat.trapAt = 0
end

local function updateCat(state: State, dt: number)
	if not manualCat(state) then
		return
	end
	state.cat.cooldown = math.max(0, state.cat.cooldown - dt)
	state.cat.energy = math.min(Config.CatEnergyMax, state.cat.energy + Config.CatEnergyRegen * dt)
end

local function advanceAttack(state: State)
	local nextIndex = state.attackIndex + 1
	local kind, telegraphAt, impactAt = attackAt(state.mode, nextIndex)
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

local function botCourseChoice(state: State): string
	if state.lives <= 3 then
		return "Recover"
	end
	if state.combo >= 2 then
		return "Risk"
	end
	return "Steady"
end

local function laneEscape(state: State, threatLane: number): number
	threatLane = clampLane(math.round(threatLane))
	if threatLane ~= 0 then
		return 0
	end
	return if state.lane <= 0 then 1 else -1
end

local function botCues(state: State, bot: Role, bothBots: boolean?)
	local decision = Round.decision(state)
	if decision > 0 then
		if bot == "Rear" and state.preference == "" then
			Round.input(state, bot, "Prefer" .. botCourseChoice(state), nil)
		elseif bot == "Front" then
			if state.preference ~= "" then
				if state.selection ~= state.preference then
					Round.input(state, bot, "Choose" .. state.preference, nil)
				end
			elseif Round.decisionEnd(decision) - state.elapsed <= 0.7 then
				local course = botCourseChoice(state)
				if state.selection ~= course then
					Round.input(state, bot, "Choose" .. course, nil)
				end
			end
		end
	end
	if bot == "Front" then
		if state.returnAt ~= nil then
			if state.botReturnAt ~= state.returnAt then
				state.botReturnAt = state.returnAt
				Round.input(state, bot, "PingCenter", if bothBots then "Rear" else nil)
			end
			return
		end
		local row = state.rows[state.nextRow]
		if row ~= nil and state.botCueRow < state.nextRow and row.time - state.elapsed <= Round.window(row) then
			state.botCueRow = state.nextRow
			local cueLane = row.targetLane
			local recoveryLane = Round.recoveryLane(row, state.lives)
			if recoveryLane ~= nil then
				cueLane = recoveryLane
			elseif row.bonusLane ~= nil and state.combo >= 2 then
				cueLane = row.bonusLane
			end
			local ping = if cueLane < 0 then "PingLeft" elseif cueLane > 0 then "PingRight" else "PingCenter"
			Round.input(state, bot, ping, if bothBots then "Rear" else nil)
		end
	elseif bot == "Rear" then
		if state.cat.trapLane ~= Config.CatNoLane and state.lane == state.cat.trapLane then
			local escapeLane = laneEscape(state, state.cat.trapLane)
			if state.botLaneTarget ~= escapeLane then
				queueBotLaneResponse(state, escapeLane)
			end
		end
		if state.botCueAttack < state.attackIndex and state.attackImpactAt - state.elapsed <= 0.65 then
			state.botCueAttack = state.attackIndex
			if state.attackKind == "Dash" then
				queueBotLaneResponse(state, laneEscape(state, state.cat.lane))
			else
				local action = if state.attackKind == "Tackle" then "Jump" else "Guard"
				Round.input(state, bot, "Ping" .. action, if bothBots then "Front" else nil)
			end
		end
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
	state.botReturnAt = nil
	state.preference = ""
	state.selection = ""
	state.pings.Front = emptyPing()
	state.pings.Rear = emptyPing()
end

local function lockDecision(state: State)
	if not Round.isCourseMode(state.mode) then
		return
	end
	local nextIndex = string.len(state.history) + 1
	if nextIndex > 3 or state.elapsed < Config.SegmentLocks[nextIndex] then
		return
	end
	local choice = state.selection
	if not validChoice(choice) then
		choice = "Steady"
	end
	state.history ..= choiceLetter(choice)
	state.selection = ""
	state.preference = ""
	refreshCourse(state)
end

function Round.step(state: State, dt: number, bot: Role?, bothBots: boolean?)
	if state.status ~= "Running" or dt <= 0 then
		return
	end
	local runBothBots = bothBots == true
	if runBothBots then
		botCues(state, "Rear", true)
		botCues(state, "Front", true)
		runQueuedBot(state, "Rear")
		runQueuedBot(state, "Front")
	elseif bot ~= "Front" and bot ~= "Rear" then
		state.botLaneTarget = nil
		state.botDefenseAction = nil
	else
		botCues(state, bot)
		runQueuedBot(state, bot)
	end

	state.elapsed = math.min(Config.Duration, state.elapsed + dt)
	updateCat(state, dt)
	lockDecision(state)
	updateLane(state, dt)

	while state.status == "Running" and state.nextRow <= #state.rows do
		local row = state.rows[state.nextRow]
		if row.time > state.elapsed then
			break
		end
		resolveRow(state, row)
	end

	if state.status == "Running" and state.returnAt ~= nil and state.elapsed >= state.returnAt then
		local due = state.returnAt :: number
		state.returnAt = nil
		local passed = currentLane(state) == 0
		if passed then
			state.coins += 2
		else
			damage(state)
		end
		local ping = state.pings.Rear
		sync(state, passed and ping.id > 0 and ping.text == lanePingText(0) and ping.at >= due - Config.ReturnDelay)
	end

	if state.status == "Running" then
		resolveCatTrap(state)
	end
	if state.status == "Running" and not state.attackResolved and state.elapsed >= state.attackImpactAt then
		resolveAttack(state)
	end
	if state.opponent == "CPU" and state.attackResolved and state.attackImpactAt < Config.Duration then
		advanceAttack(state)
	end

	if state.status == "Running" and state.elapsed >= Config.Duration then
		state.status = "Clear"
		state.finishReason = "finish"
	end

	if runBothBots then
		runQueuedBot(state, "Rear")
		runQueuedBot(state, "Front")
	elseif bot == "Front" or bot == "Rear" then
		runQueuedBot(state, bot)
	end
end

function Round.score(state: State): number
	return state.coins * Config.CoinScore + state.lives * Config.LifeScore + state.bonusScore
end

function Round.riderView(state: State, role: Role): { [string]: any }
	local decision = Round.decision(state)
	local ping = state.pings[role]
	local view: { [string]: any } = {
		preference = state.preference,
		status = state.status,
		mode = state.mode,
		opponent = state.opponent,
		elapsed = state.elapsed,
		lives = state.lives,
		score = Round.score(state),
		combo = state.combo,
		lane = state.lane,
		level = state.level,
		course = state.course,
		segment = state.segment,
		decision = decision,
		pingId = ping.id,
		pingText = ping.text,
	}
	if decision > 0 then
		view.offers = Round.offerMap(state.mode, state.level, decision)
		view.decisionEndsIn = Round.decisionEnd(decision) - state.elapsed
	end
	if role == "Front" then
		view.returnAt = state.returnAt
		view.nextLane, view.bonusLane, view.recoveryLane, view.nextRowAt =
			Round.routeCue(state.rows[state.nextRow], state.elapsed, state.lives, state.returnAt)
		view.timeToImpact = Round.timeToImpact(state)
		view.jumpDuration = Config.JumpDuration
		view.guardDuration = Config.GuardDuration
	else
		view.attack = Round.attackName(state)
		view.catLane = state.cat.lane
		view.trapLane = state.cat.trapLane
		view.trapAt = state.cat.trapAt
		view.timeToImpact = Round.timeToImpact(state)
	end
	return view
end

function Round.catView(state: State): { [string]: any }
	return {
		elapsed = state.elapsed,
		status = state.status,
		mode = state.mode,
		opponent = state.opponent,
		lives = state.lives,
		lane = state.lane,
		lanePosition = state.lanePosition,
		catLane = state.cat.lane,
		catEnergy = state.cat.energy,
		catCooldown = state.cat.cooldown,
		trapLane = state.cat.trapLane,
		jumping = state.elapsed < state.jumpUntil,
		guarding = state.elapsed < state.guardUntil,
		attack = Round.attackName(state),
		catActions = Round.catActions(state.opponent, state.cat, if state.attackResolved then "" else state.attackKind),
	}
end

return table.freeze(Round)
