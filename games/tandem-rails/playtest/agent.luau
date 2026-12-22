--!nonstrict

local process = require("@lune/process")
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")
local Round = require("../src/shared/Round")

local state = Round.new(process.args[1])
local events, pending = {}, {}
local hits, heals = 0, 0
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

local function observe()
	local seats = { Front = Round.riderView(state, "Front"), Rear = Round.riderView(state, "Rear") }
	print(serde.encode("json", { seats = seats }))
	local commands = serde.decode("json", stdio.readLine())
	for _, command in commands do
		if command.read then
			record(command.role, "read", command.read)
		end
		record(command.role, "decisionInput", command.action)
		for _, input in command.inputs do
			table.insert(pending, { at = state.elapsed + input[1], role = command.role, action = input[2] })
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
