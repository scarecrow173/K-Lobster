--!nonstrict

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local Round = require("../src/shared/Round")
local Config = require("../src/shared/GameConfig")
local policy = require("./policy")

local function play(trial)
	local state = Round.new(trial.variant)
	local events, players = {}, {}
	local hazards, hits, heals = 0, 0, 0
	local function record(role, kind, value)
		table.insert(events, { at = state.elapsed, role = role, kind = kind, value = value })
	end
	for _, role in { "Front", "Rear" } do
		players[role] = policy(role, trial.players[role], trial.offset, function(kind, value)
			record(role, kind, value)
		end)
	end
	local tick = 0
	while state.status == "Running" do
		if tick % 2 == 0 then
			local row = state.rows[state.nextRow]
			local visible = row and row.time - state.elapsed <= Round.window(row) and not state.returnAt
			local warning = state.elapsed >= state.attackTelegraphAt
			local views = {
				Front = {
					nextLane = if state.returnAt then 0 elseif visible then row.targetLane else nil,
					bonusLane = if visible then row.bonusLane else nil,
					recoveryLane = if visible then Round.recoveryLane(row, state.lives) else nil,
					returnAt = state.returnAt,
				},
				Rear = { attack = if warning then state.attackKind else "" },
			}
			for role, view in views do
				view.elapsed = state.elapsed
				view.lives = state.lives
				view.combo = state.combo
				view.segment = state.segment
				view.level = state.level
				view.course = state.course
				view.preference = state.preference
				view.decision = Round.decision(state)
				view.lane = state.lane
				local ping = state.pings[role]
				view.ping = ""
				local impact = if role == "Front" and warning then state.attackImpactAt - ping.at else 0
				if ping.id > 0 and state.elapsed - ping.at < Config.pingDuration(impact) then
					view.ping = ping.text
					if role == "Front" and warning then
						view.ping ..= string.format(" %.1f", state.attackImpactAt - state.elapsed)
					end
				end
			end
			for _, role in { "Front", "Rear" } do
				players[role](views[role], function(action)
					record(role, "input", action)
					Round.input(state, role, action, nil)
				end)
			end
		end
		local lives, row, attack, coins = state.lives, state.nextRow, state.attackIndex, state.coins
		local pendingReturn = state.returnAt
		Round.step(state, 1 / 30, nil)
		local returned = pendingReturn and not state.returnAt
		if row ~= state.nextRow or attack ~= state.attackIndex or returned then
			local damage = math.max(0, lives - state.lives)
			hits += damage
			hazards += 1
			record("team", if returned then "return" elseif row ~= state.nextRow then "row" else "attack", damage)
			if state.lives > lives then
				heals += state.lives - lives
				record("team", "heal", state.lives - lives)
			end
			if state.mode ~= "Classic" then
				record("team", "combo", state.combo)
				if row ~= state.nextRow and state.rows[row].bonusLane ~= nil then
					record("team", "forkCoins", state.coins - coins)
					if state.returnAt then
						record("team", "challenge", state.returnAt)
					end
				end
			end
		end
		tick += 1
		assert(state.elapsed <= Config.Duration and tick <= Config.Duration * 30 + 1, "round exceeded duration")
	end
	return {
		id = trial.id,
		mode = state.mode,
		bonusScore = state.bonusScore,
		clear = state.status == "Clear",
		score = Round.score(state),
		hits = hits,
		heals = heals,
		initialLives = Config.Lives,
		lives = state.lives,
		hazards = hazards,
		coins = state.coins,
		events = events,
	}
end

for _, trial in serde.decode("json", fs.readFile(process.args[1])) do
	local result = play(trial)
	fs.writeFile(`{process.args[2]}/{trial.id}.json`, serde.encode("json", result))
end
