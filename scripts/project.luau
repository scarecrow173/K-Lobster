--!strict

local process = require("@lune/process")
local files = require("./files")

local report, finish = require("./validators/reporter").new()

local function run()
	local action = process.args[1]
	local target = process.args[2]
	if (action ~= "serve" and action ~= "sourcemap") or not target or process.args[3] then
		error("Usage: mise run <serve|sourcemap> <game>", 0)
	end
	local name = files.projects(target)[1]
	local project = `games/{name}/default.project.json`
	local params = if action == "serve"
		then { "serve", project }
		else { "sourcemap", project, "--absolute", "--include-non-scripts", "--output", "sourcemap.json" }
	local result = process.exec("rojo", params, { stdio = "inherit" })
	if not result.ok then
		error(`rojo {action} for {name} exited with code {result.code}`, 0)
	end
end

local ok, reason = xpcall(run, debug.traceback)
if not ok then
	report(
		"ROJO_PROJECT",
		"games",
		tostring(reason),
		"A valid game project target",
		"Use a directory under games/ with default.project.json, then rerun the task."
	)
end
finish()
