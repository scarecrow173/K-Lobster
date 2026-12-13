--!strict

local fs = require("@lune/fs")
local process = require("@lune/process")
local files = require("./files")

local function ensureDir(path: string)
	if not fs.isDir(path) then
		fs.writeDir(path)
	end
end

local function run(command: string, params: { string }, context: string, cwd: string?)
	local result = process.exec(command, params, { stdio = "inherit", cwd = cwd })
	if not result.ok then
		error(`{context} exited with code {result.code}`, 0)
	end
end

local function validateProject(name: string)
	if name == "" then
		error("A game project name is required", 0)
	end
	files.projects(name)
end

local function ensureGenerated(name: string)
	ensureDir(`games/{name}/src/shared/generated`)
end

local function install(name: string)
	validateProject(name)
	local root = `games/{name}`
	if not fs.isFile(`{root}/wally.toml`) then
		print(`Skipping {name}: no wally.toml`)
		return
	end
	run("wally", { "install", "--project-path", root }, `wally install for {name}`)
	ensureDir("build")
	ensureGenerated(name)
	local sourcemap = `build/{name}.sourcemap.json`
	run("rojo", { "sourcemap", `{root}/default.project.json`, "--output", sourcemap }, `rojo sourcemap for {name}`)
	if fs.isDir(`{root}/Packages`) then
		run(
			"wally-package-types",
			{ "--sourcemap", `../../{sourcemap}`, "Packages" },
			`wally-package-types for {name}`,
			root
		)
	end
end

local function generate(name: string): number
	validateProject(name)
	local network = `games/{name}/network`
	if not fs.isDir(network) then
		return 0
	end
	ensureGenerated(name)
	local schemas = {}
	files.walk(network, function(path, entryName)
		if entryName:match("%.blink$") then
			table.insert(schemas, path)
		end
	end, false)
	table.sort(schemas)
	for _, path in schemas do
		run("blink", { (path:gsub("%.blink$", "")) }, `blink compile for {path}`)
	end
	return #schemas
end

return { install = install, generate = generate }
