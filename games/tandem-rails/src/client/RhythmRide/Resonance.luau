--!strict
-- Short, world-space strokes. The note field and camera never move with an award.
local storage = game:GetService("ReplicatedStorage")
local GuiService = game:GetService("GuiService")
local Layout = require(script.Parent.Layout)
local Feedback = require(storage.Shared.RhythmFeedback)
local Spring = require(storage.Packages.FractalitySpring)
local parts = require(script.Parent.Parts)
local cf, v, angles = CFrame.new, Vector3.new, CFrame.Angles
local neon = Enum.Material.Neon

-- The entire crescent stays on the cart side of the line, even on the next eighth.
local function wave(parent: Instance, origin: CFrame, side: number, rim: number)
	local arc = Instance.new("Model")
	arc.Name = "Wave"
	arc.WorldPivot = origin
	arc.Parent = parent
	local p = parts(arc, origin)
	local lines: { Part } = {}
	for i = 0, 1 do
		local function point(k: number)
			local u = k / 12
			return v(side * (1.45 * math.sin(u * math.pi) - 0.52 * i), (u - 0.5) * (5.4 - i), (0.5 - u) * 1.76)
		end
		for k = 1, 12 do
			local stroke = p.line(
				"Resonance",
				point(k - 1),
				point(k),
				if i == 0 then 0.21 else 0.09,
				if i == 0 then "de66ff" else "fff4ff",
				neon
			)
			stroke.Transparency = 1
			table.insert(lines, stroke)
		end
	end
	local shown = false
	return function(age: number, reduced: boolean)
		local u = math.min(age / 0.43, 1)
		if u >= 1 and not shown then
			return
		end
		shown = u < 1
		local distance = if reduced then 1.2 else 6 * (1 - (1 - u) ^ 2)
		arc:PivotTo(origin * cf(side * (rim + distance), 2.96, 0.51))
		for _, stroke in lines do
			stroke.Transparency = u * u
		end
	end
end

local function handoff(parent: Instance, origin: CFrame, layout: Layout.CrossSection)
	local span = if layout.split then 2 * (layout.laneX - layout.axle) else 5.4
	local p = parts(parent, origin)
	local lights: { Part } = {}
	for i = 1, 5 do
		local d = (0.69 - i * 0.092) * (if layout.split then 1.54 else 1)
		local dot = p.oval(
			"Relay",
			cf(),
			v(d, d, d),
			if i == 1 then "fffad4" elseif layout.split then "ffb325" else "e396ff",
			neon
		)
		dot.Transparency = 1
		table.insert(lights, dot)
	end
	local shown = false
	return function(age: number, from: number, reduced: boolean)
		if age >= 1 and not shown then
			return
		end
		shown = age < 1
		for i, dot in lights do
			local t = age - (i - 1) * 0.057
			if not shown or t < 0 or (reduced and i > 1) then
				dot.Transparency = 1
			else
				local sign = if from == 1 then 1 else -1
				local phase = if reduced then 1 else t
				local arc = math.sin(phase * math.pi)
				dot.CFrame = origin
					* cf(
						sign * (phase - 0.5) * span,
						if layout.split then 3.35 + 2.2 * arc else 2.91 + 1.05 * arc,
						3.68
					)
				dot.Transparency = math.max(0, (age - 0.75) * 4)
			end
		end
	end
end

-- The connector across a pair of notes is a prompt. Only an awarded
-- pair can join the cars here, safely behind the judgment line.
local function join(parent: Instance, origin: CFrame, reach: number)
	local p = parts(parent, origin * cf(0, 3.22, 2.24))
	local bar = p.part("Duet", cf(), v(2 * reach, 0.22, 0.28), "db6bff", neon)
	local core = p.oval("Flare", cf(), v(1, 1, 1), "fff1cc", neon)
	local halo = p.oval("Halo", cf(), v(1, 1, 1), "cb5cff", neon)
	local shown = false
	bar.Transparency, core.Transparency, halo.Transparency = 1, 1, 1
	return function(age: number, reduced: boolean)
		local u = math.clamp(age / 0.42, 0, 1)
		if u == 1 and not shown then
			return
		end
		shown = u < 1
		local r = if reduced then 1 else 1 - (1 - u) ^ 4
		bar.Transparency, core.Transparency, halo.Transparency = u, u * u, 0.58 + 0.42 * u
		core.Size = v(1 + r * 2, 1 + r * 0.5, 1)
		halo.Size = v(2 + r * 4, 1 + r * 2.5, 1.8)
	end
