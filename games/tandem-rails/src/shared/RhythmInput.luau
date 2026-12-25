--!strict
-- One accepted edge stream for score charts, action rides, Studio and Lune.
local R = require("./Rhythm")
local Input = {}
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
export type Trial = {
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

Input.roles = roles
Input.timestamp = timestamp

function Input.new(
	Bus: any,
	Journal: any,
	trial: Trial,
	duration: number,
	accept: (number, string, boolean, number) -> ()
)
	validateRecording(trial, duration)
	local bus =
		Bus.new({ A1 = "button", L1 = "button", R1 = "button", A2 = "button", L2 = "button", R2 = "button" }, 173)
	local journal = Journal.new()
	local cursor, at = 1, 0
	local recording = trial.recording or {}
	for side, role in roles do
		assert(sources[trial.controllers[role]], "missing or invalid rhythm controller for " .. role)
		for _, control in { "A", "L", "R" } do
			bus.subscribe(control .. side, function(value: boolean)
				journal.record(timestamp(at), role, control .. (if value then "Down" else "Up"))
				accept(side, control, value, at)
			end)
		end
	end
	local function dispatch(side: number, control: string, value: boolean, now: number)
		at = now
		return bus.dispatch(sources[trial.controllers[roles[side]]], control .. side, value)
	end
	local function replay(now: number, edge: (number, string, number) -> ())
		-- Inputs are journaled on the microsecond grid. Comparing to a raw mixer
		-- sample can postpone a rounded-up edge by an entire audio block.
		local through = timestamp(now)
		while recording[cursor] and recording[cursor].at <= through do
			local row = recording[cursor]
			edge(if row.seat == "Front" then 1 else 2, row.action, row.at - R.countIn)
			cursor += 1
		end
	end
	local function snapshot()
		assert(cursor > #recording, "recording extends past song end")
		-- Pad calibration can reorder events from different seats. Keep stable ties.
		local entries = journal.snapshot()
		table.sort(entries, function(a, b)
			return a.elapsed < b.elapsed or (a.elapsed == b.elapsed and a.sequence < b.sequence)
		end)
		return entries
	end
	return { dispatch = dispatch, replay = replay, snapshot = snapshot }
end

function Input.finish(out: any, clock: any, arrangement: any, entries: { any })
	if arrangement then
		out.route = clock.track.route
		out.courseLayout = clock.track.layout
		out.legs = clock.track.legs
		out.mix = arrangement.mode
		out.arrangement = arrangement.events
	end
	out.acceptedInputs = {}
	for _, entry in entries do
		table.insert(out.acceptedInputs, { seat = entry.role, at = entry.elapsed, action = entry.action })
	end
	return out
end
return Input
