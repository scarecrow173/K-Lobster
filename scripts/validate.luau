--!strict

local files = require("./files")
local phases = require("./phases")
local assets = require("./validators/assets_regulation")
local models = require("./validators/datamodel_gimmicks")
local events = require("./validators/event_schema")
local source = require("./validators/luau_strict")
local report, finish = require("./validators/reporter").new()

local function run()
	local registered = assets.catalog(report)
	local shared = assets.scan("assets", registered, report)
	for _, name in files.directories("packages") do
		local root = "packages/" .. name
		source(root, report)
		events.scan(root, shared, {}, report)
	end
	source("scripts", report)
	local games = files.directories("games")
	if #games == 0 then
		report(
			"GAME_MISSING",
			"games",
			"No games found",
			"At least one game",
			"Restore the game folder and its phase.toml."
		)
	end
	for _, name in games do
		local root = "games/" .. name
		local index = phases.read(root .. "/phase.toml", report)
		if not index then
			continue
		end
		print(name, phases.stages[index].id)
		models.scan(`build/{name}.rbxl`, index >= 2, report)
		if index >= 2 then
			source(root, report)
			local own = assets.scan(root .. "/assets", registered, report)
			events.scan(root, shared, own, report)
		end
	end
end

local ok, reason = xpcall(run, debug.traceback)
if not ok then
	report(
		"VALIDATOR_RUNTIME",
		"scripts/validate.luau",
		tostring(reason),
		"All validators complete",
		"Check the failing input and stack trace, then rerun mise run validate."
	)
end
finish()
print("Validation passed")
