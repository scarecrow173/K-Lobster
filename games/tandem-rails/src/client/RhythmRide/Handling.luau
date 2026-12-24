--!strict
-- Keep rail loads separate from the two players' feedback springs.
-- No transform from these effects is fed back into the camera or the rail clock.
local storage = game:GetService("ReplicatedStorage")
local GuiService = game:GetService("GuiService")
local Spring = require(storage.Packages.FractalitySpring)
local Feedback = require(storage.Shared.RhythmFeedback)
local Cart = require(script.Parent.Cart)
local Motion = require(storage.Shared.RhythmMotion)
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
	local suspension = Spring.new(0.68, 2.1, 0, 0)
	local tail = Spring.new(0.62, 1.7, 0, 0)
	local positions = { origin:ToObjectSpace(riders[1]:GetPivot()), origin:ToObjectSpace(riders[2]:GetPivot()) }
	local last: number? = nil
	return function(t: number, visual: number, state: Feedback.State, motion: Motion.State?, distance: number)
		local dt = if last then math.max(0, visual - last) else 0
		last = visual
		local reduced = GuiService.ReducedMotionEnabled
		local scale = if reduced then 0.22 else 1
		local m = if reduced then nil else motion
		local turn, pitch = if m then m.turn else 0, if m then m.pitch else 0
		local accel = if m then math.clamp(m.acceleration / 43, -1, 1) else 0
		suspension:setGoal(if m then 0.22 * m.crest - 0.17 * m.load else 0)
		tail:setGoal(turn)
		local travel = suspension:step(dt)
		local sway = tail:step(dt)
		local lift = if reduced then 0 else travel
		local angular = if reduced then 0 else -(distance / coach.radius) % (2 * math.pi)
		for _, wheel in coach.wheels do
			wheel.model:PivotTo(origin * wheel.pivot * angles(angular, 0, 0))
		end
		local front, rear = state.hands[1], state.hands[2]
		local direction = if front.neutral then 0 else front.lane
		local steer = if front.hold then 1 elseif front.event == "tap" then 0.75 * pulse(t, front.changedAt, 0.18) else 0
		local hit = if rear.event == "hold" or rear.event == "tap" then pulse(t, rear.changedAt, 0.18) else 0
		lean:setGoal(steer * direction)
		strike:setGoal(hit)
		local tilt, bounce = lean:step(dt) * scale, strike:step(dt) * scale
		local pose = origin
			* cf(0, lift, 0)
			* angles(pitch * 0.17 + 0.026 * accel, -0.036 * turn, -tilt * coach.lean - coach.bank * turn)
		coach.body:PivotTo(pose)
		local flutter = if m then 0.12 * m.air * math.sin(visual * 17) else 0
		coach.tail.model:PivotTo(
			pose * coach.tail.pivot * angles(-lift * 0.8 + flutter, if m then -0.49 * sway else 0, 0)
		)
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
			ear.model:PivotTo(
				pose * ear.pivot * angles(-0.32 * lift + 0.45 * flutter, 0, -side * active * 0.25 + lift * 0.17 * side)
			)
			ear.rim.Material = if glow > 0 then neon else Enum.Material.SmoothPlastic
			ear.rim.Color = color("ffcb88"):Lerp(orange, glow):Lerp(cyan, echo)
			ear.inner.Color = color("c37251"):Lerp(cyan, echo)
			ear.velvet.Color = color("ed9474"):Lerp(orange, glow)
			ear.light.Brightness = 1.65 + 2.65 * glow
		end
		local weight = 0.058 * accel + 0.25 * lift
		local seated = pose * cf(0, lift * 0.56, 0)
		riders[1]:PivotTo(seated * positions[1] * angles(weight, 0, -tilt * 0.04 + 0.054 * turn))
		riders[2]:PivotTo(
			seated * cf(0, bounce * 0.16, 0) * positions[2] * angles(bounce * 0.07 + weight, 0, 0.054 * turn)
		)
		local energy = math.max(hit, if rear.hold then 0.72 else 0)
		strikeLamp(energy, bounce, if rear.hold then pulse(t, rear.echoedAt, 0.18) else 0)
		receiver(receivers[-1], front, -1, t, orange)
		receiver(receivers[1], front, 1, t, orange)
		receiver(receivers[0], rear, 0, t, cyan)
	end
end
