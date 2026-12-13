--!strict

local process = require("@lune/process")
local files = require("./files")
local gameSetup = require("./game_setup")

local report, finish = require("./validators/reporter").new()

local function run()
	if process.args[2] then
		error("Usage: mise run net:gen [game]", 0)
	end
	local count = 0
	for _, game in files.projects(process.args[1]) do
		count += gameSetup.generate(game)
	end
	if count == 0 then
		print("No .blink schemas found")
	end
end

local ok, reason = xpcall(run, debug.traceback)
if not ok then
	report(
		"BLINK_GENERATE",
		"scripts/netgen.luau",
		tostring(reason),
		"All selected network schemas compile",
		"Check the schema path and compiler output, then rerun mise run net:gen [game]."
	)
end
finish()
print("Network generation passed")
