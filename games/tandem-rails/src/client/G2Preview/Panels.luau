--!strict
local ivory, ink = "fff6df", "24192a"
local function round(target: GuiObject, radius: number, edge: string?)
	local corner = Instance.new("UICorner")
	corner.CornerRadius = UDim.new(0, radius)
	corner.Parent = target
	if edge then
		local border = Instance.new("UIStroke")
		border.ApplyStrokeMode = Enum.ApplyStrokeMode.Border
		border.Color = Color3.fromHex(edge)
		border.Transparency = 0.48
		border.Thickness = 1.4
		border.Parent = target
	end
end
local function label(parent: Instance, title: string, rect: Vector2, width: number, size: number, color: string)
	local l = Instance.new("TextLabel")
	l.BackgroundTransparency = 1
	l.Font = Enum.Font.GothamBold
	l.TextColor3 = Color3.fromHex(color)
	l.TextXAlignment = Enum.TextXAlignment.Left
	l.TextSize = size
	l.Text = title
	l.Position = UDim2.fromOffset(rect.X, rect.Y)
	l.Size = UDim2.fromOffset(width, size + 8)
	l.Parent = parent
	return l
end

local function cards(gui: ScreenGui)
	local panels = {}
	local function panel(name: string, x: number, y: number, width: number, height: number)
		local frame = Instance.new("Frame")
		frame.Name = name
		frame.AnchorPoint = Vector2.new(x, y)
		frame.Position = UDim2.new(x, 22 - 44 * x, y, 19 - 38 * y)
		frame.Size = UDim2.fromOffset(width, height)
		frame.BackgroundColor3 = Color3.fromHex(ink)
		frame.BackgroundTransparency = 0.29
		frame.Parent = gui
		round(frame, 17, "f4d5bc")
		local scale = Instance.new("UIScale")
		scale.Parent = frame
		table.insert(panels, scale)
		return frame
	end

	local function resize(scale: number)
		for _, s in panels do
			s.Scale = scale
		end
	end
	return panel, resize
end
return { label = label, round = round, cards = cards, ivory = ivory }
