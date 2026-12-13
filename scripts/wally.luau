--!strict

local fs = require("@lune/fs")
local process = require("@lune/process")
local files = require("./files")
local gameSetup = require("./game_setup")

local report, finish = require("./validators/reporter").new()
local installed = 0

local function installPackage(name: string)
	local root = `packages/{name}`
	local result = process.exec("wally", { "install", "--project-path", root }, { stdio = "inherit" })
	if result.ok then
		installed += 1
	else
		report(
			"WALLY_INSTALL",
			`{root}/wally.toml`,
			`wally exited with code {result.code}`,
			"Package dependencies install successfully",
			"Repair the package manifest or registry access, then rerun mise run wally:install."
		)
	end
end

local function installGame(name: string)
	local ok, reason = xpcall(function()
		gameSetup.install(name)
	end, debug.traceback)
	if ok then
		installed += 1
	else
		report(
			"WALLY_INSTALL",
			`games/{name}/wally.toml`,
			tostring(reason),
			"Game dependencies and package types install successfully",
			"Repair the game manifest, project file or registry access, then rerun mise run wally:install."
		)
	end
end

local function run()
	if process.args[2] then
		error("Usage: mise run wally:install [game]", 0)
	end
	for _, name in files.directories("packages") do
		if fs.isFile(`packages/{name}/wally.toml`) then
			installPackage(name)
		end
	end
	local target = process.args[1]
	local games = if target and target ~= "" then files.projects(target) else files.directories("games")
	for _, name in games do
		if fs.isFile(`games/{name}/wally.toml`) then
			installGame(name)
		end
	end
end

local ok, reason = xpcall(run, debug.traceback)
if not ok then
	report(
		"WALLY_INSTALL",
		"games",
		tostring(reason),
		"A valid optional game target",
		"Use a directory under games/ with default.project.json, then rerun mise run wally:install [game]."
	)
end
finish()
print(`Wally install passed for {installed} project(s)`)
