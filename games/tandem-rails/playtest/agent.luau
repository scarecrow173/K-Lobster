--!nonstrict

local process = require("@lune/process")
local serde = require("@lune/serde")
local play = require("./playRound")
local trial = {
	variant = process.args[1],
	players = serde.decode("json", process.args[2]),
	offset = tonumber(process.args[3]),
	intro = process.args[4],
	controllers = if process.args[5] then serde.decode("json", process.args[5]) else nil,
	recording = if process.args[6] then serde.decode("json", process.args[6]) else nil,
	opponent = process.args[7],
}
print(serde.encode("json", { result = play(trial) }))
