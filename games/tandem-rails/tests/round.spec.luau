--!strict

local Round = require("../src/shared/Round")
local Config = require("../src/shared/GameConfig")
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
		local routesRestart = Round.new("Routes")
		assert(routesRestart.mode == "Routes", "routes restart keeps its mode")
		assert(routesRestart.combo == 0 and routesRestart.bonusScore == 0, "routes restart chain is clean")
	end)
end
