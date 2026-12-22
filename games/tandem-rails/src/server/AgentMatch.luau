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

function AgentMatch.start(_mode: Round.Mode?, _opponent: Round.Opponent?): Round.State
	-- The generated WatchAI recording is authoritative. Requested values are accepted
	-- for caller compatibility but intentionally do not fork the recorded match.
	local state = Round.new(Recording.mode :: Round.Mode, Recording.opponent :: Round.Opponent)
	playbacks[state] = { nextIndex = 1 }
	return state
end

function AgentMatch.prepareStep(state: Round.State)
	local playback = playbacks[state]
	if playback ~= nil then
		applyDueInputs(state, playback)
	end
end

function AgentMatch.finishStep(state: Round.State, _livesBefore: number)
	AgentMatch.prepareStep(state)
end

function AgentMatch.step(state: Round.State, dt: number)
	assert(playbacks[state] ~= nil, "AgentMatch.step requires a state returned by AgentMatch.start")
	if dt <= 0 or state.status ~= "Running" then
		return
	end
	AgentMatch.prepareStep(state)
	local livesBefore = state.lives
	Round.step(state, dt, nil)
	AgentMatch.finishStep(state, livesBefore)
end

return table.freeze(AgentMatch)
