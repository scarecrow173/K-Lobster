--!nonstrict
local process = require("@lune/process")
local serde = require("@lune/serde")
local stdio = require("@lune/stdio")
local Decisions = require("../src/shared/SeatDecisions")
local Round = require("../src/shared/Round")

local state = Round.new("Classic", process.args[1])
for _, row in serde.decode("json", stdio.readLine()) do
	assert(Decisions.validInput(state, row.seat, row.action), `invalid {row.seat} gameplay input: {row.action}`)
end
