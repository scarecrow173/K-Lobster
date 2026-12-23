--!strict
local storage = game:GetService("ReplicatedStorage")
local input = game:GetService("UserInputService")
local run = game:GetService("RunService")
local R = require(storage.Shared.Rhythm)
local Chart = require(storage.Shared.RhythmChart)
local Audio = require(script.Parent.RhythmAudio)
local Bus = require(storage.ActionBus)

return function(mode: string)
	local round = Chart.run(mode, R)
	local gui = Instance.new("ScreenGui")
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
	label(0.5, 0.88, 0.9, 0.045, "Gamepad 1 / 2    A: HIT    D-pad: L/R    +: HOLD    < >: SWITCH    ^: RELEASE", white)
	label(0.5, 0.94, 0.9, 0.04, "Gold = LINK    |    Follow the line    |    150 BPM", white)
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
	label(0.2, 0.5, 0.003, 0.47, "", white).BackgroundColor3 = white
	local offsets = { workspace:GetAttribute("RhythmPad1Ms") or 0, workspace:GetAttribute("RhythmPad2Ms") or 0 }
	local display = workspace:GetAttribute("RhythmDisplayMs") or 0
	if not game:IsLoaded() then
		game.Loaded:Wait()
	end
	run.RenderStepped:Wait()
	local loaded, prepared = pcall(Audio.prepare, Audio.probe)
	if not loaded then
		gui:Destroy()
		error(tostring(prepared))
	end
	local audio = prepared
	local beat = 0
	local dropped = 0
	local function cue(key: string, at: number, grid: number?)
		local ok, reason = audio.schedule(key, at, grid)
		if not ok then
			dropped += 1
			warn("rhythm", key, at, reason)
		end
	end
	for count = -8, -1 do
		cue("beat", count * R.beat, nil)
	end
	local bus =
		Bus.new({ A1 = "button", L1 = "button", R1 = "button", A2 = "button", L2 = "button", R2 = "button" }, 173)
	local dirs = { "", "" }
	local held = { false, false }
	local pending = { -math.huge, -math.huge }
	local function strike(side: number, action: string, now: number)
		local note, link = round.input(side, action, dirs[side], now)
		if not note then
			return false
		end
		feedback[side].Text =
			string.format("P%d  %s  %+.0f ms  %s", side, note.result or "", note.delta or 0, link or "")
		local at = (note.slot + 1) / 5
		cue(if side == 1 then "left" else "right", at, 0.2)
		if note.link == "relay" and note.slot % 8 > 0 then
			for _, previous in round.notes do
				if previous.slot == note.slot - 2 and previous.points and previous.points > 0 then
					cue("echo", at, 0.2)
				end
			end
		end
		if round.supported(3 - side) and action ~= "up" then
			cue("echo", at, 0.2)
		end
		if link then
			cue("echo", math.ceil((note.slot + 2) / 2) * R.beat, R.beat)
		end
		return true
	end
	for side = 1, 2 do
		for _, control in { "A", "L", "R" } do
			bus.subscribe(control .. side, function(value)
				local now = audio.position() - offsets[side] / 1000
				local action = "turn"
				if control == "A" then
					held[side] = value == true
					action = if value then "down" else "up"
				else
					if not value then
						if dirs[side] == control then
							dirs[side] = ""
						end
						return
					end
					dirs[side] = control
					if not held[side] then
						return
					end
				end
				if action == "turn" and now - pending[side] <= 0.04 then
					pending[side] = -math.huge
					if strike(side, "down", now) then
						return
					end
				end
				local hit = strike(side, action, now)
				pending[side] = if not hit and action == "down" then now else -math.huge
			end)
		end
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
			bus.dispatch("human", control .. side, down)
		end
	end
	local cancelled = false
	local begin = input.InputBegan:Connect(function(event, processed)
		if event.KeyCode == Enum.KeyCode.Backspace and not processed then
			cancelled = true
		end
		if not processed then
			dispatch(event, true)
		end
	end)
	local ended = input.InputEnded:Connect(function(event)
		dispatch(event, false)
	end)
	while true do
		local t = audio.position()
		if cancelled or t > R.duration + 1 then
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
		for side = 1, 2 do
			local now = t - offsets[side] / 1000
			round.direction(side, dirs[side], now)
			round.advance(now, side)
		end
		local visual = t + display / 1000
		for i, n in round.notes do
			local x = 0.2 + (n.slot / 5 - visual) * 0.46
			local tail = tails[i]
			if tail and n.finish then
				local stop = 0.2 + (n.finish / 5 - visual) * 0.46
				local start = math.max(0.2, x)
				tail.Visible = start < 1 and stop > start and n.result ~= "MISS"
				if tail.Visible then
					tail.Position = UDim2.fromScale((start + stop) / 2, 0.07 + n.side * 0.29)
					tail.Size = UDim2.fromScale(stop - start, 0.009)
				end
			end
			local v = views[i]
			v.Visible = x > 0.08 and x < 1 and (not n.result or n.result == "MISS")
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
	begin:Disconnect()
	ended:Disconnect()
	audio.stop()
	status.Text = "END   " .. status.Text
	if not cancelled then
		task.wait(3)
	end
	gui:Destroy()
end
