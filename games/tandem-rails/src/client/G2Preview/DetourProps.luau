--!strict
-- Made at load time. Each model occupies the same shelf footprint as the
-- toys on the main line. The guide rails and all cue colors stay untouched.
local parts = require(script.Parent.Parts)
local cf, v, angles = CFrame.new, Vector3.new, CFrame.Angles
local up = angles(0, 0, math.pi / 2)
local front = angles(0, math.pi / 2, 0)
local wood, metal = Enum.Material.Wood, Enum.Material.Metal
local ceramic, gold = "fff4da", "ebb655"
local glaze = { "408795", "b04f69", "4872ab", "5e9e84" }
local props = {}

local function cup(parent: Instance, base: CFrame, color: string, side: number)
	local p = parts(parent, base)
	p.disc("Saucer", cf(0, 0.65, 0) * up, 1.3, 28, ceramic)
	p.disc("Trim", cf(0, 1.35, 0) * up, 0.35, 27, gold, metal)
	p.disc("Foot", cf(0, 2.4, 0) * up, 2.1, 12, color)
	p.oval("Bowl", cf(0, 9.5, 0), v(21.3, 13.6, 21.3), ceramic)
	p.disc("China", cf(0, 13.1, 0) * up, 6.6, 21.3, ceramic)
	p.disc("Glaze", cf(0, 11, 0) * up, 2.35, 21.55, color)
	p.disc("Lip", cf(0, 16.25, 0) * up, 0.56, 21.7, gold, metal)
	p.disc("Tea", cf(0, 16.58, 0) * up, 0.18, 19.5, "9c4d26")
	local last = v(side * 10, 14.6, 0)
	for i = 1, 7 do
		local theta = math.pi * i / 7
		local nextPoint = v(side * (10 - 1.45 * i / 7 + 5.8 * math.sin(theta)), 10.5 + 4.1 * math.cos(theta), 0)
		p.line("Handle", last, nextPoint, 1.85, ceramic)
		last = nextPoint
	end
end

local function drum(parent: Instance, base: CFrame, width: number)
	local p = parts(parent, base)
	p.disc("Drum", cf(0, 8, 0) * up, 16, width, "af3931", wood)
	for _, h in { 1, 15 } do
		p.disc("Rim", cf(0, h, 0) * up, 1.7, width + 1.1, gold, metal)
	end
	p.disc("Head", cf(0, 16, 0) * up, 0.61, width - 0.6, "ffe6b4")
	for i = 0, 4 do
		local a = angles(0, math.pi * (i - 2) / 5, 0)
		p.part(
			"Braid",
			a * cf(0, 8, width / 2) * angles(0, 0, if i % 2 == 0 then 0.32 else -0.32),
			v(1, 13, 0.75),
			"ffe4bd"
		)
	end
end

local function crest(parent: Instance, base: CFrame)
	local p = parts(parent, base)
	p.disc("Seal", front, 3, 25, "f1a53a", metal)
	p.disc("Velvet", cf(0, 0, 1.45) * front, 1.4, 22, "70233a", Enum.Material.Fabric)
	p.oval("Pad", cf(0, -2.75, 2.4), v(11, 8, 2.1), ceramic)
	for i = -1, 1 do
		p.oval("Toe", cf(i * 5.8, 5 - 2 * math.abs(i), 2.4) * angles(0, 0, -i * 0.48), v(4.4, 6.1, 2.2), ceramic)
	end
end

function props.shelf(deck: Model, route: string, index: number, side: number)
	if route == "cupboard" then
		local floor = if index % 3 == 1 then 14 else 0
		if floor > 0 then
			local p = parts(deck, cf())
			for i = 1, 4 do
				local y = floor / 4 * (i - 0.5)
				p.disc("Plate", cf(0, y, 0) * up, 3.4, 26, ceramic)
				p.disc("Pattern", cf(0, y + 1, 0) * up, 0.85, 26.2, glaze[index % 4 + 1])
			end
		end
		cup(deck, cf(0, floor, 0) * angles(0, side * 0.18, 0), glaze[index % 4 + 1], -side)
	else
		drum(deck, cf(), 26)
		if index % 3 == 0 then
			drum(deck, cf(0, 16.6, 0) * angles(0, 0.24, 0), 21)
		else
			crest(deck, cf(0, 28, 0) * angles(-0.06, -side * 0.38, side * 0.16))
		end
	end
end

-- Big cupboard doors and rows of plates behind the close cups. Leave a
-- window in the middle so the silhouette of a descending rail stays clear.
function props.dresser(parent: Model)
	for _, side in { -1, 1 } do
		local p = parts(parent, cf(side * 228, 0, 0) * angles(0, -side * 0.31, 0))
		p.part("Back", cf(0, 0, -18), v(265, 364, 8), "2c515d", wood)
		for _, edge in { -1, 1 } do
			p.part("Stile", cf(edge * 132, 0, 0), v(12, 368, 48), "60918a", wood)
		end
		for row = -1, 1 do
			local y = row * 112 - 48
			p.part("Shelf", cf(0, y, 0), v(260, 10, 52), "72a599", wood)
			p.part("Edging", cf(0, y, 26), v(255, 3, 2), "f2c585", wood)
			for i = -1, 1 do
				local at = cf(i * 81, y + 43, 0) * front
				p.disc("Plate", at, 6, 76, ceramic)
				p.disc("Glaze", at * cf(-3.5, 0, 0), 2, 62, glaze[(i + row) % 4 + 1])
				p.disc("Center", at * cf(-5, 0, 0), 2, 52, ceramic)
			end
		end
	end
end
return props
