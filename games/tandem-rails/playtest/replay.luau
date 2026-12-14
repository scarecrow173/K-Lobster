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
	local hazards = 0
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
			local warning = state.elapsed >= state.attackTelegraphAt
			local views = {
				Front = {
					nextLane = if row and row.time - state.elapsed <= 1.5 then row.targetLane else nil,
					bonusLane = if row and row.time - state.elapsed <= 1.5 then row.bonusLane else nil,
					lives = state.lives,
					combo = state.combo,
				},
				Rear = { attack = if warning then state.attackKind else "" },
			}
			for role, view in views do
				view.elapsed = state.elapsed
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
		Round.step(state, 1 / 30, nil)
		if row ~= state.nextRow or attack ~= state.attackIndex then
			hazards += 1
			record("team", if row ~= state.nextRow then "row" else "attack", lives - state.lives)
			if state.mode == "Routes" then
				record("team", "combo", state.combo)
				if row ~= state.nextRow and state.rows[row].bonusLane ~= nil then
					record("team", "forkCoins", state.coins - coins)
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
		hits = Config.Lives - state.lives,
		hazards = hazards,
		coins = state.coins,
		events = events,
	}
end

for _, trial in serde.decode("json", fs.readFile(process.args[1])) do
	local result = play(trial)
	fs.writeFile(`{process.args[2]}/{trial.id}.json`, serde.encode("json", result))
end
