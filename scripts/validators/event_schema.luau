--!strict

local files = require("../files")
local fs = require("@lune/fs")
local serde = require("@lune/serde")
local reporter = require("./reporter")

export type Step = { duration: number, asset: string? }
export type Event = { steps: { Step } }
type Keys = { [string]: boolean }

local function validate(path: string, data: any, shared: Keys, own: Keys, report: reporter.Report)
	local steps = if type(data) == "table" then data.steps else nil
	local count = 0
	if type(steps) == "table" then
		for index in steps do
			count += 1
			if type(index) ~= "number" or index < 1 or index > #steps then
				count = 0
				break
			end
		end
	end
	if count == 0 or count ~= #steps then
		report(
			"EVENT_STEPS",
			path,
			"Missing or malformed steps",
			"A nonempty array of steps",
			'Start with {"steps":[{"duration":1}]}.'
		)
		return
	end
	for index, step in steps do
		local target = `{path}::steps[{index}]`
		local duration = if type(step) == "table" then step.duration else nil
		if type(duration) ~= "number" or not (duration >= 0 and duration < math.huge) then
			report(
				"EVENT_DURATION",
				target,
				`duration={tostring(duration)}`,
				"Finite seconds >= 0",
				"Set duration to a nonnegative number, e.g. 0.5."
			)
		end
		local asset = if type(step) == "table" then step.asset else nil
		if asset ~= nil and (type(asset) ~= "string" or not (own[asset] or shared[asset])) then
			report(
				"EVENT_ASSET",
				target,
				`Unknown asset: {tostring(asset)}`,
				"Existing shared or game-local asset path",
				"Set asset to a repository-relative source path or remove the optional field."
			)
		end
	end
end

local function scan(root: string, shared: Keys, own: Keys, report: reporter.Report)
	files.walk(root, function(path, name)
		if not (name:match("%.event%.json$") or name:match("%.cutscene%.json$")) then
			return
		end
		local ok, data = pcall(function()
			return serde.decode("json", fs.readFile(path))
		end)
		if not ok then
			report("EVENT_JSON", path, tostring(data), "Valid JSON", "Repair the JSON syntax in the event source.")
			return
		end
		validate(path, data, shared, own, report)
	end, true)
end

return { scan = scan, validate = validate }
