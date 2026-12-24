--!strict
local Rhythm = require(game:GetService("ReplicatedStorage").Shared.Rhythm)
local UserInputService = game:GetService("UserInputService")
local ui = require(script.Parent.Panels)
local label, round, ivory = ui.label, ui.round, ui.ivory

return function(gui: ScreenGui, song: number, dispatch: (string) -> ())
	local panel, scaleCards = ui.cards(gui)
	local v = Vector2.new
	local trial = panel("Trial", 0, 0, 229, 108)
	local title = label(trial, "Tandem Rails", v(17, 7), 207, 30, ivory)
	title.Font = Enum.Font.FredokaOne
	local tempo = label(trial, string.format("G-2    /    %d BPM", 60 / Rhythm.beat), v(18, 46), 165, 16, "ffcc87")
	local bar = label(
		trial,
		string.format("BAR %02d   /   %.1f s", math.floor(song / Rhythm.bar) + 1, song),
		v(18, 72),
		165,
		16,
		"ffe9c2"
	)
	local roles = panel("Riders", 0, 1, 215, 89)
	local human = label(roles, "", v(18, 10), 192, 19, "ffb356")
	label(roles, "P2   打撃     AI", v(18, 47), 192, 19, "75eaff")
	local touch = UserInputService.TouchEnabled
	local controls = panel("Controls", 1, 1, if touch then 124 else 192, if touch then 68 else 52)
	local button = Instance.new("TextButton")
	button.Name = "StopRhythm"
	button.Size = UDim2.fromScale(1, 1)
	button.BackgroundTransparency = 1
	button.Text = if touch then "戻る" else ""
	button.TextSize = 22
	button.TextColor3 = Color3.fromHex(ivory)
	button.Font = Enum.Font.GothamBold
	button.Activated:Connect(function()
		dispatch("StopRhythm")
	end)
	button.Parent = controls
	if not touch then
		local shortcut = label(button, "Backspace", v(12, 14), 100, 16, ivory)
		shortcut.BackgroundTransparency = 0.82
		shortcut.TextXAlignment = Enum.TextXAlignment.Center
		round(shortcut, 6)
		label(button, "戻る", v(125, 13), 60, 18, ivory)
	end
	local function resize()
		local size = gui.AbsoluteSize
		local scale = math.clamp(math.min(size.X / 1390, size.Y / 830), 0.67, 1.25)
		scaleCards(scale)
		title.Visible = size.X >= 670 and size.Y >= 410
		local y = if title.Visible then 46 else 9
		trial.Size = UDim2.fromOffset(if title.Visible then 229 else 192, y + 62)
		tempo.Position = UDim2.fromOffset(18, y)
		bar.Position = UDim2.fromOffset(18, y + 26)
	end
	gui:GetPropertyChangedSignal("AbsoluteSize"):Connect(resize)
	resize()
	return function(avatar: string)
		local who = if avatar == "Loading" then "読込中" elseif avatar == "StandIn" then "仮人形" else "本人"
		human.Text = "P1   方向     " .. who
	end
end
