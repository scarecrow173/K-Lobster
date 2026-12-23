--!strict
local storage = game:GetService("ReplicatedStorage")
local input = game:GetService("UserInputService")
local run = game:GetService("RunService")
local R = require(storage.Shared.Rhythm)
local Audio = require(script.Parent.RhythmAudio)
local Bus = require(storage.ActionBus)

local Session = require(storage.Shared.RhythmSession)
local Journal = require(storage.ActionBus.InputJournal)

return function(mode: string, trial: any, port: any)
	local hit
	local session = Session(Bus, Journal, trial, function(...)
		hit(...)
	end)
	local round = session.round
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
	gui.Parent = game.Players.LocalPlayer:WaitForChild("PlayerGui")
	local function label(x: number, y: number, w: number, h: number, txt: string, color: Color3)
		local v = Instance.new("TextLabel")
		v.AnchorPoint = Vector2.new(0.5, 0.5)
		v.Position = UDim2.fromScale(x, y)
		v.Size = UDim2.fromScale(w, h)
		v.BackgroundColor3 = Color3.fromRGB(12, 19, 35)
		v.BorderSizePixel = 0
		v.TextColor3 = color
		v.TextScaled = true
		v.Font = Enum.Font.Code
		v.Text = txt
		v.Parent = gui
		return v
	end
	local white = Color3.new(1, 1, 1)
	local colors = { Color3.fromRGB(72, 231, 221), Color3.fromRGB(255, 173, 84) }
	label(0.5, 0.5, 1, 1, "", white)
	local status = label(0.5, 0.09, 0.91, 0.06, mode .. " / LOADING", white)
	local feedback = {}
	for i = 1, 2 do
		feedback[i] = label(0.5, 0.16 + i * 0.29, 0.6, 0.044, "P" .. i, colors[i])
	end
	local controls = if mode == "G-2"
		then "A = HIT    L/R = A + D-pad    + HOLD    < > SWITCH    ^ RELEASE"
		else "A = HIT     |     Play your lane and answer your partner"
	label(0.5, 0.88, 0.9, 0.045, controls, white)
	label(
		0.5,
		0.94,
		0.9,
		0.034,
		string.format(
			"P1 %s   /   P2 %s      GOLD = LINK      150 BPM      Backspace = EXIT",
			trial.controllers.Front,
			trial.controllers.Rear
		),
		white
	)
	local icons = { x = "A", L = "L", R = "R", l = "L+", r = "R+", d = "A+", u = "^" }
	local views = {}
	local tails = {}
	for i, n in round.notes do
		if n.finish then
			local tail = label(0, 0.07 + n.side * 0.29, (n.finish - n.slot) * 0.092, 0.009, "", white)
			tail.BackgroundColor3 = colors[n.side]
			tail.Visible = false
			tail.ZIndex = 1
			tails[i] = tail
		end
		local v = label(0, 0.07 + n.side * 0.29, 0.046, 0.07, icons[n.key] or n.key, colors[n.side])
		v.ZIndex = 2
		v.Visible = false
		if n.link then
			v.BackgroundColor3 = Color3.fromRGB(97, 71, 21)
		end
		views[i] = v
	end
	local line = label(0.2, 0.5, 0.003, 0.47, "", white)
	line.BackgroundColor3 = white
	line.Visible = not port.readyPad
	local offsets = { workspace:GetAttribute("RhythmPad1Ms") or 0, workspace:GetAttribute("RhythmPad2Ms") or 0 }
	local display = workspace:GetAttribute("RhythmDisplayMs") or 0
	if not game:IsLoaded() then
		game.Loaded:Wait()
	end
	run.RenderStepped:Wait()
	audio = Audio.prepare(Audio.probe)
	if port.readyPad then
		local side = port.readyPad
		local pad = if side == 1 then Enum.UserInputType.Gamepad1 else Enum.UserInputType.Gamepad2
		local ready = Bus.new({ Ready = "button" }, 1)
		local confirmed = false
		ready.subscribe("Ready", function(down: boolean)
			confirmed = not down
		end)
		local prompt = label(0.5, 0.445, 0.85, 0.086, "[ A ]  準備できたらスタート", colors[side])
		local hint = label(0.5, 0.56, 0.85, 0.043, "8拍のカウント後、白い線に合わせて演奏", white)
		status.Text = mode .. "     /     150 BPM     /     56 BARS"
		local upper = feedback[1].Position
		feedback[1].Position = UDim2.fromScale(0.5, 0.26)
		for i, role in { "Front", "Rear" } do
			local who = if i == side
				then "YOU"
				elseif trial.controllers[role] == "agent" then "AI"
				else trial.controllers[role]
			feedback[i].Text = (if i == 1 then "上段    P1    " else "下段    P2    ") .. who
		end
		local function button(event: InputObject, down: boolean)
			if event.UserInputType == pad and event.KeyCode == Enum.KeyCode.ButtonA then
				ready.dispatch("human", "Ready", down)
			end
		end
		connections[1] = input.InputBegan:Connect(function(event, processed)
			if not processed then
				if event.KeyCode == Enum.KeyCode.Backspace then
					port.cancel = true
				end
				button(event, true)
			end
		end)
		connections[2] = input.InputEnded:Connect(function(event)
			button(event, false)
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
		prompt:Destroy()
		hint:Destroy()
		feedback[1].Position = upper
		line.Visible = true
		port.readyPad = nil
	end
	audio.start()
	local beat = 0
	local dropped, scheduled, deferred, maxDelay = 0, 0, 0, 0
	local function cue(key: string, at: number, grid: number?)
		local ok, reason, impact = audio.schedule(key, at, grid)
		if not ok then
			dropped += 1
			warn("rhythm", key, at, reason)
			return
		end
		scheduled += 1
		if impact > at + 1e-9 then
			deferred += 1
			maxDelay = math.max(maxDelay, impact - at)
		end
	end
	for count = -8, -1 do
		cue("beat", count * R.beat, nil)
	end
	hit = function(side, action, note, link)
		feedback[side].Text =
			string.format("P%d  %s  %+.0f ms  %s", side, note.result or "", note.delta or 0, link or "")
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
	local roles = { "Front", "Rear" }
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
	local function dispatch(event: InputObject, down: boolean)
		local pad = event.UserInputType
		local side = if pad == Enum.UserInputType.Gamepad1
			then 1
			elseif pad == Enum.UserInputType.Gamepad2 then 2
			else nil
		local key = event.KeyCode
		local control = if key == Enum.KeyCode.ButtonA
			then "A"
			elseif key == Enum.KeyCode.DPadLeft then "L"
			elseif key == Enum.KeyCode.DPadRight then "R"
			else nil
		if side and control then
			if trial.controllers[roles[side]] == "human" then
				session.send(side, control, down, audio.position() - offsets[side] / 1000)
			end
		end
	end
	local cancelled = false
	connections[1] = input.InputBegan:Connect(function(event, processed)
		if event.KeyCode == Enum.KeyCode.Backspace and not processed then
			cancelled = true
		end
		if not processed then
			dispatch(event, true)
		end
	end)
	connections[2] = input.InputEnded:Connect(function(event)
		dispatch(event, false)
	end)
	while true do
		local t = audio.position()
		if cancelled or port.cancel or t > R.duration + 1 then
			break
		end
		while beat < 224 and beat * R.beat <= t + 1.2 do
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
		local visual = t + display / 1000
		for i, n in round.notes do
			local x = R.position(n.slot, visual)
			local tail = tails[i]
			if tail and n.finish then
				local stop = R.position(n.finish, visual)
				local start = math.max(0.2, x)
				tail.Visible = start < 1 and stop > start and n.result ~= "MISS"
				if tail.Visible then
					tail.Position = UDim2.fromScale((start + stop) / 2, 0.07 + n.side * 0.29)
					tail.Size = UDim2.fromScale(stop - start, 0.009)
				end
			end
			local v = views[i]
			v.Visible = R.visible(x) and (not n.result or n.result == "MISS")
			if v.Visible then
				v.Position = UDim2.fromScale(x, 0.07 + n.side * 0.29)
				if n.result == "MISS" then
					v.TextColor3 = Color3.fromRGB(255, 70, 70)
				end
			end
		end
		status.Text = string.format(
			"%s    BAR %02d / 56    %d pts    LINK %d    ENERGY %d    DROP %d",
			mode,
			math.clamp(math.floor(t / R.bar) + 1, 0, 56),
			round.stats.points,
			round.stats.links,
			round.stats.gauge,
			dropped
		)
		run.RenderStepped:Wait()
	end
	for _, connection in connections do
		connection:Disconnect()
	end
	table.clear(connections)
	port.send, port.view, port.focus = nil, nil, nil
	if not cancelled and not port.cancel then
		port.result = session.result()
		port.result.dropped = dropped
		port.result.audioScheduled = scheduled
		port.result.audioDeferred = deferred
		port.result.audioMaxDeferralMs = math.round(maxDelay * 1000)
	else
		port.error = "cancelled"
	end
	if port.result then
		local result = port.result
		status.Text = string.format(
			"%s   %d / %d pts   LINK %d   BURST %d   DROP %d",
			mode,
			result.score,
			result.maxScore,
			result.links,
			result.burst,
			result.dropped
		)
		for i, role in roles do
			feedback[i].Text = string.format(
				"P%d   PERFECT %d   MISS %d   HIT %.1f%%",
				i,
				result[role .. "Perfect"],
				result[role .. "Miss"],
				result[role .. "Accuracy"] * 100
			)
		end
		task.wait(3)
	end
end
