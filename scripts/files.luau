--!strict

local fs = require("@lune/fs")
local ignored = { Packages = true, DevPackages = true, ServerPackages = true, generated = true }

local function directories(root: string): { string }
	local names = {}
	for _, name in fs.readDir(root) do
		if name:sub(1, 1) ~= "." and fs.isDir(root .. "/" .. name) then
			table.insert(names, name)
		end
	end
	table.sort(names)
	return names
end

local function walk(root: string, visit: (string, string) -> (), source: boolean)
	for _, name in fs.readDir(root) do
		local path = root .. "/" .. name
		if fs.isDir(path) then
			if not source or (not ignored[name] and name:sub(1, 1) ~= ".") then
				walk(path, visit, source)
			end
		else
			visit(path, name)
		end
	end
end

local function isSpec(path: string): boolean
	return path:match("%.spec%.luau$") ~= nil
end

local function projects(target: string?): { string }
	local names = {}
	for _, name in directories("games") do
		if fs.isFile(`games/{name}/default.project.json`) then
			table.insert(names, name)
		end
	end
	if target and target ~= "" then
		if not table.find(names, target) then
			error(`Unknown game project '{target}'. Expected one of: {table.concat(names, ", ")}`, 0)
		end
		return { target }
	end
	return names
end

return { directories = directories, walk = walk, isSpec = isSpec, projects = projects }
