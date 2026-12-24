--!strict
-- Presentation observes the accepted controls, judgments and awards. Nothing here sends input.
local Rhythm = require("./Rhythm")
local Chart = require("./RhythmChart")
local Rail = require("./RhythmRailFrame")
type Note = Chart.Note
type Marker = Rail.Marker
type Round = typeof(Chart.run("G-2", Rhythm))
local function hand()
	return {
		hold = nil :: Note?,
		nextMarker = nil :: Marker?,
		lane = 0,
		neutral = false,
		slot = -1,
		grade = "",
		event = "",
		pressed = false,
		pressedAt = -math.huge,
		direction = 0,
		contact = 0,
		changed = false,
		changedAt = -math.huge,
		echoed = false,
		echoedAt = -math.huge,
	}
end
export type Hand = typeof(hand())
local function new(round: Round, markers: { Marker }, partnerPulse: boolean)
	local independent = round.mode == "G-1"
	local hands = { hand(), hand() }
	local lanes: { { Marker } } = { {}, {} }
	local byNote: { [Note]: Marker } = {}
	local pairs: { { Note } } = {}
	-- A relay travels only between consecutive, opposite hands in this phrase.
	-- A detour can repeat a hand, or hand over on an eighth instead of the beat.
	local passes: { [Note]: number } = {}
	for i, marker in markers do
		local n = marker.note
		local following = markers[i + 1]
		if n.link == "relay" and following then
			local target = following.note
			if
				target.link == "relay"
				and target.side ~= n.side
				and math.floor(n.slot / 8) == math.floor(target.slot / 8)
			then
				passes[n] = round.clock.slot(target.slot)
			end
		end
		byNote[n] = marker
		table.insert(lanes[n.side], marker)
		if n.link == "sync" or n.link == "burst" then
			if n.side == 1 then
				table.insert(pairs, { n })
			else
				table.insert(pairs[#pairs], n)
			end
		end
	end
	local cursor = { 1, 1 }
	local nextPair = 1
	local sent: { [number]: boolean } = {}
	local team = { kind = "", at = -math.huge, count = 0, failure = "", failedAt = -math.huge }
	local relay = { from = 0, at = -math.huge, arrival = -math.huge, pending = false }

	local function control(side: number, key: string, down: boolean)
		local h = hands[side]
		if key == "A" then
			if down then
				h.pressed = true
				h.contact = if independent then lanes[side][1].lane elseif side == 1 then h.direction else 0
			end
		elseif not independent then
			local dir = if key == "L" then -1 else 1
			if down then
				h.direction = dir
				if side == 1 and not round.supported(side) then
					h.pressed, h.contact = true, dir
				end
			elseif h.direction == dir then
				h.direction = 0
			end
		end
	end

	local function change(h: Hand, marker: Marker, event: string)
		local n = marker.note
		h.grade, h.event = n.result or "", event
		h.neutral = marker.glyph == "Button"
		h.lane, h.slot, h.changed = marker.lane, n.slot, true
	end

	local function hit(side: number, n: Note)
		local h, other = hands[side], hands[3 - side]
		if n.finish then
			h.hold = n
			change(h, byNote[n], "hold")
		elseif n.key == "u" then
			h.hold = nil
			change(h, byNote[n], "release")
		elseif n.key == "<" or n.key == ">" then
			change(h, byNote[n], "switch")
		else
			change(h, byNote[n], "tap")
		end
		if h.pressed then
			h.contact = h.lane
		end
		if partnerPulse and other.hold and other.hold.slot < n.slot and round.supported(3 - side) and n.key ~= "u" then
			other.echoed = true
		end
		if passes[n] then
			relay.pending, relay.from, relay.arrival = true, side, passes[n]
		end
	end

	local function step(now: number)
		for side, h in hands do
			-- A valid head can become a miss long after it scrolled off the rail.
			if h.hold and h.hold.result == "MISS" then
				local broken = h.hold
				h.hold = nil
				change(h, byNote[broken], "broken")
			end
			local lane = lanes[side]
			while cursor[side] <= #lane do
				local marker = lane[cursor[side]]
				local n = marker.note
				if not n.result then
					break
				end
				if n.result == "MISS" and n.slot > h.slot then
					change(h, marker, "miss")
				end
				cursor[side] += 1
			end
			h.nextMarker = lane[cursor[side]]
			if h.pressed then
				h.pressedAt, h.pressed = now, false
			end
			if h.changed then
				h.changedAt, h.changed = now, false
			end
			if h.echoed then
				h.echoedAt, h.echoed = now, false
			end
		end
		if relay.pending then
			relay.at, relay.pending = now, false
		end

		-- The linked heads predict a chance. Only the round can award it.
		for id, kind in round.awards do
			if not sent[id] then
				sent[id] = true
				team.kind, team.at, team.count = kind, now, team.count + 1
			end
		end
		while nextPair <= #pairs do
			local pair = pairs[nextPair]
			local a, b = pair[1], pair[2]
			if not a.result or not b.result then
				break
			end
			nextPair += 1
			if sent[math.floor(a.slot / 8)] then
				continue
			end
			if a.link == "sync" then
				local _, reason = Rhythm.sync(a.stamp, b.stamp, round.clock.slot(a.slot))
				if reason then
					team.failure, team.failedAt = reason, now
				end
			elseif a.stamp and b.stamp then
				team.failure, team.failedAt = "charge", now
			end
		end
	end
	return { hands = hands, team = team, relay = relay, control = control, hit = hit, step = step }
end
export type State = typeof(new(Chart.run("G-2", Rhythm), {}, true))
return new
