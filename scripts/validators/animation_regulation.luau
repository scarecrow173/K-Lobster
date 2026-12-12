--!strict

local fs = require("@lune/fs")
local roblox = require("@lune/roblox")
local files = require("../files")
local reporter = require("./reporter")

local r15Parts = {
	"HumanoidRootPart",
	"LowerTorso",
	"UpperTorso",
	"Head",
	"LeftUpperArm",
	"LeftLowerArm",
	"LeftHand",
	"RightUpperArm",
	"RightLowerArm",
	"RightHand",
	"LeftUpperLeg",
	"LeftLowerLeg",
	"LeftFoot",
	"RightUpperLeg",
	"RightLowerLeg",
	"RightFoot",
}
local validParts = {}
for _, name in r15Parts do
	validParts[name] = true
end

local function finite(value: number): boolean
	return value == value and math.abs(value) < math.huge
end

local function finiteCFrame(value: CFrame): boolean
	local ok, components = pcall(function()
		return table.pack(value:GetComponents())
	end)
	if not ok then
		return false
	end
	for index = 1, components.n do
		local component = components[index]
		if type(component) ~= "number" or not finite(component) then
			return false
		end
	end
	return true
end

local function inspectPose(pose: Instance, source: string, report: reporter.Report)
	local location = `{source}::{pose:GetFullName()}`
	if not validParts[pose.Name] then
		report(
			"ANIMATION_BONE",
			location,
			`Unknown R15 pose name: {pose.Name}`,
			"One of: " .. table.concat(r15Parts, ", "),
			"Rename the pose to the exact R15 part name used by the target rig."
		)
	end
	if not finiteCFrame(pose.CFrame) then
		report(
			"ANIMATION_CFRAME",
			location,
			"Pose contains NaN or infinite CFrame components",
			"Finite position and rotation components",
			"Recreate the pose or remove the corrupted keyframe in the animation source."
		)
	end
end

local function inspectSequence(sequence: Instance, source: string, report: reporter.Report)
	local keyframes = {}
	for _, child in sequence:GetChildren() do
		if child.ClassName == "Keyframe" then
			table.insert(keyframes, child)
		end
	end
	local location = `{source}::{sequence:GetFullName()}`
	if #keyframes == 0 then
		report(
			"ANIMATION_EMPTY",
			location,
			"KeyframeSequence has no Keyframe children",
			"At least one keyframe with a positive end time",
			"Export a posed animation or remove the unused KeyframeSequence."
		)
		return
	end
	local length = 0
	for _, keyframe in keyframes do
		local time = keyframe.Time
		if type(time) ~= "number" or not finite(time) or time < 0 then
			report(
				"ANIMATION_KEY_TIME",
				`{location}.{keyframe.Name}`,
				`Time={tostring(time)}`,
				"A finite nonnegative keyframe time",
				"Repair the keyframe time in the animation source."
			)
		else
			length = math.max(length, time)
		end
		for _, pose in keyframe:GetDescendants() do
			if pose.ClassName == "Pose" then
				inspectPose(pose, source, report)
			end
		end
	end
	if length <= 0 then
		report(
			"ANIMATION_LENGTH",
			location,
			"Animation ends at 0 seconds",
			"A keyframe sequence longer than 0 seconds",
			"Move the final keyframe after time zero or remove the empty animation."
		)
	end
end

local function inspect(root: Instance, source: string, report: reporter.Report)
	if root.ClassName == "KeyframeSequence" then
		inspectSequence(root, source, report)
	end
	for _, item in root:GetDescendants() do
		if item.ClassName == "KeyframeSequence" then
			inspectSequence(item, source, report)
		end
	end
end

local function scanFile(path: string, report: reporter.Report)
	local ok, reason = pcall(function()
		local bytes = fs.readFile(path)
		local roots = if path:match("%.rbxl$")
			then { roblox.deserializePlace(bytes) }
			else roblox.deserializeModel(bytes)
		for _, root in roots do
			inspect(root, path, report)
		end
	end)
	if not ok then
		report(
			"ANIMATION_READ",
			path,
			tostring(reason),
			"Readable Roblox place or model",
			"Re-export the animation model or rebuild the place."
		)
	end
end

local function scanTree(root: string, report: reporter.Report)
	if not fs.isDir(root) then
		return
	end
	files.walk(root, function(path, name)
		if name:match("%.rbxm$") or name:match("%.rbxl$") then
			scanFile(path, report)
		end
	end, true)
end

return {
	inspect = inspect,
	inspectSequence = inspectSequence,
	scanFile = scanFile,
	scanTree = scanTree,
	r15Parts = r15Parts,
}
