--!strict
local Layout = require(script.Parent.Layout)
local parts = require(script.Parent.Parts)
local cf, v, angles = CFrame.new, Vector3.new, CFrame.Angles
local brass, plush, glow = Enum.Material.Metal, Enum.Material.SmoothPlastic, Enum.Material.Neon
local facing = angles(0, math.pi / 2, 0)
local upright = angles(0, 0, math.pi / 2)
export type Ear = { model: Model, pivot: CFrame, rim: Part, inner: Part, velvet: Part, light: PointLight }
type Mount = { model: Model, pivot: CFrame }
export type Coach = {
	body: Model,
	origin: CFrame,
	paint: Layout.Paint?,
	ears: { [number]: Ear },
	wheels: { Mount },
	radius: number,
	tail: Mount,
	bank: number,
	lean: number,
}
local radius = 0.81

local function shell(parent: Instance, wheels: Instance, origin: CFrame, axleX: number, paint: Layout.Paint?)
	-- Move the cheeks and wheel wells inward for a single bucket. Keep the
	-- wheel diameter, seat height and avatar scale the same on both chassis.
	local inset = 3.8 - axleX
	local narrowing = inset * 2
	local rotors: { Mount } = {}
	local ears: { [number]: Ear } = {}
	local p = parts(parent, origin)
	local function layer(name: string, y: number, w: number, h: number, d: number, color: string)
		w -= narrowing
		local z, r = -0.62, 0.94
		p.part(name, cf(0, y, z), v(w - 2 * r, h, d), color)
		for _, side in { -1, 1 } do
			local x = (w / 2 - r) * side
			p.part(name, cf(x + side * r / 2, y, z), v(r, h, d - 2 * r), color)
			for _, e in { -1, 1 } do
				p.disc(name, cf(x, y, z + e * (d / 2 - r)) * upright, h, 2 * r, color)
			end
		end
	end
	layer("Bumper", 1.21, 8.73, 0.68, 7.28, "422b35")
	layer("Coach", 2.06, 8.44, 1.18, 7.04, if paint then paint.shell else "db8b47")
	layer("Moulding", 2.65, 8.61, 0.18, 7.19, "ffdc93")
	layer("Cockpit", 2.73, 7.86, 0.08, 6.53, "533032")
	p.oval("Cowl", cf(0, 2.64, -3.51), v(8.34 - narrowing, 1.51, 2.01), if paint then paint.top else "ffbc61")
	p.oval("Boot", cf(0, 2.37, 2.53), v(7.86 - narrowing, 1.57, 1.35), if paint then paint.top else "ffbe6a")
	p.oval("Rim", cf(0, 2.77, 2.46), v(7.7 - narrowing, 0.98, 1.18), "ffda91")
	for _, side in { -1, 1 } do
		p.oval(
			"Wing",
			cf(side * (3.79 - inset), 2.74, -0.24),
			v(0.84, 1.27, 5.42),
			if paint then paint.top else "ffbd69"
		)
		p.line("Trim", v(side * (3.76 - inset), 3.1, 1.85), v(side * (3.76 - inset), 3.14, -2.79), 0.17, "ffe4ad")
		p.oval("Rivet", cf(side * (3.41 - inset), 2.24, 2.95), v(0.23, 0.23, 0.2), "955633", brass)
		local x = side * axleX
		for _, z in { -2.76, 1.36 } do
			local model = Instance.new("Model")
			local hub = cf(x, 0.96, z)
			model.Name = "Axle"
			model.WorldPivot = origin * hub
			model.Parent = wheels
			local axle = parts(model, origin * hub)
			axle.disc("Wheel", cf(), 1.12, radius * 2, "362e35", brass)
			axle.disc("Rim", cf(side * 0.54, 0, 0), 0.24, 1.32, "c38450", brass)
			axle.disc("Pin", cf(side * 0.67, 0, 0), 0.13, 0.67, "fbdb8b", brass)
			axle.disc("Crank", cf(side * 0.68, 0.48, 0), 0.12, 0.2, "ffe0a2", brass)
			table.insert(rotors, { model = model, pivot = hub })
		end
		local model = Instance.new("Model")
		model.Name = if side == -1 then "LeftEar" else "RightEar"
		local pivot = cf(side * (3.62 - inset), 2.91, -1.38)
		model.WorldPivot = origin * pivot
		model.Parent = parent
		local fabric = parts(model, origin)
		local ear = cf(side * (4.11 - inset), 4.02, -1.38) * angles(-0.28, -side * 0.3, -side * 0.09)
		local rim = fabric.oval("Ear", ear, v(3.16, 3.48, 0.98), "ffcb88", plush)
		local inner = fabric.oval("InnerEar", ear * cf(0, 0.06, 0.29), v(2.71, 3.01, 0.55), "c37251", plush)
		local velvet = fabric.oval(
			"Velvet",
			ear * cf(0, 0.06, 0.38),
			v(2.46, 2.77, 0.49),
			if paint then paint.velvet else "ed9474",
			plush
		)
		local lamp = cf(side * (2.23 - inset * 0.52), 2.23, 3.02) * angles(-0.22, 0, 0)
		p.disc("Mount", lamp * facing, 0.32, 1.18, "955338", brass)
		p.disc("Bezel", lamp * cf(0, 0, 0.14) * facing, 0.14, 1.05, "ffcf65", brass)
		local glass = p.oval("Lamp", lamp * cf(0, 0, 0.2), v(0.85, 0.85, 0.46), "ffb536", glow)
		p.oval("Core", lamp * cf(0, 0, 0.32), v(0.64, 0.64, 0.29), "fff599", glow)
		local light = Instance.new("PointLight")
		light.Range, light.Brightness, light.Color = 3.4, 1.65, Color3.fromHex("ff8221")
		light.Parent = glass
		ears[side] = { model = model, pivot = pivot, rim = rim, inner = inner, velvet = velvet, light = light }
		p.part("EndCap", cf(side * (3.12 - inset), 1.17, 3.04), v(0.24, 0.66, 0.1), "b97844", brass)
	end
	p.disc("Socket", cf(0, 2.16, 3.17) * facing, 0.27, 0.71, "844444", brass)
	local last = v(0, 2.16, 3.2)
	local tail = Instance.new("Model")
	local socket = cf(last)
	tail.Name = "MouseTail"
	tail.WorldPivot = origin * socket
	tail.Parent = parent
	local cord = parts(tail, origin)
	for i = 1, 14 do
		local t = i / 14
		local at = v(0.66 * math.sin(t * math.pi * 1.5), 2.16 - 0.85 * t, 3.2 + t * 2.8)
		local width = 0.47 - 0.14 * t
		cord.line("Tail", last, at, width, "f28188")
		cord.oval("Tail", cf(at), v(width, width, width), "f28188")
		last = at
	end
	return ears, rotors, { model = tail, pivot = socket }
