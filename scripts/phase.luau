--!strict

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local phases = require("./phases")
local files = require("./files")
local report, finish = require("./validators/reporter").new()

local gameName, action = process.args[1], process.args[2]
if not table.find(files.directories("games"), gameName) or (action and action ~= "--advance") then
	report(
		"PHASE_ARGS",
		"games",
		"Unknown game or action",
		"Game folder and optional --advance",
		"Run mise run phase -- sandbox to audit without advancing."
	)
	finish()
end
local root = `games/{gameName}`
local path = root .. "/phase.toml"
local index, data = phases.read(path, report)
finish()
local stage = phases.stages[index]
print(stage.id, data.exit_gate)
for _, key in stage.criteria do
	print(key, if data.exit_gate == "approved" then data.evidence[key] else "pending")
end
if not action then
	return
end
local nextStage = phases.stages[index + 1]
if data.exit_gate ~= "approved" or not nextStage then
	report(
		"PHASE_TRANSITION",
		path,
		`{stage.id}: {data.exit_gate}`,
		"Human approval and a following stage",
		"Keep pending until review. Record approved_by and each printed criterion in [evidence]. LiveOps is terminal."
	)
	finish()
end
local before = fs.readFile(path)
local function check()
	return process.exec("mise", { "run", "check" }, { stdio = "inherit" }).ok
end
if not check() or before ~= fs.readFile(path) then
	report(
		"PHASE_CHECK",
		path,
		"Preflight failed or manifest changed",
		"Green check on reviewed stage",
		"Resolve the diagnostics and review the current manifest."
	)
	finish()
end
local history = root .. "/gate-history.json"
local ok, reason = pcall(function()
	local records = {}
	if fs.isFile(history) then
		local text = fs.readFile(history)
		if not text:match("^%s*%[") then
			error("Expected a JSON array in " .. history)
		end
		records = serde.decode("json", text)
	end
	table.insert(
		records,
		{ from = stage.id, to = nextStage.id, evidence = data.evidence, at = os.date("!%Y-%m-%dT%H:%M:%SZ") }
	)
	local updated = serde.encode("json", records, true)
	fs.writeFile(path, serde.encode("toml", { current_phase = nextStage.id, exit_gate = "pending", evidence = "" }))
	if not check() then
		error("New stage failed check")
	end
	fs.writeFile(history, updated .. "\n")
end)
if not ok then
	fs.writeFile(path, before)
	report(
		"PHASE_ROLLBACK",
		path,
		tostring(reason),
		"Green check at next stage",
		"Fix the reported violations before retrying. Previous stage restored."
	)
	finish()
end
print(nextStage.id, stage.nextWork)
