--!strict
-- A toy room seen from a moving rail. Props sit beside a particular bar,
-- never beside the camera. The window and the cat give a distant horizon.
local Motion = require(game:GetService("ReplicatedStorage").Shared.RhythmMotion)
local Transport = require(game:GetService("ReplicatedStorage").Shared.RhythmTransport)
local props = require(script.Parent.DetourProps)
local parts = require(script.Parent.Parts)
local kitten = require(script.Parent.Kitten)
local toys = require(script.Parent.Toys)
local cf, v, angles = CFrame.new, Vector3.new, CFrame.Angles
local wood = Enum.Material.Wood
local blocks = { "df9651", "cb5751", "317e8a", "e4a443", "7e984e", "9171a2" }

local function group(parent: Instance, name: string)
	local model = Instance.new("Model")
	model.Name = name
	model.WorldPivot = cf()
	model.Parent = parent
	return model
end

-- Objects on the tabletop supply a scale reference below the viaduct.
local function room(parent: Instance)
	local model = group(parent, "Workbench")
	local p = parts(model, cf())
	for i = -18, 18 do
		p.part("Maple", cf(i * 55, -2, -310), v(54.85, 4, 1420), if i % 2 == 0 then "ac663d" else "b66f40", wood)
	end
	for i = -6, 6 do
		p.part("Mullion", cf(i * 148, 236, -530), v(13, 900, 12), "a75f38", wood)
		local left = i * 97 + 9 * math.sin(2 * i)
		local size = 46 + 15 * math.cos(3 * i)
		local z = -402 + 52 * math.cos(2 * i)
		local y = 0
		for j = 0, (i * 7) % 4 do
			p.part(
				"Toy",
				cf(left, y + size / 2, z) * angles(0, 0.24 * math.sin(i * 5 + j), 0),
				v(size, size, size),
				blocks[(i + j) % #blocks + 1],
				wood
			)
			y += size
			size *= 0.88
		end
	end
	for _, y in { 9, 177, 345, 513 } do
		p.part("Lintel", cf(0, y, -530), v(1900, 15, 15), "d78950", wood)
	end
	local upright = angles(0, 0, math.pi / 2)
	for _, side in { -1, 1 } do
		local row = group(model, "Desktop")
		for i = -1, 3 do
			local anchor = cf(side * (62 + i % 3 * 10), 0, -46 * i)
			if i % 3 == 0 then
				toys.plant(row, anchor, true)
			elseif i % 3 == 1 then
				toys.spool(row, anchor * cf(0, 7.2, 0), if side < 0 then "4865a9" else "ab434c", true)
			else
				toys.book(row, anchor * cf(0, 3.14, 0) * angles(0, i * 0.65, 0), "4e807c", true)
				toys.book(row, anchor * cf(0, 9.42, 0) * angles(0, i * 0.2, 0), "c96f40", true)
			end
		end
		row:ScaleTo(2.8)
		for i = 0, 6, 2 do
			local here = cf(side * (67 + 38 * math.sin(i * 3.7)), 1.5, 95 - 47 * i)
			local shade = blocks[(side * i) % #blocks + 1]
			p.disc("Button", here * upright, 3, 24, shade)
			p.disc("ButtonRim", here * cf(0, 1.6, 0) * upright, 0.35, 19, "e2b079")
			p.disc("ButtonFace", here * cf(0, 1.85, 0) * upright, 0.3, 17, shade)
			for _, a in { -1, 1 } do
				for _, b in { -1, 1 } do
					p.disc("Eyelet", here * cf(a * 3, 2.06, b * 3) * upright, 0.3, 2.36, "633830")
				end
			end
		end
	end
	return model
end

local function shelf(parent: Instance, index: number, scene: string?, side: number)
	local deck = group(parent, if scene then "PassingScene" else "PassingToys")
	local p = parts(deck, cf())
	p.part("Platform", cf(0, -1.25, 0), v(35, 2.5, 38), "dd9859", wood)
	p.part("Lip", cf(0, -3.65, 0), v(33.5, 2.3, 36), "934a34", wood)
	for _, s in { -1, 1 } do
		p.part("Leg", cf(12 * s, -259, 0), v(6, 512, 8), "a96438", wood)
		p.line("Brace", v(14 * s, -4, 0), v(0, -26, 0), 2.6, "854431", wood)
	end
	if scene then
		props.shelf(deck, scene, index, side)
		return deck
	end
	local choice = index % 5
	if choice == 1 then
		toys.book(deck, cf(0, 3.14, 0) * angles(0, -0.11, 0), "254568")
		toys.book(deck, cf(0, 9.42, 0) * angles(0, 0.08, 0), "773339")
		toys.spool(deck, cf(3, 19.7, 2), "426190")
	elseif choice == 2 then
		toys.plant(deck, cf())
		toys.block(deck, cf(-8, 5, 10) * angles(0, 0.18, 0), 10, "d09738")
	elseif choice == 3 then
		toys.block(deck, cf(1, 11, 0) * angles(0, 0.18, 0), 22, "dfa257")
		toys.block(deck, cf(-3, 30, 0) * angles(0, -0.22, 0), 16, "98ad52")
		toys.block(deck, cf(0, 44, 1) * angles(0, 0.25, 0), 12, "ce5543")
	elseif choice == 4 then
		toys.block(deck, cf(-4, 8, -3) * angles(0, -0.24, 0), 16, "33847e")
		toys.spool(deck, cf(6, 7.3, 10), "bf4343")
	else
		toys.plant(deck, cf())
		-- Put the second pot on the outside edge on both banks. Its leaves
		-- extend past the platform and must never reach the note corridor.
		toys.plant(deck, cf(10 * side, 0, -8), true)
	end
	return deck
end

return function(parent: Instance, origin: CFrame, clock: Transport.Clock)
	local bench = room(parent)
	local flags = group(parent, "Flags")
	toys.pennants(flags, cf())
	local layout = clock.track.layout
	local detour = clock.track.legs[2]
	local entry = if detour then detour.beat else math.huge
	local exit = if detour then clock.track.legs[3].beat else math.huge
	local chase = detour and detour.song == "boss"
	local dresser = if detour and detour.song == "cupboard" then group(parent, "Dresser") else nil
	if dresser then
		props.dresser(dresser)
	end
	local shelves, visitors, active = {}, {}, {}
	local park = origin * cf(0, -320, 500)
	for i = 1, 10 do
		local side = if i % 2 == 1 then -1 else 1
		local index = i + layout.decoration
		shelves[i] = shelf(parent, index, nil, side)
		active[i] = shelves[i]
		if detour then
			visitors[i] = shelf(parent, index, detour.song, side)
			visitors[i]:PivotTo(park)
		end
	end
	local function place(index: number, beat: number, pose: CFrame)
		local deck = if beat >= entry and beat < exit then visitors[index] else shelves[index]
		if deck ~= active[index] then
			active[index]:PivotTo(park)
			active[index] = deck
		end
		deck:PivotTo(pose)
	end
	local cat = kitten(parent, origin)
	local rest = cat:GetPivot()
	local plush = parts(cat, rest)
	plush.oval("Shoulder", cf(0, -61, -15), v(118, 107, 92), "393143", Enum.Material.Fabric)
	plush.oval("Chest", cf(-1, -59, 12), v(70, 88, 60), "ffe8c9", Enum.Material.Fabric)
	plush.oval("Arm", cf(-43, -22, 21) * angles(-0.51, 0, 0.46), v(34, 87, 34), "383141", Enum.Material.Fabric)
	local perch = group(parent, "Perch")
	local base = parts(perch, cf())
	base.part("Stool", cf(0, -251, 0), v(95, 500, 82), "905637", wood)
	base.part("Cushion", cf(), v(106, 18, 99), "993c4a", Enum.Material.Fabric)
	local recoil = cf()
	local function react(delta: CFrame)
		recoil = delta
		cat:PivotTo(rest * recoil)
	end
	local still = false
	local lastScene = false
	local function draw(ride: Motion.State, at: (number) -> CFrame, reduced: boolean)
		local beat = ride.beat
		local visiting = beat >= entry and beat < exit
		if reduced and still and lastScene == visiting then
			return
		end
		still, lastScene = reduced, visiting
		local u = if reduced
			then (if visiting then 1 else 0)
			else math.clamp(math.min((beat - entry + 12) / 12, (exit + 4 - beat) / 12), 0, 1)
		local weight = u * u * (3 - 2 * u)
		local grade = if reduced then 0 else ride.pitch
		local height = if reduced then 65 else math.max(0, ride.height + 76)
		local heading = if reduced then 0 else ride.yaw
		local dive = if reduced then 0 else ride.chase
		local ground = origin
			* cf(0, -43 - height * 0.76, 0)
			* angles(math.min(-(0.5 + 0.47 * dive) * grade, height * 0.0026), 0, 0)
			* angles(0, heading * 0.42, 0)
		bench:PivotTo(ground)
		local distant = origin * angles(-grade * (0.56 + 0.29 * dive), heading * 0.18, 0)
		flags:PivotTo(distant * cf(-24, -9 - height * 0.1, -76))
		local leap = if chase and not reduced then weight * math.max(0, math.cos(beat * math.pi / 4)) ^ 4 else 0
		if dresser then
			dresser:PivotTo(distant * cf(0, -420 * (1 - weight) - height * 0.12, -374))
		end
		local back = if dresser then weight * 229 else 0
		local advance = if chase then weight * 36 + leap * 15 else 0
		rest = distant
			* cf(97 + back - advance * 0.29, 12 - height * (0.19 - weight * 0.12) + leap * 6, -235 + advance)
			* angles(0, 0, leap * 0.07)
		perch:PivotTo(cf(rest.Position) * cf(0, -100, -15))
		cat:PivotTo(rest * recoil)
		if reduced then
			-- Keep the shelves off the moving track, including when the player
			-- changes the motion preference halfway through a turn.
			for i = 1, #shelves do
				local side = if i % 2 == 1 then -1 else 1
				place(i, beat, origin * cf(side * 63, -25, -28 - i * 24))
			end
			return
		end
		local start = math.floor((beat + 2) / 2)
		for n = start, start + #shelves - 1 do
			local offset = n * 2 - beat
			local side = if n % 2 == 0 then -1 else 1
			local track = at(offset)
			local forward = track.LookVector * v(1, 0, 1)
			local level = CFrame.lookAt(track.Position, track.Position + forward)
			local y = -14
				- math.min(80, height * 0.18)
				+ 12 * dive
				- math.max(0, offset - 9) * 11
				+ 7 * math.sin(n * 0.74)
			local x = side * (40 - 6 * dive + 5 * math.sin(n * 7.5) + math.max(0, offset - 3))
			place(n % #shelves + 1, n * 2, level * cf(x, y, 0) * angles(0, -side * 0.14, 0))
		end
	end
	return draw, react
end
