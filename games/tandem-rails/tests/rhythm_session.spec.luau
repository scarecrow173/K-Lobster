--!strict
local Session = require("../src/shared/RhythmSession")
local R = require("../src/shared/Rhythm")
local Bus = require("../../../packages/action-bus/src")
local Journal = require("../../../packages/action-bus/src/InputJournal")

local function play(trial: any, hz: number)
	local session = Session(Bus, Journal, trial)
	for tick = -math.ceil(hz * R.countIn), math.ceil(hz * R.duration) do
		session.step(tick / hz)
	end
	return session.result()
end
local function identical(a: any, b: any)
	for key, value in a do
		if key == "arrangement" or key == "legs" then
			assert(#value == #b[key], "different timeline length: " .. key)
			for i, event in value do
				for field, expected in event do
					assert(b[key][i][field] == expected, key .. ": " .. i .. " / " .. field)
				end
			end
		elseif key == "courseLayout" then
			for field, expected in value do
				assert(b.courseLayout[field] == expected, "changed course: " .. field)
			end
		elseif key ~= "acceptedInputs" then
			assert(value == b[key], "changed metric: " .. key)
		end
	end
	assert(#a.acceptedInputs == #b.acceptedInputs, "replay length changed")
	for i, row in a.acceptedInputs do
		local replay = b.acceptedInputs[i]
		assert(row.action == replay.action and row.seat == replay.seat and row.at == replay.at, "changed edge " .. i)
	end
end

return function(test: (string, () -> ()) -> ())
	for _, pair in { { "G-1", "g1" }, { "G-2", "g2" }, { "G-1", "common" }, { "G-2", "common" } } do
		local mode, song = pair[1], pair[2]
		test(mode .. " / " .. song .. " follows variable tempo and replays through every hold", function()
			local ref =
				play({ variant = mode, song = song, controllers = { Front = "fixed-policy", Rear = "cpu" } }, 120)
			assert(
				ref.song == song and ref.FrontMiss == 0 and ref.RearMiss == 0 and ref.scoreRate == 1,
				"perfect reference"
			)
			identical(
				ref,
				play({
					variant = mode,
					song = song,
					controllers = { Front = "recorded", Rear = "recorded" },
					recording = ref.acceptedInputs,
				}, 7)
			)
		end)
	end
	for _, mode in { "G-1", "G-2" } do
		test(mode .. " independent controllers and a coarse-frame replay agree", function()
			local a = play({ variant = mode, controllers = { Front = "fixed-policy", Rear = "cpu" } }, 120)
			assert(a.scoreRate == 1 and a.FrontMiss == 0 and a.RearMiss == 0, "visible-lane reference should complete")
			local b = play({
				variant = mode,
				controllers = { Front = "recorded", Rear = "recorded" },
				recording = a.acceptedInputs,
			}, 7)
			identical(a, b)
		end)
	end
	test("a rounded-up recorded edge reaches the same mixer tick as the live press", function()
		local live = Session(Bus, Journal, { variant = "G-1", controllers = { Front = "human", Rear = "human" } })
		-- Sub-microsecond residue at a mixer boundary. Waiting one block longer
		-- can put the next eighth inside the 50 ms lead plus 40 ms attack.
		local now = 0.09041666666667
		assert(live.send(1, "A", true, now), "live press")
		local source = live.result()
		assert(source.acceptedInputs[1].at > R.countIn + now, "test requires an upward rounding")
		local hits = 0
		local replay = Session(Bus, Journal, {
			variant = "G-1",
			controllers = { Front = "recorded", Rear = "recorded" },
			recording = source.acceptedInputs,
		}, function()
			hits += 1
		end)
		replay.step(now - 0.000001)
		assert(hits == 0, "cannot play before the recorded microsecond")
		replay.step(now)
		assert(hits == 1, "do not defer the hit to another mixer block")
		replay.step(now)
		assert(hits == 1, "repeated mixer times do not repeat hits")
		identical(source, replay.result())
	end)
	test("P1 taps directions and saves the button for standalone circles", function()
		local hits = {}
		local session = Session(
			Bus,
			Journal,
			{ variant = "G-2", controllers = { Front = "human", Rear = "human" } },
			function(_, _, note)
				table.insert(hits, note.key)
			end
		)
		local function tap(key: string, t: number)
			session.send(1, key, true, t)
			session.send(1, key, false, t + 0.03)
		end
		tap("L", 0)
		tap("A", R.time(1, 4))
		tap("L", R.time(48, 0))
		tap("A", R.time(48, 6))
		assert(table.concat(hits) == "Lx" and session.result().FrontPerfect == 2, "independent controls")
		local live = { variant = "G-2", legacyChord = true, controllers = { Front = "human", Rear = "cpu" } }
		local ok, problem = pcall(Session, Bus, Journal, live)
		assert(
			not ok and string.find(tostring(problem), "chords are for old recordings only", 1, true),
			"legacy chords must be rejected for live players"
		)
	end)
	test("directional holds tolerate neutral and overlapping switch edges within the timing window", function()
		local session = Session(Bus, Journal, { variant = "G-2", controllers = { Front = "human", Rear = "human" } })
		local t = R.time(10, 0)
		session.send(1, "L", true, t)
		session.send(1, "L", false, t + 0.32)
		session.step(t + 0.36)
		session.send(1, "R", true, t + 0.4)
		session.send(1, "L", true, t + 0.8)
		session.send(1, "R", false, t + 0.84)
		session.send(1, "L", false, t + 1.2)
		local result = session.result()
		assert(result.FrontPerfect == 4 and #result.acceptedInputs == 6, "two switches, one lift, no synthetic button")
		local replay = {
			variant = "G-2",
			controllers = { Front = "recorded", Rear = "recorded" },
			recording = result.acceptedInputs,
		}
		identical(result, play(replay, 5))
	end)
	test("old G-2 records still require the separate button strike", function()
		local t = R.countIn
		local rows = {
			{ seat = "Front", action = "LDown", at = t },
			{ seat = "Front", action = "LUp", at = t + 0.05 },
			{ seat = "Front", action = "RDown", at = t + 0.78 },
			{ seat = "Front", action = "ADown", at = t + 0.8 },
			{ seat = "Front", action = "AUp", at = t + 0.835 },
			{ seat = "Front", action = "RUp", at = t + 0.86 },
		}
		local trial = {
			variant = "G-2",
			controllers = { Front = "recorded", Rear = "recorded" },
			recording = rows,
			legacyChord = true,
		}
		assert(play(trial, 10).FrontPerfect == 1, "historical chord")
		trial.legacyChord = false
		assert(play(trial, 10).FrontPerfect == 2, "both arrows now count")
	end)
	test("rhythm calibration and short direction loss survive replay", function()
		local session = Session(Bus, Journal, { variant = "G-2", controllers = { Front = "human", Rear = "human" } })
		local t = R.time(9, 0)
		session.send(1, "R", true, t - 0.02)
		session.send(1, "A", true, t)
		session.send(1, "R", false, t + 0.2)
		session.send(1, "R", true, t + 0.203)
		session.send(2, "A", true, t + 0.19)
		session.send(2, "A", true, t + 0.195)
		session.send(1, "A", false, t + 1.2)
		local a = session.result()
		assert(#a.acceptedInputs == 6 and a.acceptedInputs[3].seat == "Rear", "calibrated ordering or repeated edge")
		assert(a.FrontMiss == a.FrontNotes and a.RearMiss == a.RearNotes - 1, "three millisecond hold break")
		identical(
			a,
			play({
				variant = "G-2",
				controllers = { Front = "recorded", Rear = "recorded" },
				recording = a.acceptedInputs,
			}, 5)
		)
	end)
	test("separate absent inputs, off-beat hits and inter-player spread", function()
		local session = Session(Bus, Journal, { variant = "G-1", controllers = { Front = "human", Rear = "human" } })
		for index, pair in { { 0, 0.02 }, { -0.025, 0.025 }, { 0.08, 0.075 } } do
			for side, offset in pair do
				local now = R.time(index + 32, 6) + offset
				session.send(side, "A", true, now)
				session.send(side, "A", false, now + 0.03)
			end
		end
		local summary = session.result()
		assert(summary.syncPairs == 3 and summary.syncSuccess == 1, "only the first pair qualifies")
		assert(
			summary.syncSpreadMiss == 1 and summary.syncGradeMiss == 1 and summary.syncMissing == summary.syncGroups - 3,
			"reason counts"
		)
		assert(summary.FrontPerfect == 2 and summary.FrontGood == 1 and summary.FrontGreat == 0, "grade distribution")
		assert(
			summary.FrontEdgesPerSecond == 0.07 and summary.FrontLongestGapMs == 52400,
			"edge spacing includes initial rest"
		)
	end)
	test("rhythm public frames expose only current lane symbols", function()
		local session = Session(Bus, Journal, { variant = "G-2", controllers = { Front = "human", Rear = "cpu" } })
		assert(#session.view(-2).lanes.Front == 0, "future symbol disclosed")
		local v = session.view(0)
		assert(#v.lanes.Front == 3 and #v.lanes.Rear == 2, "visible bounds")
		for _, n in v.lanes.Front do
			for key in n do
				assert(key == "id" or key == "key" or key == "x" or key == "gold", "hidden detail: " .. key)
			end
			assert(R.visible(n.x), "offscreen note")
		end
		v.lanes.Front[1].key = "x"
		assert(session.view(0).lanes.Front[1].key == "L", "observation aliases chart")
	end)
	test("reject impossible input recordings", function()
		for _, row in
			{
				{ at = 1, seat = "Front", action = "AUp" },
				{ at = 0, seat = "Rear", action = "ADown" },
				{ at = 1, seat = "Front", action = "Strafe" },
				{ at = 100, seat = "Front", action = "RDown" },
			}
		do
			local ok = pcall(
				Session,
				Bus,
				Journal,
				{ variant = "G-2", controllers = { Front = "recorded", Rear = "cpu" }, recording = { row } }
			)
			assert(not ok, "bad input accepted")
		end
	end)
end
