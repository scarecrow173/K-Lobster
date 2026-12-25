--!strict
-- Near-field parallax on the way down. Alternate long and short reflectors
-- on the offbeats, leaving the existing downbeat lamps and lanes clear.
local parts = require(script.Parent.Parts)
local cf, v = CFrame.new, Vector3.new
local wood, metal, neon = Enum.Material.Wood, Enum.Material.Metal, Enum.Material.Neon
local capacity = 48 -- 24 beats, including the bend visible past the lip and the racks behind the car

type Move = (Part, CFrame) -> ()
type Join = (Part, Vector3, Vector3, Vector3) -> ()

local function station(parent: Instance, edge: number, slot: number, move: Move, join: Join)
	local frame = Instance.new("Folder")
	frame.Name = "DropFins"
	local p = parts(frame, cf())
	local tall, short = slot % 4 == 3, slot % 4 == 1
	local lamp = tall or short
	local reach = if tall then 6 elseif short then 3.6 else 1
	local paint = if tall then "1d5360" elseif short then "9f3523" else "82422c"
	for _, side in { -1, 1 } do
		local height = (if tall then 17.7 elseif short then 9.2 else 2.2) * (if lamp and side < 0 then 0.77 else 1)
		local x = (edge + (if short then 6 else 3.25)) * side
		local top = x + side * reach
		p.part("Shoe", cf((edge + 3.4) * side, -1.1, 0), v(if short then 10.2 else 7.6, 1.05, 3.4), "7c4330", wood)
		p.line("Timber", v(x, -3, 0), v(top, height, -2.8), if lamp then 2.45 else 1.35, paint, wood)
		p.part(
			"Brass",
			cf(top, height, -2.8),
			v(if lamp then 3.5 else 2.3, 1.15, if lamp then 4 else 2.4),
			"f8bc56",
			metal
		)
		if lamp then
			p.line("Gusset", v(x + 1.3 * side, -1.5, 0), v((edge - 0.95) * side, -4.8, 0), 1.15, "ac6b3d", wood)
			p.line(
				"Reflector",
				v(x + side * reach * 0.31, height * 0.31, 0.1),
				v(top, height - 1, -1.51),
				0.70,
				"ffd985",
				neon
			)
			p.part("Stripe", cf(top, height + 0.74, -2.8), v(2.6, 0.32, 3.3), "ffedb2", neon)
		end
	end
	local members = frame:GetChildren()
	local fixed = {}
	for _, child in members do
		local part = child :: Part
		table.insert(fixed, { part = part, offset = part.CFrame })
	end
	local function mount(plane: CFrame)
		for _, item in fixed do
			move(item.part, plane * item.offset)
		end
	end
	local guards = {}
	local deck = parts(parent, cf())
	for _, side in { -1, 1 } do
		local rib = deck.part("GuardTimber", cf(), v(1.28, 1.38, 11), "5e3326", wood)
		local cap = deck.part("GuardCap", cf(), v(1.48, 0.34, 11), "ffbe4a", metal)
		table.insert(members, rib)
		table.insert(members, cap)
		table.insert(guards, { rib = rib, cap = cap, x = (edge + 1.38) * side })
	end
	for _, part in members do
		(part :: BasePart).CastShadow = false
		(part :: BasePart).Transparency = 1
	end
	frame.Parent = parent
	local last = 0
	return function(offset: number, strength: number, at: (number) -> CFrame)
		if last ~= strength then
			last = strength
			for _, part in members do
				(part :: BasePart).Transparency = 1 - strength
			end
			-- Clear the old curve when a rack leaves the pool window or the
			-- player switches to a stationary scene in the middle of a turn.
			if strength == 0 then
				mount(cf())
				for _, bar in guards do
					move(bar.rib, cf())
					move(bar.cap, cf())
				end
			end
		end
		if strength == 0 then
			return
		end
		-- Each guard runs from this post to the next. The rail and the
		-- two adjacent guards share the same half-beat endpoints.
		local a, b = at(offset), at(offset + 0.5)
		mount(a)
		for _, bar in guards do
			join(bar.rib, a * v(bar.x, -0.27, 0), b * v(bar.x, -0.27, 0), a.UpVector)
			join(bar.cap, a * v(bar.x, 0.59, 0), b * v(bar.x, 0.59, 0), a.UpVector)
		end
	end
end

return function(parent: Instance, edge: number, drops: { number }, move: Move, join: Join)
	local slots, pieces = {}, {}
	for _, drop in drops do
		for slot = 2 * (drop + 3), 2 * (drop + 25) do
			slots[slot] = true
		end
	end
	for i = 0, capacity - 1 do
		pieces[i] = station(parent, edge, i, move, join)
	end
	return function(beat: number, at: (number) -> CFrame, reduced: boolean)
		local first = math.floor(beat * 2) - 5
		for slot = first, first + capacity - 1 do
			local d = slot / 2 - beat
			local strength = if slots[slot] and not reduced and d > -2.35 then math.clamp((20 - d) / 4, 0, 1) else 0
			pieces[slot % capacity](d, strength, at)
		end
	end
end
