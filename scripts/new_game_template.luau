--!strict

local fs = require("@lune/fs")
local serde = require("@lune/serde")

export type ScaffoldFile = {
	path: string,
	contents: string,
}

local SCENE_SUFFIX = "_pv_cut01"
local MAX_PROJECT_NAME_LENGTH = 64

local WINDOWS_DEVICE_NAMES = {
	CON = true,
	PRN = true,
	AUX = true,
	NUL = true,
	COM1 = true,
	COM2 = true,
	COM3 = true,
	COM4 = true,
	COM5 = true,
	COM6 = true,
	COM7 = true,
	COM8 = true,
	COM9 = true,
	LPT1 = true,
	LPT2 = true,
	LPT3 = true,
	LPT4 = true,
	LPT5 = true,
	LPT6 = true,
	LPT7 = true,
	LPT8 = true,
	LPT9 = true,
}

local function lines(values: { string }): string
	return table.concat(values, "\n") .. "\n"
end

local function normalizeSnakeId(name: string): string
	local normalized = name:gsub("-", "_"):gsub("_+", "_"):gsub("^_+", ""):gsub("_+$", "")
	return normalized
end

local function captureSceneId(name: string): string
	return normalizeSnakeId(name) .. SCENE_SUFFIX
end

local function nameParts(name: string): { string }
	local parts = {}
	for part in name:gmatch("[^-_]+") do
		table.insert(parts, part)
	end
	return parts
end

local function pascalCase(name: string): string
	local parts = {}
	for _, part in nameParts(name) do
		table.insert(parts, part:sub(1, 1):upper() .. part:sub(2))
	end
	return table.concat(parts)
end

local function displayName(name: string): string
	local parts = {}
	for _, part in nameParts(name) do
		table.insert(parts, part:sub(1, 1):upper() .. part:sub(2))
	end
	return table.concat(parts, " ")
end

local function remoteScope(name: string): string
	return normalizeSnakeId(name):upper() .. "_CAPTURE"
end

local function validateName(name: any): (boolean, string?)
	if type(name) ~= "string" or name == "" then
		return false, "Project name is missing"
	end
	if #name > MAX_PROJECT_NAME_LENGTH then
		return false, `Project name is {#name} characters; the limit is {MAX_PROJECT_NAME_LENGTH}`
	end
	if name:match("^[a-z][a-z0-9_-]*$") == nil then
		return false, `Project name '{name}' is not kebab-case or lower_snake_case`
	end
	if WINDOWS_DEVICE_NAMES[name:upper()] then
		return false, `Project name '{name}' is a reserved Windows device name`
	end
	return true, nil
end

local function packageProjectNames(): { string }
	local names = {}
	if not fs.isDir("packages") then
		return names
	end
	for _, name in fs.readDir("packages") do
		local root = `packages/{name}`
		if
			name:sub(1, 1) ~= "."
			and name ~= "game-runtime"
			and fs.isDir(root)
			and fs.isFile(`{root}/default.project.json`)
		then
			table.insert(names, name)
		end
	end
	table.sort(names)
	return names
end

local function projectJson(name: string): string
	local display = displayName(name)
	local pascal = pascalCase(name)
	local replicatedStorage = {}
	for _, packageName in packageProjectNames() do
		replicatedStorage[pascalCase(packageName)] = {
			["$path"] = `../../packages/{packageName}/default.project.json`,
		}
	end
	replicatedStorage.Shared = { ["$path"] = "src/shared" }
	replicatedStorage.Packages = { ["$path"] = "Packages" }

	local project = {
		name = display,
		globIgnorePaths = { "**/*.spec.luau" },
		tree = {
			["$className"] = "DataModel",
			HttpService = {
				["$className"] = "HttpService",
				["$properties"] = { HttpEnabled = true },
			},
			ReplicatedStorage = replicatedStorage,
			ServerScriptService = {
				GameServerRuntime = { ["$path"] = "../../packages/game-runtime/server" },
				[pascal .. "Server"] = { ["$path"] = "src/server" },
			},
			StarterPlayer = {
				StarterPlayerScripts = {
					GameClientRuntime = { ["$path"] = "../../packages/game-runtime/client" },
					[pascal .. "Client"] = { ["$path"] = "src/client" },
				},
			},
			Workspace = {
				Floor = {
					["$className"] = "Part",
					["$properties"] = {
						Anchored = true,
						Position = { 0, -1, 0 },
						Size = { 64, 2, 64 },
					},
				},
				SpawnLocation = {
					["$className"] = "SpawnLocation",
					["$properties"] = { Anchored = true, Position = { 0, 0.5, 0 } },
				},
			},
		},
	}
	return serde.encode("json", project, true) .. "\n"
end

local function vision(display: string): string
	return lines({
		`# {display}`,
		"",
		"## Why",
		"",
		"このゲームで検証したい楽しさや価値を1〜2文で書く。",
		"",
		"## Core Loop",
		"",
		"プレイヤーが繰り返す最短の行動ループを書く。",
		"",
		"## Tone & Manner",
		"",
		"画面と音の方向性、避けたい表現を書く。",
	})
