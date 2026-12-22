--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Config = require(ReplicatedStorage.Shared.GameConfig)
local Round = require(ReplicatedStorage.Shared.Round)

local FIXED_DT = 1 / 30
local INPUT_GAP = FIXED_DT * 5
local CAT_FIRST_DECISION_AT = 1
local CAT_DECISION_INTERVAL = 3
local TIME_EPSILON = 1e-6

local REACTION = {
	Front = 0.22,
	Rear = 0.24,
	Cat = 0.20,
}

local CAT_ACTIONS = { "CatLeft", "CatRight", "CatDash", "CatTackle", "CatPunch", "CatTrap" }

type Seat = "Front" | "Rear" | "Cat"
type Status = "connecting" | "failed" | "live"

type Question = {
	id: string,
	deadline: number,
	seat: Seat,
	event: string,
	actions: { string },
	opportunity: { [string]: any },
	view: { [string]: any },
}

type PendingInput = {
	at: number,
	seat: Seat,
	action: string,
}

type Controller = {
	realtime: boolean,
	expired: { string },
	serial: number,
	phase: Status,
	accumulator: number,
	nextCatAt: number,
	triggers: { [string]: boolean },
	seenPing: { Front: number, Rear: number },
	warningPlanned: { [number]: boolean },
	pendingInputs: { PendingInput },
	pendingQuestions: { Question },
	questionById: { [string]: Question },
}

local controllers: { [Round.State]: Controller } = {}
setmetatable(controllers, { __mode = "k" })

local controllerSerial = 0
local questionSerial = 0

local LiveMatch = {}

local function round3(value: number): number
	return math.floor(value * 1000 + 0.5) / 1000
end

local function laneName(lane: number?): string?
	if lane == nil then
		return nil
	end
	if lane < 0 then
		return "left"
	end
	if lane > 0 then
		return "right"
	end
	return "center"
end

local function catLaneName(lane: number?): string?
	if lane == nil or lane == Config.CatNoLane then
		return nil
	end
	return laneName(lane)
end

local function laneNames(lanes: { number }): { string }
	local result = {}
	for index, lane in lanes do
		result[index] = laneName(lane) :: string
	end
	return result
end

local function offers(state: Round.State): { any }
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

local function pingView(ping: Round.Ping, elapsed: number, duration: number?): { [string]: any }?
	if ping.id <= 0 or ping.text == "" then
		return nil
	end
	local age = math.max(0, elapsed - ping.at)
	if age > (duration or 0.75) then
		return nil
	end
	return {
		text = ping.text,
		age = round3(age),
	}
end

local function decisionView(state: Round.State): { [string]: any }?
	local index = Round.decision(state)
	if index == 0 then
		return nil
	end
	return {
		index = index,
		endsIn = round3(math.max(0, Round.decisionEnd(index) - state.elapsed)),
		partnerPreference = if state.preference ~= "" then state.preference else nil,
		currentSelection = if state.selection ~= "" then state.selection else nil,
		offers = offers(state),
	}
end

