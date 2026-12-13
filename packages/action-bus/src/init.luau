--!strict

export type ActionKind = "button" | "axis"
export type Source = "human" | "auto" | "agent" | "replay"
export type Axis = { x: number, y: number }
export type ActionValue = boolean | Axis
export type RecordedEvent = {
	time: number,
	name: string,
	value: ActionValue,
}
export type InputLog = {
	seed: number,
	events: { RecordedEvent },
}
export type Subscriber = (value: ActionValue, source: Source) -> ()
export type FrameBotControls = {
	set: (name: string, value: ActionValue) -> boolean,
	release: (name: string) -> boolean,
}
export type FrameBot = (dt: number, controls: FrameBotControls) -> ()
export type Bus = {
	subscribe: (name: string, callback: Subscriber) -> () -> (),
	dispatch: (source: Source, name: string, value: ActionValue) -> boolean,
	step: (dt: number) -> (),
	export: () -> InputLog,
	play: (events: { RecordedEvent }) -> () -> (),
	startRecording: (maxEvents: number?) -> () -> (),
	stopRecording: () -> (),
	addFrameBot: (callback: FrameBot) -> () -> (),
}

type PlaybackEvent = {
	time: number,
	name: string,
	value: ActionValue,
	order: number,
}

type Playback = {
	events: { PlaybackEvent },
	nextIndex: number,
	cancelled: boolean,
}

type BotSession = {
	callback: FrameBot,
	controls: FrameBotControls,
	cancelled: boolean,
}

local SOURCES_IN_PRIORITY_ORDER: { Source } = { "human", "agent", "auto", "replay" }

local NEUTRAL_AXIS: Axis = table.freeze({ x = 0, y = 0 })

local function isFiniteNumber(value: unknown): boolean
	return type(value) == "number" and value == value and value ~= math.huge and value ~= -math.huge
end

local function isSource(value: unknown): boolean
	for _, source in SOURCES_IN_PRIORITY_ORDER do
		if value == source then
			return true
		end
	end
	return false
end

local function neutralValue(kind: ActionKind): ActionValue
	if kind == "button" then
		return false
	end
	return NEUTRAL_AXIS
end

local function canonicalValue(kind: ActionKind, value: unknown): ActionValue?
	if kind == "button" then
		if type(value) ~= "boolean" then
			return nil
		end
		return value :: boolean
	end

	if type(value) ~= "table" then
		return nil
	end
	local candidate = value :: any
	if not isFiniteNumber(candidate.x) or not isFiniteNumber(candidate.y) then
		return nil
	end
	for key in candidate do
		if key ~= "x" and key ~= "y" then
			return nil
		end
	end
	if table.isfrozen(candidate) then
		return candidate :: Axis
	end
	return table.freeze({ x = candidate.x, y = candidate.y }) :: Axis
end

local function isNeutral(kind: ActionKind, value: ActionValue): boolean
	if kind == "button" then
		return value == false
	end
	local axisValue = value :: Axis
	return axisValue.x == 0 and axisValue.y == 0
end

local function valuesEqual(kind: ActionKind, left: ActionValue, right: ActionValue): boolean
	if kind == "button" then
		return left == right
	end
	local leftAxis = left :: Axis
	local rightAxis = right :: Axis
	return leftAxis.x == rightAxis.x and leftAxis.y == rightAxis.y
end

local ActionBus = {}

