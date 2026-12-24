--!strict
local ContentProvider = game:GetService("ContentProvider")
local RunService = game:GetService("RunService")
local parts = require(script.Parent.Parts)
local cf, v, angles = CFrame.new, Vector3.new, CFrame.Angles
local hip = cf(0, 1.18, 0)

-- Both stand-ins are local toys. Neither replaces a Player.Character.
local function toy(parent: Instance, partner: boolean)
	local model = Instance.new("Model")
	model.Name = if partner then "Partner" else "StandIn"
	model.WorldPivot = CFrame.identity
	local p = parts(model, CFrame.identity)
	local cap = if partner then "e7678b" else "403657"
	local rim = if partner then "ffd5c7" else "ffe3ae"
	local color = if partner then "53e5ef" else "ff9338"
	local hoodie = if partner then "318aa1" else "ffba52"
	p.oval("Jacket", cf(0, 0.92, 0), v(2.1, 2.12, 1.53), hoodie, Enum.Material.Fabric)
	p.oval("Hood", cf(0, 1.4, 0.36), v(2.06, 1.21, 1.28), rim, Enum.Material.Fabric)
	p.oval("Face", cf(0, 2.23, -0.13), v(1.76, 1.84, 1.72), "ffca91")
	p.oval("Hair", cf(0, 2.51, 0.05), v(2.16, 1.95, 2.03), cap)
	for i = -3, 3 do
		p.oval("Lock", cf(i * 0.256, 2.09, 0.77 - i * i * 0.048) * angles(0.04, 0, i * 0.063), v(0.57, 1.37, 0.6), cap)
	end
	for _, side in { -1, 1 } do
		p.oval("Sleeve", cf(1.06 * side, 0.95, -0.54) * angles(1.02, 0, 0), v(0.71, 1.81, 0.79), hoodie)
		p.oval("Hand", cf(1.08 * side, 0.75, -1.3), v(0.62, 0.62, 0.64), "ffc896")
		local pivot = cf(side * 0.69, 3.37, 0.05) * angles(0, 0, -side * 0.5)
		p.oval("Tuft", pivot, v(0.56, 0.94, 0.55), rim)
		p.oval("Blush", pivot * cf(0, 0, 0.14), v(0.4, 0.66, 0.33), cap)
		p.disc("Headphones", cf(side * 1.04, 2.39, 0), 0.39, 1.03, rim)
		p.disc("Cup", cf(side * 1.23, 2.39, 0), 0.21, 0.79, cap)
		p.disc("Light", cf(side * 1.34, 2.39, 0), 0.05, 0.58, color, Enum.Material.Neon)
	end
	p.oval("Band", cf(0, 2.45, 0.05), v(2.32, 2.29, 0.45), rim)
	model.Parent = parent
	return model
end

local function seated(model: Model)
	local human = model:FindFirstChildOfClass("Humanoid")
	local root = model:FindFirstChild("HumanoidRootPart")
	assert(human and root and root:IsA("BasePart"), "avatar has no root or humanoid")
	human.DisplayDistanceType = Enum.HumanoidDisplayDistanceType.None
	human.EvaluateStateMachine = false
	root.Anchored = true
	model.PrimaryPart = root
	model.Name = "Rider"
	local pose: { [AnimationConstraint | Motor6D]: CFrame } = {}
	for _, item in model:GetDescendants() do
		if item:IsA("BaseScript") then
			item:Destroy()
		elseif item:IsA("BasePart") then
			item.CanCollide, item.CanQuery, item.CanTouch = false, false, false
		elseif item:IsA("AnimationConstraint") or item:IsA("Motor6D") then
			-- R6 joint axes differ from R15. Express the seated pose in torso space.
			local degrees = if item.Name:match("Hip$") then 82 elseif item.Name:match("Shoulder$") then 54 else nil
			if degrees then
				local axis = item.C0.Rotation
				pose[item] = axis:Inverse() * angles(math.rad(degrees), 0, 0) * axis
			end
		end
	end
	-- The display rig has no animation script. Apply its pose once after assembly.
	RunService.PreSimulation:Once(function()
		if model.Parent then
			for joint, transform in pose do
				joint.Transform = transform
			end
		end
	end)
	return human.RigType.Name
end

return function(
	parent: Instance,
	left: CFrame,
	right: CFrame,
	seat: number,
	load: () -> Model,
	changed: (string, { Model }) -> ()
)
	local first, second = toy(parent, false), toy(parent, true)
	first:PivotTo(left)
	second:PivotTo(right)
	local occupants = { first, second }
	if seat == 0 then
		changed("Toys", occupants)
		return occupants
	end
	local standIn = if seat == 1 then first else second
	local at = if seat == 1 then left else right
	if seat == 2 then
		first.Name = "Partner"
		second.Name = "StandIn"
	end
	local loading = true
	local function fallback()
		if loading and parent.Parent then
			loading = false
			changed("StandIn", occupants)
		end
	end
	task.delay(10, fallback)
	task.spawn(function()
		local avatar: Model? = nil
		local ok, rig = pcall(function()
			local model = load()
			avatar = model
			if not loading or not parent.Parent then
				model:Destroy()
				return nil
			end
			-- Assemble the rig out of view before replacing the visible stand-in.
			local kind = seated(model)
			model:PivotTo(at * cf(0, 0, 48))
			model.Parent = parent
			ContentProvider:PreloadAsync({ model })
			RunService.PreRender:Wait()
			if not loading or not parent.Parent then
				model:Destroy()
				return nil
			end
			model:PivotTo(at * hip)
			return kind
		end)
		if not ok then
			if avatar then
				avatar:Destroy()
			end
			fallback()
		elseif rig then
			loading = false
			standIn:Destroy()
			occupants[seat] = avatar :: Model
			changed(rig, occupants)
		end
	end)
	return occupants
end
