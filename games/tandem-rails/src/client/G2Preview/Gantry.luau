--!strict
-- A short, close flight of toy timber frames followed by open air. Reuse the
-- same four arches on the approach to the lift and at the foot of the dive.
local Transport = require(game:GetService("ReplicatedStorage").Shared.RhythmTransport)
local parts = require(script.Parent.Parts)
local cf, v = CFrame.new, Vector3.new
local front = CFrame.Angles(0, math.pi / 2, 0)
local wood, brass = Enum.Material.Wood, Enum.Material.Metal
local paint = { "286266", "c95235", "cf8830", "286266" }

local function arch(parent: Instance, edge: number, index: number)
	local frame = Instance.new("Model")
	frame.Name = "TimberArch"
	frame.WorldPivot = cf()
	local p = parts(frame, cf())
	local x, h = edge + 6, 34
	local color = paint[index]
	p.part("Sill", cf(0, -4, 0), v(2 * x + 6, 2.2, 4.5), "914928", wood)
	p.part("Lintel", cf(0, h, 0), v(2 * x + 7.5, 4.3, 5), color, wood)
	p.part("Top", cf(0, h + 2.5, 0), v(2 * x + 9, 0.92, 5.5), "fcc05b", wood)
	for _, side in { -1, 1 } do
		local col = x * side
		p.part("Column", cf(col, (h - 5) / 2, 0), v(4.2, h + 3, 4), color, wood)
		for _, y in { 1, h - 5 } do
			p.part("Band", cf(col, y, 0), v(4.7, 1.4, 4.5), "ffd186", wood)
		end
		p.line("Knee", v(col, h - 12, 0), v(side * (x - 12), h, 0), 2.2, "ae5928", wood)
		p.disc("Peg", cf(col, h, 2.6) * front, 0.95, 2.8, "f6bf62", brass)
		p.disc("Screw", cf(col, h, 3.1) * front, 0.24, 1.4, "804325", brass)
		p.part("Reflector", cf(col, 7, 2.04), v(1, 6, 0.16), "ffdd87", Enum.Material.Neon)
	end
	frame.Parent = parent
	local partsInFrame = frame:GetChildren()
	local opacity = -1
	return function(offset: number, at: (number) -> CFrame)
		local strength = if offset < -3 then 0 else math.clamp((23 - offset) / 6, 0, 1)
		if strength ~= opacity then
			opacity = strength
			for _, member in partsInFrame do
				(member :: BasePart).Transparency = 1 - strength
			end
		end
		if strength > 0 then
			frame:PivotTo(at(offset))
		end
	end
end

return function(parent: Instance, edge: number, clock: Transport.Clock)
	local arches, exits = {}, {}
	for i = 1, #paint do
		arches[i] = arch(parent, edge, i)
	end
	for _, section in clock.track.sections do
		if section.id == "Climb" or section.id == "Junction" or section.id == "Escape" or section.id == "Porcelain" then
			table.insert(exits, section.beat)
		end
	end
	return function(beat: number, at: (number) -> CFrame, reduced: boolean)
		local remaining = math.huge
		if not reduced then
			for _, exit in exits do
				if exit >= beat - 3 then
					remaining = exit - beat
					break
				end
			end
		end
		for i, place in arches do
			place(remaining - 2 * (#arches - i), at)
		end
	end
end