function ActionBus.new(schema: { [string]: ActionKind }, seed: number): Bus
	assert(type(schema) == "table", "ActionBus.new requires an action schema table")
	assert(isFiniteNumber(seed), "ActionBus.new requires a finite numeric seed")

	local kinds: { [string]: ActionKind } = {}
	local subscribers: { [string]: { Subscriber } } = {}
	local holds: { [string]: { [Source]: ActionValue } } = {}
	local currentValues: { [string]: ActionValue } = {}
	local actionCount = 0

	for name, kind in schema do
		assert(type(name) == "string" and name ~= "", "action names must be non-empty strings")
		assert(kind == "button" or kind == "axis", `action {name} must be a button or axis`)
		kinds[name] = kind
		subscribers[name] = {}
		holds[name] = {}
		currentValues[name] = neutralValue(kind)
		actionCount += 1
	end
	assert(actionCount > 0, "ActionBus.new requires at least one action")

	local currentTime = 0
	local recordedEvents: { RecordedEvent } = {}
	local recordingEnabled = false
	local recordingLimit: number? = nil
	local recordingCount = 0
	local recordingGeneration = 0
	local currentPlayback: Playback? = nil
	local currentBot: BotSession? = nil
	local stepping = false

	local function emit(name: string, value: ActionValue, source: Source)
		if recordingEnabled then
			table.insert(recordedEvents, {
				time = currentTime,
				name = name,
				value = value,
			})
			recordingCount += 1
			if recordingLimit ~= nil and recordingCount >= recordingLimit then
				recordingEnabled = false
				recordingLimit = nil
				recordingGeneration += 1
			end
		end

		local callbacks: { Subscriber } = {}
		for _, callback in subscribers[name] do
			table.insert(callbacks, callback)
		end
		for _, callback in callbacks do
			callback(value, source)
		end
	end

	local function resolveAndEmit(name: string, fallbackSource: Source)
		local kind = kinds[name]
		local winningSource: Source? = nil
		local winningValue: ActionValue? = nil

		for _, source in SOURCES_IN_PRIORITY_ORDER do
			local heldValue = holds[name][source]
			if heldValue ~= nil then
				winningSource = source
				winningValue = heldValue
				break
			end
		end

		local nextValue = if winningValue ~= nil then winningValue else neutralValue(kind)
		local nextSource: Source = if winningSource ~= nil then winningSource else fallbackSource
		if not valuesEqual(kind, currentValues[name], nextValue) then
			currentValues[name] = nextValue
			emit(name, nextValue, nextSource)
		end
	end

	local function dispatchInternal(source: Source, name: string, value: ActionValue): boolean
		if not isSource(source) or type(name) ~= "string" then
			return false
		end
		local kind = kinds[name]
		if kind == nil then
			return false
		end
		local canonical = canonicalValue(kind, value)
		if canonical == nil then
			return false
		end

		if isNeutral(kind, canonical) then
			holds[name][source] = nil
		else
			holds[name][source] = canonical
		end
		resolveAndEmit(name, source)
		return true
	end

	local function releaseHeld(source: Source)
		local names: { string } = {}
		for name, bySource in holds do
			if bySource[source] ~= nil then
				table.insert(names, name)
			end
		end
		table.sort(names)
		for _, name in names do
			dispatchInternal(source, name, neutralValue(kinds[name]))
		end
	end

	local function cancelPlayback(playback: Playback)
		if playback.cancelled then
			return
		end
		playback.cancelled = true
		if currentPlayback == playback then
			currentPlayback = nil
		end
		releaseHeld("replay")
	end

	local function disconnectBot(session: BotSession)
		if session.cancelled then
			return
		end
		session.cancelled = true
		if currentBot == session then
			currentBot = nil
		end
		releaseHeld("auto")
	end

	local function subscribe(name: string, callback: Subscriber): () -> ()
		assert(type(name) == "string" and kinds[name] ~= nil, "subscribe requires a declared action name")
		assert(type(callback) == "function", "subscribe requires a callback function")

		table.insert(subscribers[name], callback)

		local disconnected = false
		return function()
			if disconnected then
				return
			end
			disconnected = true
			local list = subscribers[name]
			local index = table.find(list, callback)
			if index ~= nil then
				table.remove(list, index)
			end
		end
	end

	local function play(events: { RecordedEvent }): () -> ()
		assert(type(events) == "table", "play requires an array of events")

		local eventCount = 0
		for key in events do
			assert(type(key) == "number" and key % 1 == 0 and key >= 1, "play events must use a dense array")
			eventCount += 1
		end

		local copiedEvents: { PlaybackEvent } = {}
		for index = 1, eventCount do
			local event = events[index]
			assert(type(event) == "table", "play events must be tables")
			local candidate = event :: any
			assert(
				isFiniteNumber(candidate.time) and candidate.time >= 0,
				"play event times must be non-negative finite numbers"
			)
			assert(
				type(candidate.name) == "string" and kinds[candidate.name] ~= nil,
				"play event names must be declared actions"
			)

			local kind: ActionKind = kinds[candidate.name] :: ActionKind
			local value = canonicalValue(kind, candidate.value)
			assert(value ~= nil, `play event {candidate.name} has invalid data for {kind}`)
			table.insert(copiedEvents, {
				time = currentTime + candidate.time,
				name = candidate.name,
				value = value,
				order = index,
			})
		end

		table.sort(copiedEvents, function(left, right)
			if left.time == right.time then
				return left.order < right.order
			end
			return left.time < right.time
		end)

		if currentPlayback ~= nil then
			cancelPlayback(currentPlayback)
		end

		local playback: Playback = {
			events = copiedEvents,
			nextIndex = 1,
			cancelled = false,
		}
		currentPlayback = playback

		return function()
			cancelPlayback(playback)
		end
	end

	local function step(dt: number)
		assert(isFiniteNumber(dt) and dt >= 0, "step requires a non-negative finite dt")
		if stepping then
			error("ActionBus.step cannot be reentered", 2)
		end

		stepping = true
		local ok, reason = xpcall(function()
			local targetTime = currentTime + dt

			local playback = currentPlayback
			if playback ~= nil then
				while not playback.cancelled do
					local event = playback.events[playback.nextIndex]
					if event == nil or event.time > targetTime then
						if event == nil then
							table.clear(playback.events)
						end
						break
					end
					currentTime = event.time
					playback.nextIndex += 1
					dispatchInternal("replay", event.name, event.value)
				end
			end

			currentTime = targetTime

			local bot = currentBot
			if bot ~= nil and not bot.cancelled then
				bot.callback(dt, bot.controls)
			end
		end, debug.traceback)
		stepping = false

		if not ok then
			error(reason, 0)
		end
	end

	local function exportLog(): InputLog
		local events: { RecordedEvent } = {}
		for index, event in recordedEvents do
			events[index] = {
				time = event.time,
				name = event.name,
				value = event.value,
			}
		end
		return {
			seed = seed,
			events = events,
		}
	end

	local function startRecording(maxEvents: number?): () -> ()
		if maxEvents ~= nil then
			assert(
				type(maxEvents) == "number" and maxEvents % 1 == 0 and maxEvents > 0,
				"recording bounds must be positive integers"
			)
		end
		recordingEnabled = true
		recordingLimit = maxEvents
		recordingCount = 0
		recordingGeneration += 1
		local generation = recordingGeneration

		local stopped = false
		return function()
			if stopped then
				return
			end
			stopped = true
			if generation == recordingGeneration then
				recordingEnabled = false
				recordingLimit = nil
			end
		end
	end

	local function stopRecording()
		recordingEnabled = false
		recordingLimit = nil
		recordingGeneration += 1
	end

	local function addFrameBot(callback: FrameBot): () -> ()
		assert(type(callback) == "function", "addFrameBot requires a callback function")

		if currentBot ~= nil then
			disconnectBot(currentBot)
		end

		local session: BotSession = {
			callback = callback,
			controls = nil :: any,
			cancelled = false,
		}
		session.controls = table.freeze({
			set = function(name: string, value: ActionValue): boolean
				if session.cancelled then
					return false
				end
				return dispatchInternal("auto", name, value)
			end,
			release = function(name: string): boolean
				if session.cancelled then
					return false
				end
				local kind = kinds[name]
				if kind == nil then
					return false
				end
				return dispatchInternal("auto", name, neutralValue(kind))
			end,
		})
		currentBot = session

		return function()
			disconnectBot(session)
		end
	end

	local bus: Bus = {
		subscribe = subscribe,
		dispatch = dispatchInternal,
		step = step,
		export = exportLog,
		play = play,
		startRecording = startRecording,
		stopRecording = stopRecording,
		addFrameBot = addFrameBot,
	}
	return table.freeze(bus)
end

return table.freeze(ActionBus)
