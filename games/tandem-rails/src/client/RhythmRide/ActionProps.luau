--!strict
-- Toys at the scale of the wheels. Red thread blocks a path, brass stores
-- a launch and the teal side of the bridge is open at ground level.
local Parts = require(script.Parent.Parts)
local Map = require(game:GetService("ReplicatedStorage").Shared.RhythmActionCourse)
local cf, rot, v = CFrame.new, CFrame.Angles, Vector3.new
local wood, metal, neon = Enum.Material.Wood, Enum.Material.Metal, Enum.Material.Neon
local upright = rot(0, 0, math.pi / 2)
local face = rot(0, math.pi / 2, 0)
local gold, cream = "ffb128", "fff2ba"
type Kit = typeof(Parts(workspace, cf()))
local function spool(p: Kit, width: number)
	local dia = Map.low
	local y = dia / 2
	p.disc("Winding", cf(0, y, 0), width, dia - 0.38, "d9343d", Enum.Material.Fabric)
	for j = -3, 3 do
		p.disc(
			"Thread",
			cf(j * width * 0.106, y, 0),
			width * 0.075,
			dia - 0.25,
			if j % 3 == 0 then "ffe5af" else "ff5051"
		)
	end
	for _, sign in { -1, 1 } do
		local x = sign * (width / 2 - 0.2)
		p.disc("Flange", cf(x, y, 0), 0.58, dia, "e79f4a", wood)
		p.disc("Axis", cf(x + sign * 0.34, y, 0), 0.35, 1.26, "722d30", metal)
	end
end

local function paw(p: Kit, width: number)
	local w = width / 9
	p.oval("Fur", cf(0, 0.49, -1), v(width, 3.6, 5.4), "fbe2c8", Enum.Material.Fabric)
	p.oval("Pad", cf(0, 0.65, 1.28), v(w * 3.6, 1.74, 1.1), "e4677d")
	for i = 1, 4 do
		local x = (i - 2.5) * 2.12 * w
		local y = if i == 2 or i == 3 then 1.47 else 1.08
		p.oval("Toe", cf(x, y, 0.64), v(2.65 * w, 2.36, 2.95), "fff0d1", Enum.Material.Fabric)
		p.oval("Bean", cf(x, y + 0.25, 1.92), v(1.71 * w, 1.28, 0.76), "ff8e97")
	end
end

local function crate(p: Kit)
	for layer = 0, 1 do
		local block = cf(0, 2.9 + layer * 5.8, 0) * rot(0, layer * -0.08, 0)
		p.part("Parcel", block, v(12.1, 5.8, 5), if layer == 0 then "a32a35" else "d74a37", wood)
		for _, sign in { -1, 1 } do
			p.part("Brace", block * cf(0, sign * 2.46, 0), v(12.52, 0.82, 5.58), "ed9458", wood)
			p.part("Band", block * cf(sign * 4.91, 0, 0), v(0.77, 5.84, 5.73), "82384a", metal)
			p.part("Brace", block * cf(0, 0, 2.57) * rot(0, 0, 0.44 * sign), v(10, 0.75, 0.36), "ffc283", wood)
			for _, y in { -2.31, 2.31 } do
				p.disc("Bolt", block * cf(sign * 4.91, y, 2.9) * face, 0.12, 0.42, gold, metal)
			end
		end
	end
end

local function spring(p: Kit, at: CFrame)
	for j = 0, 3 do
		p.disc("Spring", at * cf(0, j * 0.48, 0) * upright, 0.26, 3.9, if j % 2 == 0 then "3b626f" else "8beeef", metal)
	end
end
local function pad(p: Kit, at: CFrame, width: number, tint: string)
	p.part("Bed", at, v(width, 0.61, 20.4), "834527", wood)
	p.part("Enamel", at * cf(0, 0.37, 0), v(width - 0.4, 0.23, 19.85), tint)
	for i = -3, 3 do
		p.part("Grip", at * cf(0, 0.53, i * 2.4), v(width - 1.6, 0.19, 1.05), gold, metal)
	end
	for _, sign in { -1, 1 } do
		p.part("Lip", at * cf(sign * (width / 2 - 0.16), 0.43, 0), v(0.42, 0.34, 20.4), cream, neon)
		p.part("Buffer", at * cf(0, 0.54, sign * 9.59), v(width, 0.27, 0.86), "ffcf42")
	end
end

