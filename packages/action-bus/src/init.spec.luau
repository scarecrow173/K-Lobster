--!strict

local ActionBus = require("../src")
local HumanAdapter = require("../src/HumanAdapter")
local InputJournal = require("../src/InputJournal")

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

local function playbackLog(stepSizes: { number }): { any }
	local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 77)
	bus.startRecording()
	bus.play({
		{ time = 0.25, name = "Move", value = { x = 1, y = 0 } },
		{ time = 0.5, name = "Jump", value = true },
		{ time = 0.75, name = "Move", value = { x = 0, y = 0 } },
	})
	for _, dt in stepSizes do
		bus.step(dt)
	end
	return bus.export().events
end

return function(test: Test)
	test("accepted inputs retain same-tick ordering across seats and isolated snapshots", function()
		local journal = InputJournal.new()
		journal.record(1, "Rear", "Left")
		local first = journal.snapshot()
		journal.record(1, "Front", "Jump")
		assert(#first == 1, "later inputs changed the snapshot")
		table.clear(first)
		local entries = journal.snapshot()
		assert(entries[1].role == "Rear" and entries[2].sequence == 2, "same-tick order changed")
		assert(entries[2].action == "Jump" and table.isfrozen(entries[2]), "expected immutable jump")
	end)

	test("dispatches button input to subscribers and disconnects them", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		local captured = capture(bus, "Jump")

		assert(bus.dispatch("human", "Jump", true), "a valid press should be accepted")
		assert(#captured == 1, "one press should fire once")
		assert(captured[1].value == true, "the press value should reach the subscriber")
		assert(captured[1].source == "human", "the source should reach the subscriber")

		assert(bus.dispatch("human", "Jump", true), "a repeated press is still valid input")
		assert(#captured == 1, "a repeated press should not fire a duplicate transition")

		local disconnect = bus.subscribe("Jump", function() end)
		disconnect()
		disconnect()
		assert(bus.dispatch("human", "Jump", false), "release should be accepted")
		assert(#captured == 2, "the first subscriber should observe the release")
		assert(captured[2].value == false, "the release value should be false")
	end)

	test("dispatches axis input as immutable x and y data", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		local captured = capture(bus, "Move")
		local input = { x = 1, y = -0.5 }

		assert(bus.dispatch("agent", "Move", input), "a valid axis should be accepted")
		input.x = 99

		assert(#captured == 1, "the axis change should fire once")
		assertAxis(captured[1].value, 1, -0.5, "the bus should copy axis input before storing it")
		assert(table.isfrozen(captured[1].value), "dispatched axis data should be frozen")
		assert(captured[1].source == "agent", "the axis source should reach the subscriber")
	end)

	test("reuses frozen axis values instead of copying them", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		local captured = capture(bus, "Move")
		local frozen = table.freeze({ x = 0.5, y = 0.5 })

		assert(bus.dispatch("agent", "Move", frozen), "a frozen axis should be accepted")
		assert(#captured == 1, "the frozen axis should fire once")
		assert(captured[1].value == frozen, "an already frozen axis should be shared, not copied")
	end)

	test("rejects invalid sources actions and values without firing", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		local jump = capture(bus, "Jump")
		local move = capture(bus, "Move")

		local untyped = bus :: any
		assert(not untyped.dispatch("system", "Jump", true), "unknown sources should be rejected")
		assert(not untyped.dispatch("human", "Missing", true), "undeclared actions should be rejected")
		assert(not untyped.dispatch("human", "Jump", 1), "button values must be booleans")
		assert(not untyped.dispatch("human", "Move", true), "axis values must be x/y tables")
		assert(not untyped.dispatch("human", "Move", { x = math.huge, y = 0 }), "axis values must be finite")
		assert(not untyped.dispatch("human", "Move", { x = 0 / 0, y = 0 }), "axis values must not be NaN")
		assert(not untyped.dispatch("human", "Move", { x = 0, y = 0, z = 1 }), "axis values must only contain x and y")
		assert(#jump == 0, "invalid button input must not fire")
		assert(#move == 0, "invalid axis input must not fire")
	end)

	test("priority is per action and neutral releases restore held lower priority", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		local move = capture(bus, "Move")
		local jump = capture(bus, "Jump")

		assert(bus.dispatch("auto", "Move", { x = 1, y = 0 }), "auto input should be accepted")
		assert(bus.dispatch("agent", "Jump", true), "agent input on another action should be independent")
		assert(bus.dispatch("agent", "Move", { x = -1, y = 0 }), "agent input should override auto input")
		assert(bus.dispatch("human", "Move", { x = 0, y = 1 }), "human input should override agent input")
		assert(bus.dispatch("auto", "Move", { x = 0.5, y = 0 }), "auto may update its held input while masked")
		assert(bus.dispatch("human", "Move", { x = 0, y = 0 }), "human release should be accepted")

		assert(#jump == 1, "input on another action should not be blocked")
		assert(#move == 4, "only winning transitions should fire")
		assertAxis(move[1].value, 1, 0, "auto should control the first transition")
		assert(move[1].source == "auto", "auto should be the first winning source")
		assertAxis(move[2].value, -1, 0, "agent should override auto")
		assert(move[2].source == "agent", "agent should win over auto")
		assertAxis(move[3].value, 0, 1, "human should override agent")
		assert(move[3].source == "human", "human should win over agent")
		assertAxis(move[4].value, -1, 0, "releasing human should restore the higher-priority agent input")
		assert(move[4].source == "agent", "the restored input should keep its original source")

		assert(bus.dispatch("agent", "Move", { x = 0, y = 0 }), "agent release should be accepted")
		assert(#move == 5, "releasing agent should expose the held auto input")
		assertAxis(move[5].value, 0.5, 0, "the latest held auto input should be restored")
		assert(move[5].source == "auto", "the restored auto input should keep its source")

		assert(bus.dispatch("auto", "Move", { x = 0, y = 0 }), "auto release should be accepted")
		assert(#move == 6, "releasing the final holder should emit neutral")
		assertAxis(move[6].value, 0, 0, "the final release should emit neutral axis input")
	end)

	test("recording is opt-in bounded stoppable and exportable with the seed", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 123)
		assert(bus.dispatch("human", "Jump", true), "input before recording should be valid")
		assert(#bus.export().events == 0, "recording should be off by default")

		local stopFirst = bus.startRecording(2)
		assert(bus.dispatch("human", "Jump", false), "release should be accepted")
		bus.step(0.5)
		assert(bus.dispatch("human", "Jump", true), "press should be accepted")
		assert(bus.dispatch("human", "Jump", false), "release should be accepted")
		stopFirst()

		local bounded = bus.export()
		assert(bounded.seed == 123, "export should include the constructor seed")
		assert(#bounded.events == 2, "a bounded recording should stop at its event limit")
		assert(bounded.events[1].time == 0, "the first event should use the dispatch time")
		assert(bounded.events[1].name == "Jump", "events should export their action name")
		assert(bounded.events[1].value == false, "events should export their value")
		assert(bounded.events[2].time == 0.5, "later events should use accumulated frame time")

		bus.startRecording()
		assert(bus.dispatch("human", "Jump", true), "a new press should be accepted")
		bus.stopRecording()
		assert(bus.dispatch("human", "Jump", false), "release after stopping should be accepted")
		assert(#bus.export().events == 3, "manual stop should end recording without clearing earlier events")
	end)

	test("scripted playback preserves exact event times across big and small steps", function()
		local bigStep = playbackLog({ 1 })
		local smallSteps = playbackLog({ 0.25, 0.25, 0.25, 0.25 })

		assert(#bigStep == 3, "big-step playback should emit every event")
		assert(#smallSteps == 3, "small-step playback should emit every event")
		for index = 1, 3 do
			assert(bigStep[index].time == smallSteps[index].time, "event times should not depend on step size")
			assert(bigStep[index].name == smallSteps[index].name, "event order should not depend on step size")
			if type(bigStep[index].value) == "table" then
				assertAxis(
					bigStep[index].value,
					smallSteps[index].value.x,
					smallSteps[index].value.y,
					"axis event payloads should match across step sizes"
				)
			else
				assert(bigStep[index].value == smallSteps[index].value, "event payloads should match across step sizes")
			end
		end
		assert(bigStep[1].time == 0.25, "the first scripted time should be exact")
		assert(bigStep[2].time == 0.5, "the second scripted time should be exact")
		assert(bigStep[3].time == 0.75, "the third scripted time should be exact")
	end)

	test("exported input logs re-execute through scripted playback", function()
		local recordedBus = ActionBus.new({ Move = "axis", Jump = "button" }, 91)
		recordedBus.startRecording()
		assert(recordedBus.dispatch("human", "Move", { x = 1, y = 0 }), "recorded move should be accepted")
		assert(recordedBus.dispatch("human", "Jump", true), "recorded jump should be accepted")
		recordedBus.step(0.25)
		assert(recordedBus.dispatch("human", "Move", { x = 0, y = 0 }), "recorded neutral move should be accepted")
		recordedBus.step(0.25)
		assert(recordedBus.dispatch("human", "Jump", false), "recorded jump release should be accepted")
		local inputLog = recordedBus.export()

		local replayBus = ActionBus.new({ Move = "axis", Jump = "button" }, inputLog.seed)
		replayBus.startRecording()
		replayBus.play(inputLog.events)
		replayBus.step(0.5)
		local replayLog = replayBus.export()

		assert(replayLog.seed == inputLog.seed, "the replay export should preserve the seed")
		assert(#replayLog.events == #inputLog.events, "the replay should emit the same number of events")
		for index = 1, #inputLog.events do
			assert(replayLog.events[index].time == inputLog.events[index].time, "replayed event times should match")
			assert(replayLog.events[index].name == inputLog.events[index].name, "replayed event names should match")
			if type(inputLog.events[index].value) == "table" then
				assertAxis(
					replayLog.events[index].value,
					inputLog.events[index].value.x,
					inputLog.events[index].value.y,
					"replayed axis values should match"
				)
			else
				assert(replayLog.events[index].value == inputLog.events[index].value, "replayed values should match")
			end
		end
	end)

	test("stopping playback synchronously from a subscriber still releases its new hold", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		local captured = {}
		local stop: () -> () = function() end
		bus.subscribe("Jump", function(value: any)
			table.insert(captured, value)
			if value == true then
				stop()
			end
		end)
		stop = bus.play({
			{ time = 0, name = "Jump", value = true },
			{ time = 1, name = "Jump", value = false },
		})

		bus.step(0)
		assert(#captured == 2, "the synchronous stop should emit the press then its release")
		assert(captured[1] == true, "the scripted press should reach the subscriber first")
		assert(captured[2] == false, "the cancellation should release the pressed state immediately")
	end)

	test("scripted playback can be stopped before stepping", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		local jump = capture(bus, "Jump")
		local stop = bus.play({
			{ time = 0.25, name = "Jump", value = true },
		})
		stop()
		stop()
		bus.step(1)
		assert(#jump == 0, "a stopped playback should not dispatch")
	end)

	test("stopping a sequence mid movement releases its held actions", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		local move = capture(bus, "Move")
		local stop = bus.play({
			{ time = 0.1, name = "Move", value = { x = 1, y = 0 } },
			{ time = 0.5, name = "Move", value = { x = 0, y = 0 } },
		})

		bus.step(0.3)
		assert(#move == 1, "the scripted move should have started")
		assertAxis(move[1].value, 1, 0, "the scripted move should reach subscribers")

		stop()
		assert(#move == 2, "cancelling mid movement should release the held axis")
		assertAxis(move[2].value, 0, 0, "the release should emit neutral movement")
		assert(move[2].source == "replay", "the cancellation release should come from the replay source")

		bus.step(0.5)
		assert(#move == 2, "the cancelled sequence should not fire its remaining events")
	end)

	test("a finished sequence preserves its final state until cancelled", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		local move = capture(bus, "Move")
		local stop = bus.play({
			{ time = 0.1, name = "Move", value = { x = 0, y = 1 } },
		})

		bus.step(0.5)
		assert(#move == 1, "the sequence should fire its only event")
		assertAxis(move[1].value, 0, 1, "the final state should reach subscribers")

		bus.step(0.5)
		assert(#move == 1, "a finished sequence must not auto-release its final state")

		stop()
		assert(#move == 2, "cancelling after completion should release the preserved state")
		assertAxis(move[2].value, 0, 0, "the late release should emit neutral movement")

		stop()
		assert(#move == 2, "a repeated cancel should be a no-op")
	end)

	test("releasing a bot restores sequence input masked by the bot", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		local move = capture(bus, "Move")

		bus.play({
			{ time = 0.1, name = "Move", value = { x = 1, y = 0 } },
		})
		bus.step(0.2)
		assert(#move == 1, "the sequence should control movement first")
		assertAxis(move[1].value, 1, 0, "the sequence move should reach subscribers")

		local disconnect = bus.addFrameBot(function(_dt: number, controls: any)
			controls.set("Move", { x = 0.5, y = 0 })
		end)
		bus.step(0.2)
		assert(#move == 2, "the bot should mask the sequence input")
		assertAxis(move[2].value, 0.5, 0, "the bot input should win over the replay input")

		disconnect()
		assert(#move == 3, "releasing the bot should restore the masked sequence input")
		assertAxis(move[3].value, 1, 0, "the sequence input should win again after the bot release")
		assert(move[3].source == "replay", "the restored input should keep its replay source")
	end)

	test("a new sequence replaces the active one and stale handles are no-ops", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		local move = capture(bus, "Move")
		local jump = capture(bus, "Jump")

		local stopFirst = bus.play({
			{ time = 0.1, name = "Move", value = { x = 1, y = 0 } },
		})
		bus.step(0.2)
		assert(#move == 1, "the first sequence should have started moving")

		bus.play({
			{ time = 0.1, name = "Jump", value = true },
		})
		assert(#move == 2, "replacement should release the first sequence's held movement")
		assertAxis(move[2].value, 0, 0, "the replacement release should emit neutral movement")

		bus.step(0.2)
		assert(#jump == 1, "the replacement sequence should fire its events")
		assert(jump[1].value == true, "the replacement jump should reach subscribers")

		stopFirst()
		assert(#move == 2, "a stale handle must not affect the newer session")
		assert(#jump == 1, "a stale handle must not cancel the newer sequence")
	end)

	test("scripted sequences use relative time on an advanced clock", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		bus.step(5)
		bus.startRecording()
		bus.play({
			{ time = 0.25, name = "Move", value = { x = 1, y = 0 } },
			{ time = 0.5, name = "Jump", value = true },
		})
		bus.step(0.25)
		bus.step(0.25)

		local events = bus.export().events
		assert(#events == 2, "both scripted events should fire on an advanced bus")
		assert(events[1].time == 5.25, "the first event should be offset from the playback start")
		assert(events[1].name == "Move", "the first event should be the scripted move")
		assert(events[2].time == 5.5, "the second event should keep its relative spacing")
		assert(events[2].name == "Jump", "the second event should be the scripted jump")
	end)

	test("recordings re-execute on a bus whose clock is already advanced", function()
		local recordedBus = ActionBus.new({ Move = "axis", Jump = "button" }, 91)
		recordedBus.startRecording()
		assert(recordedBus.dispatch("human", "Move", { x = 1, y = 0 }), "recorded move should be accepted")
		recordedBus.step(0.25)
		assert(recordedBus.dispatch("human", "Move", { x = 0, y = 0 }), "recorded neutral move should be accepted")
		local inputLog = recordedBus.export()

		local replayBus = ActionBus.new({ Move = "axis", Jump = "button" }, inputLog.seed)
		replayBus.step(10)
		replayBus.startRecording()
		replayBus.play(inputLog.events)
		replayBus.step(0.5)

		local replayLog = replayBus.export()
		assert(#replayLog.events == 2, "the replay should emit every recorded event")
		assert(replayLog.events[1].time == 10, "the first event should play at the playback start")
		assert(replayLog.events[2].time == 10.25, "relative spacing should survive the advanced clock")
		assertAxis(replayLog.events[1].value, 1, 0, "the replayed move should match the recording")
		assertAxis(replayLog.events[2].value, 0, 0, "the replayed release should match the recording")
	end)

	test("frame bots inject auto input once per step until disconnected", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		local move = capture(bus, "Move")
		local calls = 0
		local disconnect = bus.addFrameBot(function(dt: number, controls: any)
			calls += 1
			assert(dt == 0.5, "the bot should receive the frame dt")
			assert(controls.set("Move", { x = 0, y = 1 }), "bot input should be accepted")
		end)

		bus.step(0.5)
		assert(calls == 1, "the bot should run once per step")
		assert(#move == 1, "repeated identical bot input should not duplicate transitions")
		assertAxis(move[1].value, 0, 1, "the bot axis should reach subscribers")
		assert(move[1].source == "auto", "frame bot input should use the auto source")

		disconnect()
		disconnect()
		assert(#move == 2, "disconnecting a bot should release its held movement")
		assertAxis(move[2].value, 0, 0, "the bot release should emit neutral movement")

		bus.step(0.5)
		assert(calls == 1, "a disconnected bot should stop running")
		assert(#move == 2, "a disconnected bot should not inject further input")
	end)

	test("a new frame bot replaces the old one and stale handles are no-ops", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		local move = capture(bus, "Move")
		local firstCalls = 0
		local secondCalls = 0

		local disconnectFirst = bus.addFrameBot(function(_dt: number, controls: any)
			firstCalls += 1
			controls.set("Move", { x = 1, y = 0 })
		end)
		bus.step(0.5)
		assert(firstCalls == 1, "the first bot should run before replacement")
		assert(#move == 1, "the first bot should hold movement")

		bus.addFrameBot(function(_dt: number, controls: any)
			secondCalls += 1
			controls.set("Jump", true)
		end)
		assert(#move == 2, "replacing the bot should release the first bot's held movement")
		assertAxis(move[2].value, 0, 0, "the replacement release should emit neutral movement")

		disconnectFirst()
		bus.step(0.5)
		assert(firstCalls == 1, "the replaced bot should never run again")
		assert(secondCalls == 1, "the replacement bot should run instead")
		assert(#move == 2, "the stale disconnect must not affect the newer session")
	end)

	test("bot controls stop injecting after the bot session ends", function()
		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		local move = capture(bus, "Move")
		local staleControls: any = nil

		local disconnect = bus.addFrameBot(function(_dt: number, controls: any)
			staleControls = controls
			controls.set("Move", { x = 1, y = 0 })
		end)
		bus.step(0.5)
		assert(#move == 1, "the bot should hold movement after its step")

		disconnect()
		assert(#move == 2, "disconnect should release the held movement")
		assert(not staleControls.set("Move", { x = 1, y = 0 }), "stale controls should reject input")
		assert(not staleControls.release("Move"), "stale controls should reject releases")
		bus.step(0.5)
		assert(#move == 2, "stale controls must not inject into the bus")
	end)

	test("HumanAdapter binds bool and Direction2D StateChanged events by action name", function()
		local function makeSignal()
			local listeners: { any } = {}
			return {
				Connect = function(_self: any, callback: (value: any) -> ())
					local connection = { active = true }
					function connection:Disconnect()
						self.active = false
					end
					table.insert(listeners, { callback = callback, connection = connection })
					return connection
				end,
				fire = function(_self: any, value: any)
					for _, listener in listeners do
						if listener.connection.active then
							listener.callback(value)
						end
					end
				end,
			}
		end

		local jumpState = makeSignal()
		local moveState = makeSignal()
		local jump = {
			Name = "Jump",
			Type = { Name = "Bool" },
			StateChanged = jumpState,
		}
		function jump:IsA(className: string)
			return className == "InputAction"
		end
		local move = {
			Name = "Move",
			Type = { Name = "Direction2D" },
			StateChanged = moveState,
		}
		function move:IsA(className: string)
			return className == "InputAction"
		end
		local context = {}
		function context:GetChildren()
			return { jump, move }
		end

		local bus = ActionBus.new({ Move = "axis", Jump = "button" }, 42)
		local jumpEvents = capture(bus, "Jump")
		local moveEvents = capture(bus, "Move")
		local disconnect = HumanAdapter.bind(context :: any, bus)

		jumpState:fire(true)
		moveState:fire({ X = 0.25, Y = -1 })
		disconnect()
		jumpState:fire(false)

		assert(#jumpEvents == 1, "the bool StateChanged event should dispatch once")
		assert(jumpEvents[1].value == true, "the bool state should be forwarded")
		assert(jumpEvents[1].source == "human", "adapter input should use the human source")
		assert(#moveEvents == 1, "the Direction2D StateChanged event should dispatch once")
		assertAxis(moveEvents[1].value, 0.25, -1, "Vector2 state should become x/y data")
	end)
end
