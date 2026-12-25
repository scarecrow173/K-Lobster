--!strict
local shared = game:GetService("ReplicatedStorage").Shared
local Transport = require(shared.RhythmTransport)
local path = require(script.Parent.Parent.RhythmPath)
local parts = require(script.Parent.Parts)
local Layout = require(script.Parent.Layout)
local signals = require(script.Parent.Signals)
local gantry = require(script.Parent.Gantry)
local dropRails = require(script.Parent.DropRails)
local cf, v = CFrame.new, Vector3.new
local wood, metal, neon = Enum.Material.Wood, Enum.Material.Metal, Enum.Material.Neon
local timber = { "925335", "a56643", "865138", "aa6940", "965d44" }
local colors = {
	Climb = "a1ffac",
	Drop = "ffe56e",
	Junction = "acd6ff",
	Pounce = "ff925c",
	Escape = "a5ecff",
	["Tea cups"] = "a3ffda",
	Return = "ffdc80",
}
local dark = Color3.fromHex("613c30")
local behind, detailed, middle, ahead = 3, 6, 14, 38

-- Every part has one destination per frame. Moving the entire model first
-- would move the rails, shims and supports twice and dirty their bounds twice.
type Move = (Part, CFrame) -> ()
local function batch()
	local members: { BasePart } = {}
	local poses: { CFrame } = {}
	local function move(part: Part, to: CFrame)
		table.insert(members, part)
		table.insert(poses, to)
	end
	local function flush()
		workspace:BulkMoveTo(members, poses, Enum.BulkMoveMode.FireCFrameChanged)
		table.clear(members)
		table.clear(poses)
	end
	return move, flush
end

-- A turn changes the length of the inside and outside rail differently.
-- Join their actual endpoints, not just the midpoints of the sleepers.
local function beam(move: Move, part: Part, from: Vector3, to: Vector3, up: Vector3)
	local size = part.Size
	local length = (to - from).Magnitude + 0.19
	if math.abs(size.Z - length) > 0.12 then
		part.Size = v(size.X, size.Y, length)
	end
	move(part, CFrame.lookAt((from + to) * 0.5, to, up))
end

