--!strict

local ReplicatedStorage = game:GetService("ReplicatedStorage")

local Round = require(ReplicatedStorage.Shared.Round)
local Recording = require(ReplicatedStorage.Shared.WatchAIReplay)

export type Playback = {
	nextIndex: number,
}

local EPSILON = 1e-6
local playbacks: { [Round.State]: Playback } = {}
setmetatable(playbacks, { __mode = "k" })

local AgentMatch = {}

local function applyInput(state: Round.State, seat: string, action: string)
	if seat == "Cat" then
		Round.catInput(state, action)
	elseif seat == "Front" or seat == "Rear" then
		Round.input(state, seat :: Round.Role, action, nil)
	end
end

local function applyDueInputs(state: Round.State, playback: Playback)
	while playback.nextIndex <= #Recording.inputs do
		local input = Recording.inputs[playback.nextIndex]
		if input.at > state.elapsed + EPSILON then
			break
		end
		applyInput(state, input.seat, input.action)
		playback.nextIndex += 1
	end
end

local function stepOneInterval(state: Round.State, playback: Playback, dt: number)
	applyDueInputs(state, playback)
	local stepSize = dt
	local nextInput = Recording.inputs[playback.nextIndex]
	if nextInput ~= nil then
		local untilInput = nextInput.at - state.elapsed
		if untilInput <= EPSILON then
			applyDueInputs(state, playback)
			return 0
		end
		stepSize = math.min(stepSize, untilInput)
	end
	Round.step(state, stepSize, nil)
	applyDueInputs(state, playback)
	return stepSize
end

function AgentMatch.start(_mode: Round.Mode?, _opponent: Round.Opponent?): Round.State
	-- The generated WatchAI recording is authoritative. Requested values are accepted
	-- for caller compatibility but intentionally do not fork the recorded match.
	local state = Round.new(Recording.mode :: Round.Mode, Recording.opponent :: Round.Opponent)
	playbacks[state] = { nextIndex = 1 }
	return state
end

function AgentMatch.step(state: Round.State, dt: number)
	local playback = playbacks[state]
	assert(playback ~= nil, "AgentMatch.step requires a state returned by AgentMatch.start")
	if dt <= 0 or state.status ~= "Running" then
		return
	end
	local remaining = dt
	local guard = 0
	while remaining > EPSILON and state.status == "Running" do
		guard += 1
		assert(guard <= math.max(32, #Recording.inputs * 2 + 8), "AgentMatch replay did not advance")
		local advanced = stepOneInterval(state, playback, remaining)
		if advanced <= EPSILON then
			-- A same-timestamp input batch was consumed; keep the remaining time unchanged.
			continue
		end
		remaining = math.max(0, remaining - advanced)
	end
end

return table.freeze(AgentMatch)
