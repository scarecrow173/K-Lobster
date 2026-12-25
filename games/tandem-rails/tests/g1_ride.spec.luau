--!strict
local Rhythm = require("../src/shared/Rhythm")
local Session = require("../src/shared/RhythmSession")
local Chart = require("../src/shared/RhythmChart")
local Feedback = require("../src/shared/RhythmFeedback")
local compile = require("../src/shared/RhythmRailFrame")
local Bus = require("../../../packages/action-bus/src")
local Journal = require("../../../packages/action-bus/src/InputJournal")

local function rig(song: string?, route: string?)
	local state: Feedback.State
	local session = Session(Bus, Journal, {
		variant = "G-1",
		song = song,
		route = route,
		controllers = { Front = "human", Rear = "human" },
	}, function(side, _, n)
		state.hit(side, n)
	end, function(side, key, down)
		state.control(side, key, down)
	end)
	local round = session.round
	state = Feedback(round, compile(round.mode, round.notes, round.clock).markers, false)
	local function step(t: number)
		session.step(t)
		state.step(t)
	end
	local function tap(side: number, t: number)
		assert(session.send(side, "A", true, t), "rejected tap")
		assert(session.send(side, "A", false, t), "rejected lift")
	end
	return state, session, step, tap
end

return function(test: (string, () -> ()) -> ())
	test("G-1 keeps one button shape on each track at every authored instant, including detours and seeks", function()
		local function check(song: string?, route: string?)
			local round = Chart.run("G-1", Rhythm, song, nil, route)
			local rail = compile(round.mode, round.notes, round.clock)
			assert(#rail.markers == #round.notes and #rail.bands == 0, "unexpected heads or bands")
			for i, n in round.notes do
				local first = rail.sample(round.clock.slot(n.slot)).markers
				local m = rail.markers[i]
				assert(m.note == n and m.beats == 0 and table.find(first, m), "wrong contact time")
				if n.side == 1 then
					assert(m.lane == -1 and m.glyph == "Circle", "P1 must never steer or cross")
				else
					assert(m.lane == 1 and m.glyph == "Diamond", "P2 must stay on the right")
				end
			end
			assert(rail.sample(0).markers[1] == rail.markers[1], "seek did not reset the cursors")
		end
		check()
		for _, song in { "g1", "common" } do
			check(song)
			check(song, "boss")
			check(song, "cupboard")
		end
	end)
	test("G-1 uses two independent buttons even off beat, and a missed handoff leaves the answer playable", function()
		local f, session, step, tap = rig()
		assert(session.send(1, "R", true, -0.32), "direction input")
		step(-0.3)
		assert(f.hands[1].pressedAt == -math.huge, "direction masquerades as a tap")
		tap(2, -0.24)
		tap(1, -0.23)
		step(-0.22)
		assert(
			f.hands[1].contact == -1 and f.hands[2].contact == 1 and session.round.stats.points == 0,
			"unmatched press"
		)
		local t = Rhythm.time(21, 0)
		step(t + 0.12)
		assert(f.hands[1].grade == "MISS" and f.relay.from == 0, "a miss sent a relay")
		local nextNote = assert(f.hands[2].nextMarker, "missing relay target")
		assert(nextNote.note.slot == 162 and nextNote.lane == 1, "answer was consumed")
		tap(2, Rhythm.time(21, 2))
		step(Rhythm.time(21, 2))
		assert(
			f.hands[2].grade == "PERFECT"
				and f.relay.from == 2
				and math.abs(f.relay.arrival - Rhythm.time(21, 4)) < 1e-9,
			"answer should travel to the next beat"
		)
		assert(f.team.count == 0, "a partial relay paid a bonus")
	end)
	test("G-1 relay light targets the next player's actual beat, including a repeated hit in the cupboard", function()
		local f, session, step, tap = rig("g1", "cupboard")
		local clock = session.round.clock
		local passes, repeats, short, earlyEnd = 0, 0, 0, 0
		for i, n in session.round.notes do
			if n.link ~= "relay" then
				continue
			end
			local t = clock.slot(n.slot)
			tap(n.side, t)
			step(t)
			local nextNote = session.round.notes[i + 1]
			if not nextNote or math.floor(n.slot / 8) ~= math.floor(nextNote.slot / 8) then
				if n.slot % 8 < 6 then
					earlyEnd += 1
				end
				assert(f.relay.at < t, "crossed into the next phrase")
				continue
			end
			if nextNote.side == n.side then
				repeats += 1
				assert(f.relay.at < t, "repeat sent to the wrong cart")
			else
				assert(
					f.relay.at == t and f.relay.from == n.side and f.relay.arrival == clock.slot(nextNote.slot),
					"wrong destination"
				)
				passes += 1
				if nextNote.slot - n.slot == 1 then
					short += 1
				end
			end
		end
		assert(passes > 0 and repeats > 0 and short > 0, "did not exercise the short handoff")
		assert(earlyEnd > 0, "did not exercise the rest at the end of a short relay")
	end)
	test("G-1 links the two carts only after a scored pair and keeps both individual judgments", function()
		local f, _, step, tap = rig()
		local t = Rhythm.time(33, 6)
		tap(1, t)
		step(t)
		assert(f.team.count == 0 and f.hands[1].grade == "PERFECT", "one side cannot sync")
		tap(2, t + 0.014)
		step(t + 0.014)
		step(t + 0.02)
		assert(f.hands[2].grade == "PERFECT" and f.team.kind == "sync" and f.team.count == 1, "sync once")
	end)
end
