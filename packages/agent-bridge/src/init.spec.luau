--!strict

local serde = require("@lune/serde")

local ActionBus = require("../../action-bus/src")
local AgentBridge = require("../src")

type Test = (name: string, body: () -> ()) -> ()

type CapturedEvent = {
	value: any,
	source: string,
}

local function capture(bus: any, name: string): { CapturedEvent }
	local captured: { CapturedEvent } = {}
	bus.subscribe(name, function(value: any, source: string)
		table.insert(captured, { value = value, source = source })
	end)
	return captured
end

local function assertAxis(value: any, x: number, y: number, message: string)
	assert(type(value) == "table", message)
	assert(value.x == x, message)
	assert(value.y == y, message)
end

local function createScheduler()
	local time = 0
	local nextId = 0
	local entries = {}
	local cancelCount = 0

	local function now()
		return time
	end

	local function schedule(delaySeconds: number, callback: () -> ())
		nextId += 1
		local entry = { due = time + delaySeconds, id = nextId, callback = callback, cancelled = false }
		table.insert(entries, entry)
		return entry
	end

	local function cancel(entry: any)
		cancelCount += 1
		entry.cancelled = true
	end

	local function advance(amount: number)
		time += amount
		table.sort(entries, function(left, right)
			if left.due == right.due then
				return left.id < right.id
			end
			return left.due < right.due
		end)
		while #entries > 0 and entries[1].due <= time do
			local entry = table.remove(entries, 1)
			if not entry.cancelled then
				entry.callback()
			end
		end
	end

	local function cancelled()
		return cancelCount
	end

	return table.freeze({
		now = now,
		schedule = schedule,
		cancel = cancel,
		advance = advance,
		cancelled = cancelled,
	})
end

local function createHarness(studio: boolean, captureScene: any?)
	local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 1337)
	local scheduler = createScheduler()
	local bridge = AgentBridge.new({
		isStudio = function()
			return studio
		end,
		bus = bus,
		encodeJson = function(value: any)
			return serde.encode("json", value)
		end,
		now = scheduler.now,
		schedule = scheduler.schedule,
		cancel = scheduler.cancel,
		captureScene = captureScene,
	})

	return {
		bridge = bridge,
		bus = bus,
		scheduler = scheduler,
		move = capture(bus, "Move"),
		jump = capture(bus, "Jump"),
	}
end

