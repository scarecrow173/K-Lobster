--!strict
-- Both hosts run the same input pipeline. Time zero is the first playable beat.
local R = require("./Rhythm")
local Chart = require("./RhythmChart")
local Motor = require("./RhythmMotor")
local Arrangement = require("./RhythmArrangement")
local summarize = require("./RhythmMetrics")
local roles = { "Front", "Rear" }
local sources: { [string]: string } = {
	human = "human",
	recorded = "replay",
	agent = "agent",
	external = "agent",
	cpu = "auto",
	["fixed-policy"] = "auto",
}
type Row = { seat: string, at: number, action: string }
type Trial = {
	variant: string,
	song: string?,
	mix: string?,
	route: string?,
	seed: number?,
	legacyChord: boolean?,
	legacyPattern: boolean?,
	controllers: { [string]: string },
	recording: { Row }?,
	players: { [string]: any }?,
	offset: number?,
}
type Hit = (number, string, Chart.Note, string?) -> ()
type Control = (number, string, boolean) -> ()

local function validateRecording(trial: Trial, duration: number)
	local previous = 0
	local states: { [string]: boolean } = {}
	for _, row in trial.recording or {} do
		assert(
			(row.seat == "Front" or row.seat == "Rear") and trial.controllers[row.seat] == "recorded",
			"recorded input assigned to wrong seat"
		)
		assert(row.at >= previous and row.at <= R.countIn + duration + 0.5, "invalid rhythm input timestamp")
		previous = row.at
		local control, edge = row.action:match("^([ALR])(%a+)$")
		assert(control and (edge == "Down" or edge == "Up"), "invalid recorded rhythm input")
		local name = row.seat .. control
		local down = edge == "Down"
		assert((states[name] == true) ~= down, "duplicate or unmatched rhythm input edge")
		states[name] = down
	end
end

-- Use the same microsecond grid when judging and journaling. A JSON round trip
-- must not drift by a floating-point unit, even at a judgment boundary.
local function timestamp(now: number): number
	return math.round((now + R.countIn) * 1000000) / 1000000
end

