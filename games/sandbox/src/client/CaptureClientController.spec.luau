--!strict

local serde = require("@lune/serde")

local CaptureClientController = require("./CaptureClientController")

type Test = (name: string, body: () -> ()) -> ()

local function createHarness()
	local scene = { sceneId = "pv_cut01" }
	local invocations = {}
	local runCalls = 0
	local runImplementation: any = nil

	local controller = CaptureClientController.new({
		loadScenes = function()
			return {
				{ name = "pv_cut01", scene = scene },
				{ name = "ignored", scene = "not-a-table" },
				{ name = "mismatched", scene = { sceneId = "other_scene" } },
			}
		end,
		invoke = function(starting, sceneId)
			table.insert(invocations, { starting = starting, sceneId = sceneId })
			if starting then
				return serde.encode("json", { ok = true })
			end
			return serde.encode("json", { ok = true, outputPath = "captures/sandbox/pv_cut01.mp4" })
		end,
		decodeJson = function(encoded)
			return serde.decode("json", encoded)
		end,
		runScene = function(runScene, transport)
			runCalls += 1
			if runImplementation then
				return runImplementation(runScene, transport)
			end
			local started = transport(true)
			assert(started.ok == true, "start response should decode")
			return transport(false)
		end,
	})

	return {
		controller = controller,
		scene = scene,
		invocations = invocations,
		runCalls = function()
			return runCalls
		end,
		setRunImplementation = function(callback)
			runImplementation = callback
		end,
	}
end

return function(test: Test)
	test("auto-registers table scenes by module name and runs a known id", function()
		local harness = createHarness()
		assert(
			harness.controller.isRegistered("pv_cut01") == true,
			"a matching table scene must register by module name"
		)
		assert(harness.controller.isRegistered("ignored") == false, "non-table module results must not register")
		assert(harness.controller.isRegistered("mismatched") == false, "scene data must match the module name")

		local result = harness.controller.captureScene("pv_cut01")
		assert(result.ok == true, "a known scene should complete")
		assert(result.outputPath == "captures/sandbox/pv_cut01.mp4", "the stop response should reach the caller")
		assert(harness.runCalls() == 1, "the scene runner should be invoked once")
		assert(#harness.invocations == 2, "the runner should invoke start and stop transport")
		assert(harness.invocations[1].starting == true, "the first transport call must start recording")
		assert(harness.invocations[2].starting == false, "the second transport call must stop recording")
		assert(harness.invocations[1].sceneId == "pv_cut01", "transport must use the registered module name")
		assert(harness.invocations[2].sceneId == "pv_cut01", "stop transport must use the same scene id")
	end)

	test("unknown and invalid ids fail before scene execution or transport", function()
		local harness = createHarness()
		local unknown = harness.controller.captureScene("missing_scene")
		assert(unknown.ok == false, "unknown scene ids must fail")
		assert(unknown.error:match("unknown capture scene") ~= nil, "unknown scene ids must explain the failure")

		local blank = harness.controller.captureScene(" ")
		assert(blank.ok == false, "blank scene ids must fail")
		assert(harness.runCalls() == 0, "invalid ids must not execute scenes")
		assert(#harness.invocations == 0, "invalid ids must not invoke transport")
	end)

	test("transport and JSON failures are returned as structured responses", function()
		local harness = createHarness()
		local broken = CaptureClientController.new({
			loadScenes = function()
				return { { name = "pv_cut01", scene = harness.scene } }
			end,
			invoke = function()
				return "not-json"
			end,
			decodeJson = function(encoded)
				return serde.decode("json", encoded)
			end,
			runScene = function(_, transport)
				return transport(true)
			end,
		})

		local result = broken.captureScene("pv_cut01")
		assert(result.ok == false, "invalid JSON must fail")
		assert(result.error:match("valid JSON") ~= nil, "invalid JSON must explain the failure")
	end)

	test("scene runner errors and unstructured results are converted to failures", function()
		local harness = createHarness()
		harness.setRunImplementation(function()
			error("runner boom")
		end)
		local thrown = harness.controller.captureScene("pv_cut01")
		assert(thrown.ok == false, "runner errors must fail closed")
		assert(thrown.error:match("runner boom") ~= nil, "runner errors must be structured")

		harness.setRunImplementation(function()
			return nil
		end)
		local unstructured = harness.controller.captureScene("pv_cut01")
		assert(unstructured.ok == false, "unstructured runner results must be rejected")
	end)
end
