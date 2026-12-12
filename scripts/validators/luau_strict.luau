--!strict

local files = require("../files")
local fs = require("@lune/fs")
local reporter = require("./reporter")

return function(root: string, report: reporter.Report)
	local hasSpec = false
	files.walk(root, function(path, name)
		if name:match("%.luau$") then
			hasSpec = hasSpec or files.isSpec(name)
			local first = fs.readFile(path):match("^[^\n]*")
			if not first:match("^%-%-!strict%s*$") then
				report(
					"LUAU_STRICT",
					path,
					"Missing or invalid directive",
					"--!strict on line 1",
					"Start the file with --!strict and resolve type errors."
				)
			end
		end
	end, true)
	if not hasSpec then
		report(
			"TEST_REQUIRED",
			root,
			"No test suite found",
			"At least one *.spec.luau",
			"Add a regression test under tests/ and run mise run test."
		)
	end
end
