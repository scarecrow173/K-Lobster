--!strict
-- Eight slots per bar. d = hold button, l/r = hold direction, </> = switch, u = lift.
local transport = require("./RhythmTransport")
local spool = require("./RhythmSpool")
local paws = require("./RhythmPaws")
local detour = require("./RhythmDetours")
local Chart = {}
export type Note = {
	slot: number,
	side: number,
	key: string,
	link: string?,
	result: string?,
	stamp: number?,
	points: number?,
	delta: number?,
	finish: number?,
}
local function pattern(mode: string, bar: number): (string, string, string?)
	local flip = bar % 2 == 0
	if bar <= 8 then
		if mode == "G-2" then
			return "L...R...", "..x...x.", nil
		end
		return "x...x...", "..x...x.", nil
	end
	if bar % 4 == 0 and bar >= 48 then
		return "x.....x.", "x.....x.", "burst"
	end
	if bar >= 33 and (bar <= 44 or flip) then
		if mode == "G-2" then
			return "l.>ur.<u", "xx.xx.xx", "sync"
		end
		return "x.x.x.x.", ".x.x.xx.", "sync"
	end
	if bar >= 21 and bar <= 32 then
		if mode == "G-2" then
			return if flip then "..L...R." else "R...L...", if flip then "x...x..." else "..x...x.", "relay"
		end
		return if flip then "..x...x." else "x...x...", if flip then "x...x..." else "..x...x.", "relay"
	end
	if mode == "G-2" then
		if flip then
			return "l.>.<.u.", "d.....u.", "overlap"
		end
		return "r.....u.", ".xx.x.x.", "overlap"
	end
	return "x.x.x.x.", ".x.x.x.x", "interlock"
end

