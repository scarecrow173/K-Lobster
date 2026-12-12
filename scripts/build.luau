--!strict

local fs = require("@lune/fs")
local process = require("@lune/process")
local files = require("./files")

if not fs.isDir("build") then
	fs.writeDir("build")
end
local games = files.directories("games")
local report, finish = require("./validators/reporter").new()
if #games == 0 then
	report("GAME_MISSING", "games", "No projects", "At least one game", "Restore games/<game>/default.project.json.")
end
for _, name in games do
	local result = process.exec(
		"rojo",
		{ "build", `games/{name}/default.project.json`, "--output", `build/{name}.rbxl` },
		{ stdio = "inherit" }
	)
	if not result.ok then
		report(
			"ROJO_BUILD",
			`games/{name}/default.project.json`,
			"Rojo build failed",
			"A buildable place",
			"Correct the project paths and Rojo errors above."
		)
	end
end
finish()
