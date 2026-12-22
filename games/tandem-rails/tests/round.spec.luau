--!strict

local Round = require("../src/shared/Round")
local Config = require("../src/shared/GameConfig")
local InputJournal = require("../../../packages/action-bus/src/InputJournal")
type Test = (name: string, body: () -> ()) -> ()

local function step(state: Round.State, seconds: number, bot: Round.Role?)
	local elapsed = 0
	while elapsed < seconds do
		local dt = math.min(0.025, seconds - elapsed)
		Round.step(state, dt, bot)
		elapsed += dt
	end
end

local function stepUntil(state: Round.State, target: number, bot: Round.Role?)
	while state.elapsed < target and state.status == "Running" do
		Round.step(state, math.min(0.025, target - state.elapsed), bot)
	end
end

local function pingForLane(lane: number): string
	if lane < 0 then
		return "PingLeft"
	end
	if lane > 0 then
		return "PingRight"
	end
	return "PingCenter"
end

return function(test: Test)
	test("CPU riders can be replaced by their accepted input stream", function()
		local source = Round.new("Hybrid", "CPU")
		local journal = InputJournal.new()
		source.recordInput = journal.record
		while source.status == "Running" do
			Round.step(source, 1 / 60, nil, true)
		end
		local entries = journal.snapshot()
		assert(#entries > 0, "expected rider inputs")
		local replay = Round.new("Hybrid", "CPU")
		for _, entry in entries do
			stepUntil(replay, entry.elapsed, nil)
			Round.input(replay, entry.role :: Round.Role, entry.action, nil)
		end
		stepUntil(replay, source.elapsed, nil)
		assert(replay.status == source.status and Round.score(replay) == Round.score(source), "replay outcome changed")
		assert(replay.lives == source.lives and replay.coins == source.coins, "replay rewards changed")
	end)

	test("seat cues respect visibility and never share the other rider's ping", function()
		local state = Round.new("Classic")
		state.pings.Front.text = "defense"
		state.pings.Rear.text = "lane"
		state.elapsed = state.rows[1].time - Round.window(state.rows[1])
		local front = Round.riderView(state, "Front")
		local rear = Round.riderView(state, "Rear")
		local cat = Round.catView(state)
		assert(front.catLane == nil and front.trapLane == nil and front.catEnergy == nil, "Front cannot see Cat")
		assert(rear.catLane == state.cat.lane and rear.catEnergy == nil, "Rear sees the lane but not energy")
		assert(cat.score == nil and cat.decision == nil and cat.pingText == nil, "Cat cannot see rider information")
		assert(front.nextLane == state.rows[1].targetLane and rear.nextLane == nil, "only Front sees the route")
		assert(
			front.attack == nil and front.pingText == "defense" and rear.pingText == "lane",
			"each rider gets only the incoming ping"
		)
		state.elapsed -= 0.1
		assert(Round.riderView(state, "Front").nextLane == nil, "route is hidden before the cue window")
	end)

	test("cat choices and accepted inputs agree at cooldown and energy boundaries", function()
		for _, energy in { 0, Config.CatAttackCost, Config.CatDashCost, Config.CatTrapCost } do
			for _, cooldown in { 0, 0.1 } do
				for _, action in Round.catControls("HybridCat") do
					local state = Round.new("Classic", "HybridCat")
					local cat = state.cat
					cat.energy, cat.cooldown = energy, cooldown
					local lane = cat.lane
					local offered = table.find(Round.catActions(state.opponent, cat, ""), action) ~= nil
					Round.catInput(state, action)
					assert(offered == (cat.lane ~= lane or cat.energy ~= energy), action)
				end
			end
		end
	end)
	local function prepareDecision(mode: Round.Mode): Round.State
		local state = Round.new(mode)
		state.elapsed = 10.99
		state.nextRow = 4
		state.attackTelegraphAt = 998.2
		state.attackImpactAt = 1000
		return state
	end

	local function lockWith(state: Round.State, choiceAction: string?, preferenceAction: string?)
		stepUntil(state, 11.1)
		assert(Round.decision(state) == 1, "first decision window is active")
		if preferenceAction ~= nil then
			Round.input(state, "Rear", preferenceAction)
		end
		if choiceAction ~= nil then
			Round.input(state, "Front", choiceAction)
		end
		stepUntil(state, 15.05)
	end

	local function laneTo(state: Round.State, lane: number)
		state.lane = lane
		state.lanePosition = lane
		state.transitionFrom = lane
		state.transitionElapsed = Config.LaneTime
	end

	test("rear steering clamps at the outer lanes", function()
		local state = Round.new()
		Round.input(state, "Rear", "Right")
		Round.input(state, "Rear", "Right")
		step(state, Config.LaneTime)
		assert(state.lane == 1, "right lane clamps at 1")
		assert(state.lanePosition == 1, "lane position catches up")
		Round.input(state, "Rear", "Left")
		Round.input(state, "Rear", "Left")
		Round.input(state, "Rear", "Left")
		step(state, Config.LaneTime)
		assert(state.lane == -1, "left lane clamps at -1")
	end)

	test("wrong roles and unknown inputs are rejected", function()
		local state = Round.new()
		Round.input(state, "Front", "Left")
		Round.input(state, "Rear", "Jump")
		Round.input(state, "Rear", "Explode")
		step(state, 0.3)
		assert(state.lane == 0, "front cannot steer")
		assert(state.jumpUntil == 0, "rear cannot jump")
		assert(state.coins == 0, "unknown input has no effect")
	end)

	test("rear bot follows an absolute lane ping only after its latency", function()
		local state = Round.new()
		Round.input(state, "Front", "PingRight", "Rear")
		step(state, Config.BotDelay - 0.05, "Rear")
		assert(state.lane == 0, "bot does not respond before latency")
		step(state, Config.LaneTime + 0.1, "Rear")
		assert(state.lane == 1, "bot uses the absolute ping target")
	end)

	test("front bot times an early defense ping so it is active at impact", function()
		local state = Round.new()
		state.rows = {}
		Round.input(state, "Rear", "PingJump", "Front")
		step(state, Config.BotDelay - 0.05, "Front")
		assert(state.jumpUntil == 0, "bot does not defend before latency")
		stepUntil(state, state.attackImpactAt + 0.02, "Front")
		assert(state.lives == Config.Lives, "early jump remains active through tackle impact")
	end)

	test("simultaneous opposite pings survive in the same tick", function()
		local state = Round.new()
		Round.input(state, "Front", "PingRight")
		Round.input(state, "Rear", "PingJump")
		assert(state.pings.Rear.text == "→ 右", "rear keeps its lane ping")
		assert(state.pings.Front.text == "ジャンプ！", "front keeps its defense ping")
		assert(state.pings.Rear.id ~= state.pings.Front.id, "recipient pings have independent records")
	end)

	test("wrong and matching defenses use inputs timed before impact", function()
		local wrong = Round.new()
		wrong.rows = {}
		stepUntil(wrong, wrong.attackImpactAt - 0.2)
		Round.input(wrong, "Front", "Guard")
		stepUntil(wrong, wrong.attackImpactAt + 0.02)
		assert(wrong.lives == Config.Lives - 1, "guard does not stop tackle")

		local matching = Round.new()
		matching.rows = {}
		stepUntil(matching, matching.attackImpactAt - 0.2)
		Round.input(matching, "Front", "Jump")
		stepUntil(matching, matching.attackImpactAt + 0.02)
		assert(matching.lives == Config.Lives, "jump stops tackle")
	end)

	test("safe lanes collect coins and blocked lanes cause damage", function()
		local state = Round.new()
		Round.input(state, "Rear", "Right")
		stepUntil(state, state.rows[1].time + 0.02)
		assert(state.coins == 1, "safe lane collects coin")
		assert(state.lives == Config.Lives, "safe lane is undamaged")

		local hit = Round.new()
		stepUntil(hit, hit.rows[1].time + 0.02)
		assert(hit.coins == 0, "blocked lane does not collect")
		assert(hit.lives == Config.Lives - 1, "blocked lane damages once")
	end)

	test("hazards resolve against the current transition position", function()
		local state = Round.new()
		stepUntil(state, state.rows[1].time - 0.05)
		Round.input(state, "Rear", "Right")
		stepUntil(state, state.rows[1].time + 0.02)
		assert(state.lane == 1, "requested lane is right")
		assert(state.coins == 0, "unfinished movement does not collect")
		assert(state.lives == Config.Lives - 1, "current position is still center")
	end)

	test("damage stops the round explicitly at zero lives", function()
		local state = Round.new()
		state.lives = 1
		stepUntil(state, state.rows[1].time + 0.02)
		assert(state.status == "Failed", "round fails at zero lives")
		local lane = state.lane
		Round.input(state, "Rear", "Right")
		step(state, 1)
		assert(state.lane == lane, "failed round ignores input")
	end)

	test("defense cue lasts through impact without stretching ordinary cues", function()
		assert(Config.pingDuration(1.5) >= 1.5, "early warning vanished")
		assert(Config.pingDuration(0) == 0.75, "ordinary cue duration changed")
	end)

	test("rear bot warns only near impact instead of at the telegraph start", function()
		local state = Round.new()
		state.rows = {}
		stepUntil(state, state.attackTelegraphAt + 0.1, "Rear")
		assert(state.pings.Front.id == 0, "no cue at the early telegraph")
		stepUntil(state, state.attackImpactAt - 0.62, "Rear")
		assert(state.pings.Front.id ~= 0, "cue exists near impact")
		assert(state.attackImpactAt - state.elapsed <= 0.65, "cue is within the reaction window")
	end)

	test("responding players finish a full round through real inputs", function()
		local state = Round.new()
		local lastAttack = 0
		while state.status == "Running" do
			local row = state.rows[state.nextRow]
			if row and row.time - state.elapsed <= 1.2 then
				if state.lane < row.targetLane then
					Round.input(state, "Rear", "Right")
				elseif state.lane > row.targetLane then
					Round.input(state, "Rear", "Left")
				end
			end
			if state.attackIndex ~= lastAttack and state.attackImpactAt - state.elapsed <= 0.75 then
				lastAttack = state.attackIndex
				if state.attackKind == "Tackle" then
					Round.input(state, "Front", "Jump")
				else
					Round.input(state, "Front", "Guard")
				end
			end
			Round.step(state, 0.025)
		end
		assert(state.status == "Clear", "round reaches the finish")
		assert(state.lives == Config.Lives, "correct responses avoid all damage")
		assert(state.coins == #state.rows, "round collects every coin")
		assert(
			Round.score(state) == state.coins * Config.CoinScore + state.lives * Config.LifeScore,
			"score is observable"
		)
	end)

	test("front player and rear bot finish with ping responses only", function()
		local state = Round.new()
		local pingedRow = 0
		local seenDefensePing = 0
		local respondAt = math.huge
		local responseAction = ""
		while state.status == "Running" do
			local row = state.rows[state.nextRow]
			if row and pingedRow < state.nextRow and row.time - state.elapsed <= 1.5 then
				pingedRow = state.nextRow
				Round.input(state, "Front", pingForLane(row.targetLane), "Rear")
			end
			local ping = state.pings.Front
			if ping.id ~= seenDefensePing and ping.text ~= "" then
				seenDefensePing = ping.id
				respondAt = state.elapsed + 0.2
				responseAction = if ping.text == "ジャンプ！" then "Jump" else "Guard"
			end
			if state.elapsed >= respondAt then
				Round.input(state, "Front", responseAction, "Rear")
				respondAt = math.huge
			end
			Round.step(state, 0.025, "Rear")
		end
		assert(state.status == "Clear", "bot-assisted round reaches the finish")
		assert(state.lives == Config.Lives, "bot defense pings are timely")
		assert(state.coins == #state.rows, "bot lane responses collect every coin")
	end)

	test("rear player and front bot finish after role swap coverage", function()
		local state = Round.new()
		local seenLanePing = 0
		local laneTarget: number? = nil
		local laneRespondAt = math.huge
		local cuedAttack = 0
		while state.status == "Running" do
			local ping = state.pings.Rear
			if ping.id ~= seenLanePing and ping.text ~= "" then
				seenLanePing = ping.id
				laneTarget = if ping.text:find("左") then -1 elseif ping.text:find("右") then 1 else 0
				laneRespondAt = state.elapsed + 0.2
			end
			if laneTarget ~= nil and state.elapsed >= laneRespondAt then
				if state.lane < laneTarget then
					Round.input(state, "Rear", "Right", "Front")
				elseif state.lane > laneTarget then
					Round.input(state, "Rear", "Left", "Front")
				end
				if state.lane == laneTarget then
					laneTarget = nil
				end
			end
			if cuedAttack ~= state.attackIndex and state.elapsed >= state.attackTelegraphAt then
				cuedAttack = state.attackIndex
				Round.input(state, "Rear", if state.attackKind == "Tackle" then "PingJump" else "PingGuard", "Front")
			end
			Round.step(state, 0.025, "Front")
		end
		assert(state.status == "Clear", "front-bot round reaches the finish")
		assert(state.lives == Config.Lives, "front bot times defenses from human pings")
		assert(state.coins == #state.rows, "front bot lane cues are actionable")
	end)

	test("default Classic mode keeps the original row pattern and scoring fields", function()
		local state = Round.new()
		assert(state.mode == "Classic", "default mode is Classic")
		assert(state.combo == 0, "classic combo starts empty")
		assert(state.bonusScore == 0, "classic bonus starts empty")
		assert(#state.rows == 24, "classic row count is unchanged")
		local expected = { 1, 0, -1, 1 }
		for index, target in expected do
			local row = state.rows[index]
			assert(row.targetLane == target, "classic target pattern is unchanged")
			assert(row.coinLane == target, "classic coin remains on the target lane")
			assert(row.bonusLane == nil, "classic rows have no bonus lane")
			assert(#row.blocked == 2, "classic rows block both other lanes")
		end
	end)

	test("routes geometry forms twelve forced-side and fork pairs", function()
		local state = Round.new("Routes")
		assert(state.mode == "Routes", "routes mode is stored")
		assert(#state.rows == 24, "routes keeps 24 rows")
		local expectedSides = { 1, -1, -1, 1, -1, 1, 1, 1, -1, -1, 1, -1 }
		local forks = 0
		for pair = 1, 12 do
			local side = expectedSides[pair]
			local forced = state.rows[pair * 2 - 1]
			local fork = state.rows[pair * 2]
			assert(forced.targetLane == side, "odd row forces its route side")
			assert(forced.bonusLane == nil, "odd row has no bonus")
			assert(#forced.blocked == 2, "odd row blocks both other lanes")
			assert(table.find(forced.blocked, side) == nil, "forced side remains safe")
			assert(fork.targetLane == 0, "even fork is safe at center")
			assert(fork.bonusLane == -side, "even fork bonus is opposite the forced side")
			forks += 1
			assert(#fork.blocked == 1, "fork blocks only the previous side")
			assert(fork.blocked[1] == side, "previous side is the blocked fork lane")
		end
		assert(forks == 12, "routes has twelve fork rows")
	end)

	local function driveRoutesOpening(choice: number): Round.State
		local state = Round.new("Routes")
		stepUntil(state, 0.1)
		Round.input(state, "Rear", "Right")
		Round.input(state, "Front", "PingRight")
		stepUntil(state, state.attackTelegraphAt + 0.05)
		Round.input(state, "Rear", "PingJump")
		stepUntil(state, state.attackImpactAt - 0.2)
		Round.input(state, "Front", "Jump")
		stepUntil(state, state.attackImpactAt + 0.02)
		if choice == 0 then
			Round.input(state, "Rear", "Left")
			Round.input(state, "Front", "PingCenter")
		else
			Round.input(state, "Rear", "Left")
			Round.input(state, "Rear", "Left")
			Round.input(state, "Front", "PingLeft")
		end
		stepUntil(state, state.rows[2].time + 0.02)
		return state
	end

	test("routes bonus opening pays one immediately and two more after a synchronized center return", function()
		local center = driveRoutesOpening(0)
		assert(center.coins == 2, "center fork pays one additional coin")
		assert(center.combo == 3, "row, defense and fork chain synchronize")
		assert(center.bonusScore == 100, "third synchronized success awards a chain bonus")
		assert(center.lives == Config.Lives, "center route avoids damage")
		assert(center.returnAt == nil, "center fork starts no return challenge")

		local bonus = driveRoutesOpening(-1)
		assert(bonus.coins == 2, "opposite fork pays one additional coin immediately")
		assert(bonus.combo == 3, "bonus route keeps the same synchronization chain")
		assert(bonus.bonusScore == 100, "bonus route awards the same chain bonus")
		assert(bonus.lives == Config.Lives, "bonus route avoids damage")
		assert(bonus.returnAt ~= nil, "bonus fork starts the center return challenge")
		Round.input(bonus, "Rear", "Right")
		Round.input(bonus, "Front", "PingCenter")
		stepUntil(bonus, 7.3)
		assert(bonus.coins == 4, "successful center return pays the remaining two coins")
		assert(bonus.combo == 4, "center return continues the synchronization chain")
		assert(bonus.bonusScore == 100, "fourth success does not award another triple-chain bonus")
		assert(bonus.lives == Config.Lives, "successful center return avoids damage")
		assert(bonus.returnAt == nil, "return challenge clears after resolving")
	end)

	test("routes failed center return damages and resets combo without the extra coins", function()
		local state = driveRoutesOpening(-1)
		assert(state.coins == 2, "bonus fork pays its immediate coin")
		assert(state.combo == 3, "bonus fork enters the return challenge synchronized")
		stepUntil(state, 7.3)
		assert(state.coins == 2, "failed return does not pay the remaining two coins")
		assert(state.lives == Config.Lives - 1, "failed return damages once")
		assert(state.combo == 0, "failed return resets combo")
		assert(state.returnAt == nil, "failed return clears the challenge")
	end)

	test("routes previous side at a fork remains blocked at full life and resets combo", function()
		local state = Round.new("Routes")
		stepUntil(state, 0.1)
		Round.input(state, "Rear", "Right")
		Round.input(state, "Front", "PingRight")
		stepUntil(state, state.attackTelegraphAt + 0.05)
		Round.input(state, "Rear", "PingJump")
		stepUntil(state, state.attackImpactAt - 0.2)
		Round.input(state, "Front", "Jump")
		stepUntil(state, state.attackImpactAt + 0.02)
		Round.input(state, "Front", "PingRight")
		stepUntil(state, state.rows[2].time + 0.02)
		assert(state.coins == 1, "only the first row coin is kept")
		assert(state.lives == Config.Lives - 1, "previous side is blocked at the fork")
		assert(state.combo == 0, "damage resets the routes combo")
		assert(state.bonusScore == 0, "reset chain awards no bonus")
	end)

	test("routes recovery lane heals once with a fresh matching ping and caps at full life", function()
		local state = Round.new("Routes")
		assert(Round.recoveryLane(state.rows[2], Config.Lives) == nil, "full life keeps the recovery blocker red")
		assert(Round.recoveryLane(state.rows[2], Config.Lives - 1) == 1, "damaged recovery uses the previous side")
		stepUntil(state, state.attackTelegraphAt + 0.05)
		Round.input(state, "Rear", "PingJump")
		stepUntil(state, state.rows[1].time + 0.05)
		assert(state.lives == Config.Lives - 1, "unmatched first row leaves the cart damaged")
		Round.input(state, "Rear", "Right")
		Round.input(state, "Front", "PingRight")
		stepUntil(state, state.attackImpactAt - 0.2)
		Round.input(state, "Front", "Jump")
		stepUntil(state, state.rows[2].time + 0.02)
		assert(state.lives == Config.Lives, "fresh recovery ping heals exactly one life without overhealing")
		assert(state.coins == 0, "recovery lane grants no coins")
		assert(state.combo == 2, "defense and recovery synchronization both count")
	end)

	test("routes recovery lane without a ping passes without healing", function()
		local state = Round.new("Routes")
		stepUntil(state, state.attackTelegraphAt + 0.05)
		Round.input(state, "Rear", "PingJump")
		stepUntil(state, state.rows[1].time + 0.05)
		Round.input(state, "Rear", "Right")
		stepUntil(state, state.attackImpactAt - 0.2)
		Round.input(state, "Front", "Jump")
		stepUntil(state, state.rows[2].time + 0.02)
		assert(state.lives == Config.Lives - 1, "unpinged recovery lane does not heal")
		assert(state.coins == 0, "unpinged recovery lane grants no coins")
		assert(state.combo == 0, "unpinged recovery lane earns no combo")
		assert(state.status == "Running", "touching the green recovery lane does not damage")
	end)

	test("routes recovery lane ignores a stale ping outside the row window", function()
		local state = Round.new("Routes")
		stepUntil(state, 0.1)
		Round.input(state, "Front", "PingRight")
		stepUntil(state, state.attackTelegraphAt + 0.05)
		Round.input(state, "Rear", "PingJump")
		stepUntil(state, state.rows[1].time + 0.05)
		Round.input(state, "Rear", "Right")
		stepUntil(state, state.attackImpactAt - 0.2)
		Round.input(state, "Front", "Jump")
		stepUntil(state, state.rows[2].time + 0.02)
		assert(state.lives == Config.Lives - 1, "stale directional ping does not heal")
		assert(state.combo == 0, "stale directional ping earns no combo")
		assert(state.status == "Running", "stale-ping recovery lane remains a safe pass")
	end)

	test("routes safe lane without a matching ping earns no combo", function()
		local state = Round.new("Routes")
		stepUntil(state, 0.1)
		Round.input(state, "Rear", "Right")
		stepUntil(state, state.rows[1].time + 0.02)
		assert(state.coins == 1, "safe lane still collects")
		assert(state.combo == 0, "missing lane ping does not synchronize")
		assert(state.bonusScore == 0, "missing ping awards no bonus")
	end)

	local function driveRearWithFrontBot(state: Round.State, targetTime: number)
		local seenLanePing = 0
		local laneTarget: number? = nil
		local laneRespondAt = math.huge
		local cuedAttack = 0
		while state.elapsed < targetTime and state.status == "Running" do
			local lanePing = state.pings.Rear
			if lanePing.id ~= seenLanePing and lanePing.text ~= "" then
				seenLanePing = lanePing.id
				laneTarget = if lanePing.text:find("左") then -1 elseif lanePing.text:find("右") then 1 else 0
				laneRespondAt = state.elapsed + 0.12
			end
			if laneTarget ~= nil and state.elapsed >= laneRespondAt then
				if state.lane < laneTarget then
					Round.input(state, "Rear", "Right", "Front")
				elseif state.lane > laneTarget then
					Round.input(state, "Rear", "Left", "Front")
				end
				if state.lane == laneTarget then
					laneTarget = nil
				end
			end
			if cuedAttack ~= state.attackIndex and state.elapsed >= state.attackTelegraphAt then
				cuedAttack = state.attackIndex
				Round.input(state, "Rear", if state.attackKind == "Tackle" then "PingJump" else "PingGuard", "Front")
			end
			Round.step(state, 0.025, "Front")
		end
	end

	test("front bot chooses a bonus fork after combo and then cues the center return", function()
		local state = Round.new("Routes")
		driveRearWithFrontBot(state, state.rows[4].time - 1.45)
		assert(
			state.pings.Rear.text == "→ 右",
			"front bot chooses the row-four bonus lane once combo is established"
		)
		driveRearWithFrontBot(state, state.rows[4].time + 0.04)
		assert(state.returnAt ~= nil, "taking the bot-cued bonus starts the return challenge")
		assert(state.pings.Rear.text == "↑ 中央", "front bot immediately cues the center return")
		driveRearWithFrontBot(state, state.rows[4].time + Config.ReturnDelay + 0.1)
		assert(state.returnAt == nil, "center return challenge resolves")
		assert(state.lives == Config.Lives, "bot-cued bonus and return route avoid damage")
	end)

	test("front bot prioritizes a recovery cue while damaged and the lane heals", function()
		local state = Round.new("Routes")
		stepUntil(state, state.rows[1].time + 0.05, "Front")
		assert(state.lives == Config.Lives - 1, "ignored first row leaves the cart damaged")
		Round.input(state, "Rear", "PingJump", "Front")
		stepUntil(state, state.rows[2].time - 1.45, "Front")
		assert(state.pings.Rear.text == "→ 右", "front bot prioritizes the recovery lane over safe and bonus lanes")
		Round.input(state, "Rear", "Right", "Front")
		stepUntil(state, state.rows[2].time + 0.02, "Front")
		assert(state.lives == Config.Lives, "following the bot recovery cue heals one life")
		assert(state.coins == 0, "bot-cued recovery grants no coins")
	end)

	test("rear player and front bot finish a full Routes round", function()
		local state = Round.new("Routes")
		driveRearWithFrontBot(state, Config.Duration)
		assert(state.status == "Clear", "front-bot Routes round reaches the finish")
		assert(state.lives == Config.Lives, "front-bot Routes cues avoid all damage")
		assert(state.coins > #state.rows, "bonus returns add coins beyond the row count")
	end)

	test("course mode selections lock once and reject wrong roles or midsegment changes", function()
		local cases = {
			{ choose = "ChooseRisk", prefer = "PreferRisk", course = "Risk", letter = "R" },
			{ choose = "ChooseSteady", prefer = "PreferSteady", course = "Steady", letter = "S" },
			{ choose = "ChooseRecover", prefer = "PreferRecover", course = "Recover", letter = "H" },
		}
		for _, case in cases do
			local state = prepareDecision("Purpose")
			stepUntil(state, 11.1)
			Round.input(state, "Rear", case.choose)
			Round.input(state, "Front", case.prefer)
			assert(state.selection == "", "front cannot submit a rear preference action")
			assert(state.preference == "", "rear cannot submit a front selection action")
			Round.input(state, "Rear", case.prefer)
			Round.input(state, "Front", case.choose)
			assert(state.preference == case.course, "rear preference is visible before lock")
			assert(state.selection == case.course, "front selection is visible before lock")
			Round.input(state, "Rear", "Left")
			stepUntil(state, 15.05)
			assert(state.history == case.letter, "locked choice is appended to history")
			assert(state.course == case.course, "locked course is stored")
			assert(state.segment == 1, "first segment is locked")
			assert(state.selection == "" and state.preference == "", "lock clears pending votes")
			Round.input(state, "Front", "ChooseRecover")
			step(state, 0.1)
			assert(state.course == case.course, "lane-period input cannot change a locked course")
			assert(state.history == case.letter, "midsegment input cannot rewrite history")
		end
	end)

	test("course timeout defaults to steady and three locks accumulate distinct history", function()
		local state = prepareDecision("Difficulty")
		stepUntil(state, 15.05)
		assert(state.history == "S", "missing selection defaults to steady")
		assert(state.course == "Steady" and state.level == 3, "steady keeps the starting level")
		state.nextRow = #state.rows + 1
		state.elapsed = 30.99
		stepUntil(state, 31.1)
		Round.input(state, "Rear", "PreferRecover")
		Round.input(state, "Front", "ChooseRisk")
		assert(state.preference == "Recover" and state.selection == "Risk", "second window accepts both votes")
		stepUntil(state, 35.05)
		assert(state.history == "SR", "second lock appends without rewriting the first")
		assert(state.course == "Risk" and state.level == 4, "risk raises the cumulative difficulty")
		state.nextRow = #state.rows + 1
		state.elapsed = 50.99
		stepUntil(state, 51.1)
		Round.input(state, "Front", "ChooseRecover")
		stepUntil(state, 55.05)
		assert(state.history == "SRH", "third lock completes the three-segment history")
		assert(state.segment == 3 and state.course == "Recover", "third locked course is visible")
		assert(state.level == 3, "recovery lowers cumulative difficulty by one")
	end)

	test("course histories produce distinct cumulative levels and caps", function()
		local purposeRisk = Round.courseInfo("Purpose", "R")
		local purposeSteady = Round.courseInfo("Purpose", "S")
		local purposeRecover = Round.courseInfo("Purpose", "H")
		assert(purposeRisk.level == 5, "purpose risk is fixed at level five")
		assert(purposeSteady.level == 3, "purpose steady is fixed at level three")
		assert(purposeRecover.level == 1, "purpose recover is fixed at level one")
		assert(Round.courseInfo("Difficulty", "RRR").level == 5, "difficulty risk chain caps at five")
		assert(Round.courseInfo("Difficulty", "HHH").level == 1, "difficulty recovery chain caps at one")
		assert(Round.courseInfo("Difficulty", "RHR").level == 4, "difficulty history is cumulative")
		assert(Round.courseInfo("Hybrid", "RRR").level == 5, "hybrid difficulty uses the same cumulative cap")
		assert(Round.courseInfo("Hybrid", "RSH").course == "Recover", "course comes from the last locked trit")
	end)

	test("generated segment rows encode level count timing rewards healing and lane variety", function()
		local riskRows = Round.courseRows("Purpose", "R")
		local riskSegment = {}
		for _, row in riskRows do
			if row.segment == 1 then
				table.insert(riskSegment, row)
			end
		end
		assert(#riskSegment == 8, "level five uses eight rows")
		assert(math.abs(riskSegment[1].time - 17.5) < 0.001, "first locked row starts 2.5 seconds after lock")
		assert(riskSegment[#riskSegment].time <= 30, "segment rows finish before the next decision")
		for index, row in riskSegment do
			assert(row.reward == 3, "level five rows use the highest reward tier")
			assert(row.heal == false, "level five rows have no heal pickups")
			assert(math.abs((row.window or 0) - 1.35) < 0.001, "level five uses the shortest preview")
			if index > 1 then
				assert(row.targetLane ~= riskSegment[index - 1].targetLane, "consecutive rows do not reuse a lane")
				assert(row.time - riskSegment[index - 1].time > (row.window or 0), "preview windows do not overlap")
			end
		end
		local recoverRows = Round.courseRows("Purpose", "H")
		local recoverSegment = {}
		for _, row in recoverRows do
			if row.segment == 1 then
				table.insert(recoverSegment, row)
			end
		end
		assert(#recoverSegment == 4, "level one uses four rows")
		assert(recoverSegment[1].heal == true and recoverSegment[2].heal == true, "level one starts with two heals")
		assert(recoverSegment[3].heal == false, "later level-one rows are ordinary rewards")
		assert(recoverSegment[1].reward == 1, "level one uses the lowest reward tier")
		assert(math.abs((recoverSegment[1].window or 0) - 1.75) < 0.001, "level one uses the longest preview")
		local hybridRecovery = Round.courseRows("Hybrid", "H")
		local hybridFirst = nil
		for _, row in hybridRecovery do
			if row.segment == 1 then
				hybridFirst = row
				break
			end
		end
		assert(hybridFirst ~= nil and hybridFirst.heal == true, "hybrid keeps immediate recovery healing")
		assert(
			#hybridRecovery < #Round.courseRows("Hybrid", "R"),
			"hybrid obstacles still follow cumulative difficulty"
		)
	end)

	test("course rows contain no hazards during decisions including attacks", function()
		local rows = Round.courseRows("Hybrid", "RRR")
		for _, row in rows do
			for _, start in { 11, 31, 51 } do
				assert(not (row.time >= start and row.time < start + 4), "rows never resolve inside a decision window")
			end
		end
		for _, impact in Config.SegmentAttackImpacts do
			local telegraph = impact - Config.TelegraphDuration
			for _, start in { 11, 31, 51 } do
				local finish = start + 4
				assert(impact < start or impact >= finish, "attack impacts avoid decision windows")
				assert(telegraph >= finish or impact <= start, "attack telegraphs do not overlap decision windows")
			end
		end
		assert((Round.new("Purpose")).attackImpactAt == 4.5, "course modes use the fixed opening attack")
	end)

	test("purpose rows pay level rewards and recovery heals only with a fresh matching ping", function()
		local risk = prepareDecision("Purpose")
		lockWith(risk, "ChooseRisk", "PreferRisk")
		local riskRow = risk.rows[risk.nextRow]
		assert(riskRow.segment == 1, "first unresolved row is in the locked segment")
		laneTo(risk, riskRow.targetLane)
		stepUntil(risk, riskRow.time - 0.2)
		Round.input(risk, "Front", pingForLane(riskRow.targetLane))
		stepUntil(risk, riskRow.time + 0.02)
		assert(risk.coins == 3, "risk level-five row pays three coins")
		assert(risk.combo == 1, "matching course row ping starts linked combo")

		local heal = prepareDecision("Purpose")
		lockWith(heal, "ChooseRecover", "PreferRecover")
		local healRow = heal.rows[heal.nextRow]
		laneTo(heal, healRow.targetLane)
		heal.lives = 4
		stepUntil(heal, healRow.time - 0.2)
		Round.input(heal, "Front", pingForLane(healRow.targetLane))
		stepUntil(heal, healRow.time + 0.02)
		assert(heal.lives == 5, "fresh matching recovery ping heals one life")
		assert(heal.coins == 0, "heal pickup grants no coins")

		local unpinged = prepareDecision("Purpose")
		lockWith(unpinged, "ChooseRecover", nil)
		local row = unpinged.rows[unpinged.nextRow]
		laneTo(unpinged, row.targetLane)
		unpinged.lives = 4
		stepUntil(unpinged, row.time + 0.02)
		assert(unpinged.lives == 4, "unpinged recovery pickup does not heal")
		assert(unpinged.status == "Running", "unpinged recovery pickup is safe")

		local precise = prepareDecision("Purpose")
		lockWith(precise, "ChooseRecover", nil)
		local preciseRow = precise.rows[precise.nextRow]
		laneTo(precise, preciseRow.targetLane)
		precise.lives = 4
		stepUntil(precise, preciseRow.time - Round.window(preciseRow))
		Round.input(precise, "Front", pingForLane(preciseRow.targetLane))
		stepUntil(precise, preciseRow.time + 0.02)
		assert(precise.lives == 5, "ping exactly at the course window opening counts as fresh")
	end)

	test("course bots vote by state and front bot follows rear preference", function()
		local rear = prepareDecision("Purpose")
		stepUntil(rear, 11.05, "Rear")
		assert(rear.preference == "Steady", "rear bot defaults to steady")
		rear.preference = ""
		rear.lives = 3
		Round.step(rear, 0.025, "Rear")
		assert(rear.preference == "Recover", "rear bot prefers recovery at three lives")

		local front = prepareDecision("Purpose")
		stepUntil(front, 11.05)
		front.preference = "Risk"
		Round.step(front, 0.025, "Front")
		assert(front.selection == "Risk", "front bot follows supplied rear preference")

		local fallback = prepareDecision("Purpose")
		stepUntil(fallback, 14.5, "Front")
		assert(fallback.selection == "Steady", "front bot falls back to steady near timeout")
		fallback.selection = ""
		fallback.combo = 2
		Round.step(fallback, 0.025, "Front")
		assert(fallback.selection == "Risk", "front bot uses risk once combo is established")
	end)

	test("server state rows remain identical to deterministic client rows for the same history", function()
		for _, mode in { "Purpose", "Difficulty", "Hybrid" } do
			local state = prepareDecision(mode :: Round.Mode)
			lockWith(state, "ChooseRisk", "PreferSteady")
			local expected = Round.courseRows(mode :: Round.Mode, state.history)
			assert(#state.rows == #expected, "server and client row counts match")
			for index, row in expected do
				local actual = state.rows[index]
				assert(actual.time == row.time, "row timing is deterministic")
				assert(actual.targetLane == row.targetLane, "row target is deterministic")
				assert(actual.window == row.window, "row preview is deterministic")
				assert(actual.reward == row.reward, "row reward is deterministic")
				assert(actual.heal == row.heal, "row healing is deterministic")
			end
		end
	end)

	test("all course modes can be completed through ordinary lane defense and selection inputs", function()
		for _, mode in { "Purpose", "Difficulty", "Hybrid" } do
			local state = Round.new(mode :: Round.Mode)
			local lastAttack = 0
			while state.status == "Running" do
				local decision = Round.decision(state)
				if decision > 0 then
					Round.input(state, "Rear", "PreferSteady")
					Round.input(state, "Front", "ChooseSteady")
				end
				local row = state.rows[state.nextRow]
				if row and row.time - state.elapsed <= 1.2 then
					if state.lane < row.targetLane then
						Round.input(state, "Rear", "Right")
					elseif state.lane > row.targetLane then
						Round.input(state, "Rear", "Left")
					end
				end
				if state.attackIndex ~= lastAttack and state.attackImpactAt - state.elapsed <= 0.75 then
					lastAttack = state.attackIndex
					Round.input(state, "Front", if state.attackKind == "Tackle" then "Jump" else "Guard")
				end
				Round.step(state, 0.025)
			end
			assert(state.status == "Clear", "course round reaches the finish")
			assert(state.lives == Config.Lives, "correct ordinary inputs avoid all course damage")
			assert(state.history == "SSS", "three steady selections lock over the round")
			assert(state.coins > 0, "steady course pays row rewards")
		end
	end)

	test("opponent contract exposes a CPU default and a clean cat state", function()
		local state = Round.new()
		assert(state.opponent == "CPU", "default opponent remains the CPU")
		assert(state.cat.lane == 0, "cat starts in the center lane")
		assert(state.cat.cooldown == 0, "cat starts off cooldown")
		assert(state.cat.trapLane == Config.CatNoLane, "cat starts without a trap")
		assert(state.cat.trapAt == 0, "cat has no trap impact time")
		assert(state.cat.energy == Config.CatEnergyMax, "cat starts with full energy")
		assert(state.attackKind == "Tackle" and state.attackIndex == 1, "CPU keeps the original opening attack")

		for _, opponent in { "Attacker", "Chaser", "Director", "HybridCat" } do
			local controlled = Round.new(nil, opponent :: Round.Opponent)
			assert(controlled.opponent == opponent, "selected opponent is stored")
			assert(controlled.attackIndex == 0 and controlled.attackResolved, "controlled cats wait for cat input")
			assert(controlled.cat.trapLane == Config.CatNoLane, "controlled cats use the no-trap sentinel")
		end
	end)

	test("manual cat lane movement clamps and CPU cat input remains inert", function()
		local state = Round.new(nil, "Chaser")
		Round.catInput(state, "CatRight")
		Round.catInput(state, "CatRight")
		assert(state.cat.lane == 1, "cat lane clamps right")
		Round.catInput(state, "CatLeft")
		Round.catInput(state, "CatLeft")
		Round.catInput(state, "CatLeft")
		assert(state.cat.lane == -1, "cat lane clamps left")

		local cpu = Round.new()
		Round.catInput(cpu, "CatRight")
		Round.catInput(cpu, "CatTackle")
		assert(cpu.cat.lane == 0, "CPU cat ignores manual lane input")
		assert(cpu.attackIndex == 1, "CPU cat ignores manual attack input")
	end)

	test("opponent ability gates keep attacker chaser and director independent", function()
		local attacker = Round.new(nil, "Attacker")
		Round.catInput(attacker, "CatDash")
		Round.catInput(attacker, "CatTrap")
		assert(attacker.attackResolved, "attacker cannot dash")
		assert(attacker.cat.trapLane == Config.CatNoLane, "attacker cannot trap")

		local chaser = Round.new(nil, "Chaser")
		Round.catInput(chaser, "CatTackle")
		Round.catInput(chaser, "CatTrap")
		assert(chaser.attackResolved, "chaser cannot use timed attacks")
		assert(chaser.cat.trapLane == Config.CatNoLane, "chaser cannot trap")

		local director = Round.new(nil, "Director")
		Round.catInput(director, "CatTackle")
		Round.catInput(director, "CatDash")
		assert(director.attackResolved, "director cannot use timed attacks or dash")
	end)

	test("attacker tackle and punch are timed choices with the matching defenses", function()
		local tackle = Round.new(nil, "Attacker")
		tackle.rows = {}
		tackle.elapsed = 2.25
		Round.catInput(tackle, "CatTackle")
		assert(tackle.attackKind == "Tackle", "cat tackle selects a tackle")
		assert(tackle.attackTelegraphAt == 2.25, "manual attack telegraphs when chosen")
		assert(tackle.attackImpactAt == 2.25 + Config.TelegraphDuration, "manual attack uses the standard warning")
		Round.catInput(tackle, "CatPunch")
		assert(tackle.attackKind == "Tackle", "an active attack cannot be overwritten")
		stepUntil(tackle, tackle.attackImpactAt - 0.2)
		Round.input(tackle, "Front", "Jump")
		stepUntil(tackle, tackle.attackImpactAt + 0.02)
		assert(tackle.lives == Config.Lives, "jump answers a chosen tackle")

		local punch = Round.new(nil, "Attacker")
		punch.rows = {}
		Round.catInput(punch, "CatPunch")
		assert(punch.attackKind == "Punch", "cat punch selects a punch")
		stepUntil(punch, punch.attackImpactAt - 0.2)
		Round.input(punch, "Front", "Guard")
		stepUntil(punch, punch.attackImpactAt + 0.02)
		assert(punch.lives == Config.Lives, "guard answers a chosen punch")

		local open = Round.new(nil, "Attacker")
		open.rows = {}
		Round.catInput(open, "CatPunch")
		stepUntil(open, open.attackImpactAt + 0.02)
		assert(open.lives == Config.Lives - 1, "an unanswered chosen punch damages")
	end)

	test("cat energy spends on attacks and cooldown counts down while energy regenerates", function()
		local state = Round.new(nil, "Attacker")
		state.rows = {}
		Round.catInput(state, "CatTackle")
		assert(state.cat.energy == Config.CatEnergyMax - Config.CatAttackCost, "attack spends energy")
		assert(state.cat.cooldown == Config.CatAttackCooldown, "attack starts its cooldown")
		Round.step(state, 0.5)
		assert(math.abs(state.cat.cooldown - (Config.CatAttackCooldown - 0.5)) < 1e-6, "cooldown counts down")
		assert(
			math.abs(state.cat.energy - (Config.CatEnergyMax - Config.CatAttackCost + Config.CatEnergyRegen * 0.5))
				< 1e-6,
			"energy regenerates over time"
		)
	end)

	test("chaser dash hits only the cat lane and is lane avoidable", function()
		local hit = Round.new(nil, "Chaser")
		hit.rows = {}
		laneTo(hit, 1)
		Round.catInput(hit, "CatRight")
		Round.catInput(hit, "CatDash")
		assert(hit.attackKind == "Dash", "cat dash becomes a lane attack")
		assert(hit.attackImpactAt > hit.attackTelegraphAt, "cat dash has a warning window")
		stepUntil(hit, hit.attackImpactAt + 0.02)
		assert(hit.lives == Config.Lives - 1, "rider in the cat lane is hit by the dash")

		local avoid = Round.new(nil, "Chaser")
		avoid.rows = {}
		Round.catInput(avoid, "CatRight")
		Round.catInput(avoid, "CatDash")
		stepUntil(avoid, avoid.attackImpactAt + 0.02)
		assert(avoid.lives == Config.Lives, "rider outside the cat lane avoids the dash")
	end)

	test("director trap is telegraphed lane pressure that can be avoided", function()
		local hit = Round.new(nil, "Director")
		hit.rows = {}
		laneTo(hit, 1)
		Round.catInput(hit, "CatRight")
		Round.catInput(hit, "CatTrap")
		assert(hit.cat.trapLane == 1, "trap is placed in the cat lane")
		assert(hit.cat.trapAt == hit.elapsed + Config.CatTrapTelegraph, "trap impact time is visible immediately")
		Round.catInput(hit, "CatLeft")
		assert(hit.cat.trapLane == 1, "moving after placement does not move an armed trap")
		assert(Config.CatTrapTelegraph > Config.LaneTime, "trap telegraph leaves time to change lanes")
		stepUntil(hit, hit.cat.trapAt + 0.02)
		assert(hit.lives == Config.Lives - 1, "rider remaining in the trap lane is hit")
		assert(hit.cat.trapLane == Config.CatNoLane and hit.cat.trapAt == 0, "resolved trap clears to the sentinel")

		local avoid = Round.new(nil, "Director")
		avoid.rows = {}
		Round.catInput(avoid, "CatRight")
		Round.catInput(avoid, "CatTrap")
		stepUntil(avoid, Config.CatTrapTelegraph + 0.02)
		assert(avoid.lives == Config.Lives, "rider outside the trap lane avoids it")
	end)

	test("hybrid cat uses timed attacks traps and dashes", function()
		local state = Round.new(nil, "HybridCat")
		state.rows = {}
		Round.catInput(state, "CatRight")
		Round.catInput(state, "CatTrap")
		assert(state.cat.trapLane == 1, "hybrid can place a trap")
		stepUntil(state, Config.CatTrapCooldown + 0.05)
		assert(state.cat.trapLane == Config.CatNoLane, "hybrid trap resolves independently")
		Round.catInput(state, "CatDash")
		assert(state.attackKind == "Dash", "hybrid can also dash")

		local attack = Round.new(nil, "HybridCat")
		attack.rows = {}
		Round.catInput(attack, "CatTackle")
		assert(attack.attackKind == "Tackle", "hybrid keeps the timed attack choice")
	end)

	test("controlled opponents do not use the CPU automatic attack schedule", function()
		for _, opponent in { "Attacker", "Chaser", "Director", "HybridCat" } do
			local state = Round.new("Hybrid", opponent :: Round.Opponent)
			state.rows = {}
			step(state, 6)
			assert(state.attackIndex == 0 and state.attackResolved, "controlled opponent stays quiet without cat input")
			assert(state.lives == Config.Lives, "course obstacles remain independent of controlled cat pressure")
		end
	end)

	test("both rider bots finish Classic and course rounds without manual rider input", function()
		local classic = Round.new()
		while classic.status == "Running" do
			Round.step(classic, 0.025, nil, true)
		end
		assert(classic.status == "Clear", "both-bots round reaches the finish")
		assert(classic.lives == Config.Lives, "both bots coordinate defenses")
		assert(classic.coins == #classic.rows, "both bots coordinate lane movement")

		local course = Round.new("Hybrid")
		while course.status == "Running" do
			Round.step(course, 0.025, nil, true)
		end
		assert(course.status == "Clear", "both-bots course round reaches the finish")
		assert(course.history ~= "", "both bots lock course decisions")
		assert(course.lives == Config.Lives, "both bots coordinate course rows and attacks")
	end)

	test("rear bot movement in both-bots mode avoids dash and trap lanes", function()
		local dash = Round.new(nil, "Chaser")
		dash.rows = {}
		Round.catInput(dash, "CatDash")
		while not dash.attackResolved and dash.status == "Running" do
			Round.step(dash, 0.025, nil, true)
		end
		assert(dash.lives == Config.Lives, "bots leave the dash lane")
		assert(dash.lane ~= 0, "dash avoidance moves the cart")

		local trap = Round.new(nil, "Director")
		trap.rows = {}
		Round.catInput(trap, "CatTrap")
		while trap.cat.trapLane ~= Config.CatNoLane and trap.status == "Running" do
			Round.step(trap, 0.025, nil, true)
		end
		assert(trap.lives == Config.Lives, "bots leave the telegraphed trap lane")
	end)

	test("restart state is clean", function()
		local state = Round.new()
		state.lives = 0
		state.coins = 99
		state.status = "Failed"
		local restarted = Round.new()
		assert(restarted.status == "Running", "restart runs")
		assert(restarted.lives == Config.Lives, "restart restores lives")
		assert(restarted.coins == 0, "restart clears coins")
		assert(restarted.elapsed == 0, "restart clears elapsed time")
		assert(restarted.pings.Front.id == 0 and restarted.pings.Rear.id == 0, "restart clears cues")
		assert(restarted.mode == "Classic", "restart defaults to classic")
		assert(restarted.combo == 0, "restart clears combo")
		assert(restarted.bonusScore == 0, "restart clears bonus score")
		assert(restarted.returnAt == nil, "restart clears return challenge")
		assert(restarted.botReturnAt == nil, "restart clears bot return cue state")
		local purposeRestart = Round.new("Purpose")
		assert(purposeRestart.segment == 0 and purposeRestart.level == 3, "course restart resets segment and level")
		assert(purposeRestart.course == "" and purposeRestart.history == "", "course restart clears locked history")
		assert(
			purposeRestart.selection == "" and purposeRestart.preference == "",
			"course restart clears pending votes"
		)
		assert(#purposeRestart.rows == 3, "course restart keeps only opening rows")
		local routesRestart = Round.new("Routes")
		assert(routesRestart.mode == "Routes", "routes restart keeps its mode")
		assert(routesRestart.combo == 0 and routesRestart.bonusScore == 0, "routes restart chain is clean")
	end)
end