-- Fail at the authoring boundary, before a malformed hold can reach either renderer.
function Chart.validateRow(mode: string, a: string, b: string, kind: string?, pair: number?)
	local pairedColumn = if kind == "sync" or kind == "burst" then pair or 7 else nil
	assert(
		not kind or kind == "overlap" or kind == "interlock" or kind == "sync" or kind == "relay" or kind == "burst",
		"unknown cooperation"
	)
	for side, line in { a, b } do
		assert(#line == 8, "expected eight slots per hand")
		local held = ""
		for i = 1, 8 do
			local k = line:sub(i, i)
			if k == "." then
				continue
			end
			local steer = mode == "G-2" and side == 1
			if k == "u" then
				assert(held ~= "", "release without hold")
				held = ""
			elseif k == "<" or k == ">" then
				assert(steer and held == (if k == "<" then "r" else "l"), "switch requires opposite held direction")
				held = if k == "<" then "l" else "r"
			else
				assert(held == "", "tap inside a hold")
				if k == "d" then
					assert(not steer, "direction seat needs a directional hold")
					held = k
				elseif k == "l" or k == "r" then
					assert(steer, "wrong seat")
					held = k
				else
					assert(k == "x" or (steer and (k == "L" or k == "R")), "invalid key for seat")
				end
			end
		end
		assert(held == "", "missing release")
		if pairedColumn then
			local action = line:sub(pairedColumn, pairedColumn)
			assert(action ~= "" and action ~= ".", "missing paired action")
		end
	end
	return pairedColumn
end

-- Only the G-1 main song has two chart generations. Absence of a revision
-- in a recording of that song identifies the original practice pattern.
function Chart.revision(song: string?): string?
	return if song == "g1" then spool.id else nil
end

local function expand(mode: string, clock: transport.Clock, revision: string?): { Note }
	local song = clock.song
	assert(mode == "G-1" or mode == "G-2", "unknown chart")
	assert(
		song == nil or song == "common" or song == (if mode == "G-1" then "g1" else "g2"),
		"song has no chart for this mode"
	)
	local notes: { Note } = {}
	for bar = 1, clock.beats / 4 do
		local source, measure = clock.sourceBar(bar)
		local a, b, kind, pair
		if source and source ~= song then
			a, b, kind = detour(mode, source, measure)
		elseif revision == spool.id then
			a, b, kind, pair = spool.row(measure)
		elseif mode == "G-2" and song == "g2" then
			local row = paws[measure]
			a, b, kind = row[1], row[2], row[3]
		else
			a, b, kind = pattern(mode, measure)
		end
		local pairedColumn = Chart.validateRow(mode, a, b, kind, pair)
		for i = 1, 8 do
			for side, line in { a, b } do
				local key = line:sub(i, i)
				if key == "." then
					continue
				end
				local linked = kind
				if pairedColumn and i ~= pairedColumn then
					linked = nil
				end
				if kind == "overlap" and i > 5 then
					linked = nil
				end
				local finish = nil
				if key == "l" or key == "r" or key == "d" then
					local last = line:find("u", i + 1, true)
					assert(last, "missing release")
					finish = (bar - 1) * 8 + last - 1
				end
				table.insert(
					notes,
					{ slot = (bar - 1) * 8 + i - 1, side = side, key = key, link = linked, finish = finish }
				)
			end
		end
	end
	return notes
end
function Chart.make(mode: string, song: string?, route: string?, seed: number?): { Note }
	return expand(mode, transport(song, route, seed), Chart.revision(song))
end

-- The reference score and the two seats use the same gauge and bonus rules.
local function bonus(kind: string, gauge: number): (number, number)
	if kind == "burst" then
		if gauge < 100 then
			return 0, gauge
		end
		return 300, 0
	end
	local charge = if kind == "sync" then 15 elseif kind == "relay" then 10 else 5
	return 100, math.min(100, gauge + charge)
end

-- Separate judging from the quantized audio response.
function Chart.run(
	mode: string,
	rules: any,
	song: string?,
	onMiss: ((Note) -> ())?,
	route: string?,
	seed: number?,
	legacyPattern: boolean?
)
	local clock = transport(song, route, seed)
	local revision = if legacyPattern then nil else Chart.revision(song)
	local notes = expand(mode, clock, revision)
	local holds: { [number]: Note } = {}
	local groups: { [number]: { Note } } = {}
	for _, n in notes do
		if n.link then
			local id = math.floor(n.slot / 8)
			groups[id] = groups[id] or {}
			table.insert(groups[id], n)
		end
	end
	-- Credit the authored bar, including early hits and holds paid on release.
	local bars: { { earned: number, possible: number } } = {}
	local maximum, gauge = 0, 0
	for bar = 1, clock.beats / 4 do
		local group = groups[bar - 1]
		local extra = 0
		if group then
			extra, gauge = bonus(group[1].link :: string, gauge)
		end
		bars[bar] = { earned = 0, possible = extra }
		maximum += extra
	end
	for _, n in notes do
		bars[math.floor(n.slot / 8) + 1].possible += 100
		maximum += 100
	end
	local awards: { [number]: string } = {}
	local stats = { points = 0, gauge = 0, links = 0, burst = 0, layers = 0 }
	local function credit(slot: number, value: number)
		bars[math.floor(slot / 8) + 1].earned += value
		stats.points += value
	end
	local function miss(note: Note)
		note.result = "MISS"
		note.points = 0
		if onMiss then
			onMiss(note)
		end
	end
	local function finishHold(side: number, ok: boolean)
		local h = holds[side]
		if h then
			if ok then
				credit(h.slot, h.points or 0)
			else
				miss(h)
			end
			holds[side] = nil
		end
	end
	-- Check every interval spent in this direction, even if a replay frame spans a switch.
	local function direction(side: number, dir: string, now: number, since: number?)
		local h = holds[side]
		if not h or not h.finish or h.key == "d" then
			return
		end
		local required = h.key:upper()
		local start = h.stamp or clock.slot(h.slot)
		if since and since >= now then
			return
		end
		local from = since or now
		local function broken(stop: number)
			return dir ~= required and stop > from + 1e-9 and now > start + 1e-9 and stop > start
		end
		for _, n in notes do
			if n.side ~= side or n.slot <= h.slot or n.slot >= h.finish then
				continue
			end
			if n.key == "<" or n.key == ">" then
				if broken(clock.slot(n.slot) - 0.1) then
					finishHold(side, false)
					return
				end
				required = if n.key == "<" then "L" else "R"
				start = clock.slot(n.slot) + 0.1
			end
		end
		if broken(clock.slot(h.finish) - 0.1) then
			finishHold(side, false)
		end
	end
	local function advance(now: number, onlySide: number?)
		for _, n in notes do
			if (not onlySide or n.side == onlySide) and not n.result and now > clock.slot(n.slot) + 0.100000001 then
				miss(n)
				if n.key == "u" then
					finishHold(n.side, false)
				end
			end
		end
	end
	local function checkGroup(id: number): string?
		local group = groups[id]
		if not group then
			return nil
		end
		for _, n in group do
			if not n.result or n.result == "MISS" or holds[n.side] == n then
				return nil
			end
		end
		local kind = group[1].link :: string
		if kind == "sync" and not rules.sync(group[1].stamp, group[2].stamp, clock.slot(group[1].slot)) then
			return nil
		end
		groups[id] = nil
		local points, gaugeAfter = bonus(kind, stats.gauge)
		if points == 0 then
			return nil
		end
		stats.gauge = gaugeAfter
		if kind == "burst" then
			stats.burst += 1
		else
			stats.links += 1
		end
		credit(group[1].slot, points)
		awards[id] = kind
		return kind
	end
	local function input(side: number, action: string, dir: string, now: number): (Note?, string?)
		advance(now, side)
		local best: Note? = nil
		local distance = 0.100000001
		for _, n in notes do
			local gap = math.abs(now - clock.slot(n.slot))
			if n.side ~= side or n.result or gap > distance then
				continue
			end
			local k = n.key
			local turn = (k == "<" and dir == "L") or (k == ">" and dir == "R")
			local matches = if action == "up" or action == "lift"
				then k == "u"
				elseif action == "steer" then k:upper() == dir or turn
				elseif action == "button" then k == "x"
				elseif action == "turn" then turn
				else k == "x" or k == "d" or k:upper() == dir
			if matches and (not best or gap < distance) then
				best = n
				distance = gap
			end
		end
		if action == "up" or action == "lift" then
			local h = holds[side]
			local valid = h ~= nil and best ~= nil and h.finish == best.slot
			-- The pad can pass through neutral during a switch. The direction
			-- interval check above still breaks an early lift outside that window.
			if action == "lift" and not valid then
				return nil, nil
			end
			finishHold(side, valid)
			if not valid then
				return nil, nil
			end
		end
		if not best then
			return nil, nil
		end
		local result, points, delta = rules.judge(now, clock.slot(best.slot))
		best.result = result
		best.points = points
		best.delta = delta
		best.stamp = now
		if best.finish then
			holds[side] = best
		else
			credit(best.slot, points)
		end
		return best, checkGroup(math.floor(best.slot / 8))
	end
	return {
		supported = function(side: number)
			return holds[side] ~= nil
		end,
		mode = mode,
		revision = revision,
		clock = clock,
		notes = notes,
		stats = stats,
		awards = awards,
		bars = bars,
		maximum = maximum,
		direction = direction,
		input = input,
		advance = advance,
	}
end
return Chart
