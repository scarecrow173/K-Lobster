--!strict

local fs = require("@lune/fs")
local process = require("@lune/process")
local files = require("./files")

local report, finish = require("./validators/reporter").new()

local function run()
	if process.args[2] then
		error("Usage: mise run build [game]", 0)
	end
	if not fs.isDir("build") then
		fs.writeDir("build")
	end
	local games = files.projects(process.args[1])
	if #games == 0 then
		error("No game projects with default.project.json found", 0)
	end
	for _, name in games do
		local result = process.exec(
			"rojo",
			{ "build", `games/{name}/default.project.json`, "--output", `build/{name}.rbxl` },
			{ stdio = "inherit" }
		)
		if not result.ok then
			error(`rojo build for {name} exited with code {result.code}`, 0)
		end
	end
end

local ok, reason = xpcall(run, debug.traceback)
if not ok then
	report(
		"ROJO_BUILD",
		"games",
		tostring(reason),
		"Targeted project dependencies, networking and Rojo builds complete",
		"Correct the command output above, then rerun mise run build [game]."
	)
end
finish()
print("Build passed")
