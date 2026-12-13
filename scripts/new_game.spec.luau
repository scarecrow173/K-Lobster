--!strict

local fs = require("@lune/fs")
local serde = require("@lune/serde")
local CaptureScene = require("../packages/replay-director/src/CaptureScene")
local template = require("./new_game_template")

type Test = (name: string, body: () -> ()) -> ()

local function removeIfPresent(path: string)
	pcall(function()
		if fs.isDir(path) then
			fs.removeDir(path)
		elseif fs.isFile(path) then
			fs.removeFile(path)
		end
	end)
end

local function uniqueFixtureRoot(): string
	if not fs.isDir("out") then
		fs.writeDir("out")
	end
	for attempt = 1, 100 do
		local root = `out/.new-game-spec-{os.time()}-{math.random(100000, 999999)}-{attempt}`
		if not (fs.isDir(root) or fs.isFile(root)) then
			return root
		end
	end
	error("could not allocate an isolated fixture directory", 2)
end

local function assertMapping(container: any, key: string, expected: string)
	local entry = container[key]
	assert(type(entry) == "table" and entry["$path"] == expected, `{key} project mapping mismatch`)
end

local function assertContains(text: string, fragment: string)
	assert(text:find(fragment, 1, true) ~= nil, `missing fragment: {fragment}`)
end

return function(test: Test)
	test("validates project names, device names and the 64 character boundary", function()
		for _, name in { "obby-rush", "obby_rush", string.rep("a", 64) } do
			local valid, reason = template.validateName(name)
			assert(valid and reason == nil, `valid project name rejected: {name}: {tostring(reason)}`)
		end
		for _, name in { "Bad Name!", "1obby", "nul", "con", "com1", "lpt9", string.rep("a", 65) } do
			local valid, reason = template.validateName(name)
			assert(not valid and type(reason) == "string", `invalid or reserved name accepted: {name}`)
		end
	end)

	test("normalizes capture ids and derives project names", function()
		assert(template.normalizeSnakeId("my--game__") == "my_game", "snake normalization should collapse separators")
		assert(template.captureSceneId("my-game") == "my_game_pv_cut01", "capture id should use normalized snake case")
		assert(template.pascalCase("my-game") == "MyGame", "project key should use PascalCase")
		assert(template.displayName("my-game") == "My Game", "display name should use readable words")
		assert(template.remoteScope("my-game") == "MY_GAME_CAPTURE", "Blink scope should use upper snake case")
	end)

	test("builds the scaffold tree, project wiring, runtime entries and schema", function()
		local scaffoldFiles = template.files("obby-rush")
		local byPath = {}
		for _, file in scaffoldFiles do
			assert(byPath[file.path] == nil, `duplicate scaffold path: {file.path}`)
			byPath[file.path] = file.contents
		end

		local expected = {
			"VISION.md",
			"phase.toml",
			"default.project.json",
			"wally.toml",
			"network/main.blink",
			"src/client/init.client.luau",
			"src/server/init.server.luau",
			"src/shared/init.luau",
			"src/shared/init.spec.luau",
			"src/shared/captures/obby_rush_pv_cut01.luau",
		}
		assert(#scaffoldFiles == #expected, "scaffold file count changed")
		for _, path in expected do
			assert(type(byPath[path]) == "string", `missing scaffold file: {path}`)
		end

		local project = serde.decode("json", byPath["default.project.json"])
		assert(project.name == "Obby Rush", "project display name mismatch")
		assert(project.tree.HttpService["$properties"].HttpEnabled == true, "HttpEnabled must be true")
		assert(project.tree.Workspace.Floor ~= nil, "Floor is missing")
		assert(project.tree.Workspace.SpawnLocation ~= nil, "SpawnLocation is missing")

		for _, mapping in
			{
				{ "ActionBus", "../../packages/action-bus/default.project.json" },
				{ "AgentBridge", "../../packages/agent-bridge/default.project.json" },
				{ "CoreUtils", "../../packages/core-utils/default.project.json" },
				{ "ReplayDirector", "../../packages/replay-director/default.project.json" },
				{ "VfxKit", "../../packages/vfx-kit/default.project.json" },
				{ "Shared", "src/shared" },
				{ "Packages", "Packages" },
			}
		do
			assertMapping(project.tree.ReplicatedStorage, mapping[1], mapping[2])
		end
		assert(project.tree.ReplicatedStorage.GameRuntime == nil, "game-runtime must not be replicated as one package")
		assert(project.tree.ReplicatedStorage.ObbyRushServer == nil, "server entry must stay private")

		for _, mapping in
			{
				{ project.tree.ServerScriptService, "GameServerRuntime", "../../packages/game-runtime/server" },
				{ project.tree.ServerScriptService, "ObbyRushServer", "src/server" },
				{
					project.tree.StarterPlayer.StarterPlayerScripts,
					"GameClientRuntime",
					"../../packages/game-runtime/client",
				},
				{ project.tree.StarterPlayer.StarterPlayerScripts, "ObbyRushClient", "src/client" },
			}
		do
			assertMapping(mapping[1], mapping[2], mapping[3])
		end

		for _, entry in
			{
				{ "src/client/init.client.luau", "GameClientRuntime" },
				{ "src/server/init.server.luau", "GameServerRuntime" },
			}
		do
			local expectedEntry =
				`--!strict\n\nrequire(script.Parent:WaitForChild("{entry[2]}")).start(script, "obby-rush")\n`
			assert(byPath[entry[1]] == expectedEntry, `{entry[1]} must be the exact runtime handoff`)
		end

		local blink = byPath["network/main.blink"]
		for _, fragment in
			{
				'option ServerOutput = "../src/shared/generated/CaptureNetworkServer.luau"',
				'option ClientOutput = "../src/shared/generated/CaptureNetworkClient.luau"',
				'option RemoteScope = "OBBY_RUSH_CAPTURE"',
				"function CaptureScene {",
			}
		do
			assertContains(blink, fragment)
		end
	end)

	test("formats the game directory while excluding generated code and dependencies", function()
		local args = template.styluaArgs("obby-rush")
		assert(args[#args] == "games/obby-rush", "stylua must target the generated game directory")
		local joined = table.concat(args, "\n")
		for _, glob in { "!**/generated/**", "!**/Packages/**", "!**/DevPackages/**", "!**/ServerPackages/**" } do
			assertContains(joined, glob)
		end
	end)

	test("generated shared init and capture scene load from an isolated fixture", function()
		local sharedInit = nil
		local captureContents = nil
		for _, file in template.files("fixture-game") do
			if file.path == "src/shared/init.luau" then
				sharedInit = file.contents
			elseif file.path == "src/shared/captures/fixture_game_pv_cut01.luau" then
				captureContents = file.contents
			end
		end
		assert(sharedInit ~= nil and captureContents ~= nil, "fixture template files are missing")

		local root = uniqueFixtureRoot()
		local ok, result = xpcall(function()
			fs.writeDir(root)
			fs.writeFile(`{root}/init.luau`, sharedInit)
			fs.writeFile(`{root}/fixture_game_pv_cut01.luau`, captureContents)
			return {
				shared = require(`../{root}`),
				scene = require(`../{root}/fixture_game_pv_cut01`),
			}
		end, debug.traceback)
		removeIfPresent(root)

		assert(ok, `isolated fixture failed: {tostring(result)}`)
		assert(result.shared.gameId == "fixture-game", "directory require returned the wrong shared module")
		assert(#CaptureScene.validate(result.scene) == 0, "capture scene does not satisfy CaptureSceneDefinition")
	end)
end
