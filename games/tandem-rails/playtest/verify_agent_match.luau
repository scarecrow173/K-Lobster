--!strict

local fs = require("@lune/fs")
local luau = require("@lune/luau")
local serde = require("@lune/serde")

local roundToken = {}
local replayToken = {}
local replicatedStorage = {
	Shared = {
		Round = roundToken,
		WatchAIReplay = replayToken,
	},
}
local gameService = {}
function gameService:GetService(name: string)
	if name == "ReplicatedStorage" then
		return replicatedStorage
	end
	return nil
end

local Round = require("../src/shared/Round")
local Replay = require("../src/shared/WatchAIReplay")
local inputCounts = {
	rider = 0,
	cat = 0,
}
local roundProxy = table.clone(Round)
local roundInput = Round.input
local roundCatInput = Round.catInput
function roundProxy.input(state: Round.State, role: Round.Role, action: string, bot: string?)
	inputCounts.rider += 1
	return roundInput(state, role, action, bot)
end
function roundProxy.catInput(state: Round.State, action: string)
	inputCounts.cat += 1
	return roundCatInput(state, action)
end

local function localRequire(target: unknown)
	if target == roundToken then
		return roundProxy
	end
	if target == replayToken then
		return Replay
	end
	return require(target :: string)
end

local source = fs.readFile("games/tandem-rails/src/server/AgentMatch.luau")
local chunk = luau.load(source, {
	debugName = "AgentMatch",
	environment = {
		game = gameService,
		require = localRequire,
	},
})
local AgentMatch = chunk()

local state = AgentMatch.start("Classic", "CPU")
assert(state.mode == Replay.mode, "AgentMatch uses the recorded mode instead of the requested mode")
assert(state.opponent == Replay.opponent, "AgentMatch uses the recorded opponent instead of the requested opponent")

local steps = 0
while state.status == "Running" and steps < 2400 do
	AgentMatch.step(state, 1 / 30)
	steps += 1
end

local final = {
	status = state.status,
	finishReason = state.finishReason,
	elapsed = state.elapsed,
	lives = state.lives,
	coins = state.coins,
	score = Round.score(state),
}
local differences = {}
for _, key in { "status", "finishReason", "elapsed", "lives", "coins", "score" } do
	if final[key] ~= Replay.result[key] then
		differences[key] = {
			expected = Replay.result[key],
			actual = final[key],
		}
	end
end
local differenceCount = 0
for _ in differences do
	differenceCount += 1
end
local consumedInputs = inputCounts.rider + inputCounts.cat
local result = {
	ok = differenceCount == 0 and consumedInputs == #Replay.inputs,
	inputs = #Replay.inputs,
	consumedInputs = consumedInputs,
	riderInputs = inputCounts.rider,
	catInputs = inputCounts.cat,
	steps = steps,
	final = final,
	expected = Replay.result,
	differences = differences,
}
print(serde.encode("json", result))
assert(result.ok, "AgentMatch replay diverged from the recorded outcome")
