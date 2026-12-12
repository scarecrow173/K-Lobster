--!strict

local roblox = require("@lune/roblox")
local reporter = require("./reporter")
local animation = require("./animation_regulation")

type Test = (name: string, body: () -> ()) -> ()

local function capture()
	local messages = {}
	local report = reporter.new(function(message)
		table.insert(messages, message)
	end)
	return messages, report
end

local function sequence(poseName: string?, time: number?)
	local root = roblox.Instance.new("KeyframeSequence")
	root.Name = "TestAnimation"
	local keyframe = roblox.Instance.new("Keyframe")
	keyframe.Name = "Start"
	keyframe.Time = time or 0.5
	keyframe.Parent = root
	local pose = roblox.Instance.new("Pose")
	pose.Name = poseName or "Head"
	pose.CFrame = roblox.CFrame.new(0, 1, 0)
	pose.Parent = keyframe
	return root, pose
end

return function(test: Test)
	test("accepts a valid R15 keyframe sequence", function()
		local root = sequence()
		local messages, report = capture()
		animation.inspect(root, "test.rbxm", report)
		assert(#messages == 0, table.concat(messages, "\n"))
	end)

	test("detects misspelled R15 bone names", function()
		local root = sequence("Hed")
		local messages, report = capture()
		animation.inspect(root, "test.rbxm", report)
		assert(#messages == 1, `expected one violation, got {#messages}`)
		assert(messages[1]:find("[ANIMATION_BONE] test.rbxm", 1, true), messages[1])
		assert(messages[1]:find("Hed", 1, true), messages[1])
	end)

	test("detects NaN pose transforms", function()
		local root, pose = sequence()
		pose.CFrame = roblox.CFrame.new(0 / 0, 0, 0)
		local messages, report = capture()
		animation.inspect(root, "test.rbxm", report)
		assert(#messages == 1 and messages[1]:find("[ANIMATION_CFRAME]", 1, true), "NaN pose accepted")
	end)

	test("detects zero length animations", function()
		local root = sequence(nil, 0)
		local messages, report = capture()
		animation.inspect(root, "test.rbxm", report)
		assert(#messages == 1 and messages[1]:find("[ANIMATION_LENGTH]", 1, true), "zero length accepted")
	end)
end
