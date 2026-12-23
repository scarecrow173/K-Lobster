--!strict
-- Evaluation alone can inspect the full chart. Never pass this table to a motor.
local Chart = require("./RhythmChart")
local R = require("./Rhythm")
type Group = { Chart.Note }
type ReturnType = typeof(Chart.run("G-1", R))
local function summarize(round: ReturnType, mode: string)
	local stats = round.stats
	local out: any =
		{ mode = mode, score = stats.points, links = stats.links, burst = stats.burst, elapsed = R.duration, clear = true }
	local opportunities: { [number]: Group } = {}
	local totalPoints = 0
	for side, role in { "Front", "Rear" } do
		local total, miss, perfect, points, absMs, signedMs = 0, 0, 0, 0, 0, 0
		local holds, held = 0, 0
		for _, n in round.notes do
			if n.side ~= side then
				continue
			end
			total += 1
			if n.finish then
				holds += 1
			end
			if n.result == "MISS" then
				miss += 1
			else
				assert(n.delta and n.points, "finish the chart before evaluating")
				absMs += math.abs(n.delta)
				signedMs += n.delta
				points += n.points
				if n.result == "PERFECT" then
					perfect += 1
				end
				if n.finish then
					held += 1
				end
			end
			if n.link then
				local id = math.floor(n.slot / 8)
				opportunities[id] = opportunities[id] or {}
				table.insert(opportunities[id], n)
			end
		end
		out[role .. "Miss"] = miss
		out[role .. "Notes"] = total
		out[role .. "Perfect"] = perfect
		out[role .. "Accuracy"] = (total - miss) / total
		out[role .. "Quality"] = points / (total * 100)
		if holds > 0 then
			out[role .. "HoldRate"] = held / holds
		end
		if total > miss then
			out[role .. "MeanAbsMs"] = math.round(absMs / (total - miss) * 100) / 100
			out[role .. "BiasMs"] = math.round(signedMs / (total - miss) * 100) / 100
		end
		totalPoints += points
	end
	local syncCount, syncDelta = 0, 0
	local maximum = 100 * #round.notes
	local gauge = 0
	for bar = 0, 55 do
		local group = opportunities[bar]
		if not group then
			continue
		end
		local kind = group[1].link :: string
		local success = round.awards[bar] ~= nil
		out[kind .. "Groups"] = (out[kind .. "Groups"] or 0) + 1
		out[kind .. "Success"] = (out[kind .. "Success"] or 0) + (if success then 1 else 0)
		if kind == "sync" then
			local a, b = group[1].stamp, group[2].stamp
			if a and b then
				syncDelta += math.abs(a - b) * 1000
				syncCount += 1
			end
		end
		if kind == "burst" then
			if gauge >= 100 then
				maximum += 300
				gauge = 0
			end
		else
			maximum += 100
			gauge = math.min(100, gauge + Chart.charge(kind))
		end
	end
	out.syncPairs = syncCount
	if syncCount > 0 then
		out.syncMeanAbsMs = math.round(syncDelta / syncCount * 100) / 100
	end
	out.maxScore = maximum
	out.scoreRate = stats.points / maximum
	out.personalPoints = totalPoints
	return out
end
return summarize
