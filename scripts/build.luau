--!strict

local fs = require("@lune/fs")
local process = require("@lune/process")
local files = require("./files")

if not fs.isDir("build") then
	fs.writeDir("build")
end
local games = files.directories("games")
assert(#games > 0, "no games found")
for _, name in games do
	local result = process.exec(
		"rojo",
		{ "build", `games/{name}/default.project.json`, "--output", `build/{name}.rbxl` },
		{ stdio = "inherit" }
	)
	if not result.ok then
		process.exit(1)
	end
end
