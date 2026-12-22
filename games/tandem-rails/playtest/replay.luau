--!nonstrict

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local play = require("./playRound")

for _, trial in serde.decode("json", fs.readFile(process.args[1])) do
	trial.controllers = { Front = "fixed-policy", Rear = "fixed-policy" }
	local result = play(trial)
	fs.writeFile(`{process.args[2]}/{trial.id}.json`, serde.encode("json", result))
end
