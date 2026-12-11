--!strict

local fs = require("@lune/fs")
local process = require("@lune/process")

local specs = {}
local ignored = { Packages = true, DevPackages = true, ServerPackages = true, generated = true }

local function discover(directory: string)
	for _, entry in fs.readDir(directory) do
		local path = `{directory}/{entry}`
		if fs.isDir(path) then
			if not ignored[entry] and entry:sub(1, 1) ~= "." then
				discover(path)
			end
		elseif entry:match("%.spec%.luau$") then
			table.insert(specs, path)
		end
	end
end

discover("games")
discover("packages")
table.sort(specs)

local passed = 0
local failed = 0

local function reportFailure(name: string, reason: unknown)
	failed += 1
	print(`FAIL {name}\n{tostring(reason)}`)
end

for _, path in specs do
	local ok, reason = xpcall(function()
		local modulePath = path:gsub("%.luau$", "")
		local suite = require(`../{modulePath}`)
		assert(type(suite) == "function", "a spec must return a test registration function")
		local total = 0
		suite(function(name: string, body: () -> ())
			total += 1
			local testOk, testReason = xpcall(body, debug.traceback)
			if testOk then
				passed += 1
				print(`PASS {path} | {name}`)
			else
				reportFailure(`{path} | {name}`, testReason)
			end
		end)
		assert(total > 0, "a spec must register at least one test")
	end, debug.traceback)
	if not ok then
		reportFailure(path, reason)
	end
end

if #specs == 0 then
	reportFailure("test discovery", "no .spec.luau files found")
end
print(`{passed} passed, {failed} failed`)
if failed > 0 then
	process.exit(1)
end