local function new(
	Bus: any,
	Journal: any,
	trial: Trial,
	onHit: Hit?,
	onControl: Control?,
	onMiss: ((Chart.Note) -> ())?
)
	if trial.legacyPattern then
		assert(
			trial.song == "g1" and (trial.controllers.Front == "recorded" or trial.controllers.Rear == "recorded"),
			"the old Spool pattern is for recorded G-1 inputs only"
		)
	end
	local round = Chart.run(trial.variant, R, trial.song, onMiss, trial.route, trial.seed, trial.legacyPattern)
	local clock = round.clock
	assert(clock.track or not trial.mix, "a rhythm mix requires a song")
	local arrangement = if clock.track then Arrangement(clock, round.bars, trial.mix or "adaptive") else nil
	if arrangement then
		round.stats.layers = arrangement.events[1].layers
	end
	local steer = trial.variant == "G-2" and not trial.legacyChord
	if trial.legacyChord then
		assert(trial.variant == "G-2" and trial.controllers.Front == "recorded", "chords are for old recordings only")
	end
	validateRecording(trial, clock.duration)
	local bus =
		Bus.new({ A1 = "button", L1 = "button", R1 = "button", A2 = "button", L2 = "button", R2 = "button" }, 173)
	local journal = Journal.new()
	local dirs = { "", "" }
	local held = { false, false }
	local pending = { -math.huge, -math.huge }
	local checked = { -math.huge, -math.huge }
	local at = 0
	local function advance(side: number, now: number)
		round.direction(side, dirs[side], now, checked[side])
		round.advance(now, side)
		checked[side] = now
	end
	local function strike(side: number, action: string)
		local note, link = round.input(side, action, dirs[side], at)
		if not note then
			return false
		end
		if onHit then
			local event = if note.key == "u" then "up" elseif note.key == "<" or note.key == ">" then "turn" else "down"
			onHit(side, event, note, link)
		end
		return true
	end
	for side, role in roles do
		assert(sources[trial.controllers[role]], "missing or invalid rhythm controller for " .. role)
		for _, control in { "A", "L", "R" } do
			bus.subscribe(control .. side, function(value: boolean)
				journal.record(timestamp(at), role, control .. (if value then "Down" else "Up"))
				if onControl then
					onControl(side, control, value)
				end
				if steer and side == 1 then
					if control == "A" then
						if value then
							strike(side, "button")
						end
					elseif value then
						dirs[side] = control
						strike(side, "steer")
					elseif dirs[side] == control then
						dirs[side] = ""
						strike(side, "lift")
					end
					return
				end
				-- Button lanes and pre-D-pad G-2 recordings use button edges.
				local action = "turn"
				if control == "A" then
					held[side] = value
					action = if value then "down" else "up"
				elseif not value then
					if dirs[side] == control then
						dirs[side] = ""
					end
					return
				else
					dirs[side] = control
					if not held[side] then
						return
					end
				end
				if action == "turn" and at - pending[side] <= 0.040000001 then
					pending[side] = -math.huge
					if strike(side, "down") then
						return
					end
				end
				local hit = strike(side, action)
				pending[side] = if not hit and action == "down" then at else -math.huge
			end)
		end
	end
	local function send(side: number, control: string, value: boolean, now: number)
		now = timestamp(now) - R.countIn
		if not roles[side] or not (now >= -R.countIn and now <= clock.duration + 0.5) or now < checked[side] then
			return false
		end
		at = now
		advance(side, now)
		return bus.dispatch(sources[trial.controllers[roles[side]]], control .. side, value)
	end

	local function view(now: number)
		local lanes: { [string]: { Motor.Symbol } } = { Front = {}, Rear = {} }
		local beat = clock.at(now)
		for i, n in round.notes do
			local x = clock.positionAtBeat(n.slot, beat)
			if x >= 1 then
				break
			end
			if R.visible(x) and not n.result then
				table.insert(
					lanes[roles[n.side]],
					{ id = i, x = math.round(x * 10000) / 10000, key = n.key, gold = n.link ~= nil }
				)
			end
		end
		return {
			mode = trial.variant,
			song = trial.song,
			playing = clock.section(now).song,
			beat = beat,
			bpm = 60 / clock.section(now).period,
			elapsed = math.round(now * 1000) / 1000,
			lanes = lanes,
			score = round.stats.points,
			links = round.stats.links,
			energy = round.stats.gauge,
			layers = if arrangement then round.stats.layers else nil,
		}
	end
	local motors = {}
	local focus: { [string]: string } = {}
	local cursor = 1
	local unresolved = 1
	local recording = trial.recording or {}
	for side, role in roles do
		local controller = trial.controllers[role]
		if controller == "agent" or controller == "cpu" or controller == "fixed-policy" then
			local profile = if controller == "agent" then (trial.players or {})[role] else nil
			assert(
				controller ~= "agent" or (profile and type(profile.reaction) == "number"),
				"agent requires a motor profile"
			)
			motors[side] = Motor(profile, side * 991 + math.round((trial.offset or 0) * 1000), clock)
		end
		focus[role] = "Steady"
	end
	local function edge(side: number, action: string, now: number)
		local control = action:sub(1, 1)
		local state = action:sub(2)
		assert(
			(control == "A" or control == "L" or control == "R") and (state == "Down" or state == "Up"),
			"invalid rhythm input"
		)
		assert(send(side, control, state == "Down", now), "input outside song or out of order")
	end
	local function step(now: number, offsets: { number }?)
		-- Inputs are journaled on the microsecond grid. Comparing to a raw mixer
		-- sample can postpone a rounded-up edge by an entire audio block.
		local through = timestamp(now)
		while recording[cursor] and recording[cursor].at <= through do
			local row = recording[cursor]
			edge(if row.seat == "Front" then 1 else 2, row.action, row.at - R.countIn)
			cursor += 1
		end
		local frame = nil
		for side, role in roles do
			local motor = motors[side]
			if motor and now <= clock.duration + 0.5 then
				frame = frame or view(now)
				for _, action in motor(frame.lanes[role], now, focus[role]) do
					edge(side, action, now)
				end
			end
			local localTime = now - (if offsets and trial.controllers[role] == "human" then offsets[side] / 1000 else 0)
			advance(side, timestamp(localTime) - R.countIn)
		end
		if arrangement then
			-- A pad offset changes the judgment window, not the downbeat.
			-- Notes are ordered, and every hold has a release in the same bar.
			while round.notes[unresolved] and round.notes[unresolved].result do
				unresolved += 1
			end
			local pendingNote = round.notes[unresolved]
			arrangement.advance(now, if pendingNote then pendingNote.slot else nil)
			round.stats.layers = arrangement.events[#arrangement.events].layers
		end
	end
	local function result()
		step(clock.duration + 1)
		assert(cursor > #recording, "recording extends past song end")
		-- Pad calibration can reorder events from different seats. Keep stable ties.
		local entries = journal.snapshot()
		table.sort(entries, function(a, b)
			return a.elapsed < b.elapsed or (a.elapsed == b.elapsed and a.sequence < b.sequence)
		end)
		local out = summarize(round, trial.variant, entries)
		out.chart = round.revision
		if arrangement then
			out.route = clock.track.route
			out.courseLayout = clock.track.layout
			out.legs = clock.track.legs
			out.mix = arrangement.mode
			out.arrangement = arrangement.events
		end
		if steer then
			out.steering = "dpad"
		end
		out.acceptedInputs = {}
		for _, entry in entries do
			table.insert(out.acceptedInputs, { seat = entry.role, at = entry.elapsed, action = entry.action })
		end
		return out
	end
	return {
		round = round,
		arrangement = arrangement,
		focus = focus,
		step = step,
		send = send,
		view = view,
		result = result,
	}
end
return new
