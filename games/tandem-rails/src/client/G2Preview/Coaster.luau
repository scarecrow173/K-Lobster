--!strict
local shared = game:GetService("ReplicatedStorage").Shared
local Transport = require(shared.RhythmTransport)
local path = require(script.Parent.Parent.RhythmPath)
local parts = require(script.Parent.Parts)
local cf, v = CFrame.new, Vector3.new
local wood, metal, neon = Enum.Material.Wood, Enum.Material.Metal, Enum.Material.Neon
local timber = { "925335", "a56643", "865138", "aa6940", "965d44" }
local colors = { Climb = "a1ffac", Drop = "ffe56e", Junction = "acd6ff" }
local dark = Color3.fromHex("613c30")

-- Half-beat trestles slide through a fixed pool. Joint transforms and note
-- positions come from the very same arc; no independent speed accumulator.
return function(parent: Instance, edge: number, clock: Transport.Clock)
	local route = path(clock)
	local span = route.course.studsPerBeat / 2
	local pieces = {}
	-- Bind density to a fixed span on the course, so the next speed is
	-- already visible before the rider crosses its tempo marker.
	local tiesPerSpan = {}
	for slot = 0, clock.beats * 2 - 1 do
		local id = clock.section(clock.slot(slot)).id
		tiesPerSpan[slot] = if id == "Drop" then 4 elseif id == "Climb" then 2 else 3
	end
	for i = 1, 25 do
		local model = Instance.new("Model")
		model.Name = "RailSpan"
		model.WorldPivot = cf()
		local p = parts(model, cf())
		for _, x in { -edge, -3.8, 3.8, edge } do
			p.part("Stringer", cf(x, -2.35, 0), v(1.75, 2.25, span + 0.20), "633828", wood)
			p.part("Web", cf(x, -0.21, 0), v(0.39, 0.55, span + 0.09), "614441", metal)
			p.part("Rail", cf(x, 0.05, 0), v(0.64, 0.26, span + 0.06), "d6c5b8", metal)
			p.part("Polish", cf(x - 0.19, 0.19, 0), v(0.095, 0.03, span + 0.05), "fce5c9")
		end
		local ties = {}
		for j = 1, 4 do
			ties[j] = p.part("Sleeper", cf(), v(2 * edge + 2, 0.86, 2.32), timber[(i + j) % #timber + 1], wood)
		end
		p.part("Crossbeam", cf(0, -4.15, 0), v(2 * edge + 3, 1.5, 2), "714333", wood)
		local lights = {}
		for _, side in { -1, 1 } do
			p.part("Trestle", cf(side * 9, -32, 0), v(2, 56, 2), "814c34", wood)
			p.line("Brace", v(side * 9, -5, 0), v(-side * 9, -24, 0), 1.2, "704130", wood)
			p.part("Socket", cf(side * (edge + 1), -0.66, 0), v(1.22, 0.97, 2.3), "754335", metal)
			table.insert(
				lights,
				p.part("ApproachLight", cf(side * (edge + 1), -0.06, 0), v(0.86, 0.33, 1.9), "613c30", neon)
			)
		end
		model.Parent = parent
		pieces[i] = { model = model, lights = lights, ties = ties, count = 0 }
	end
	local function draw(t: number, anchor: CFrame, reduced: boolean)
		local beat, pitch = route.update(t, anchor)
		local warning, _, phase = route.course.warning(t)
		local light = if warning
			then dark:Lerp(
				Color3.fromHex(colors[warning]),
				if reduced then 0.66 else 0.32 + 0.68 * (1 - (phase or 0)) ^ 2
			)
			else dark
		local start = math.floor(beat * 2) - 6
		for n = start, start + #pieces - 1 do
			local piece = pieces[n % #pieces + 1]
			local offset = n / 2 + 0.25 - beat
			local pose = route.at(offset)
			piece.model:PivotTo(pose)
			local count = tiesPerSpan[n] or 3
			if count ~= piece.count then
				piece.count = count
				for j, tie in piece.ties do
					tie.Transparency = if j > count then 1 else 0
					tie.CFrame = pose * cf(0, -1, ((j - 0.5) / count - 0.5) * span)
				end
			end
			local tint = if offset > 0.3 and offset < 6.5 and n % 2 == 0 then light else dark
			for _, lamp in piece.lights do
				if lamp.Color ~= tint then
					lamp.Color = tint
				end
			end
		end
		return pitch
	end
	return { draw = draw, at = route.at, course = route.course }
end
