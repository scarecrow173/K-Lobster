--!strict

local fs = require("@lune/fs")
local luau = require("@lune/luau")

local roundToken = {}
local configToken = {}
local replicatedStorage = {
	Shared = {
		Round = roundToken,
		GameConfig = configToken,
	},
}
local gameService = {}
function gameService:GetService(name: string)
	if name == "ReplicatedStorage" then
		return replicatedStorage
	end
	return nil
end

local function localRequire(target: unknown)
	if target == roundToken then
		return require("../src/shared/Round")
	end
	if target == configToken then
		return require("../src/shared/GameConfig")
	end
	return require(target :: string)
end

local source = fs.readFile("games/tandem-rails/src/server/LiveMatch.luau")
local chunk = luau.load(source, {
	debugName = "LiveMatch",
	environment = {
		game = gameService,
		require = localRequire,
	},
})
local LiveMatch = chunk()

local function nearly(actual: number, expected: number, message: string)
	assert(math.abs(actual - expected) < 0.04, `{message}: expected {expected}, got {actual}`)
end

local function containsKey(value: unknown, key: string): boolean
	if type(value) ~= "table" then
		return false
	end
	if (value :: any)[key] ~= nil then
		return true
	end
	for _, child in value :: any do
		if containsKey(child, key) then
			return true
		end
	end
	return false
end

local ROLE_FORBIDDEN = {
	Front = { "cat", "visibleCat", "catAttack", "attackKind", "attackImpactAt", "attackTelegraphAt", "rows", "pings" },
	Rear = { "rows", "forwardRows", "returnCenterIn", "partnerWarning", "pings", "energy", "cooldown" },
	Cat = {
		"rows",
		"forwardRows",
		"decision",
		"laneSignal",
		"partnerWarning",
		"pings",
		"coins",
		"score",
		"combo",
		"course",
		"level",
		"segment",
	},
}

local function has(actions: { string }, action: string): boolean
	return table.find(actions, action) ~= nil
end