end

-- Stagger the reflected streaks at the track edges. Wheel sparks stay short
-- and fan back towards the camera so they cannot be read as lane markers.
local function burst(parent: Instance, origin: CFrame, cat: (CFrame) -> (), rim: number)
	local p = parts(parent, origin)
	local recoil = Spring.new(0.72, 3.2, 0, 0)
	local streaks = {}
	local sparks = {}
	for _, side in { -1, 1 } do
		for i = 1, 7 do
			local x = side * (14.9 + i % 4 * 2.3)
			local part =
				p.part("Streak", cf(), v(0.12, 0.09, 6 + i % 3 * 3.5), if i % 2 == 0 then "ffdf8d" else "ffe9ff", neon)
			part.Transparency = 1
			table.insert(streaks, { part = part, x = x, y = 0.5 + i % 5 * 1.62, phase = i * 0.618 })
		end
		for i = 1, 9 do
			local offset = v(side * (rim + 0.42), 0.52, 1.39)
			local delta = v(side * (1.4 + i % 4 * 0.96), 0.34 + i % 5 * 0.33, 1.85 + i % 3)
			local part = p.line(
				"Spark",
				offset,
				offset + delta * 0.31,
				0.075 + i % 3 * 0.02,
				if i % 2 == 0 then "ffb32b" else "fff7b4",
				neon
			)
			part.Transparency = 1
			table.insert(sparks, { part = part, start = part.CFrame, delta = delta, phase = i * 0.382 })
		end
	end
	local active = false
	return function(age: number, dt: number, reduced: boolean, hang: number)
		local playing = age < 0.76 and not reduced
		if not playing and not active then
			return
		end
		recoil:setGoal(if playing and age < 0.14 then 1 else 0)
		local lean = recoil:step(dt)
		cat(cf(0, 1.7 * lean, -12 * lean) * angles(-0.095 * lean, 0, 0.047 * lean))
		if not playing then
			for _, line in streaks do
				line.part.Transparency = 1
			end
			for _, spark in sparks do
				spark.part.Transparency = 1
			end
		else
			local fade = math.clamp((age - 0.48) / 0.28, 0, 1)
			-- Keep the reward sparks, but let the car leave the crest before
			-- a successful pair can paint speed lines through the hold.
			local strength = (1 - hang) * (1 - fade)
			for _, line in streaks do
				local u = (age * 1.93 + line.phase) % 1
				line.part.Transparency = 1 - strength * 0.88 * math.sin(u * math.pi)
				line.part.CFrame = origin * cf(line.x, line.y, 58 * u - 50)
			end
			for _, spark in sparks do
				local u = (age * 5.8 + spark.phase) % 1
				spark.part.Transparency = math.max(fade, u * u)
				spark.part.CFrame = spark.start + spark.delta * u - v(0, 1.17 * u * u, 0)
			end
		end
		active = playing or math.abs(lean) > 0.001
		if not active then
			cat(cf())
		end
	end
end

return function(scene: Instance, origin: CFrame, kitten: (CFrame) -> (), layout: Layout.CrossSection)
	local folder = Instance.new("Folder")
	folder.Name = "TeamEffects"
	folder.Parent = scene
	local outside = if layout.split then layout.edge else layout.axle
	local rim = outside + 1.03
	local left, right = wave(folder, origin, -1, rim), wave(folder, origin, 1, rim)
	local pass = handoff(folder, origin, layout)
	local duet = if layout.split then join(folder, origin, layout.laneX - layout.axle) else nil
	local rush = burst(folder, origin, kitten, outside)
	local last: number? = nil
	return function(t: number, state: Feedback.State, hang: number)
		local dt = if last then math.max(0, t - last) else 0
		last = t
		local reduced = GuiService.ReducedMotionEnabled
		local age = t - state.team.at
		left(age, reduced)
		right(age, reduced)
		if duet then
			local linked = state.team.kind == "sync" or state.team.kind == "burst"
			duet(if linked then age else math.huge, reduced)
		end
		local relay = state.relay
		local fraction = if relay.arrival > relay.at then (t - relay.at) / (relay.arrival - relay.at) else 1
		pass(fraction, relay.from, reduced)
		rush(if state.team.kind == "burst" then age else math.huge, dt, reduced, hang)
	end
end
