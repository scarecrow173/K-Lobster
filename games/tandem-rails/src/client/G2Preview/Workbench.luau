--!strict
local parts = require(script.Parent.Parts)
local kitten = require(script.Parent.Kitten)
local cf, v, angles = CFrame.new, Vector3.new, CFrame.Angles
local wood, cloth = Enum.Material.Wood, Enum.Material.Fabric
local upright = angles(0, 0, math.pi / 2)
local palette = { "cb5651", "238e89", "edac43", "5175ac", "86aa57" }

local function book(parent: Instance, at: CFrame, color: string)
	local p = parts(parent, at)
	p.part("Pages", cf(), v(23, 5.4, 32), "e5bd85", wood)
	for _, y in { -2.89, 2.89 } do
		p.part("Cover", cf(0, y, 0), v(24, 0.53, 33), color, cloth)
	end
	for i = -2, 2 do
		p.part("Leaves", cf(0.02, i * 0.87, 0), v(23.05, 0.08, 32.04), "bd915f")
	end
	p.disc("Spine", cf(-11.6, 0, 0) * angles(0, math.pi / 2, 0), 33, 6.3, color, cloth)
	for _, side in { -1, 1 } do
		p.part("Gilt", cf(side * 10.61, 3.17, 0), v(0.15, 0.04, 30), "cd9050")
		p.part("Gilt", cf(0, 3.17, side * 14.95), v(21.23, 0.04, 0.15), "cd9050")
		p.disc("Corner", cf(side * 10.61, 3.18, 14.95) * upright, 0.08, 1.08, "e4b876", wood)
	end
end

local function spool(parent: Instance, at: CFrame, color: string)
	local p = parts(parent, at)
	for _, y in { -6.3, 6.3 } do
		p.disc("Flange", cf(0, y, 0) * upright, 1.51, 12.61, "d59c60", wood)
		p.disc("Fillet", cf(0, y * 1.12, 0) * upright, 0.25, 11.74, "fad598", wood)
	end
	p.disc("Winding", upright, 11.42, 10.53, color, cloth)
	for i = -7, 7 do
		local tilt = if i % 3 == 0 then 0.04 else -0.018
		p.disc("Thread", cf(0, i * 0.71, 0) * angles(0, 0, tilt) * upright, 0.19, 10.64, color)
	end
	p.disc("Bobbin", cf(0, 7.19, 0) * upright, 0.08, 3.51, "532e23")
end

-- Relief on the blocks faces the track. Keep it separate from the neon input shapes.
local function block(parent: Instance, at: CFrame, size: number, color: string)
	local p = parts(parent, at)
	p.part("Block", cf(), v(size, size, size), color, wood)
	for _, face in { 0, -math.pi / 2 } do
		local frame = angles(0, face, 0) * cf(0, 0, size / 2)
		p.part("Border", frame, v(size * 0.83, size * 0.83, 0.11), "e2b579", wood)
		p.part("Inset", frame * cf(0, 0, 0.07), v(size * 0.76, size * 0.76, 0.1), color, wood)
		if size > 12 then
			continue
		end
		for i = 0, 4 do
			local petal = frame * angles(0, 0, i * math.pi * 0.4) * cf(0, size * 0.155, 0.135)
			p.oval("Petal", petal, v(size * 0.2, size * 0.25, 0.11), "f4ce87")
		end
		p.oval("Pollen", frame * cf(0, 0, 0.19), v(size * 0.22, size * 0.22, 0.14), "c97d47")
	end
end

local function pennants(parent: Instance, origin: CFrame)
	local p = parts(parent, origin)
	local function knot(i: number)
		return v(-93 + 8.5 * i, 16 + (i - 5) ^ 2 * 0.47, -109 - 4 * i)
	end
	for i = 1, 11 do
		local a, b = knot(i - 1), knot(i)
		p.line("String", a, b, 0.23, "a67948")
		local mid = (a + b) * 0.5
		local frame = cf(mid) * angles(0, 0.42, 0.3 * (i - 5) / 4)
		for _, s in { -1, 1 } do
			local axis = angles(0, math.pi / 2, 0) * angles(0, if s == 1 then math.pi else 0, math.pi)
			p.part(
				"Bunting",
				frame * cf(s * 1.64, -3.33, 0) * axis,
				v(0.27, 6.73, 3.34),
				palette[i % 5 + 1],
				cloth,
				Enum.PartType.Wedge
			)
		end
	end
end

local function plant(parent: Instance, at: CFrame)
	local p = parts(parent, at)
	p.disc("Pot", cf(0, 5, 0) * upright, 10, 15, "bc6949")
	p.disc("Lip", cf(0, 10, 0) * upright, 2.6, 17, "eb975f")
	p.disc("Soil", cf(0, 11, 0) * upright, 0.81, 14, "633830")
	local leaves = { "477453", "79a54e", "58835a", "adc65e" }
	for i = 1, 13 do
		local f = angles(0, i * 2.4, 0) * cf(0, 10, 0) * angles(0, 0, 0.22 + 0.09 * i) * cf(0, 10, 0)
		p.oval("Leaf", f, v(6.81, 23, 0.87), leaves[i % 4 + 1])
		p.oval("Vein", f * cf(0, -0.85, 0.4), v(0.28, 17, 0.16), "96ac51")
	end
end

return function(parent: Instance, origin: CFrame, valley: boolean)
	local bench = Instance.new("Model")
	bench.WorldPivot = origin
	bench.Name = "Workbench"
	bench.Parent = parent
	local p = parts(bench, origin)
	for i = -7, 7 do
		if valley and math.abs(i) <= 1 then
			continue
		end
		p.part("Table", cf(22 * i, -15, -72), v(21.93, 2.43, 251), if i % 2 == 0 then "ad693b" else "bc7644", wood)
	end
	if valley then
		-- The rails cross an open drawer. Keep a solid wooden well under
		-- the descent and leave a lip on either side for the passing toys.
		p.part("DrawerFloor", cf(0, -40, -156), v(68, 2.5, 454), "7d4933", wood)
		for _, side in { -1, 1 } do
			p.part("DrawerWall", cf(side * 24.5, -27, -82), v(16.94, 26, 296), "8d5035", wood)
			p.part("Ledge", cf(side * 24.5, -15, -72), v(16.94, 2.43, 251), "bc7644", wood)
			p.part("Lipping", cf(side * 16.36, -13.72, -72), v(0.68, 0.42, 251), "e6a75c", wood)
		end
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
	local cat = kitten(parent, if valley then origin * cf(0, 4.3, -10) else origin)
	local lastPose = origin
	return function(distance: number, pitch: number, height: number)
		-- The table recedes as we climb; stationary toys and passing rows
		-- share one support plane. Keep the kitten outside this transform.
		local pose = origin * cf(0, -math.max(0, height) * 0.20, 0) * angles(-pitch * 0.46, 0, 0)
		if pose ~= lastPose then
			bench:PivotTo(pose)
			lastPose = pose
		end
		for _, layer in layers do
			local z = (layer.z + distance - 32) % 144 - 112
			-- Bring the next row in from below the table, behind the other scenery.
			local y = math.min(0, (z + 78)) * 0.92
			layer.model:PivotTo(pose * cf(0, y, z - layer.z))
		end
	end,
		cat
end