return function(test: Test)
	test("is fully disabled outside Studio", function()
		local harness = createHarness(false)
		local bridge = harness.bridge
		local providerCalled = false

		bridge.registerProvider("player", function()
			providerCalled = true
			return { health = 100 }
		end)

		local observation = bridge.observe()
		assert(bridge.isEnabled() == false, "production bridge must report disabled")
		assert(observation.studio == false, "production observation must report disabled")
		assert(next(observation.states) == nil, "production observation must not retain providers")
		assert(providerCalled == false, "production observation must not invoke providers")
		assert(bridge.observeJSON() == "{}", "production JSON observation must be empty")
		assert(bridge.dispatch("Jump", true) == false, "production dispatch must be rejected")
		assert(bridge.moveAxes(1, 0, 1) == false, "production movement must be rejected")
		assert(#harness.jump == 0, "production bridge must not write button input to the action bus")
		assert(#harness.move == 0, "production bridge must not write axis input to the action bus")
		assert((bridge :: any).registerStateProvider == nil, "the old provider alias must not exist")
	end)

	test("observes player state through real JSON encoding and decoding", function()
		local harness = createHarness(true)
		local bridge = harness.bridge
		local unregister = bridge.registerProvider("player", function()
			return {
				position = { x = 1, y = 2, z = 3 },
				health = 80,
				maxHealth = 100,
				progress = 0.5,
			}
		end)
		bridge.registerProvider("broken", function()
			error("boom")
		end)

		local observation = bridge.observe()
		assert(observation.studio == true, "Studio observation must report enabled")
		assert(observation.states.player.position.z == 3, "observation must expose provider position data")
		assert(observation.states.player.health == 80, "observation must expose provider health data")
		assert(observation.states.broken.error ~= nil, "provider failures must be structured")

		local decoded = serde.decode("json", bridge.observeJSON())
		assert(decoded.states.player.position.x == 1, "JSON must preserve states.player.position.x")
		assert(decoded.states.player.position.y == 2, "JSON must preserve states.player.position.y")
		assert(decoded.states.player.position.z == 3, "JSON must preserve states.player.position.z")
		assert(decoded.states.player.progress == 0.5, "JSON must preserve structured provider data")
		assert(decoded.states.broken.error ~= nil, "JSON must preserve structured provider errors")

		unregister()
		assert(bridge.observe().states.player == nil, "unregistering a provider must remove it")
	end)

	test("injects semantic actions into the real action bus as the agent source", function()
		local harness = createHarness(true)
		local bridge = harness.bridge

		assert(bridge.dispatch("Jump", true) == true, "Studio dispatch should be accepted")
		assert(#harness.jump == 1, "a valid dispatch should reach the bus once")
		assert(harness.jump[1].source == "agent", "dispatch must use the agent input source")
		assert(harness.jump[1].value == true, "dispatch must preserve the action value")

		assert(bridge.dispatch("Move", { x = math.huge, y = 0 }) == false, "the real bus must reject invalid axes")
		assert(#harness.move == 0, "invalid axes must not reach movement subscribers")
	end)

	test("cancels a timed movement superseded by moveAxes", function()
		local harness = createHarness(true)
		local bridge = harness.bridge

		assert(bridge.moveAxes(1, 0, 1) == true, "timed movement should start")
		harness.scheduler.advance(0.25)
		assert(bridge.moveAxes(0, 1) == true, "a new movement command should be accepted")
		assert(harness.scheduler.cancelled() == 1, "a new movement command must cancel the stale timer")
		harness.scheduler.advance(2)

		assert(#harness.move == 2, "the stale timer must not emit a neutral axis")
		assertAxis(harness.move[1].value, 1, 0, "the initial axis should reach the bus")
		assertAxis(harness.move[2].value, 0, 1, "the superseding axis should reach the bus")
	end)

	test("cancels a timed movement superseded by dispatch Move", function()
		local harness = createHarness(true)
		local bridge = harness.bridge

		assert(bridge.moveAxes(1, 0, 1) == true, "timed movement should start")
		harness.scheduler.advance(0.25)
		assert(bridge.dispatch("Move", { x = 0, y = 1 }) == true, "an explicit Move dispatch should be accepted")
		assert(harness.scheduler.cancelled() == 1, "an explicit Move dispatch must cancel the stale timer")
		harness.scheduler.advance(2)

		assert(#harness.move == 2, "the cancelled timer must not emit a neutral axis")
		assertAxis(harness.move[1].value, 1, 0, "the timed axis should reach the bus")
		assertAxis(harness.move[2].value, 0, 1, "the explicit axis should reach the bus")
	end)

	test("emits one delayed neutral axis for a live movement timer", function()
		local harness = createHarness(true)
		local bridge = harness.bridge

		assert(bridge.moveAxes(0.5, 0.5, 0.5) == true, "timed movement should start")
		harness.scheduler.advance(0.5)

		assert(#harness.move == 2, "the current timer must emit one neutral axis")
		assertAxis(harness.move[1].value, 0.5, 0.5, "timed movement must emit the requested axis")
		assertAxis(harness.move[2].value, 0, 0, "timer completion must emit a neutral axis")
		assert(harness.move[2].source == "agent", "the neutral axis should come from the agent source")
	end)

	test("duration zero pulses movement without sticking", function()
		local harness = createHarness(true)
		local bridge = harness.bridge

		assert(bridge.moveAxes(1, 0, 0) == true, "zero-duration movement should be accepted")
		assert(#harness.move == 2, "zero-duration movement must release immediately")
		assertAxis(harness.move[1].value, 1, 0, "zero-duration movement must emit the requested axis")
		assertAxis(harness.move[2].value, 0, 0, "zero-duration movement must emit neutral before returning")
	end)

	test("destroy releases movement and disables the bridge", function()
		local harness = createHarness(true)
		local bridge = harness.bridge

		assert(bridge.moveAxes(1, 0, 1) == true, "timed movement should start")
		bridge.destroy()
		assert(harness.scheduler.cancelled() == 1, "destroy must cancel the live movement timer")
		assert(#harness.move == 2, "destroy must release movement")
		assertAxis(harness.move[2].value, 0, 0, "destroy must emit a neutral axis")
		assert(bridge.isEnabled() == false, "destroy must disable the bridge")
		assert(bridge.dispatch("Jump", true) == false, "a destroyed bridge must reject dispatch")

		harness.scheduler.advance(2)
		assert(#harness.move == 2, "a destroyed bridge must not emit timer movement")
	end)

	test("sanitizes cyclic and nonfinite observation data before JSON encoding", function()
		local harness = createHarness(true)
		local bridge = harness.bridge
		local cyclic = { value = 1 }
		cyclic.self = cyclic
		bridge.registerProvider("cyclic", function()
			return { cyclic = cyclic, nan = 0 / 0, infinite = math.huge }
		end)

		local state = bridge.observe().states.cyclic
		assert(state.cyclic.self == "[cycle]", "cyclic tables must not recurse forever")
		assert(type(state.nan) == "string", "NaN must be encoded as a string")
		assert(state.infinite == "inf", "infinity must be encoded as a string")

		local decoded = serde.decode("json", bridge.observeJSON())
		assert(decoded.states.cyclic.cyclic.self == "[cycle]", "JSON must contain the cycle marker")
		assert(type(decoded.states.cyclic.nan) == "string", "JSON must contain a safe NaN representation")
	end)

	test("captureScene is fully disabled outside Studio", function()
		local called = false
		local harness = createHarness(false, function()
			called = true
			return { ok = true }
		end)

		local result = harness.bridge.captureScene("pv_cut01")
		assert(result.ok == false, "production captureScene must report failure")
		assert(result.error ~= nil, "production captureScene must explain the failure")
		assert(called == false, "production captureScene must not invoke its callback")
	end)

	test("captureScene reports an unregistered Studio handler and invalid scene ids", function()
		local harness = createHarness(true)
		local missing = harness.bridge.captureScene("pv_cut01")
		assert(missing.ok == false, "captureScene without a callback must fail closed")
		assert(missing.error:match("not registered") ~= nil, "captureScene must identify the missing callback")

		local called = false
		local withHandler = createHarness(true, function()
			called = true
			return { ok = true }
		end)
		local invalid = withHandler.bridge.captureScene("  ")
		assert(invalid.ok == false, "blank scene ids must be rejected")
		assert(called == false, "blank scene ids must not reach the capture callback")
	end)

	test("captureScene delegates to the Studio callback and preserves structured results", function()
		local requestedScene = nil
		local harness = createHarness(true, function(sceneId)
			requestedScene = sceneId
			return { ok = true, outputPath = "captures/sandbox/pv_cut01.mp4", duration = 5 }
		end)

		local result = harness.bridge.captureScene("pv_cut01")
		assert(requestedScene == "pv_cut01", "captureScene must pass the scene id to the callback")
		assert(result.ok == true, "captureScene must preserve a successful result")
		assert(result.outputPath == "captures/sandbox/pv_cut01.mp4", "captureScene must preserve outputPath")
		assert(result.duration == 5, "captureScene must preserve duration")
	end)

	test("captureScene converts callback errors and unstructured results to failures", function()
		local throwing = createHarness(true, function()
			error("capture boom")
		end)
		local thrown = throwing.bridge.captureScene("pv_cut01")
		assert(thrown.ok == false, "capture callback errors must fail closed")
		assert(thrown.error:match("capture boom") ~= nil, "capture callback errors must be structured")

		local unstructured = createHarness(true, function()
			return "not-a-result"
		end)
		local result = unstructured.bridge.captureScene("pv_cut01")
		assert(result.ok == false, "unstructured capture callback results must be rejected")
	end)
end
