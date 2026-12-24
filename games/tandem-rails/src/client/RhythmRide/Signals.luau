--!strict
-- The brass beacons run on the section clock. Heading, judgment and audio
-- remain independent of the ornamentation along the outside of the rails.
local shared = game:GetService("ReplicatedStorage").Shared
local Transport = require(shared.RhythmTransport)
local Motion = require(shared.RhythmMotion)
local parts = require(script.Parent.Parts)
local cf, v = CFrame.new, Vector3.new
local metal, neon, wood = Enum.Material.Metal, Enum.Material.Neon, Enum.Material.Wood
local color = Color3.fromHex
local amber, silk = color("ffb853"), color("fff6bc")
local enamel: { [string]: Color3 } = {
	Climb = color("27736e"),
	Drop = color("c94435"),
	Junction = color("386095"),
	Lock = color("674084"),
	Resume = color("27736e"),
	Sprint = color("b94749"),
}
local brass = color("a95925")

local function pair(parent: Instance, edge: number, strong: boolean)
	local model = Instance.new("Model")
	model.Name = if strong then "Downbeat" else "Backbeat"
	model.WorldPivot = cf()
	local p = parts(model, cf())
	local lamps, bodies, shoes = {}, {}, {}
	local supports = parts(parent, cf())
	local height = if strong then 6.4 else 2.05
	for _, side in { -1, 1 } do
		local x = (edge + 2.9) * side
		shoes[side] = supports.part("Shoe", cf(), v(8.5, 1.5, 2.4), "85492e", wood)
		table.insert(bodies, p.part("Post", cf(x, height / 2 - 3.8, 0), v(1.15, height + 7.6, 1.15), "91472a", metal))
		if strong then
			p.part("Brass", cf(x, 0.25, 0), v(1.41, 1.04, 1.41), "f2a33e", metal)
			p.part("Band", cf(x, height - 1.0, 0), v(1.38, 0.55, 1.38), "ffe1a3", metal)
		end
		p.part("Holder", cf(x, height - 0.13, 0), v(1.9, 0.52, 1.9), "bc762e", metal)
		table.insert(lamps, p.oval("Beacon", cf(x, height + 0.5, 0), v(1.47, 1.54, 1.47), "ffcc74", neon))
	end
	model.Parent = parent
	return {
		model = model,
		lamps = lamps,
		bodies = bodies,
		shoes = shoes,
		members = model:GetChildren(),
		bar = math.huge,
		fade = 0,
	}
end

local function wind(parent: Instance, edge: number)
	local p = parts(parent, cf())
	local trails = {}
	for _, side in { -1, 1 } do
		for i = 1, 18 do
			local x = side * (edge + 2.5 + 11 * (i * 0.382 % 1))
			local y = -8 + 25 * (i * 0.729 % 1)
			local size = 0.045 + (i % 4) * 0.028
			local streak =
				p.part("Rush", cf(), v(size, size, 6 + (i % 5) * 2.65), if i % 3 == 0 then "fff7c4" else "ffbd66", neon)
			streak.Transparency = 1
			table.insert(trails, { part = streak, x = x, y = y, offset = ((side * 0.07 + i * 0.619) % 1) * 3 })
		end
	end
	local active = false
	return function(ride: Motion.State, reduced: boolean, at: (number) -> CFrame)
		local push = if reduced then 0 else math.max(0, (ride.dive - 0.35) / 0.65)
		if push == 0 and not active then
			return
		end
		active = push > 0
		for _, line in trails do
			local phase = ((line.offset - ride.beat) % 3) / 3
			local opacity = push * math.sin(phase * math.pi) ^ 2
			line.part.Transparency = 1 - opacity * 0.8
			if opacity > 0 then
				line.part.CFrame = at(phase * 3 - 1.6) * cf(line.x, line.y, 0)
			end
		end
	end
end

return function(parent: Instance, edge: number, clock: Transport.Clock)
	local lamps = {}
	for i = 1, 8 do
		lamps[i] = pair(parent, edge, i % 2 == 1)
	end
	local rush = wind(parent, edge)
	local lifts: { [number]: number } = {}
	for _, section in clock.track.sections do
		if section.id == "Drop" or section.id == "Pounce" then
			for i = 0, 4 do
				lifts[section.beat - 8 + 2 * i] = 1.35 * i
			end
		end
	end
	return function(ride: Motion.State, at: (number) -> CFrame, reduced: boolean)
		local beat = ride.beat
		local start = math.floor((beat + 2) / 2)
		for n = start, start + #lamps - 1 do
			local post = lamps[n % #lamps + 1]
			local offset = n * 2 - beat
			local pose = at(offset)
			if post.bar ~= n then
				local section = clock.section(clock.time(n * 2))
				for _, body in post.bodies do
					body.Color = enamel[section.id] or brass
				end
				post.bar = n
			end
			-- The last two bars of the lift stand out against the sky. The
			-- tops of the posts stay outside the active note lanes.
			local raised = lifts[n * 2] or 0
			post.model:PivotTo(pose * cf(0, raised, 0))
			local fade = math.clamp((offset - 10) / 3, 0, 1)
			for side, shoe in post.shoes do
				shoe.CFrame = pose * cf(side * edge, -1.45, 0)
				shoe.Transparency = fade
			end
			if fade ~= post.fade then
				post.fade = fade
				for _, item in post.members do
					(item :: BasePart).Transparency = fade
				end
			end
			local light = if reduced then amber else amber:Lerp(silk, math.max(0, 1 - math.abs(offset) * 2))
			for _, lamp in post.lamps do
				if lamp.Color ~= light then
					lamp.Color = light
				end
			end
		end
		rush(ride, reduced, at)
	end
end
