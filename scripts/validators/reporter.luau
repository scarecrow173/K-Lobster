--!strict

local stdio = require("@lune/stdio")
local process = require("@lune/process")

export type Report = (string, string, string, string, string) -> ()

local function new(write: ((string) -> ())?)
	local count = 0
	local emit = write or stdio.ewrite
	local function report(id: string, path: string, reason: string, expect: string, fix: string)
		count += 1
		reason = reason:gsub("\nstack traceback:.*", ""):gsub("[\r\n]+", " ")
		emit(`[{id}] {path}\n  Reason : {reason}\n  Expect : {expect}\n  Fix    : {fix}\n`)
	end

	local function finish()
		if count > 0 then
			stdio.ewrite(`{count} violation(s)\n`)
			process.exit(1)
		end
	end
	return report, finish
end

return { new = new }
