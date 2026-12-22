--!strict
-- Live spectator seat contract: per-seat public snapshots and primitive input
-- validation. Decision opportunities and input timing are owned by the Python
-- seat_protocol module; this module only transports what Round already knows.
local Round = require("./Round")
local Decisions = {}
local FIXED_DT = 1 / 30
local TIME_EPSILON = 1e-6

type Seat = "Front" | "Rear" | "Cat"

local RIDER_INPUTS: { [string]: { [string]: boolean } } = {
	Front = {
		Jump = true,
		Guard = true,
		PingLeft = true,
		PingCenter = true,
		PingRight = true,
		ChooseRisk = true,
		ChooseSteady = true,
		ChooseRecover = true,
	},
	Rear = {
		Left = true,
		Right = true,
		PingJump = true,
		PingGuard = true,
		PreferRisk = true,
		PreferSteady = true,
		PreferRecover = true,
	},
}

function Decisions.snapshot(state: Round.State, seat: Seat): { [string]: any }
	if seat == "Cat" then
		return Round.catView(state)
	end
	return Round.riderView(state, seat)
end

function Decisions.validInput(state: Round.State, seat: Seat, action: string): boolean
	if type(action) ~= "string" or action == "" then
		return false
	end
	if seat == "Cat" then
		return Round.catActionAllowed(action, state.opponent)
	end
	local inputs = RIDER_INPUTS[seat]
	return inputs ~= nil and inputs[action] == true
end

function Decisions.apply(state: Round.State, seat: Seat, action: string)
	if seat == "Cat" then
		Round.catInput(state, action)
	else
		Round.input(state, seat :: Round.Role, action, nil)
	end
end

Decisions.dt = FIXED_DT
Decisions.epsilon = TIME_EPSILON
return table.freeze(Decisions)
