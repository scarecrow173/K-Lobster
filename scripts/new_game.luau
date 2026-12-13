--!strict

local datetime = require("@lune/datetime")
local fs = require("@lune/fs")
local process = require("@lune/process")
local gameSetup = require("./game_setup")
local template = require("./new_game_template")
local report, finish = require("./validators/reporter").new()

local STAGING_PREFIX = ".new-game-"
local STAGING_ATTEMPTS = 100

type ScaffoldFile = {
	path: string,
	contents: string,
}

local function pathExists(path: string): boolean
	return fs.isDir(path) or fs.isFile(path)
end

local function fail(id: string, path: string, reason: string, expect: string, fix: string)
	report(id, path, reason, expect, fix)
	finish()
end

local function usageFailure(reason: string)
	fail(
		"GAME_NEW_ARGS",
		"games/<project_name>",
		reason,
		"One kebab-case or lower_snake_case project name",
		"Run mise run game:new obby-rush."
	)
end

local function plainError(message: unknown): unknown
	return message
end

local function stagingPath(name: string): string?
	for attempt = 1, STAGING_ATTEMPTS do
		local timestamp = tostring(datetime.now().unixTimestampMillis)
		local random = tostring(math.random(100000, 999999))
		local path = `games/{STAGING_PREFIX}{name}-{timestamp}-{random}-{attempt}`
		if not pathExists(path) then
			return path
		end
	end
	return nil
end

local function isOwnedStaging(path: string, name: string): boolean
	local parent, leaf = path:match("^([^/]+)/([^/]+)$")
	local prefix = `{STAGING_PREFIX}{name}-`
	return parent == "games" and leaf ~= nil and leaf:sub(1, #prefix) == prefix
end

local function cleanupStaging(path: string, name: string)
	if not isOwnedStaging(path, name) then
		return
	end
	pcall(function()
		if fs.isDir(path) then
			fs.removeDir(path)
		end
	end)
end

local function writeStaging(staging: string, scaffoldFiles: { ScaffoldFile })
	fs.writeDir(staging)
	for _, directory in
		{
			"network",
			"src",
			"src/client",
			"src/server",
			"src/shared",
			"src/shared/captures",
		}
	do
		fs.writeDir(`{staging}/{directory}`)
	end
	for _, file in scaffoldFiles do
		fs.writeFile(`{staging}/{file.path}`, file.contents)
	end
end

local function formatGame(name: string)
	local result = process.exec("stylua", template.styluaArgs(name), { stdio = "inherit" })
	if not result.ok then
		error(`stylua exited with code {result.code}`, 0)
	end
end

local function formatCommand(name: string): string
	return `mise exec -- stylua --glob "**/*.luau" --glob "!**/generated/**" --glob "!**/Packages/**" --glob "!**/DevPackages/**" --glob "!**/ServerPackages/**" games/{name}`
end

local function retryFix(name: string, step: string): string
	if step == "format" then
		return `Fix the format error, then run {formatCommand(name)}. The published scaffold was kept.`
	end
	if step == "generate" then
		return `Fix the generate error, then run mise run net:gen {name} and {formatCommand(name)}. The published scaffold was kept.`
	end
	return `Fix the install error, then run mise run wally:install {name}, mise run net:gen {name}, and {formatCommand(
		name
	)}. The published scaffold was kept.`
end

local function run()
	if #process.args ~= 1 then
		usageFailure("Expected exactly one project name argument")
	end
	local name = process.args[1]
	local valid, validationReason = template.validateName(name)
	if not valid then
		usageFailure(validationReason or "Project name is invalid")
	end

	local destination = `games/{name}`
	if pathExists(destination) then
		fail(
			"GAME_EXISTS",
			destination,
			"A file or directory already uses this project name",
			"A new game directory that does not exist yet",
			"Choose another project name; existing games are never overwritten."
		)
	end
	if not fs.isDir("games") then
		fail(
			"GAME_ROOT_MISSING",
			"games",
			"The games directory does not exist",
			"A repository checkout with games/ present",
			"Run the command from the repository root."
		)
	end

	local scaffoldFiles = template.files(name)
	local staging = stagingPath(name)
	if staging == nil then
		fail(
			"GAME_STAGING",
			`games/{STAGING_PREFIX}{name}-*`,
			"Could not allocate a unique hidden staging directory",
			"An unused hidden staging path under games/",
			"Inspect stale .new-game-* directories before removing only those owned by interrupted game:new runs."
		)
	end

	local writeOk, writeReason = xpcall(function()
		writeStaging(staging, scaffoldFiles)
	end, plainError)
	if not writeOk then
		cleanupStaging(staging, name)
		fail(
			"GAME_STAGE_WRITE",
			staging,
			tostring(writeReason),
			"All scaffold files written inside the hidden staging directory",
			"Check filesystem permissions and rerun game:new; no project was published."
		)
	end

	local moveOk, moveReason = xpcall(function()
		fs.move(staging, destination)
	end, plainError)
	if not moveOk then
		cleanupStaging(staging, name)
		fail(
			"GAME_PUBLISH",
			destination,
			tostring(moveReason),
			"An atomic non-overwriting move from hidden staging into games/",
			"Check whether the destination appeared concurrently, then rerun game:new with a free name."
		)
	end

	local step = "install"
	local setupOk, setupReason = xpcall(function()
		gameSetup.install(name)
		step = "generate"
		gameSetup.generate(name)
		step = "format"
		formatGame(name)
	end, plainError)
	if not setupOk then
		fail(
			"GAME_SETUP",
			destination,
			`{step} failed: {tostring(setupReason)}`,
			"Wally installation, Blink generation and StyLua formatting complete without errors",
			retryFix(name, step)
		)
	end

	print(`Created games/{name}`)
end

run()
