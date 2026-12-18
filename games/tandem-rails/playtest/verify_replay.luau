--!nonstrict

local process = require("@lune/process")
local serde = require("@lune/serde")
local Round = require("../src/shared/Round")
local Recording = require("../src/shared/WatchAIReplay")

local EPSILON = 1e-6

local function applyInput(state, input)
	if input.seat == "Cat" then
		Round.catInput(state, input.action)
	else
		Round.input(state, input.seat, input.action, nil)
	end
end

local function applyDue(state, playback)
	while playback.nextIndex <= #Recording.inputs do
		local input = Recording.inputs[playback.nextIndex]
		if input.at > state.elapsed + EPSILON then
			break
		end
		applyInput(state, input)
		playback.nextIndex += 1
	end
end

local function replayStep(state, playback, dt)
	local remaining = dt
	local guard = 0
	while remaining > EPSILON and state.status == "Running" do
		guard += 1
		assert(guard <= math.max(32, #Recording.inputs * 2 + 8), "replay did not advance")
		applyDue(state, playback)
		local stepSize = remaining
		local nextInput = Recording.inputs[playback.nextIndex]
		if nextInput ~= nil then
			local untilInput = nextInput.at - state.elapsed
			if untilInput <= EPSILON then
				applyDue(state, playback)
				continue
			end
			stepSize = math.min(stepSize, untilInput)
		end
		Round.step(state, stepSize, nil)
		remaining = math.max(0, remaining - stepSize)
		applyDue(state, playback)
	end
end

local state = Round.new(Recording.mode, Recording.opponent)
local playback = { nextIndex = 1 }
local ticks = 0
while state.status == "Running" and ticks < 3000 do
	replayStep(state, playback, Recording.dt)
	ticks += 1
end

local final = {
	status = state.status,
	finishReason = state.finishReason,
	elapsed = state.elapsed,
	lives = state.lives,
	coins = state.coins,
	score = Round.score(state),
}
local expected = Recording.result
local differences = {}
for _, key in { "status", "finishReason", "lives", "coins", "score" } do
	if final[key] ~= expected[key] then
		table.insert(differences, { key = key, expected = expected[key], actual = final[key] })
	end
end
if math.abs(final.elapsed - expected.elapsed) > 0.001 then
	table.insert(differences, { key = "elapsed", expected = expected.elapsed, actual = final.elapsed })
end

print(serde.encode("json", {
	ok = #differences == 0 and playback.nextIndex > #Recording.inputs,
	inputs = #Recording.inputs,
	consumedInputs = playback.nextIndex - 1,
	ticks = ticks,
	final = final,
	expected = expected,
	differences = differences,
}))
if #differences > 0 or playback.nextIndex <= #Recording.inputs then
	process.exit(1)
end
