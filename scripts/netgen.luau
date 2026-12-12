--!strict

local fs = require("@lune/fs")
local process = require("@lune/process")
local files = require("./files")

local report, finish = require("./validators/reporter").new()

local function compile(path: string)
	local input = path:gsub("%.blink$", "")
	local result = process.exec("blink", { input }, { stdio = "inherit" })
	if not result.ok then
		report(
			"BLINK_COMPILE",
			path,
			`Blink exited with code {result.code}`,
			"Generated Server and Client networking modules",
			"Repair the .blink schema shown by the compiler output, then rerun mise run net:gen."
		)
	end
end

local function run()
	local count = 0
	for _, game in files.directories("games") do
		local network = `games/{game}/network`
		if not fs.isDir(network) then
			continue
		end
		local generated = `games/{game}/src/shared/generated`
		if not fs.isDir(generated) then
			fs.writeDir(generated)
		end
		files.walk(network, function(path, name)
			if name:match("%.blink$") then
				count += 1
				compile(path)
			end
		end, false)
	end
	if count == 0 then
		print("No .blink schemas found")
	end
end

local ok, reason = xpcall(run, debug.traceback)
if not ok then
	report(
		"BLINK_GENERATE",
		"scripts/netgen.luau",
		tostring(reason),
		"All network schemas compile",
		"Check the schema path and stack trace, then rerun mise run net:gen."
	)
end
finish()
print("Network generation passed")
