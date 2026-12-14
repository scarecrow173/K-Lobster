--!nonstrict

local process = require("@lune/process")
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")
local Round = require("../src/shared/Round")
local Config = require("../src/shared/GameConfig")

local state = Round.new(process.args[1])
local players = serde.decode("json", process.args[2])
local offset = tonumber(process.args[3])
local events, pending = {}, {}
local hits, heals = 0, 0
local seen = { Front = 0, Rear = 0 }
local lastRow, lastAttack, lastReturn, lastVote, lastChoice = 0, 0, nil, 0, 0
local lanes = { [-1] = "Left", [0] = "Center", [1] = "Right" }

if process.args[4] == "intro" then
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

local questions = {
	track = "Which lane should you signal to Rear? nextLane is the safe route. Wait sends nothing.",
	steer = "Choose a destination based on the new ping: 左 Left, 中央 Center, 右 Right. Wait ignores the ping.",
	cat = "Warn Front about the visible attack: Tackle needs Jump, Punch needs Guard. Wait sends no warning.",
	defend = "Which defense covers impact? ジャンプ means Jump, ガード Guard. Late centers the defense on impact. Wait skips defense.",
	["return"] = "Which lane should you signal for the timed return to center?",
	vote = "Which offer do you want to recommend for the upcoming section?",
	choose = "Which offer best balances your priorities and the partner preference?",
}

local descriptions = {
	PingLeft = "Signal the left lane",
	PingCenter = "Signal the center lane",
	PingRight = "Signal the right lane",
	GoLeft = "Move to the left lane",
	GoCenter = "Move to the center lane",
	GoRight = "Move to the right lane",
	PingJump = "Warn partner to jump against a tackle",
	PingGuard = "Warn partner to guard against a punch",
	Jump = "Jump as soon as possible",
	JumpLate = "Jump just before impact",
	Guard = "Guard as soon as possible",
	GuardLate = "Guard just before impact",
	Wait = "Skip this opportunity without acting",
}

local function defenseDelay(action, delay, secondsLeft)
	return if string.match(action, "Late$") then math.max(delay, secondsLeft - 0.4) else delay
end

local function ask(role, event, actions, extra, delay)
	local view = {
		elapsed = math.round(state.elapsed * 1000) / 1000,
		lives = state.lives,
		score = Round.score(state),
		combo = state.combo,
		lane = lanes[state.lane],
		level = state.level,
		course = state.course,
		segment = state.segment,
	}
	for key, value in extra do
		view[key] = value
	end
	table.insert(actions, "Wait")
	local criteria = {}
	for _, action in actions do
		local offer = if extra.offers then extra.offers[string.sub(action, 7)] else nil
		criteria[action] = if offer
			then `Level {offer.level}, coins per row {offer.coinsPerNormalRow}, healing rows {offer.healingRows}`
			else descriptions[action]
	end
	local windows = nil
	if event == "defend" then
		windows = {}
		for _, candidate in actions do
			if candidate ~= "Wait" then
				local start = defenseDelay(candidate, delay, view.secondsLeft)
				local duration = if string.match(candidate, "^Jump") then Config.JumpDuration else Config.GuardDuration
				windows[candidate] = { start = start, duration = duration }
			end
		end
	end
	local junctionOpen = Round.decision(state)
	print(serde.encode("json", {
		role = role,
		event = event,
		question = questions[event],
		criteria = criteria,
		view = view,
		actions = actions,
		actionWindows = windows,
		budget = delay,
		epoch = math.max(junctionOpen, state.segment),
		replan = junctionOpen > 0,
	}))
	local action = string.gsub(stdio.readLine(), "%s+$", "")
	assert(table.find(actions, action), "invalid seat action")
	record(role, "decisionInput", action)
	if action == "Wait" then
		return
	end
	if action == "JumpLate" or action == "GuardLate" then
		delay = defenseDelay(action, delay, view.secondsLeft)
		action = string.gsub(action, "Late$", "")
	end
	local count = 1
	if event == "steer" then
		local destination = table.find({ "GoLeft", "GoCenter", "GoRight" }, action) - 2
		local delta = destination - state.lane
		count = math.abs(delta)
		action = if delta > 0 then "Right" else "Left"
	end
	for i = 1, count do
		table.insert(pending, {
			at = state.elapsed + delay + (i - 1) * 0.15,
			role = role,
			action = action,
		})
	end
