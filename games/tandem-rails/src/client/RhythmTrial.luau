--!strict
local players = game:GetService("Players")
local storage = game:GetService("ReplicatedStorage")
local input = game:GetService("UserInputService")
local guiService = game:GetService("GuiService")
local run = game:GetService("RunService")
local padControl = require(script.Parent.RhythmPad)
local Effects = require(storage.Shared.RhythmEffects)
local R = require(storage.Shared.Rhythm)
local frameTimes = require(storage.Shared.RhythmFrameTimes)
local Audio = require(script.Parent.RhythmAudio)
local Bus = require(storage.ActionBus)

local Session = require(storage.Shared.RhythmSession)
local ActionSession = require(storage.Shared.RhythmActionSession)
local ActionMap = require(storage.Shared.RhythmActionCourse)
local Journal = require(storage.ActionBus.InputJournal)

local FlatView = require(script.Parent.RhythmFlatView)

return function(trial: any, port: any, course: Folder, camera: Camera, dispatchAction: (string) -> ())
	local effects
	local hit
	local view
	local actionSong = ActionMap.songs[trial.variant]
	local session
	if actionSong then
		session = ActionSession(Bus, Journal, trial, function(side, kind, beat, link)
			if effects then
				effects.action(side, kind, beat, link)
			end
		end)
	else
		session = Session(Bus, Journal, trial, function(...)
			hit(...)
		end, function(side, control, down)
			if view.control then
				view.control(side, control, down)
			end
		end, function(note)
			if view.miss then
				view.miss(note.side)
			end
			if effects then
				effects.miss(note)
			end
		end)
	end
	local round = session.round
	local clock = round.clock
	local gui = Instance.new("ScreenGui")
	local connections: { RBXScriptConnection } = {}
	local audio
	port.close = function()
		for _, connection in connections do
			connection:Disconnect()
		end
		if audio then
			audio.stop()
		end
		gui:Destroy()
		port.close, port.view, port.send, port.focus = nil, nil, nil, nil
	end
	gui.DisplayOrder = 100
	gui.Name = "RhythmTrial"
	gui.Parent = players.LocalPlayer:WaitForChild("PlayerGui")
	local strike = if input:GetStringForKeyCode(Enum.KeyCode.ButtonA) == "ButtonCross" then "×" else "A"
	if port.presentation == "3d" then
		local Ride = if actionSong
			then require(script.Parent.RhythmRide.ActionRide)
			else require(script.Parent.RhythmRide)
		view = Ride(gui, trial.controllers, round, strike, port, course, camera, dispatchAction)
	else
		view = FlatView(gui, trial.variant, trial.controllers, round, strike, port.readyPad ~= nil)
	end
	local pads = { workspace:GetAttribute("RhythmPad1Ms") or 0, workspace:GetAttribute("RhythmPad2Ms") or 0 }
	local offsets = if port.firstSide == 2 then { pads[2], pads[1] } else pads
	local display = workspace:GetAttribute("RhythmDisplayMs") or 0
	local samples = frameTimes(clock)
	repeat
		run.RenderStepped:Wait()
	until game:IsLoaded() or port.cancel
	if port.cancel then
		port.error = "cancelled"
		return
	end
	local bank = if clock.track
		then Effects.bank(clock.track, if actionSong then (if round.split then "G-1" else "G-2") else trial.variant)
		else Audio.probe
	if clock.track then
		bank.beat = Audio.probe.beat
	end
	audio = Audio.prepare(bank, clock.track, session.arrangement)
	if port.presentation == "3d" then
		view.loaded()
	end
	if port.cancel then
		port.error = "cancelled"
		return
	end
	local roles = { "Front", "Rear" }
	local function bindPad(dispatch: (number, string, boolean) -> ())
		local function route(event: InputObject, down: boolean, processed: boolean)
			-- Always deliver releases so opening the menu cannot leave a button held.
			local uiActive = down
				and (guiService.MenuIsOpen or input:GetFocusedTextBox() ~= nil or guiService.SelectedObject ~= nil)
			local side, control =
				padControl(event.UserInputType.Name, event.KeyCode.Name, down and processed, uiActive, port.firstSide)
			if side and control and trial.controllers[roles[side]] == "human" then
				dispatch(side, control, down)
			end
		end
		connections[1] = input.InputBegan:Connect(function(event, processed)
			route(event, true, processed)
		end)
		connections[2] = input.InputEnded:Connect(function(event)
			route(event, false, false)
		end)
	end
	if port.readyPad then
		local side = port.readyPad
		local ready = Bus.new({ Ready = "button" }, 1)
		local confirmed = false
		ready.subscribe("Ready", function(down: boolean)
			confirmed = not down
		end)
		local dismiss = view.ready(side)
		bindPad(function(player, control, down)
			if player == side and control == "A" then
				ready.dispatch("human", "Ready", down)
			end
		end)
		while not confirmed and not port.cancel do
			run.RenderStepped:Wait()
		end
		if port.cancel then
			port.error = "cancelled"
			return
		end
		for _, connection in connections do
			connection:Disconnect()
		end
		table.clear(connections)
		dismiss()
		port.readyPad = nil
	end
	audio.start()
	local beat = 0
	local dropped, scheduled, maxDelay = 0, 0, 0
	local deferrals = {}
	local function cue(key: string, at: number, grid: number?, requested: number?, voice: Effects.Voice?)
		local ok, reason, impact, observed = audio.schedule(key, at, grid, voice)
		if not ok then
			dropped += 1
			warn("rhythm", key, at, reason)
			return
		end
		scheduled += 1
		local intended = requested or at
		if impact > intended + 1e-9 then
			table.insert(deferrals, {
				clip = key,
				observedMs = math.round(observed * 1000),
				requestedMs = math.round(intended * 1000),
				impactMs = math.round(impact * 1000),
			})
			maxDelay = math.max(maxDelay, impact - intended)
		end
	end
	for count = -8, -1 do
		cue("beat", clock.time(count), nil)
	end
	if clock.track then
		effects = Effects.new(clock, audio, cue, view.course)
	end
	hit = function(side, action, note, link)
		view.hit(side, note, link)
		if effects then
			effects.hit(side, action, note, link)
			return
		end
		local eighth = R.beat / 2
		local at = (note.slot + 1) * eighth
		cue(if side == 1 then "left" else "right", at, eighth)
		if note.link == "relay" and note.slot % 8 > 0 then
			for _, previous in round.notes do
				if previous.slot == note.slot - 2 and previous.points and previous.points > 0 then
					cue("echo", at, eighth)
				end
			end
		end
		if round.supported(3 - side) and action ~= "up" then
			cue("echo", at, eighth)
		end
		if link then
			cue("echo", math.ceil((note.slot + 2) / 2) * R.beat, R.beat)
		end
	end
	port.view = function()
		return session.view(audio.position())
	end
	port.focus = session.focus
	port.send = function(side, control, value)
		local role = roles[side]
		if trial.controllers[role] ~= "external" then
			return false
		end
		return session.send(side, control, value, audio.position())
	end
	bindPad(function(side, control, down)
		session.send(side, control, down, audio.position() - offsets[side] / 1000)
	end)
	while true do
		local t = audio.position()
		if port.cancel or t > clock.duration + 1 then
			break
		end
		audio.measure(t)
		while not clock.track and beat < clock.beats and beat * R.beat <= t + 1.2 do
			cue("beat", beat * R.beat, nil)
			-- Backing pattern is independent of the success layer.
			if beat % 4 == 1 or beat % 4 == 3 then
				cue("backbeat", beat * R.beat, nil)
			end
			if beat % 4 == 0 then
				cue("downbeat", beat * R.beat, nil)
			end
			beat += 1
		end
		session.step(t, offsets)
		if effects then
			audio.arrange(t)
			effects.step(t)
		end
		view.draw(t, t + display / 1000, dropped + (if effects then effects.stats.busy else 0))
		local dt = run.RenderStepped:Wait()
		samples.record(t, dt, round.stats.burst)
	end
	for _, connection in connections do
		connection:Disconnect()
	end
	table.clear(connections)
	port.send, port.view, port.focus = nil, nil, nil
	if not port.cancel then
		port.result = session.result()
		port.result.presentation = port.presentation
		port.result.display = {
			frameTimes = samples.summary(),
			viewport = { width = camera.ViewportSize.X, height = camera.ViewportSize.Y },
			reducedMotion = guiService.ReducedMotionEnabled,
			displayMs = display,
			pad1Ms = pads[1],
			pad2Ms = pads[2],
			pad1Side = port.firstSide,
		}
		if effects then
			port.result.stems = audio.report()
			port.result.effects = effects.stats
			dropped += effects.stats.busy
		end
		port.result.dropped = dropped
		port.result.audioScheduled = scheduled
		port.result.audioDeferred = #deferrals
		port.result.audioDeferrals = if #deferrals > 0 then deferrals else nil
		port.result.audioMaxDeferralMs = math.round(maxDelay * 1000)
	else
		port.error = "cancelled"
	end
	if port.result then
		view.finish(port.result)
		local untilTime = os.clock() + (if not port.id and port.presentation == "3d" then 9 else 3)
		repeat
			run.RenderStepped:Wait()
		until port.cancel or os.clock() >= untilTime
	end
end
