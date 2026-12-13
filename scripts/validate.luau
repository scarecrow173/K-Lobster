--!strict

local files = require("./files")
local phases = require("./phases")
local assets = require("./validators/assets_regulation")
local animation = require("./validators/animation_regulation")
local models = require("./validators/datamodel_gimmicks")
local events = require("./validators/event_schema")
local input = require("./validators/input_abstraction")
local source = require("./validators/luau_strict")
local vfx = require("./validators/vfx_regulation")
local capture = require("./validators/capture_scene_regulation")
local report, finish = require("./validators/reporter").new()

local function run()
	local registered = assets.catalog(report)
	local shared = assets.scan("assets", registered, report)
	animation.scanTree("assets", report)
	for _, name in files.directories("packages") do
		local root = "packages/" .. name
		if name ~= "action-bus" then
			input.scan(root, report)
		end
		source(root, report)
		events.scan(root, shared, {}, report)
		vfx.scan(root, shared, {}, report)
		animation.scanTree(root, report)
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
		animation.scanFile(`build/{name}.rbxl`, report)
		animation.scanTree(root .. "/assets", report)
		capture.scan(root, report)
		if index >= 2 then
			input.scan(root .. "/src", report)
			source(root, report)
			local own = assets.scan(root .. "/assets", registered, report)
			events.scan(root, shared, own, report)
			vfx.scan(root, shared, own, report)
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
