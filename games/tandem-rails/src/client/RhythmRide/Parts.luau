--!strict
-- One local coordinate system per miniature. All shapes are visual only.
local v = Vector3.new
local function new(parent: Instance, origin: CFrame)
	local function part(
		name: string,
		at: CFrame,
		size: Vector3,
		color: string,
		material: Enum.Material?,
		shape: Enum.PartType?
	)
		local p = Instance.new("Part")
		p.Name = name
		p.Anchored = true
		p.CanCollide, p.CanQuery, p.CanTouch = false, false, false
		p.Shape = shape or Enum.PartType.Block
		p.Size, p.CFrame = size, origin * at
		p.Color = Color3.fromHex(color)
		p.Material = material or Enum.Material.SmoothPlastic
		p.CastShadow = material ~= Enum.Material.Neon
		p.Parent = parent
		return p
	end

	local function oval(name: string, at: CFrame, size: Vector3, color: string, material: Enum.Material?)
		local p = part(name, at, size, color, material)
		local mesh = Instance.new("SpecialMesh")
		mesh.MeshType = Enum.MeshType.Sphere
		mesh.Parent = p
		return p
	end

	-- Cylinder axis is local X.
	local function disc(
		name: string,
		at: CFrame,
		depth: number,
		diameter: number,
		color: string,
		material: Enum.Material?
	)
		return part(name, at, v(depth, diameter, diameter), color, material, Enum.PartType.Cylinder)
	end

	local function line(name: string, a: Vector3, b: Vector3, width: number, color: string, material: Enum.Material?)
		local at = CFrame.lookAt((a + b) * 0.5, b) * CFrame.Angles(0, math.pi / 2, 0)
		return disc(name, at, (b - a).Magnitude + width * 0.1, width, color, material)
	end

	return { part = part, oval = oval, disc = disc, line = line }
end

return new
