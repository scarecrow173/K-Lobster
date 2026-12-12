--!strict

local fs = require("@lune/fs")
local process = require("@lune/process")
local serde = require("@lune/serde")
local files = require("./files")

local phases = {
	"phase1_greybox",
	"phase2_architecture",
	"phase3_production",
	"phase4_polish",
	"phase5_qa",
	"phase6_liveops",
}

local errors = {}
local function fail(path: string, message: string)
	table.insert(errors, `{path}: {message}`)
end

local function readPhase(path: string): number?
	local ok, manifest = pcall(function()
		return serde.decode("toml", fs.readFile(path))
	end)
	if not ok then
		fail(path, tostring(manifest))
		return nil
	end
	local index = table.find(phases, manifest.current_phase)
	if not index then
		fail(path, `unknown current_phase: {tostring(manifest.current_phase)}`)
	end
	if manifest.exit_gate ~= "pending" and manifest.exit_gate ~= "approved" then
		fail(path, "exit_gate must be pending or approved")
	end
	if
		type(manifest.evidence) ~= "string" or (manifest.exit_gate == "approved" and not manifest.evidence:find("%S"))
	then
		fail(path, "provide evidence as a string (required for approval)")
	end
	return index
end

local function checkSource(root: string)
	local hasSpec = false
	files.walk(root, function(path, name)
		if name:match("%.luau$") then
			hasSpec = hasSpec or files.isSpec(name)
			local first = fs.readFile(path):match("^[^\n]*")
			if not first:match("^%-%-!strict%s*$") then
				fail(path, "expected --!strict on line 1")
			end
		end
	end, true)
	if not hasSpec then
		fail(root, "missing *.spec.luau")
	end
end

local function checkAssets(root: string)
	if not fs.isDir(root) then
		return
	end
	files.walk(root, function(path, name)
		if name == ".gitkeep" or path:match("^assets/branding/") then
			return
		end
		if not name:match("^[a-z][a-z0-9%-]*%.[a-z0-9]+$") or name:find("--", 1, true) or name:find("%-%.") then
			fail(path, "use lowercase kebab-case with an extension")
		end
		if fs.metadata(path).size == 0 then
			fail(path, "empty asset")
		end
	end, false)
end

local games = files.directories("games")
if #games == 0 then
	fail("games", "no games found")
end
local checkShared = false
for _, name in games do
	local root = `games/{name}`
	local phase = readPhase(root .. "/phase.toml")
	if phase then
		print(`{name}: {phases[phase]}`)
		if phase >= 2 then
			checkShared = true
			checkSource(root)
			checkAssets(root .. "/assets")
		end
	end
end

if checkShared then
	for _, name in files.directories("packages") do
		checkSource("packages/" .. name)
	end
	checkAssets("assets")
end

if #errors > 0 then
	table.sort(errors)
	for _, message in errors do
		print("FAIL " .. message)
	end
	process.exit(1)
end
