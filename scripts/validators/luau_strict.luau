--!strict

local files = require("../files")
local fs = require("@lune/fs")
local reporter = require("./reporter")

local remoteClasses = { "RemoteEvent", "RemoteFunction", "UnreliableRemoteEvent" }
local legacyTasks = { "wait", "spawn", "delay" }

local function architecture(path: string, text: string, report: reporter.Report)
	local lineNumber = 0
	for line in (text .. "\n"):gmatch("([^\n]*)\n") do
		lineNumber += 1
		for _, className in remoteClasses do
			if line:find(`Instance.new`, 1, true) and line:find(`"{className}"`, 1, true) then
				report(
					"LUAU_RAW_REMOTE",
					`{path}:{lineNumber}`,
					`Direct Instance.new("{className}") networking`,
					"Networking generated from a Blink schema",
					".blink スキーマと mise run net:gen を使用してください"
				)
			end
		end
		for _, name in legacyTasks do
			local pattern = "%f[%w_]" .. name .. "%s*%("
			local startAt = 1
			while true do
				local first = line:find(pattern, startAt)
				if not first then
					break
				end
				if first == 1 or line:sub(first - 1, first - 1) ~= "." then
					report(
						"LUAU_LEGACY_TASK",
						`{path}:{lineNumber}`,
						`Legacy global {name}()`,
						`task.{name}()`,
						`グローバルの {name}() ではなく task.{name}() へ置き換えてください`
					)
					break
				end
				startAt = first + 1
			end
		end
	end
end

return function(root: string, report: reporter.Report)
	local hasSpec = false
	files.walk(root, function(path, name)
		if name:match("%.luau$") then
			hasSpec = hasSpec or files.isSpec(name)
			local text = fs.readFile(path)
			local first = text:match("^[^\n]*")
			if not first:match("^%-%-!strict%s*$") then
				report(
					"LUAU_STRICT",
					path,
					"Missing or invalid directive",
					"--!strict on line 1",
					"Start the file with --!strict and resolve type errors."
				)
			end
			architecture(path, text, report)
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
