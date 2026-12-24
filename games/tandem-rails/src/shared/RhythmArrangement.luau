--!strict
-- Decide once per completed phrase from the chart ledger. Only the gain
-- envelope uses display-rate samples; neither the music nor the game seeks.
local music = require("./RhythmMusic")
local Transport = require("./RhythmTransport")
local config = music.vertical
local fade = config.fadeMs / 1000
local maximum = #music.layers
type Bar = { earned: number, possible: number }
type Event = { bar: number, at: number, layers: number, earned: number, possible: number }

local function choose(previous: number, earned: number, possible: number)
	if possible == 0 then
		return previous
	end
	if earned / possible >= config.raiseAt then
		return math.min(maximum, previous + 1)
	elseif earned / possible < config.lowerBelow then
		return math.max(1, previous - 1)
	end
	return previous
end

local function new(clock: Transport.Clock, bars: { Bar }, mode: string)
	assert(mode == "adaptive" or mode == "full", "invalid rhythm mix")
	local size = config.intervalBars
	local layers = if mode == "full" then maximum else config.initialLayers
	local events: { Event } = { { bar = 1, at = 0, layers = layers, earned = 0, possible = 0 } }
	local done = 0
	local waiting, fadeStart = false, 0
	local function advance(through: number, firstUnjudgedSlot: number?)
		while done + size < #bars do
			local last = done + size
			local at = clock.time(last * 4)
			if through + 1e-9 < at then
				break
			end
			if firstUnjudgedSlot and firstUnjudgedSlot < last * 8 then
				waiting = true
				break
			end
			local earned, possible = 0, 0
			for bar = done + 1, last do
				earned += bars[bar].earned
				possible += bars[bar].possible
			end
			if mode == "adaptive" then
				layers = choose(layers, earned, possible)
			end
			-- A late pad may leave the last eighth open past the downbeat.
			-- Finish its fade in real time but journal the musical boundary.
			fadeStart = if waiting then through else at
			waiting = false
			table.insert(events, { bar = last + 1, at = at, layers = layers, earned = earned, possible = possible })
			done = last
		end
	end
	local function gains(t: number): (number, number)
		local index = #events
		while index > 1 and events[index].at > t do
			index -= 1
		end
		local event = events[index]
		local from = events[math.max(1, index - 1)].layers
		local start = if index == #events then fadeStart else event.at
		local u = math.clamp((t - start) / fade, 0, 1)
		local level = from + (event.layers - from) * u
		return math.clamp(level - 1, 0, 1), math.clamp(level - 2, 0, 1)
	end
	return { mode = mode, events = events, advance = advance, gains = gains }
end

export type Arrangement = typeof(new(Transport(nil), {}, "full"))
return new
