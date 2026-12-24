--!strict
-- Two independent springs drive the suspended coach and the strike lamp.
-- No transform from these effects is fed back into the camera or the rail clock.
local storage = game:GetService("ReplicatedStorage")
local GuiService = game:GetService("GuiService")
local Spring = require(storage.Packages.FractalitySpring)
local Feedback = require(storage.Shared.G2Feedback)
local Cart = require(script.Parent.Cart)
local parts = require(script.Parent.Parts)
local cf, angles, v = CFrame.new, CFrame.Angles, Vector3.new
local color = Color3.fromHex
local orange, cyan, warm, red = color("ff7d18"), color("24ecff"), color("fff7e6"), color("ff4363")
local neon = Enum.Material.Neon

local function lamp(parent: Model, origin: CFrame)
	local p = parts(parent, origin * cf(0, 2.89, 3.07) * angles(-0.46, 0, 0))
	p.oval("StrikeMount", cf(), v(2.58, 1.01, 0.48), "633548", Enum.Material.Metal)
	local ring = p.oval("StrikeRim", cf(0, 0, 0.10), v(2.38, 0.84, 0.43), "bb9b77", neon)
	local glass = p.oval("StrikeLamp", cf(0, 0, 0.17), v(2.03, 0.61, 0.48), "0e6177", neon)
	local light = Instance.new("PointLight")
	light.Color, light.Range, light.Brightness = cyan, 4, 0
	light.Parent = glass
	return function(hit: number, bounce: number, echo: number)
		ring.Color = color("bb9b77"):Lerp(orange, echo)
		ring.Size = v(2.38 + echo * 0.56, 0.84 + echo * 0.32 + bounce * 0.18, 0.43)
		glass.Color = color("0e6177"):Lerp(cyan, hit)
		glass.Size = v(2.03 + bounce * 0.25, 0.61 + bounce * 0.39, 0.48 + bounce * 0.18)
		light.Brightness = hit * 2.8
	end
end

local function pulse(now: number, at: number, duration: number)
	return math.clamp(1 - (now - at) / duration, 0, 1)
end

local function receiver(edges: { Part }, hand: Feedback.Hand, lane: number, now: number, tint: Color3)
	local press = if hand.contact == lane then pulse(now, hand.pressedAt, 0.11) else 0
	local level = if hand.lane == lane then pulse(now, hand.changedAt, 0.17) else 0
	if hand.hold and hand.lane == lane then
		level = math.max(0.6, level)
	end
	local hue = if hand.grade == "MISS" then red else tint
	local glow = warm:Lerp(hue, level)
	local width = 0.15 + 0.25 * level + press * 0.12
	for _, edge in edges do
		edge.Color = glow
		edge.Size = v(edge.Size.X, width, width)
	end
end

return function(origin: CFrame, coach: Cart.Coach, riders: { Model }, receivers: { [number]: { Part } })
	local strikeLamp = lamp(coach.body, origin)
	local lean = Spring.new(0.8, 5, 0, 0)
	local strike = Spring.new(0.65, 8, 0, 0)
	local positions = { origin:ToObjectSpace(riders[1]:GetPivot()), origin:ToObjectSpace(riders[2]:GetPivot()) }
	local last: number? = nil
	return function(t: number, visual: number, state: Feedback.State, pitch: number, turn: number)
		local dt = if last then math.max(0, visual - last) else 0
		last = visual
		local scale = if GuiService.ReducedMotionEnabled then 0.22 else 1
		local front, rear = state.hands[1], state.hands[2]
		local direction = if front.neutral then 0 else front.lane
		local steer = if front.hold then 1 elseif front.event == "tap" then 0.75 * pulse(t, front.changedAt, 0.18) else 0
		local hit = if rear.event == "hold" or rear.event == "tap" then pulse(t, rear.changedAt, 0.18) else 0
		lean:setGoal(steer * direction)
		strike:setGoal(hit)
		local tilt, bounce = lean:step(dt) * scale, strike:step(dt) * scale
		local pose = origin * angles(pitch * 0.19 * scale, -0.045 * turn, -tilt * 0.062 - 0.075 * turn)
		coach.body:PivotTo(pose)
		for side, ear in coach.ears do
			local active = math.max(0, side * tilt)
			local echo = if front.hold and front.lane == side then pulse(t, front.echoedAt, 0.19) else 0
			local glow = if front.lane == side and front.grade ~= "MISS" then pulse(t, front.changedAt, 0.19) else 0
			if front.event == "switch" or front.event == "release" then
				glow = 0
			end
			if front.hold and front.lane == side then
				glow = math.max(0.72, glow)
			end
			ear.model:PivotTo(pose * ear.pivot * angles(0, 0, -side * active * 0.25))
			ear.rim.Material = if glow > 0 then neon else Enum.Material.SmoothPlastic
			ear.rim.Color = color("ffcb88"):Lerp(orange, glow):Lerp(cyan, echo)
			ear.inner.Color = color("c37251"):Lerp(cyan, echo)
			ear.velvet.Color = color("ed9474"):Lerp(orange, glow)
			ear.light.Brightness = 1.65 + 2.65 * glow
		end
		riders[1]:PivotTo(pose * positions[1] * angles(0, 0, -tilt * 0.04))
		riders[2]:PivotTo(pose * cf(0, bounce * 0.16, 0) * positions[2] * angles(bounce * 0.07, 0, 0))
		local energy = math.max(hit, if rear.hold then 0.72 else 0)
		strikeLamp(energy, bounce, if rear.hold then pulse(t, rear.echoedAt, 0.18) else 0)
		receiver(receivers[-1], front, -1, t, orange)
		receiver(receivers[1], front, 1, t, orange)
		receiver(receivers[0], rear, 0, t, cyan)
	end
end
