--!strict

local CaptureScene = require("../../packages/replay-director/src/CaptureScene")
local ReplayDirector = require("../../packages/replay-director/src")
local sandboxScene = require("../../games/sandbox/src/shared/captures/sandbox_pv_cut01")
local sandboxDebugScene = require("../../games/sandbox/src/shared/captures/sandbox_debug")
local reporter = require("./reporter")
local capture = require("./capture_scene_regulation")

type Test = (name: string, body: () -> ()) -> ()

local function captureMessages()
	local messages = {}
	local report = reporter.new(function(message)
		table.insert(messages, message)
	end)
	return messages, report
end

local function validScene()
	return {
		sceneId = "test_scene",
		cameraSpline = {
			{
				time = 0,
				position = { 10, 4, 0 },
				lookAt = { 0, 1, 0 },
			},
			{
				time = 1,
				position = { 0, 4, 10 },
				lookAt = { 0, 1, 0 },
				fov = 60,
			},
			{
				time = 2,
				position = { -10, 4, 0 },
				lookAt = { 0, 1, 0 },
			},
		},
	}
end

return function(test: Test)
	test("accepts the actual sandbox scene and project", function()
		assert(#CaptureScene.validate(sandboxScene) == 0, "sandbox scene rejected")
		assert(CaptureScene.duration(sandboxScene) == 5, "sandbox scene should be five seconds")
		assert(#CaptureScene.keys(sandboxScene) == 9, "sandbox scene should expose all orbit keys")

		local messages, report = captureMessages()
		capture.scan("games/sandbox", report)
		assert(#messages == 0, table.concat(messages, "\n"))
	end)

	test("accepts the sandbox debug scene as a short centered debug capture", function()
		assert(#CaptureScene.validate(sandboxDebugScene) == 0, "sandbox debug scene rejected")
		assert(sandboxDebugScene.mode == "debug", "sandbox debug scene should opt into debug mode")
		assert(CaptureScene.duration(sandboxDebugScene) == 3, "sandbox debug scene should be three seconds")

		local keys = CaptureScene.keys(sandboxDebugScene)
		assert(#keys == 3, "sandbox debug scene should expose its distinct camera move")
		assert(keys[1].position.x ~= keys[#keys].position.x, "debug camera should move across the avatar")
		for index, key in keys do
			assert(key.target.y == 4, `debug camera target {index} should center the avatar at y=4`)
		end
	end)

	test("accepts omitted debug and cinematic modes but rejects unknown modes", function()
		local scene = validScene()
		assert(#CaptureScene.validate(scene) == 0, "omitted mode should be valid")

		scene.mode = "cinematic"
		assert(#CaptureScene.validate(scene) == 0, "explicit cinematic mode rejected")
		scene.mode = "debug"
		assert(#CaptureScene.validate(scene) == 0, "debug mode rejected")

		scene.mode = "verbose"
		local issues = CaptureScene.validate(scene)
		assert(#issues == 1, `expected one mode issue, got {#issues}`)
		assert(issues[1].code == "CAPTURE_SCHEMA", issues[1].code)
		assert(issues[1].reason:find("mode", 1, true) ~= nil, "unknown mode should be explained")
		assert(issues[1].expect:find("cinematic", 1, true) ~= nil, "mode expectation should name valid values")

		local messages, report = captureMessages()
		capture.validateScene("captures/test_scene.luau", scene, report)
		assert(#messages == 1, `expected one reported mode violation, got {#messages}`)
		assert(messages[1]:find("[CAPTURE_SCHEMA]", 1, true) ~= nil, messages[1])
		assert(messages[1]:find("mode", 1, true) ~= nil, "reported violation should name mode")

		scene = validScene()
		scene.mode = 4
		issues = CaptureScene.validate(scene)
		assert(#issues == 1 and issues[1].code == "CAPTURE_SCHEMA", "non-string mode accepted")
	end)

	test("converts spline arrays to CameraRig keys with target xyz fields and default fov", function()
		local scene = validScene()
		scene.playbackSpeed = 0.25
		local keys = CaptureScene.keys(scene)
		assert(keys[1].position.x == 10 and keys[1].position.y == 4 and keys[1].position.z == 0, "position xyz")
		assert(keys[1].target.x == 0 and keys[1].target.y == 1 and keys[1].target.z == 0, "target xyz")
		assert(keys[1].fov == 70, "missing fov should default to 70")
		assert(keys[2].fov == 60, "explicit fov should be preserved")
		local rig = ReplayDirector.CameraRig.new(keys)
		assert(math.abs(rig:getDuration() - 2) < 1e-6, "keys should construct the existing CameraRig")
		assert(CaptureScene.duration(scene) == 2, "duration should use the final unscaled timeline time")
		scene.duration = 4
		assert(CaptureScene.duration(scene) == 4, "explicit duration should remain unscaled")
	end)

	test("returns structured CAPTURE_01 issues for malformed and mismatched ids", function()
		local scene = validScene()
		scene.sceneId = "Bad_ID"
		local issues = CaptureScene.validate(scene)
		assert(#issues == 1, `expected one issue, got {#issues}`)
		assert(issues[1].code == "CAPTURE_01", issues[1].code)
		assert(type(issues[1].reason) == "string", "reason must be a string")
		assert(type(issues[1].expect) == "string", "expect must be a string")
		assert(type(issues[1].fix) == "string", "fix must be a string")

		local matching = validScene()
		local messages, report = captureMessages()
		capture.validateScene("captures/other_scene.luau", matching, report)
		assert(#messages == 1 and messages[1]:find("[CAPTURE_01]", 1, true), "filename mismatch accepted")

		local wrongTypes = validScene()
		wrongTypes.sceneName = 4
		wrongTypes.replaySource = false
		local typeIssues = CaptureScene.validate(wrongTypes)
		assert(#typeIssues == 2, `expected two schema issues, got {#typeIssues}`)
		assert(
			typeIssues[1].code == "CAPTURE_SCHEMA" and typeIssues[2].code == "CAPTURE_SCHEMA",
			"optional field types accepted"
		)
	end)

	test("reports reversed or duplicate keyframe times as CAPTURE_02", function()
		local scene = validScene()
		scene.cameraSpline[2].time = scene.cameraSpline[1].time
		local issues = CaptureScene.validate(scene)
		assert(#issues == 1 and issues[1].code == "CAPTURE_02", "duplicate time accepted")
	end)

	test("reports NaN-producing geometry, bad vectors, invalid speed and negative rolls as CAPTURE_03", function()
		local scene = validScene()
		scene.cameraSpline[1].position = { 0, 1, 0 }
		local issues = CaptureScene.validate(scene)
		assert(#issues == 1 and issues[1].code == "CAPTURE_03", "position equal to lookAt accepted")

		scene = validScene()
		scene.cameraSpline[1].position = { 0, 0 / 0, 2 }
		scene.playbackSpeed = 0
		scene.prerollSeconds = -0.1
		scene.postrollSeconds = -0.2
		issues = CaptureScene.validate(scene)
		assert(#issues == 4, `expected four CAPTURE_03 issues, got {#issues}`)
		for _, issue in issues do
			assert(issue.code == "CAPTURE_03", issue.code)
		end
	end)

	test("reports missing or false HttpEnabled as CAPTURE_04", function()
		local messages, report = captureMessages()
		capture.validateProject("default.project.json", { tree = {} }, report)
		capture.validateProject("default.project.json", {
			tree = {
				HttpService = {
					["$properties"] = { HttpEnabled = false },
				},
			},
		}, report)
		assert(#messages == 2, `expected two violations, got {#messages}`)
		assert(messages[1]:find("[CAPTURE_04]", 1, true), messages[1])
		assert(messages[2]:find("[CAPTURE_04]", 1, true), messages[2])
	end)
end