end

local function wally(name: string): string
	return lines({
		"[package]",
		`name = "scarecrow173/{name}"`,
		'version = "0.1.0"',
		'registry = "https://github.com/UpliftGames/wally-index"',
		'realm = "shared"',
		"private = true",
		"",
		"[dependencies]",
		'FractalitySpring = "egomoose/fractality-spring@0.2.0"',
	})
end

local function blink(name: string): string
	return lines({
		'option ServerOutput = "../src/shared/generated/CaptureNetworkServer.luau"',
		'option ClientOutput = "../src/shared/generated/CaptureNetworkClient.luau"',
		`option RemoteScope = "{remoteScope(name)}"`,
		"option WriteValidations = true",
		"",
		"function CaptureScene {",
		"\tYield: Coroutine,",
		"\tData: (boolean, string),",
		"\tReturn: string",
		"}",
	})
end

local function clientEntry(name: string): string
	return lines({
		"--!strict",
		"",
		`require(script.Parent:WaitForChild("GameClientRuntime")).start(script, "{name}")`,
	})
end

local function serverEntry(name: string): string
	return lines({
		"--!strict",
		"",
		`require(script.Parent:WaitForChild("GameServerRuntime")).start(script, "{name}")`,
	})
end

local function sharedInit(name: string): string
	return lines({
		"--!strict",
		"",
		"export type GameConfig = {",
		"\tgameId: string,",
		"\tdisplayName: string,",
		"}",
		"",
		"local Config: GameConfig = {",
		`\tgameId = "{name}",`,
		`\tdisplayName = "{displayName(name)}",`,
		"}",
		"",
		"return table.freeze(Config)",
	})
end

local function sharedSpec(name: string): string
	return lines({
		"--!strict",
		"",
		'local Shared = require("../shared")',
		"",
		"type Test = (name: string, body: () -> ()) -> ()",
		"",
		"return function(test: Test)",
		'\ttest("loads the shared init module by directory", function()',
		`\t\tassert(Shared.gameId == "{name}", "generated game id should match the project slug")`,
		`\t\tassert(Shared.displayName == "{displayName(name)}", "generated display name should be readable")`,
		"\tend)",
		"end",
	})
end

local function captureScene(name: string): string
	local sceneId = captureSceneId(name)
	return lines({
		"--!strict",
		"",
		"return {",
		`\tsceneId = "{sceneId}",`,
		"\tduration = 3,",
		"\tprerollSeconds = 0.2,",
		"\tpostrollSeconds = 0.5,",
		"\tcameraSpline = {",
		"\t\t{",
		"\t\t\ttime = 0,",
		"\t\t\tposition = { 10, 4, 0 },",
		"\t\t\tlookAt = { 0, 0.5, 0 },",
		"\t\t},",
		"\t\t{",
		"\t\t\ttime = 1.5,",
		"\t\t\tposition = { 0, 4, 10 },",
		"\t\t\tlookAt = { 0, 0.5, 0 },",
		"\t\t},",
		"\t\t{",
		"\t\t\ttime = 3,",
		"\t\t\tposition = { -10, 4, 0 },",
		"\t\t\tlookAt = { 0, 0.5, 0 },",
		"\t\t},",
		"\t},",
		"}",
	})
end

local function files(name: string): { ScaffoldFile }
	return {
		{ path = "VISION.md", contents = vision(displayName(name)) },
		{ path = "phase.toml", contents = 'current_phase = "phase1_greybox"\nexit_gate = "pending"\nevidence = ""\n' },
		{ path = "default.project.json", contents = projectJson(name) },
		{ path = "wally.toml", contents = wally(name) },
		{ path = "network/main.blink", contents = blink(name) },
		{ path = "src/client/init.client.luau", contents = clientEntry(name) },
		{ path = "src/server/init.server.luau", contents = serverEntry(name) },
		{ path = "src/shared/init.luau", contents = sharedInit(name) },
		{ path = "src/shared/init.spec.luau", contents = sharedSpec(name) },
		{
			path = `src/shared/captures/{captureSceneId(name)}.luau`,
			contents = captureScene(name),
		},
	}
end

local function styluaArgs(name: string): { string }
	return {
		"--glob",
		"**/*.luau",
		"--glob",
		"!**/generated/**",
		"--glob",
		"!**/Packages/**",
		"--glob",
		"!**/DevPackages/**",
		"--glob",
		"!**/ServerPackages/**",
		`games/{name}`,
	}
end

return table.freeze({
	captureSceneId = captureSceneId,
	displayName = displayName,
	files = files,
	normalizeSnakeId = normalizeSnakeId,
	pascalCase = pascalCase,
	remoteScope = remoteScope,
	styluaArgs = styluaArgs,
	validateName = validateName,
})