end

local function junction(index)
	local offers = {}
	for _, choice in { "Risk", "Steady", "Recover" } do
		local difficulty, reward = Round.projectedLevel(state.mode, state.level, choice)
		offers[choice] = {
			level = difficulty,
			coinsPerNormalRow = Config.SegmentRewards[reward],
			healingRows = Config.SegmentHealRows[reward],
		}
	end
	if lastVote ~= index then
		lastVote = index
		ask(
			"Rear",
			"vote",
			{ "PreferRisk", "PreferSteady", "PreferRecover" },
			{ offers = offers },
			players.Rear.cue + offset
		)
	elseif lastChoice ~= index and state.elapsed >= Round.decisionEnd(index) - 2.8 then
		lastChoice = index
		ask("Front", "choose", { "ChooseRisk", "ChooseSteady", "ChooseRecover" }, {
			offers = offers,
			preference = state.preference,
		}, players.Front.cue + offset)
	end
end

local function observe()
	local decision = Round.decision(state)
	if decision > 0 then
		junction(decision)
		return
	end
	local row = state.rows[state.nextRow]
	if state.returnAt and lastReturn ~= state.returnAt then
		lastReturn = state.returnAt
		ask(
			"Front",
			"return",
			{ "PingLeft", "PingCenter", "PingRight" },
			{ returnAt = state.returnAt },
			players.Front.cue + offset
		)
	elseif
		not state.returnAt
		and row
		and state.nextRow ~= lastRow
		and row.time - state.elapsed <= Round.window(row)
	then
		lastRow = state.nextRow
		ask("Front", "track", { "PingLeft", "PingCenter", "PingRight" }, {
			nextLane = lanes[row.targetLane],
			bonusLane = lanes[row.bonusLane],
			recoveryLane = lanes[Round.recoveryLane(row, state.lives)],
		}, players.Front.cue + offset)
	end
	if lastAttack ~= state.attackIndex and not state.attackResolved and state.elapsed >= state.attackTelegraphAt then
		lastAttack = state.attackIndex
		ask("Rear", "cat", { "PingJump", "PingGuard" }, { attack = state.attackKind }, players.Rear.cue + offset)
	end
	for _, role in { "Front", "Rear" } do
		local ping = state.pings[role]
		if ping.id > seen[role] then
			seen[role] = ping.id
			record(role, "read", ping.text)
			local delay = players[role].reaction + offset
			if role == "Front" then
				ask(role, "defend", { "Jump", "Guard", "JumpLate", "GuardLate" }, {
					ping = ping.text,
					secondsLeft = math.round((state.attackImpactAt - state.elapsed) * 10) / 10,
				}, delay)
			else
				ask(role, "steer", { "GoLeft", "GoCenter", "GoRight" }, { ping = ping.text }, delay)
			end
		end
	end
end

while state.status == "Running" do
	for i = #pending, 1, -1 do
		local input = pending[i]
		if input.at <= state.elapsed then
			Round.input(state, input.role, input.action, nil)
			record(input.role, "input", input.action)
			table.remove(pending, i)
		end
	end
	observe()
	local lives, segment, preference = state.lives, state.segment, state.preference
	Round.step(state, 1 / 30, nil)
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
end
print(serde.encode("json", {
	result = {
		clear = state.status == "Clear",
		mode = state.mode,
		elapsed = state.elapsed,
		lives = state.lives,
		coins = state.coins,
		score = Round.score(state),
		bonusScore = state.bonusScore,
		hits = hits,
		heals = heals,
		events = events,
	},
}))
