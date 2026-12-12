--!strict

local files = require("./files")
local process = require("@lune/process")

local report = require("./validators/reporter").new()
local specs = {}
for _, root in { "games", "packages", "scripts" } do
	files.walk(root, function(path, name)
		if files.isSpec(name) then
			table.insert(specs, path)
		end
	end, true)
end
table.sort(specs)

local passed = 0
local failed = 0

local function reportFailure(name: string, reason: unknown)
	failed += 1
	report(
		"UNIT_TEST",
		name,
		tostring(reason),
		"Suite loads, registers tests and passes",
		"Check the failing assertion and correct the behavior or the test fixture."
	)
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