local function rocker(p: Kit, sign: number, lane: number)
	local x = sign * lane
	p.part("Seesaw", cf(0, 0.39, 0), v(21.9, 0.82, 3.5), "d38836", wood)
	p.disc("Fulcrum", cf(0, 0.23, 0) * face, 4.6, 3.15, "597780", metal)
	p.disc("Pin", cf(0, 0.23, 2.35) * face, 0.21, 2.1, gold, metal)
	pad(p, cf(x, 0.34, 0), 7.35, if sign < 0 then "bb2641" else "1856aa")
	p.part("Launcher", cf(-x, 0.18, 0), v(7.3, 0.63, 7.6), "6ed3cc", metal)
	for _, z in { -5.4, 5.4 } do
		spring(p, cf(x, -1.3, z))
	end
end

local function ramp(p: Kit)
	spring(p, cf(0, -0.84, 4.8))
	spring(p, cf(0, -0.28, -4.8))
	pad(p, cf(0, 0.87, 0) * rot(0.108, 0, 0), 10.35, "b85b1f")
end

local function arch(p: Kit, x: number)
	local y = 7.25 + Map.clearance
	for _, sign in { -1, 1 } do
		local post = cf(x + sign * 6, y * 0.5, 0)
		p.part("Portal", post, v(1.1, y, 3.8), "136061", wood)
		p.part("Trim", post * cf(0, 0, 2), v(0.34, y, 0.18), "6fffe1", neon)
		p.part("Foot", post * cf(0, 0.65 - y * 0.5, 0), v(1.64, 1.48, 4.19), "33a99a")
		p.part("FencePost", cf(-x + sign * 5.5, Map.fence / 2, 0), v(1.1, Map.fence, 2), "762737", wood)
	end
	p.part("Lintel", cf(x, y + 0.8, 0), v(14.6, 1.6, 4), "158577", wood)
	p.part("Trim", cf(x, y + 0.35, 2.04), v(12.34, 0.3, 0.2), "92ffe1", neon)
	p.part("Canopy", cf(x, y + 1.88, 0), v(15.65, 0.74, 5.1), "41c6b1")
	for i = 0, 2 do
		p.part(
			"Fence",
			cf(-x, Map.fence - 0.66 - i * 1.64, 0),
			v(12.5, 1.32, 1.21),
			if i == 1 then "c3373d" else "ef503b",
			wood
		)
	end
	for i = -2, 2 do
		p.part("Stripe", cf(-x + i * 2.43, Map.fence - 0.66, 0.65) * rot(0, 0, -0.48), v(1.13, 1.44, 0.12), "fff1c4")
	end
end

local function cheese(p: Kit)
	p.disc("Rind", cf() * upright, 2.56, 4.65, "ef9514")
	p.disc("Top", cf(0, 1.28, 0) * upright, 0.23, 4.62, "ffdf4c")
	p.disc("Glow", cf(0, -1.31, 0) * upright, 0.14, 4.84, "ffda38", neon)
	for i = 0, 4 do
		local theta = i * 2 * math.pi / 5
		local base = rot(0, theta, 0)
		p.disc("Hole", base * cf(0, (i % 2) * 0.69 - 0.36, 2.3) * face, 0.09, 0.94, "ae571b")
		p.disc("Hole", base * cf(0, 1.41, 1.42) * upright, 0.07, 0.7, "dc7c0c")
	end
	local light = Instance.new("PointLight")
	light.Color, light.Brightness, light.Range = Color3.fromHex("ffca42"), 1.5, 11
	light.Parent = p.oval("Core", cf(), v(0.5, 0.5, 0.5), gold)
end

return function(root: Instance, kind: string, sign: number, split: boolean, laneX: number)
	local function model(name: string)
		local item = Instance.new("Model")
		item.Name = name
		item.WorldPivot = cf()
		item.Parent = root
		return item, Parts(item, cf())
	end
	local body, p = model(kind)
	if kind == "crate" then
		crate(p)
	elseif kind == "arch" then
		arch(p, sign * laneX)
	elseif kind == "ramp" then
		ramp(p)
	elseif kind == "rocker" then
		rocker(p, sign, laneX)
	elseif kind == "paw" then
		paw(p, if split then 9.6 else 24.8)
	else
		spool(p, if split then 7.8 else 24.5)
	end
	local prize: Model? = nil
	if kind == "arch" or kind == "vault" then
		local item, kit = model("Cheese")
		cheese(kit)
		prize = item
	end
	return body, prize
end
