--!strict
local R = require("../src/shared/Rhythm")
local Session = require("../src/shared/RhythmSession")
local Feedback = require("../src/shared/G2Feedback")
local Rail = require("../src/shared/G2RailFrame")
local Bus = require("../../../packages/action-bus/src")
local Journal = require("../../../packages/action-bus/src/InputJournal")

local function rig(partnerPulse: boolean?)
	local state: Feedback.State
	local session = Session(
		Bus,
		Journal,
		{ variant = "G-2", controllers = { Front = "human", Rear = "human" } },
		function(side, _, note)
			state.hit(side, note)
		end,
		function(side, key, down)
			state.control(side, key, down)
		end
	)
	state = Feedback(session.round, Rail(session.round.notes).markers, partnerPulse ~= false)
	local function step(t: number)
		session.step(t)
		state.step(t)
	end
	local function edge(side: number, key: string, t: number)
		assert(session.send(side, key:sub(1, 1), key:sub(2) == "Down", t), "input not accepted: " .. key)
	end
	return state, session, step, edge
end

return function(test: (string, () -> ()) -> ())
	test("G-2 unscored presses have contact, and a timeout marks only the missed seat", function()
		local f, session, step, edge = rig()
		edge(1, "RDown", -0.25)
		edge(1, "ADown", -0.24)
		step(-0.24)
		assert(f.hands[1].pressedAt == -0.24 and f.hands[1].contact == 1 and f.hands[1].grade == "", "unmatched press")
		step(0.11)
		assert(f.hands[1].event == "miss" and f.hands[1].lane == -1 and f.hands[2].grade == "", "timeout is not a hit")
		assert(session.round.stats.points == 0 and f.team.count == 0, "no points from contact")
	end)
	test("G-2 holds echo the other seat, break immediately and keep the partner's hit", function()
		local f, session, step, edge = rig()
		local t = R.time(9, 0)
		edge(1, "RDown", t - 0.01)
		edge(1, "ADown", t)
		step(t)
		edge(2, "ADown", t + 0.2)
		step(t + 0.2)
		local front, rear = f.hands[1], f.hands[2]
		assert(
			front.hold and front.lane == 1 and front.echoedAt == t + 0.2 and front.event == "hold",
			"holding through partner tap"
		)
		edge(1, "RUp", t + 0.21)
		step(t + 0.22)
		assert(front.hold == nil and front.event == "broken" and front.grade == "MISS", "lost direction")
		assert(rear.grade == "PERFECT" and session.round.stats.points == 100 and f.team.count == 0, "independent hit")
	end)
	test("G-2 individual hold lights keep their grades and rewards without the partner pulse", function()
		local f, session, step, edge = rig(false)
		local t = R.time(9, 0)
		edge(1, "RDown", t)
		edge(1, "ADown", t)
		step(t)
		for _, slot in { 1, 2, 4, 6 } do
			local at = t + slot / 5
			edge(2, "ADown", at)
			step(at)
			assert(f.hands[2].grade == "PERFECT" and f.hands[1].hold, "individual feedback")
			assert(f.hands[1].echoedAt == -math.huge, "partner pulse leaked into the holding ear")
			edge(2, "AUp", at + 0.01)
		end
		edge(1, "AUp", t + 1.2)
		step(t + 1.21)
		assert(f.team.kind == "overlap" and session.round.stats.points == 700, "same score and award")
	end)
	test("G-2 switches do not retrigger a held button and overlap waits for both releases", function()
		local f, session, step, edge = rig()
		local t = R.time(10, 0)
		edge(1, "LDown", t)
		edge(1, "ADown", t)
		edge(2, "ADown", t)
		step(t)
		edge(1, "LUp", t + 0.4)
		edge(1, "RDown", t + 0.4)
		step(t + 0.4)
		local a, b = f.hands[1], f.hands[2]
		assert(a.event == "switch" and a.lane == 1 and a.pressedAt == t and a.hold, "switch on the original press")
		assert(b.echoedAt == t + 0.4 and b.hold and b.event == "hold", "cyan center stays held")
		edge(1, "RUp", t + 0.8)
		edge(1, "LDown", t + 0.8)
		step(t + 0.8)
		edge(1, "AUp", t + 1.2)
		step(t + 1.2)
		assert(a.event == "release" and not a.hold and b.hold and f.team.count == 0, "one hold outstanding")
		edge(2, "AUp", t + 1.2)
		step(t + 1.2)
		assert(session.round.awards[9] == "overlap" and f.team.kind == "overlap" and f.team.count == 1, "one overlap")
		local at = f.team.at
		step(t + 1.3)
		assert(f.team.at == at and f.team.count == 1 and not b.hold, "no duplicate")
	end)
	test("G-2 relay follows the successful hand in both directions without a sync award", function()
		local f, _, step, edge = rig()
		local t = R.time(21, 0)
		edge(1, "RDown", t)
		edge(1, "ADown", t)
		step(t)
		assert(f.relay.at == t and f.relay.from == 1 and f.team.count == 0, "pass to strike")
		local u = R.time(22, 0)
		edge(2, "ADown", u)
		step(u)
		assert(f.relay.at == u and f.relay.from == 2 and f.team.count == 0, "pass to steer")
	end)
	test("G-2 at bar 33 keeps personal grades separate from pair timing at 30, 40 and 50 ms", function()
		for _, spread in { 0.03, 0.04, 0.05 } do
			local f, session, step, edge = rig()
			local t = R.time(33, 6)
			edge(1, "RDown", t - 0.4)
			edge(1, "ADown", t - 0.4)
			step(t - 0.4)
			edge(1, "RUp", t - spread / 2)
			edge(1, "LDown", t - spread / 2)
			step(t - spread / 2)
			assert(f.team.count == 0, "cannot predict the partner's hit")
			edge(2, "ADown", t + spread / 2)
			step(t + spread / 2)
			assert(f.hands[1].grade == "PERFECT" and f.hands[2].grade == "PERFECT", "personal results")
			local count = if spread <= 0.04 then 1 else 0
			assert(f.team.count == count and session.round.stats.links == count, "only a confirmed pair")
			assert(if count == 0 then f.team.failure == "spread" else f.team.kind == "sync", "separate spread feedback")
			edge(1, "AUp", t + 0.2)
			step(t + 0.2)
			assert(f.team.count == count and f.hands[1].event == "release", "next eighth is still playable")
		end
	end)
	test("G-2 distinguishes absent notes from a weak grade on the designated pair", function()
		for _, skip in { true, false } do
			local f, session, step, edge = rig()
			local t = R.time(33, 6)
			edge(1, "RDown", t - 0.4)
			edge(1, "ADown", t - 0.4)
			edge(1, "RUp", t)
			edge(1, "LDown", t)
			if not skip then
				edge(2, "ADown", t + 0.08)
			end
			step(t + 0.11)
			local result = session.result()
			assert(f.team.count == 0 and f.hands[1].grade == "PERFECT", "retain the steering grade")
			if skip then
				assert(f.team.failure == "missing" and result.syncMissing == result.syncGroups, "missing strike")
			else
				assert(f.team.failure == "grade" and result.syncGradeMiss == 1, "grade is too low")
			end
		end
	end)
	test("G-2 burst effects consume an actual award once, never a full meter or pair alone", function()
		for _, charge in { 95, 100 } do
			local f, session, step, edge = rig()
			local t = R.time(48, 6)
			session.round.stats.gauge = charge
			step(t - 0.1)
			assert(f.team.count == 0, "waiting for the pair")
			edge(1, "ADown", t)
			edge(2, "ADown", t)
			step(t)
			step(t + 0.1)
			if charge == 100 then
				assert(
					f.team.count == 1 and f.team.kind == "burst" and f.team.at == t and session.round.stats.gauge == 0,
					"one burst"
				)
			else
				assert(f.team.count == 0 and f.team.failure == "charge" and session.round.stats.gauge == 95, "no burst")
			end
		end
	end)
end
