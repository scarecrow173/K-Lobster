--!strict
-- The original still and the constant-tempo comparison use a straight table.
local parts = require(script.Parent.Parts)
local kitten = require(script.Parent.Kitten)
local toys = require(script.Parent.Toys)
local book, spool, plant, block, pennants = toys.book, toys.spool, toys.plant, toys.block, toys.pennants
local cf, v, angles = CFrame.new, Vector3.new, CFrame.Angles
local wood, cloth = Enum.Material.Wood, Enum.Material.Fabric

return function(parent: Instance, origin: CFrame)
	local bench = Instance.new("Model")
	bench.WorldPivot = origin
	bench.Name = "Workbench"
	bench.Parent = parent
	local p = parts(bench, origin)
	for i = -7, 7 do
		p.part("Table", cf(22 * i, -15, -72), v(21.93, 2.43, 251), if i % 2 == 0 then "ad693b" else "bc7644", wood)
	end
	for i = 0, 4 do
		p.part("Frame", cf(-106, 19, 4 - 57 * i), v(6, 80, 5), "a36037", wood)
		p.part("Mullion", cf(i * 32 - 142, 19, -162), v(4.36, 91, 5), "ad643a", wood)
	end
	p.part("Sill", cf(-85, 1, -163), v(160, 5, 7), "edaa69", wood)
	p.part("Ledge", cf(-106, -2, -97), v(8, 5, 204), "db8d59", wood)
	p.part("Lintel", cf(-106, 27, -97), v(8, 4, 204), "a6683b", wood)
	-- Group nearby toys by depth. The far window, flags and kitten stay fixed.
	local layers = {}
	local function row(z: number)
		local model = Instance.new("Model")
		model.Name = "PassingToys"
		model.WorldPivot = origin
		model.Parent = parent
		table.insert(layers, { model = model, z = z })
		return model
	end
	local books, cubes, thread, close = row(-30), row(-57), row(-64), row(-12)
	book(books, origin * cf(-28.5, -10.61, -30) * angles(0, -0.11, 0), "274165")
	book(books, origin * cf(-29, -4.31, -30) * angles(0, 0.08, 0), "7a3435")
	spool(books, origin * cf(-23.9, 6.08, -36), "476393")
	spool(thread, origin * cf(32, -6.57, -64), "b54552")
	local yarn = parts(books, origin)
	local last = v(-24.5, -0.87, -31)
	for i = 1, 26 do
		local t = i / 26
		local at = v(-25.5 - 3.8 * math.sin(t * math.pi * 2), -1.02, -31 + 16 * t)
		yarn.line("LooseEnd", last, at, 0.26, "699abd", cloth)
		last = at
	end
	block(cubes, origin * cf(-33, -5.8, -57) * angles(0, 0.23, 0), 16, "98ad52")
	block(cubes, origin * cf(-33, 8.2, -57) * angles(0, -0.19, 0), 12, "cb5443")
	block(bench, origin * cf(-52, -2.8, -74) * angles(0, 0.22, 0), 22, "df9648")
	block(books, origin * cf(29, -6.8, -36) * angles(0, 0.11, 0), 14, "c07943")
	block(books, origin * cf(30, 5.2, -35) * angles(0, -0.24, 0), 10, "4a938a")
	block(close, origin * cf(22, -8.3, -12) * angles(0, 0.28, 0), 11, "e09e59")
	block(close, origin * cf(22, 0.2, -12) * angles(0, -0.16, 0), 6, "c95347")
	plant(bench, origin * cf(-31, -13.8, -116))
	plant(bench, origin * cf(46, -13.8, -44))
	plant(bench, origin * cf(-42, -13.8, -10))
	pennants(parent, origin)
	local cat = kitten(parent, origin)
	local rest = cat:GetPivot()
	return function(distance: number)
		for _, layer in layers do
			local z = (layer.z + distance - 32) % 144 - 112
			local y = math.min(0, (z + 78)) * 0.92
			layer.model:PivotTo(origin * cf(0, y, z - layer.z))
		end
	end, function(delta: CFrame)
		cat:PivotTo(rest * delta)
	end
end
