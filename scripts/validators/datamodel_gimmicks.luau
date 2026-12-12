--!strict

local roblox = require("@lune/roblox")
local fs = require("@lune/fs")
local reporter = require("./reporter")

local schemas = {
	InteractableGimmick = {
		PromptText = {
			expect = "nonempty string",
			valid = function(v: any)
				return type(v) == "string" and v:find("%S") ~= nil
			end,
		},
		CooldownSeconds = {
			expect = "finite number >= 0",
			valid = function(v: any)
				return type(v) == "number" and v >= 0 and v < math.huge
			end,
		},
	},
}

local function inspect(root: Instance, source: string, report: reporter.Report)
	local function check(item: Instance)
		for tag, attributes in schemas do
			if item:HasTag(tag) then
				for key, rule in attributes do
					local value = item:GetAttribute(key)
					if not rule.valid(value) then
						report(
							"GIMMICK_ATTRIBUTE",
							`{source}::{item:GetFullName()}`,
							`{tag}.{key} = {tostring(value)} ({typeof(value)})`,
							rule.expect,
							`Set the {key} attribute on the source instance and rebuild.`
						)
					end
				end
			end
		end
	end
	check(root)
	for _, item in root:GetDescendants() do
		check(item)
	end
end

local function scan(path: string, strict: boolean, report: reporter.Report)
	local ok, reason = pcall(function()
		local bytes = fs.readFile(path)
		local roots = if path:match("%.rbxl$")
			then { roblox.deserializePlace(bytes) }
			else roblox.deserializeModel(bytes)
		if strict then
			for _, root in roots do
				inspect(root, path, report)
			end
		end
	end)
	if not ok then
		report(
			"MODEL_READ",
			path,
			tostring(reason),
			"Readable Roblox place or model",
			"Re-export the model or run mise run build to regenerate the place."
		)
	end
end

return { inspect = inspect, scan = scan }