local function span(parent: Instance, layout: Layout.CrossSection, length: number, beats: number, index: number)
	local edge = layout.edge
	local close = beats == 0.5
	local model = Instance.new("Model")
	model.Name = if close then "RailSpan" else "Viaduct"
	model.WorldPivot = cf()
	local p = parts(model, cf())
	local beds = {}
	local gauge = if layout.split then { -layout.axle, layout.axle } else layout.rails
	for _, center in layout.beds do
		local rails = {}
		for _, x in gauge do
			local outer = math.abs(center + x) == edge
			if beats == 2 and not outer and not layout.split then
				continue
			end
			local base = if close or outer then p.part("Stringer", cf(), v(1.75, 2.5, length), "633828", wood) else nil
			local rail = p.part("Rail", cf(), v(0.72, 0.58, length), "ddc9b7", metal)
			local polish = if close then p.part("Polish", cf(), v(0.14, 0.045, length), "fff2d0") else nil
			table.insert(rails, { x = x, base = base, rail = rail, polish = polish })
		end

		local ties = {}
		for j = 1, (if beats == 2 then 0 else 4) do
			ties[j] = p.part(
				"Sleeper",
				cf(),
				v(layout.deckWidth + 2, 0.86, if close then 2.32 else 3.1),
				timber[(index + j) % #timber + 1],
				wood
			)
		end
		local deck = if beats == 2 then p.part("Deck", cf(), v(layout.deckWidth, 1.6, length), "965d44", wood) else nil
		table.insert(beds, { x = center, deck = deck, ties = ties, rails = rails })
	end
	local fixed = {}
	local function attach(part: Part)
		table.insert(fixed, { part = part, offset = part.CFrame })
		return part
	end
	attach(p.part("Crossbeam", cf(0, -4.15, 0), v(2 * edge + 3, 1.5, 2), "714333", wood))
	local lights, feet = {}, {}
	for _, side in { -1, 1 } do
		if not close or index % 2 == 0 then
			feet[side] = p.part("Trestle", cf(), v(2.3, 512, 2.3), "814c34", wood)
			attach(p.line("Brace", v(side * 9, -5, 0), v(-side * 9, -24, 0), 1.2, "704130", wood))
		end
		if close then
			attach(p.part("Socket", cf(side * (edge + 1), -0.66, 0), v(1.22, 0.97, 2.3), "754335", metal))
			table.insert(
				lights,
				attach(p.part("ApproachLight", cf(side * (edge + 1), -0.06, 0), v(0.86, 0.33, 1.9), "613c30", neon))
			)
		end
	end
	model.Parent = parent
	return {
		model = model,
		beds = beds,
		fixed = fixed,
		split = layout.split,
		count = 0,
		lights = lights,
		feet = feet,
	}
end

type Span = typeof(span(workspace, Layout.forMode("G-2"), 11, 0.5, 1))
local function place(move: Move, piece: Span, a: CFrame, b: CFrame, count: number, tint: Color3)
	local up = a.UpVector + b.UpVector
	local pose = CFrame.lookAt((a.Position + b.Position) * 0.5, b.Position, up)
	if piece.split then
		pose = Layout.crossbar(pose)
	end
	piece.model.WorldPivot = pose
	for _, part in piece.fixed do
		move(part.part, pose * part.offset)
	end
	for side, leg in piece.feet do
		move(leg, cf(pose * v(9 * side, -4, 0) - v(0, leg.Size.Y / 2, 0)))
	end
	for _, bed in piece.beds do
		local entry, exit = Layout.bed(a, bed.x), Layout.bed(b, bed.x)
		for _, r in bed.rails do
			local left, right = entry * v(r.x, -0.1, 0), exit * v(r.x, -0.1, 0)
			beam(move, r.rail, left, right, up)
			if r.base then
				beam(move, r.base, left - a.UpVector * 2.25, right - b.UpVector * 2.25, up)
			end
			if r.polish then
				local shine = v(-0.2, 0.31, 0)
				beam(move, r.polish, left + a:VectorToWorldSpace(shine), right + b:VectorToWorldSpace(shine), up)
			end
		end
		if bed.deck then
			local offset = v(0, -1.2, 0)
			beam(move, bed.deck, entry * offset, exit * offset, up)
		end
		for j, tie in bed.ties do
			if count ~= piece.count then
				tie.Transparency = if j > count then 1 else 0
			end
			if j <= count then
				move(tie, entry:Lerp(exit, (j - 0.5) / count) * cf(0, -1, 0))
			end
		end
	end
	piece.count = count
	for _, lamp in piece.lights do
		if lamp.Color ~= tint then
			lamp.Color = tint
		end
	end
end

return function(parent: Instance, layout: Layout.CrossSection, clock: Transport.Clock)
	local edge = layout.edge
	local route = path(clock)
	local length = route.course.studsPerBeat
	local beacons = signals(parent, edge, clock, route.course.drops)
	local bridges = gantry(parent, edge, clock)
	local move, flush = batch()
	local reflectors = dropRails(parent, edge, route.course.drops, move, function(part, a, b, up)
		beam(move, part, a, b, up)
	end)
	local function pool(total: number, beats: number)
		local spans = {}
		for i = 1, total / beats do
			spans[i] = span(parent, layout, length * beats, beats, i)
		end
		return spans
	end
	local near = pool(behind + detailed, 0.5)
	local mid = pool(middle - detailed, 1)
	local far = pool(ahead - middle, 2)
	local tiesPerSpan = {}
	for slot = 0, clock.beats * 2 - 1 do
		local id = clock.section(clock.slot(slot)).id
		local gap = route.course.atBeat((slot + 1) / 2) - route.course.atBeat(slot / 2)
		tiesPerSpan[slot] = if gap < 5
			then 1
			elseif id == "Drop" or id == "Pounce" or id == "Claws" then 4
			elseif id == "Climb" or id == "Tea cups" then 2
			else 3
	end
	local function crossAt(offset: number)
		return Layout.crossbar(route.at(offset))
	end
	local supports = if layout.split then crossAt else route.at
	local function draw(t: number, anchor: CFrame, reduced: boolean, burstAt: number?)
		local beat = route.update(t, anchor, reduced, burstAt)
		local warning, _, phase = route.course.warning(t)
		local light = if warning
			then dark:Lerp(
				Color3.fromHex(colors[warning]),
				if reduced then 0.66 else 0.32 + 0.68 * (1 - (phase or 0)) ^ 2
			)
			else dark
		local base = math.floor(beat)
		local pose = route.at(base - behind - beat)
		for n = 2 * (base - behind), 2 * (base + detailed) - 1 do
			local offset = n / 2 - beat
			local nextPose = route.at(offset + 0.5)
			local tint = if offset >= 0 and offset < 7 and n % 2 == 0 then light else dark
			place(move, near[n % #near + 1], pose, nextPose, tiesPerSpan[n] or 3, tint)
			pose = nextPose
		end
		for n = base + detailed, base + middle - 1 do
			local nextPose = route.at(n + 1 - beat)
			place(move, mid[n % #mid + 1], pose, nextPose, 4, dark)
			pose = nextPose
		end
		-- Keep distant piers anchored to the same even beats when the pool wraps.
		local start = math.floor((base + middle) / 2)
		for n = start, start + #far - 1 do
			local nextPose = route.at(2 * n + 2 - beat)
			place(move, far[n % #far + 1], pose, nextPose, 4, dark)
			pose = nextPose
		end
		reflectors(beat, supports, reduced)
		flush()
		beacons(route.ride.motion, supports, reduced)
		bridges(beat, supports, reduced)
	end
	return { draw = draw, at = route.at, course = route.course, ride = route.ride }
end