local function forwardRows(state: Round.State): { any }
	local rows = {}
	for index = state.nextRow, math.min(state.nextRow + 1, #state.rows) do
		local row = state.rows[index]
		local visibleIn = row.time - state.elapsed
		if visibleIn >= 0 and visibleIn <= Round.window(row) then
			table.insert(rows, {
				["in"] = round3(visibleIn),
				safeLane = laneName(row.targetLane),
				coinLane = laneName(row.coinLane),
				bonusLane = laneName(row.bonusLane),
				recoveryLane = laneName(Round.recoveryLane(row, state.lives)),
				blockedLanes = laneNames(row.blocked),
				reward = row.reward or 1,
				heals = row.heal == true,
			})
		end
	end
	return rows
end

local function baseView(state: Round.State): { [string]: any }
	return {
		elapsed = round3(state.elapsed),
		status = state.status,
		mode = state.mode,
		opponent = state.opponent,
		lives = state.lives,
		coins = state.coins,
		score = Round.score(state),
		combo = state.combo,
		cartLane = laneName(state.lane),
		cartLanePosition = round3(state.lanePosition),
		course = state.course,
		level = state.level,
		segment = state.segment,
	}
end

local function attackVisible(state: Round.State): boolean
	return state.attackKind ~= ""
		and not state.attackResolved
		and state.attackImpactAt < 1000
		and state.elapsed + TIME_EPSILON >= state.attackTelegraphAt
end

local function frontView(state: Round.State): { [string]: any }
	local view = baseView(state)
	local warning = state.pings.Front
	view.role = "Front"
	view.forwardRows = forwardRows(state)
	view.returnCenterIn = if state.returnAt then round3(math.max(0, state.returnAt - state.elapsed)) else nil
	view.partnerWarning = pingView(warning, state.elapsed, math.max(0.75, state.attackImpactAt - warning.at))
	view.jumpActiveFor = round3(math.max(0, state.jumpUntil - state.elapsed))
	view.guardActiveFor = round3(math.max(0, state.guardUntil - state.elapsed))
	view.defenseCooldownFor = round3(math.max(0, state.cooldownUntil - state.elapsed))
	view.decision = decisionView(state)
	return view
end

local function rearView(state: Round.State): { [string]: any }
	local view = baseView(state)
	local cat = state.cat
	view.role = "Rear"
	view.laneSignal = pingView(state.pings.Rear, state.elapsed)
	view.visibleCat = {
		lane = laneName(cat.lane),
		trapLane = catLaneName(cat.trapLane),
		trapActiveIn = if cat.trapLane ~= Config.CatNoLane
			then round3(math.max(0, cat.trapAt - state.elapsed))
			else nil,
	}
	view.catAttack = if attackVisible(state)
		then {
			kind = state.attackKind,
			impactIn = round3(math.max(0, state.attackImpactAt - state.elapsed)),
			telegraphAge = round3(math.max(0, state.elapsed - state.attackTelegraphAt)),
		}
		else nil
	view.decision = decisionView(state)
	return view
end

local function catView(state: Round.State): { [string]: any }
	local cat = state.cat
	return {
		role = "Cat",
		elapsed = round3(state.elapsed),
		status = state.status,
		mode = state.mode,
		opponent = state.opponent,
		lives = state.lives,
		cartLane = laneName(state.lane),
		cartLanePosition = round3(state.lanePosition),
		self = {
			lane = laneName(cat.lane),
			cooldown = round3(math.max(0, cat.cooldown)),
			energy = round3(cat.energy),
			trapLane = catLaneName(cat.trapLane),
			trapActiveIn = if cat.trapLane ~= Config.CatNoLane
				then round3(math.max(0, cat.trapAt - state.elapsed))
				else nil,
		},
		visibleCart = {
			lane = laneName(state.lane),
			lanePosition = round3(state.lanePosition),
			lives = state.lives,
			jumping = state.elapsed < state.jumpUntil,
			guarding = state.elapsed < state.guardUntil,
		},
		activeAttack = if state.attackKind ~= ""
				and not state.attackResolved
				and state.attackImpactAt < 1000
			then {
				kind = state.attackKind,
				impactIn = round3(math.max(0, state.attackImpactAt - state.elapsed)),
			}
			else nil,
	}
end

local function publicView(state: Round.State, seat: Seat): { [string]: any }
	if seat == "Front" then
		return frontView(state)
	end
	if seat == "Rear" then
		return rearView(state)
	end
	return catView(state)
end

local function trapActive(cat: Round.Cat): boolean
	return cat.trapLane ~= Config.CatNoLane
end

local function attackActive(state: Round.State): boolean
	return not state.attackResolved
end

local function canSpend(cat: Round.Cat, cost: number): boolean
	return cat.cooldown <= 0 and cat.energy >= cost
end

local function legalCatActions(state: Round.State): { string }
	local cat = state.cat
	local opponent = state.opponent
	local canAttack = opponent == "Attacker" or opponent == "HybridCat"
	local canDash = opponent == "Chaser" or opponent == "HybridCat"
	local canTrap = opponent == "Director" or opponent == "HybridCat"
	local actions = {}
	for _, action in CAT_ACTIONS do
		local legal = false
		if action == "CatLeft" then
			legal = cat.lane > -1 and not (state.attackKind == "Dash" and attackActive(state))
		elseif action == "CatRight" then
			legal = cat.lane < 1 and not (state.attackKind == "Dash" and attackActive(state))
		elseif action == "CatTackle" or action == "CatPunch" then
			legal = canAttack and not attackActive(state) and canSpend(cat, Config.CatAttackCost)
		elseif action == "CatDash" then
			legal = canDash and not attackActive(state) and canSpend(cat, Config.CatDashCost)
		elseif action == "CatTrap" then
			legal = canTrap and not trapActive(cat) and canSpend(cat, Config.CatTrapCost)
		end
		if legal then
			table.insert(actions, action)
		end
	end
	table.insert(actions, "Wait")
	return actions
end

local function triggered(controller: Controller, key: string): boolean
	if controller.triggers[key] == true then
		return true
	end
	controller.triggers[key] = true
	return false
end

local function makeQuestion(
	state: Round.State,
	seat: Seat,
	event: string,
	actions: { string },
	opportunity: { [string]: any }
): Question
	opportunity.kind = opportunity.kind or event
	questionSerial += 1
	return {
		id = `q{questionSerial}`,
		deadline = state.elapsed + REACTION[seat],
		seat = seat,
		event = event,
		actions = actions,
		opportunity = opportunity,
		view = publicView(state, seat),
	}
end

local function collectQuestions(controller: Controller, state: Round.State): { Question }
	local questions = {}
	local elapsed = state.elapsed
	local row = state.rows[state.nextRow]
	if row ~= nil and state.returnAt == nil and row.time >= elapsed then
		local key = `front-track-{state.nextRow}-{row.time}-{row.segment or 0}`
		if row.time - elapsed <= Round.window(row) + TIME_EPSILON and not triggered(controller, key) then
			table.insert(
				questions,
				makeQuestion(state, "Front", "track", { "PingLeft", "PingCenter", "PingRight", "Wait" }, {
					kind = "laneSignal",
					rowIn = round3(row.time - elapsed),
					safeLane = laneName(row.targetLane),
					bonusLane = laneName(row.bonusLane),
					recoveryLane = laneName(Round.recoveryLane(row, state.lives)),
					prompt = "Choose which lane signal to send to Rear for this visible row.",
				})
			)
		end
	end
	if state.returnAt ~= nil then
		local key = `front-return-{state.returnAt}`
		if not triggered(controller, key) then
			table.insert(
				questions,
				makeQuestion(state, "Front", "return", { "PingLeft", "PingCenter", "PingRight", "Wait" }, {
					kind = "returnSignal",
					returnIn = round3(math.max(0, (state.returnAt :: number) - elapsed)),
					prompt = "Choose which lane signal to send for the visible timed return.",
				})
			)
		end
	end

	local decision = Round.decision(state)
	if decision > 0 then
		local preferKey = `rear-prefer-{decision}-{#state.history}`
		if not triggered(controller, preferKey) then
			table.insert(
				questions,
				makeQuestion(state, "Rear", "prefer", { "PreferRisk", "PreferSteady", "PreferRecover", "Wait" }, {
					kind = "coursePreference",
					prompt = "Choose which course offer you recommend.",
				})
			)
		end
		local chooseKey = `front-choose-{decision}-{#state.history}`
		if Round.decisionEnd(decision) - elapsed <= 2.8 and not triggered(controller, chooseKey) then
			table.insert(
				questions,
				makeQuestion(state, "Front", "choose", { "ChooseRisk", "ChooseSteady", "ChooseRecover", "Wait" }, {
					kind = "courseChoice",
					prompt = "Choose the course offer, considering Rear's visible preference if present.",
				})
			)
		end
	end

	local rearPing = state.pings.Rear
	if rearPing.id > controller.seenPing.Rear and rearPing.text ~= "" then
		controller.seenPing.Rear = rearPing.id
		table.insert(
			questions,
			makeQuestion(state, "Rear", "steer", { "GoLeft", "GoCenter", "GoRight", "Wait" }, {
				kind = "laneSignalRead",
				signal = rearPing.text,
				prompt = "Choose the cart destination lane after reading Front's signal.",
			})
		)
	end
	local frontPing = state.pings.Front
	if frontPing.id > controller.seenPing.Front and frontPing.text ~= "" then
		controller.seenPing.Front = frontPing.id
		table.insert(
			questions,
			makeQuestion(state, "Front", "defend", { "Jump", "Guard", "Wait" }, {
				kind = "warningRead",
				signal = frontPing.text,
				rule = "ジャンプ means Jump. ガード means Guard. The warning names the defense Rear believes is needed.",
				prompt = "Choose your defense after reading Rear's warning.",
			})
		)
	end

	local cat = state.cat
	if cat.trapLane ~= Config.CatNoLane and cat.trapAt > elapsed then
		local key = `rear-trap-{cat.trapAt}-{cat.trapLane}`
		if not triggered(controller, key) then
			table.insert(
				questions,
				makeQuestion(state, "Rear", "trap", { "GoLeft", "GoCenter", "GoRight", "Wait" }, {
					kind = "trapDodge",
					trapLane = laneName(cat.trapLane),
					trapActiveIn = round3(cat.trapAt - elapsed),
					rule = "The trap damages the cart only if the cart is in trapLane when it activates; any other lane is safe. Moving one lane takes 0.25 seconds.",
					prompt = "Choose the cart destination lane to avoid the visible cat trap.",
				})
			)
		end
	end

	if attackVisible(state) then
		local impactIn = state.attackImpactAt - elapsed
		local attackKey = `rear-attack-{state.attackIndex}-{state.attackKind}`
		if not triggered(controller, attackKey) then
			if state.attackKind == "Dash" then
				table.insert(
					questions,
					makeQuestion(state, "Rear", "dash", { "GoLeft", "GoCenter", "GoRight", "Wait" }, {
						kind = "dashDodge",
						attack = "Dash",
						catLane = laneName(cat.lane),
						impactIn = round3(impactIn),
						rule = "Dash damages the cart only if cartLane equals catLane at impact; any other lane is safe. Moving one lane takes 0.25 seconds.",
						prompt = "Choose the cart destination lane to dodge the visible cat dash.",
					})
				)
			else
				table.insert(
					questions,
					makeQuestion(state, "Rear", "warn", {
						"PingJumpNow",
						"PingJumpLate",
						"PingGuardNow",
						"PingGuardLate",
						"Wait",
					}, {
						kind = "defenseWarning",
						attack = state.attackKind,
						impactIn = round3(impactIn),
						rule = "Tackle is countered only by Jump; Punch is countered only by Guard. Jump and Guard protection each last only 0.85 seconds after Front acts. A Jump or Guard ping tells Front which defense to use. Late sends the warning near impact.",
						prompt = "Choose whether and when to warn Front about the visible cat attack.",
					})
				)
			end
		end
		local urgentKey = `rear-attack-urgent-{state.attackIndex}-{state.attackKind}`
		if
			(state.attackKind == "Tackle" or state.attackKind == "Punch")
			and impactIn <= 0.75
			and not controller.warningPlanned[state.attackIndex]
			and not triggered(controller, urgentKey)
		then
			table.insert(
				questions,
				makeQuestion(state, "Rear", "warnUrgent", { "PingJumpNow", "PingGuardNow", "Wait" }, {
					kind = "urgentDefenseWarning",
					attack = state.attackKind,
					impactIn = round3(impactIn),
					rule = "Tackle is countered only by Jump; Punch is countered only by Guard.",
					prompt = "The attack is imminent; choose an immediate warning or explicitly wait.",
				})
			)
		end
	end

	if state.opponent ~= "CPU" and elapsed + TIME_EPSILON >= controller.nextCatAt then
		while controller.nextCatAt <= elapsed + TIME_EPSILON do
			controller.nextCatAt += CAT_DECISION_INTERVAL
		end
		table.insert(
			questions,
			makeQuestion(state, "Cat", "act", legalCatActions(state), {
				kind = "catTurn",
				prompt = "Choose your next cat action from the legal actions for this opponent variant.",
			})
		)
	end
	return questions
end

local function fail(controller: Controller, reason: string?)
	if controller.phase ~= "failed" then
		warn(`[LiveMatch] {reason or "unknown live match failure"}`)
	end
	controller.phase = "failed"
end

local function alignDelay(state: Round.State, delay: number): number
	local currentTick = math.floor(state.elapsed / FIXED_DT + 0.5)
	local rawTick = math.ceil((state.elapsed + delay - TIME_EPSILON) / FIXED_DT)
	return math.max(currentTick + 1, rawTick) * FIXED_DT
end

local function insertInput(controller: Controller, seat: Seat, at: number, action: string)
	table.insert(controller.pendingInputs, {
		at = at,
		seat = seat,
		action = action,
	})
	table.sort(controller.pendingInputs, function(left, right)
		return left.at < right.at
	end)
end

local function scheduleInputs(controller: Controller, state: Round.State, question: Question, action: string)
	if action == "Wait" then
		return
	end
	local baseDelay = math.max(0, question.deadline - state.elapsed)
	if question.event == "steer" or question.event == "dash" or question.event == "trap" then
		local destination = if action == "GoLeft"
			then -1
			elseif action == "GoCenter" then 0
			elseif action == "GoRight" then 1
			else nil
		assert(destination ~= nil, `unexpected destination action {action}`)
		local delta = destination - state.lane
		if delta ~= 0 then
			local primitive = if delta > 0 then "Right" else "Left"
			local first = alignDelay(state, baseDelay)
			for index = 0, math.abs(delta) - 1 do
				insertInput(controller, question.seat, first + index * INPUT_GAP, primitive)
			end
		end
		return
	end
	if question.event == "warn" or question.event == "warnUrgent" then
		local primitive = if string.find(action, "^PingJump")
			then "PingJump"
			elseif string.find(action, "^PingGuard") then "PingGuard"
			else nil
		assert(primitive ~= nil, `unexpected warning action {action}`)
		local delay = baseDelay
		if string.sub(action, -4) == "Late" then
			delay = math.max(baseDelay, state.attackImpactAt - 0.65 - state.elapsed)
		end
		insertInput(controller, question.seat, alignDelay(state, delay), primitive)
		controller.warningPlanned[state.attackIndex] = true
		return
	end
	insertInput(controller, question.seat, alignDelay(state, baseDelay), action)
end

local function applyDueInputs(controller: Controller, state: Round.State)
	while #controller.pendingInputs > 0 and controller.pendingInputs[1].at <= state.elapsed + TIME_EPSILON do
		local input = table.remove(controller.pendingInputs, 1)
		if state.status == "Running" then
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
		scheduleInputs(controller, state, question, action)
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
		return collectQuestions(controller, state)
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
		nextCatAt = CAT_FIRST_DECISION_AT,
		triggers = {},
		seenPing = { Front = 0, Rear = 0 },
		warningPlanned = {},
		pendingInputs = {},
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
		Round.step(state, FIXED_DT, nil)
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
