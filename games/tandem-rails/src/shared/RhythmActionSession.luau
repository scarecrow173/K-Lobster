--!strict
-- Both seats can change the same trajectory. Buffer only until the slower
-- calibrated pad has crossed an instant, then consume edges in journal order.
local Input = require("./RhythmInput")
local Transport = require("./RhythmTransport")
local R = require("./Rhythm")
local Map = require("./RhythmActionCourse")
local Round = require("./RhythmActionRound")
local Motor = require("./RhythmActionMotor")
local Arrangement = require("./RhythmArrangement")
type Edge = { side: number, control: string, down: boolean, at: number }

local function new(Bus: any, Journal: any, trial: Input.Trial, emit: Round.Event?)
	local default = Map.songs[trial.variant]
	assert(default and (not trial.song or trial.song == default or trial.song == "common"), "wrong action ride song")
	assert(not trial.legacyChord and not trial.legacyPattern, "original charts cannot control an action ride")
	local clock = Transport(trial.song or default, trial.route, trial.seed)
	local round = Round(trial.variant, clock, emit)
	local arrangement = Arrangement(clock, round.bars, trial.mix or "adaptive")
	local pending: { Edge } = {}
	local checked = { -math.huge, -math.huge }
	local committed = -math.huge
	local input = Input.new(Bus, Journal, trial, clock.duration, function(side, control, down, at)
		local i = #pending + 1
		while i > 1 and pending[i - 1].at > at do
			i -= 1
		end
		table.insert(pending, i, { side = side, control = control, down = down, at = at })
	end)
	local function send(side: number, key: string, down: boolean, now: number): boolean
		local at = Input.timestamp(now) - R.countIn
		if
			not Input.roles[side]
			or not (at >= -R.countIn and at <= clock.duration + 0.5)
			or at < checked[side]
			or at < committed
		then
			return false
		end
		checked[side] = at
		return input.dispatch(side, key, down, at)
	end
	local function edge(side: number, action: string, at: number)
		assert(send(side, action:sub(1, 1), action:sub(2) == "Down", at), "out-of-order ride input")
	end
	local function drain(untilTime: number)
		local count = 0
		for _, row in pending do
			if row.at > untilTime then
				break
			end
			round.control(row.side, row.control, row.down, clock.at(row.at))
			count += 1
		end
		if count == #pending then
			table.clear(pending)
		else
			for _ = 1, count do
				table.remove(pending, 1)
			end
		end
	end
	local motors = {}
	local focus: { [string]: string } = {}
	for side, role in Input.roles do
		local controller = trial.controllers[role]
		local profile = if controller == "agent" then (trial.players or {})[role] else nil
		if controller == "agent" then
			assert(profile and type(profile.reaction) == "number", "agent requires a motor profile")
		end
		if profile or controller == "cpu" or controller == "fixed-policy" then
			motors[side] = Motor(round.split, side, if profile then profile.reaction else nil)
		end
		focus[role] = if profile then "Steady" else "Link"
	end
	local function step(now: number, offsets: { number }?)
		local delay = 0
		if offsets then
			for side, role in Input.roles do
				if trial.controllers[role] == "human" then
					delay = math.max(delay, offsets[side] / 1000)
				end
			end
		end
		local through = math.max(committed, Input.timestamp(now - delay) - R.countIn)
		input.replay(through, edge)
		drain(through)
		local beat = clock.at(through)
		round.advance(beat)
		committed = through
		if through >= -R.countIn and through <= clock.duration then
			local scene = nil
			for side, role in Input.roles do
				local motor = motors[side]
				if motor then
					scene = scene or round.view(beat)
					for _, action in motor(scene, through, beat, focus[role]) do
						edge(side, action, through)
					end
				end
			end
			drain(through)
		end
		arrangement.advance(through, nil)
		round.stats.layers = arrangement.events[#arrangement.events].layers
	end
	local function view(now: number)
		local t = if committed == -math.huge then now else committed
		local beat = clock.at(t)
		local section = clock.section(t)
		local scene = round.view(beat)
		return {
			mode = trial.variant,
			song = clock.song,
			playing = section.song,
			beat = beat,
			bpm = 60 / section.period,
			elapsed = math.round(t * 1000) / 1000,
			obstacles = scene.obstacles,
			cars = scene.cars,
			score = round.stats.points,
			cheese = round.stats.cheese,
			bumps = round.stats.collisions,
			links = round.stats.links,
			layers = round.stats.layers,
		}
	end
	local function result()
		step(clock.duration + 1)
		return Input.finish(round.result(), clock, arrangement, input.snapshot())
	end
	return {
		round = round,
		step = step,
		send = send,
		view = view,
		result = result,
		focus = focus,
		arrangement = arrangement,
	}
end
return new