local function assertPublicQuestion(question: any, seen: { [string]: boolean })
	assert(type(question.id) == "string" and question.id ~= "", "pending question has a stable string id")
	assert(type(question.event) == "string" and question.event ~= "", "pending question has an event")
	assert(type(question.actions) == "table" and #question.actions > 0, "pending question exposes action ids")
	assert(type(question.opportunity) == "table", "pending question exposes only public opportunity data")
	assert(type(question.view) == "table", "pending question exposes only public view data")
	assert(question.view.role == question.seat, "question view role matches its seat")
	assert(ROLE_FORBIDDEN[question.seat] ~= nil, `unknown live seat {tostring(question.seat)}`)
	local unique = {}
	for _, action in question.actions do
		assert(type(action) == "string" and action ~= "", "action ids are nonempty strings")
		assert(unique[action] ~= true, `duplicate action id {action}`)
		unique[action] = true
	end
	for _, key in ROLE_FORBIDDEN[question.seat] do
		assert(not containsKey(question.view, key), `{question.seat} observation leaks {key}`)
		assert(not containsKey(question.opportunity, key), `{question.seat} opportunity leaks {key}`)
	end
	seen[question.seat] = true
end

local function chooseAction(question: any): string
	local actions = question.actions
	local event = question.event
	if event == "act" then
		for _, action in { "CatTackle", "CatPunch", "CatDash", "CatTrap", "CatRight", "CatLeft", "Wait" } do
			if has(actions, action) then
				return action
			end
		end
	elseif event == "warn" then
		local now = if question.opportunity.attack == "Punch" then "PingGuardNow" else "PingJumpNow"
		local late = if question.opportunity.attack == "Punch" then "PingGuardLate" else "PingJumpLate"
		if has(actions, late) then
			return late
		end
		if has(actions, now) then
			return now
		end
	elseif event == "warnUrgent" then
		local now = if question.opportunity.attack == "Punch" then "PingGuardNow" else "PingJumpNow"
		if has(actions, now) then
			return now
		end
	elseif event == "defend" then
		if string.find(tostring(question.opportunity.signal), "ガード", 1, true) ~= nil then
			return "Guard"
		end
		return "Jump"
	elseif event == "track" or event == "return" then
		local lane = question.opportunity.safeLane
		if lane == "left" then
			return "PingLeft"
		end
		if lane == "right" then
			return "PingRight"
		end
		return "PingCenter"
	elseif event == "steer" then
		local signal = tostring(question.opportunity.signal)
		if string.find(signal, "左", 1, true) ~= nil then
			return "GoLeft"
		end
		if string.find(signal, "右", 1, true) ~= nil then
			return "GoRight"
		end
		return "GoCenter"
	elseif event == "trap" or event == "dash" then
		local dangerLane = question.opportunity.trapLane or question.opportunity.catLane
		if dangerLane == "left" then
			return "GoRight"
		end
		return "GoLeft"
	elseif event == "prefer" then
		return "PreferSteady"
	elseif event == "choose" then
		return "ChooseSteady"
	end
	return "Wait"
end

local function answerPending(state: any, seen: { [string]: boolean }): number
	local payload = LiveMatch.pendingQuestions(state)
	assert(payload.active == true, "a started live match is active")
	local count = 0
	for _, question in payload.questions do
		assertPublicQuestion(question, seen)
		local action = chooseAction(question)
		assert(has(question.actions, action), `mock chose unavailable action {action} for {question.id}`)
		local accepted, reason = LiveMatch.submitAction(question.id, action)
		assert(accepted, `valid action {action} was rejected: {tostring(reason)}`)
		count += 1
	end
	return count
end

local function observe(state: any, observed: { [string]: boolean })
	if state.pings.Front.text == "ジャンプ！" then
		observed.jumpWarning = true
	end
	if state.pings.Rear.text == "→ 右" then
		observed.rightSignal = true
	end
	if state.jumpUntil > state.elapsed then
		observed.jumpActive = true
	end
	if state.lane == 1 then
		observed.movedRight = true
	end
end

local function runLive(state: any, targetElapsed: number, seen: { [string]: boolean }, observed: { [string]: boolean }?)
	local guard = 0
	while state.status == "Running" and state.elapsed + 1e-6 < targetElapsed do
		guard += 1
		assert(guard < 1200, "live mock exceeded its simulation budget")
		LiveMatch.step(state, 1 / 30)
		if observed ~= nil then
			observe(state, observed)
		end
		answerPending(state, seen)
	end
end

local function stepUntilEvent(state: any, event: string): any
	for _ = 1, 120 do
		LiveMatch.step(state, 1 / 30)
		local payload = LiveMatch.pendingQuestions(state)
		for _, question in payload.questions do
			if question.event == event then
				return question
			end
		end
	end
	error(`no pending {event} question appeared`)
end

local seen = {}
local observed = {}
local state = LiveMatch.start("Classic", "HybridCat")
assert(LiveMatch.status(state) == "connecting", "a new live match starts connecting")

local catQuestion = stepUntilEvent(state, "act")
nearly(state.elapsed, 1, "the first cat question appears at the public cat decision time")
assert(catQuestion.seat == "Cat", "the first live question is the cat turn")
assertPublicQuestion(catQuestion, seen)
assert(has(catQuestion.actions, "CatTackle"), "the first hybrid cat turn can choose Tackle")

local pausedAt = state.elapsed
LiveMatch.step(state, 0.5)
assert(state.elapsed == pausedAt, "an unanswered public question pauses round time")
local retryPayload = LiveMatch.pendingQuestions(state)
assert(#retryPayload.questions == 1, "the missing driver can retry polling the first question")
assert(retryPayload.questions[1].id == catQuestion.id, "the first question keeps its id while the driver is missing")

local unknownAccepted = LiveMatch.submitAction("missing", "Wait")
assert(not unknownAccepted, "an unknown question id is rejected")
local invalidAccepted = LiveMatch.submitAction(catQuestion.id, "GoLeft")
assert(not invalidAccepted, "an action outside the question's action ids is rejected")
retryPayload = LiveMatch.pendingQuestions(state)
assert(#retryPayload.questions == 1, "rejected submissions do not consume the pending question")

local accepted, reason = LiveMatch.submitAction(catQuestion.id, "CatTackle")
assert(accepted, `the validated cat action is accepted: {tostring(reason)}`)
assert(LiveMatch.status(state) == "live", "the first accepted driver answer marks the match live")
assert(#LiveMatch.pendingQuestions(state).questions == 0, "an accepted submission consumes the question")

runLive(state, 3.4, seen, observed)
assert(state.attackKind == "Tackle", "the cat answer schedules the selected cat attack")
assert(state.attackResolved, "the fixed round reaches and resolves the cat attack")
assert(observed.jumpWarning == true, "the Rear seat warns Front through the module")
assert(observed.jumpActive == true, "the Front seat uses the warned defense through the module")
assert(observed.rightSignal == true, "the Front seat sends the visible safe-lane signal")
assert(observed.movedRight == true, "the Rear seat steers from Front's public signal")
assert(state.lives == 5, "the coordinated seats avoid the first attack and row")
assert(seen.Front and seen.Rear and seen.Cat, "the live mock exercises all three seats")

local course = LiveMatch.start("Hybrid", "HybridCat")
course.lives = 99
runLive(course, 15.2, seen, nil)
assert(LiveMatch.status(course) == "live", "course-mode live play remains healthy")
assert(#course.history >= 1, "live Front/Rear course inputs lock a course choice")

local realtime = LiveMatch.start("Classic", "Attacker")
LiveMatch.step(realtime, 1.5)
local first = LiveMatch.pendingQuestions(realtime, true)
local late = first.questions[1]
LiveMatch.step(realtime, 0.5)
local advanced = LiveMatch.pendingQuestions(realtime)
assert(advanced.elapsed > first.elapsed + 0.4, "inference cannot pause an armed match")
assert(advanced.expired[1] == late.id, "unanswered input expires on the game clock")
assert(not LiveMatch.submitAction(late.id, "CatPunch"), "stale attack cannot reach a later turn")
local nextTurn = nil
for _ = 1, 100 do
	LiveMatch.step(realtime, 1 / 30)
	nextTurn = LiveMatch.pendingQuestions(realtime).questions[1]
	if nextTurn then
		break
	end
end
assert(nextTurn and LiveMatch.submitAction(nextTurn.id, "Wait"), "voluntary wait is a valid choice")
LiveMatch.step(realtime, 0.3)
assert(not table.find(advanced.expired, nextTurn.id), "Wait is not a missed deadline")

local invalid = LiveMatch.start("Classic", "CPU")
assert(LiveMatch.status(invalid) == "failed", "an inert CPU opponent is not a controlled live cat")
LiveMatch.step(invalid, 0.1)
assert(invalid.elapsed > 0.09, "a failed live match does not stay paused for a driver")

print(
	`livemock ok: {LiveMatch.status(state)} driver-polled three-seat contract, first question retry, validated actions`
)