end

local function bucket(parent: Instance, at: CFrame, color: string)
	local p = parts(parent, at)
	p.oval("Cushion", cf(0, 0.08, 0), v(3.45, 0.7, 2.38), "432c35", plush)
	local back = cf(0, 0.79, 0.88) * angles(0.17, 0, 0)
	p.oval("Seat", back, v(3.15, 1.97, 1.18), "3a2633", plush)
	p.oval("Piping", back * cf(0, 0.2, -0.08), v(3.19, 1.62, 1.08), color)
	p.oval("Headrest", back * cf(0, 0.14, 0.03), v(3.06, 1.48, 1.13), "58404a", plush)
	p.oval("Back", back * cf(0, -0.11, 0.23), v(2.65, 1.49, 0.94), "43303a")
	for i = -1, 1 do
		p.oval("Stitch", back * cf(i * 0.49, -0.02, 0.67 - i * i * 0.036), v(0.042, 0.59, 0.05), "976d56")
	end
end

local function chassis(parent: Instance, origin: CFrame, axle: number, side: number?): Coach
	local cart = Instance.new("Model")
	local paint = if side then Layout.paint[side] else nil
	local suffix = if side then tostring(side) else ""
	cart.WorldPivot = origin
	cart.Name = "Cart" .. suffix
	cart.Parent = parent
	local wheels = Instance.new("Folder")
	wheels.Name = "Wheels" .. suffix
	wheels.Parent = parent
	local ears, rotors, tail = shell(cart, wheels, origin, axle, paint)
	return {
		body = cart,
		origin = origin,
		paint = paint,
		ears = ears,
		wheels = rotors,
		radius = radius,
		tail = tail,
		bank = math.rad(7),
		lean = if side then 0 else math.rad(3.2),
	}
end

return function(parent: Instance, origin: CFrame, layout: Layout.CrossSection)
	local coaches: { Coach } = {}
	for i, x in layout.beds do
		table.insert(coaches, chassis(parent, origin * cf(x, 0, 0), layout.axle, if layout.split then i else nil))
	end
	local left, right = coaches[1], coaches[#coaches]
	local offset = if layout.split then 0 else 1.96
	local first = left.origin * cf(-offset, 2.75, 0.4)
	local second = right.origin * cf(offset, 2.75, 0.4)
	bucket(left.body, first, if layout.split then Layout.paint[1].text else "ff9626")
	bucket(right.body, second, if layout.split then Layout.paint[2].text else "53ecff")
	return first, second, coaches
end
