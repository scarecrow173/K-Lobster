--!strict
local Layout = require(script.Parent.Layout)
local parts = require(script.Parent.Parts)
local cf, v, angles = CFrame.new, Vector3.new, CFrame.Angles
local wood, metal = Enum.Material.Wood, Enum.Material.Metal

-- A full repeat of the timber pattern extends behind the horizon. Only its
-- absolute phase moves, so frame skips cannot accumulate distance errors.
local function moving(parent: Instance, origin: CFrame, name: string, span: number)
	local model = Instance.new("Model")
	model.Name = name
	model.WorldPivot = origin
	model.Parent = parent
	return parts(model, origin), function(distance: number)
		model:PivotTo(origin * cf(0, 0, distance % span))
	end
end

return function(parent: Instance, origin: CFrame, layout: Layout.CrossSection)
	local edgeRail = layout.edge
	local inside = if layout.split then layout.laneX - layout.axle + 1 else 4.65
	local pins = { -edgeRail + 1, -inside, inside, edgeRail - 1 }
	local sleepers, slideTies = moving(parent, origin, "Sleepers", 5 * 3.8)
	local supports, slideBeams = moving(parent, origin, "Supports", 12)
	local p = parts(parent, origin)
	local timbers = { "925335", "a56643", "865138", "aa6940", "965d44" }
	for i = 0, 50 do
		local z = 12 - i * 3.8
		for _, x in layout.beds do
			sleepers.part("Sleeper", cf(x, -1, z), v(layout.deckWidth + 2, 0.86, 2.76), timbers[1 + i % #timbers], wood)
		end
		if i < 23 then
			for _, x in pins do
				sleepers.disc("Pin", cf(x, -0.52, z) * angles(0, 0, math.pi / 2), 0.14, 0.32, "614441", metal)
			end
		end
	end
	for _, x in layout.rails do
		p.part("Stringer", cf(x, -2.5, -73), v(1.75, 2.3, 173), "633828", wood)
		p.part("Foot", cf(x, -0.48, -73), v(0.89, 0.19, 173), "493637", metal)
		p.part("Web", cf(x, -0.21, -73), v(0.34, 0.44, 173), "796564", metal)
		p.part("Rail", cf(x, 0.05, -73), v(0.6, 0.23, 173), "c5b3a8", metal)
		p.part("Polish", cf(x - 0.19, 0.17, -73), v(0.09, 0.03, 173), "fce5c9")
	end
	for z = 7, -170, -12 do
		supports.part("Crossbeam", cf(0, -4.15, z), v(2 * edgeRail + 3, 1.5, 2), "714333", wood)
		for _, side in { -1, 1 } do
			supports.part("Trestle", cf(side * 9, -18, z), v(2, 27, 2), "814c34", wood)
			supports.line("Brace", v(side * 9, -5, z), v(-side * 9, -24, z), 1.2, "704130", wood)
		end
	end

	return function(distance: number)
		slideTies(distance)
		slideBeams(distance)
	end
end
