--!strict
-- One player per leg and layer. Never seek a playing source. The return
-- leg is primed at the cut before any of the players start.
type Leg = { song: string, seconds: number, finish: number, offset: number }
type Set = { [string]: any }
local level = 0.74

local function milliseconds(seconds: number)
	return math.round(seconds * 100000) / 100
end
local function percentile(list: { number }, ratio: number)
	return milliseconds(list[math.ceil(#list * ratio)] or 0)
end

return function(legs: { Leg }, voices: { Set }, running: { any }, arrangement: any)
	local previousBody, previousSpark = -1, -1
	local function arrange(t: number)
		if not arrangement then
			return
		end
		local body, spark = arrangement.gains(t)
		if previousBody ~= body or previousSpark ~= spark then
			for _, group in voices do
				group.body.Volume = level * body
				group.spark.Volume = level * spark
			end
			previousBody, previousSpark = body, spark
		end
	end
	local function start(origin: number)
		for i, leg in legs do
			for _, player in voices[i] do
				player.Volume = level
				player.TimePosition = leg.offset
			end
		end
		arrange(0)
		for i, leg in legs do
			for _, player in voices[i] do
				player:Play(origin + leg.seconds)
				if i < #legs then
					player:Stop(origin + leg.finish)
				end
			end
		end
	end

	local spreads, drifts = {}, {}
	local interruptions, index = 0, 1
	local missing, maximum, worstAt, longest, late = 0, 0, 0, 0, 0
	local cuts = {}
	local function measure(t: number)
		if #legs == 0 or t < 0.2 or t > legs[#legs].finish - 0.2 then
			return
		end
		for _, a in running do
			if not a.IsPlaying then
				interruptions += 1
			end
		end
		while index < #legs and t >= legs[index].finish do
			index += 1
			local leg = legs[index]
			table.insert(cuts, {
				song = leg.song,
				at = leg.seconds,
				firstPollMs = milliseconds(t - leg.seconds),
				samples = 0,
				outgoingOverrunMs = 0,
				incomingDuringFlagMs = 0,
				missing = 0,
				overlap = 0,
				peakDriftMs = 0,
			})
		end
		local leg = legs[index]
		local first, last, stopped = math.huge, -math.huge, 0
		for _, a in voices[index] do
			if not a.IsPlaying then
				stopped += 1
			end
			local value = leg.seconds + a.TimePosition - leg.offset
			first = math.min(first, value)
			last = math.max(last, value)
		end
		missing += stopped
		local drift = math.max(math.abs(t - first), math.abs(t - last))
		if index > 1 and t - leg.seconds < 0.25 then
			local cut = cuts[index - 1]
			cut.samples += 1
			cut.missing += stopped
			cut.peakDriftMs = math.max(cut.peakDriftMs, milliseconds(drift))
			-- Scheduled players can report IsPlaying before their start.
			-- Keep that raw flag and independently sample both source cursors.
			local previous = legs[index - 1]
			local endPosition = previous.offset + previous.finish - previous.seconds
			for layer, a in voices[index - 1] do
				cut.outgoingOverrunMs = math.max(cut.outgoingOverrunMs, milliseconds(a.TimePosition - endPosition))
				if a.IsPlaying then
					cut.overlap += 1
					local incoming = voices[index][layer].TimePosition - leg.offset
					cut.incomingDuringFlagMs = math.max(cut.incomingDuringFlagMs, milliseconds(incoming))
				end
			end
		end
		table.insert(spreads, last - first)
		table.insert(drifts, drift)
		if drift > maximum then
			maximum, worstAt = drift, t
		end
		late = if drift > 0.03 then late + 1 else 0
		longest = math.max(longest, late)
	end
	return {
		start = start,
		arrange = arrange,
		measure = measure,
		report = function()
			table.sort(spreads)
			table.sort(drifts)
			return {
				samples = #drifts,
				maxSpreadMs = percentile(spreads, 1),
				p95SpreadMs = percentile(spreads, 0.95),
				maxDriftMs = percentile(drifts, 1),
				p95DriftMs = percentile(drifts, 0.95),
				medianDriftMs = percentile(drifts, 0.5),
				longestOver30MsFrames = longest,
				worstAt = math.round(worstAt * 1000) / 1000,
				missing = missing,
				missingLoops = interruptions,
				cuts = if #cuts > 0 then cuts else nil,
			}
		end,
	}
end
