--!strict
local shared = game:GetService("ReplicatedStorage").Shared
local Chart = require(shared.RhythmChart)
local compile = require(shared.RhythmRailFrame)
local Layout = require(script.Parent.Layout)
local signs = require(script.Parent.RailSigns)
local Cart = require(script.Parent.Cart)
local track = require(script.Parent.Track)
local cf, v = CFrame.new, Vector3.new
local Transport = require(shared.RhythmTransport)
local Coaster = require(script.Parent.Coaster)
local Course = require(shared.RhythmCourse)

-- Upper bound for both banks. A corner at distance x from the axle can
-- rise by at most |x| times the turn angle in radians.
local function topSlope(eye: Vector3, rider: Model, pivotX: number, bank: number): number
	local slope = math.huge
	for _, part in rider:GetDescendants() do
		if not part:IsA("BasePart") or part.Transparency == 1 then
			continue
		end
		local half = part.Size / 2
		for _, x in { -half.X, half.X } do
			for _, y in { -half.Y, half.Y } do
				for _, z in { -half.Z, half.Z } do
					local offset = eye - part.CFrame * v(x, y, z)
					if offset.Z > 0 then
						slope = math.min(slope, (offset.Y - math.abs(eye.X - offset.X - pivotX) * bank) / offset.Z)
					end
				end
			end
		end
	end
	return slope
end

-- Assign a shape to successive non-overlapping windows before the song starts.
-- Inactive models are detached. The pool itself owns them until teardown.
type Piece = { model: Model, through: number, frame: number, strips: { BasePart } }
local function pool(cues: Model, horizon: number)
	local pieces: { Piece } = {}
	local groups: { [string]: { Piece } } = {}
	local tickId = 0
	local function reserve(key: string, first: number, last: number, build: (Model) -> ())
		local group = groups[key] or {}
		groups[key] = group
		for _, piece in group do
			if (first - piece.through) / 2 > horizon then
				piece.through = last
				return piece
			end
		end
		local model = Instance.new("Model")
		model.Name = key
		model.WorldPivot = cf()
		build(model)
		local piece: Piece = { model = model, through = last, frame = 0, strips = {} }
		table.insert(group, piece)
		table.insert(pieces, piece)
		return piece
	end
	local function place(piece: Piece, at: CFrame)
		piece.frame = tickId
		piece.model:PivotTo(at)
		if not piece.model.Parent then
			piece.model.Parent = cues
		end
	end
	local function finish()
		for _, piece in pieces do
			if piece.model.Parent and piece.frame ~= tickId then
				piece.model.Parent = nil
			end
		end
		tickId += 1
	end
	local function close()
		for _, piece in pieces do
			piece.model:Destroy()
		end
	end
	return reserve, place, finish, close
end

return function(
	scene: Instance,
	origin: CFrame,
	notes: { Chart.Note },
	clock: Transport.Clock,
	layout: Layout.CrossSection
)
	local coaster = if clock.track then Coaster(scene, layout, clock) else nil
	local slide = if coaster then nil else track(scene, origin, layout)
	local course = if coaster then coaster.course else Course(clock)
	local scale = course.studsPerBeat
	local cues = Instance.new("Model")
	cues.Name = "Cues"
	cues.WorldPivot = origin
	cues.Parent = scene
	local receivers, line = signs.receptors(cues, origin, layout)
	local chart = compile(layout.mode, notes, clock)
	local reserve, place, finish, close = pool(cues, chart.horizon)
	local heads, bands, bridges = {}, {}, {}
	for _, m in chart.markers do
		local note = m.note
		local relay = layout.split and note.link == "relay"
		local shape = m.glyph .. m.lane .. (if relay then "Relay" else "")
		heads[m] = reserve(shape, note.slot, note.slot, function(model)
			signs.marker(model, m.glyph, m.lane, relay)
		end)
		if note.side == 1 and (note.link == "sync" or note.link == "burst") then
			bridges[m] = reserve(note.link, note.slot, note.slot, function(model)
				signs.link(model, note.link == "burst", layout.linkWidth)
			end)
		end
	end
	for _, b in chart.bands do
		local middle, overlap = b.lane == 0, b.note.link == "overlap"
		local key = (if middle then "Strike" else "Steer") .. (if overlap then "Overlap" else "Hold")
		-- Split at each eighth so a long hold follows the crest.
		local slices = {}
		for slot = b.first, b.last - 1 do
			local piece = reserve(key, slot, slot + 1, function(model)
				signs.band(model, middle, overlap)
			end)
			if #piece.strips == 0 then
				for _, part in piece.model:GetChildren() do
					if part:IsA("BasePart") then
						table.insert(piece.strips, part)
					end
				end
			end
			slices[slot] = piece
		end
		bands[b] = slices
	end

	local surface = origin
	local function fit(eye: Vector3, occupants: { Model }, coaches: { Cart.Coach }, margin: number)
		-- Reserve the full footprint of a head at the line, even during an empty count-in.
		local nearest = origin * v(0, 0.34, signs.judgment + 2.9)
		local slope = math.huge
		for side, rider in occupants do
			local coach = coaches[if layout.split then side else 1]
			local roll = if coaster then coach.bank + coach.lean else 0
			local pivot = coach.origin.X
			-- Measure the highest struck pose without moving the live models.
			local clearance = eye
			if layout.split then
				local rim = coach.ears[1].rim
				local flex = rim.Size.X * 0.5 * math.sin(Layout.earAngle)
				local travel = (Layout.bodyLift + math.max(Layout.riderLift, flex)) * 1.1
				clearance -= v(0, travel, 0)
			end
			slope = math.min(slope, topSlope(clearance, rider, pivot, roll))
			if coaster and (side == 1 or layout.split) then
				slope = math.min(slope, topSlope(clearance, coach.body, pivot, roll))
			end
		end
		local depth = (eye.Y - nearest.Y) / math.max(0.01, slope - 0.009 - margin)
		local room = 158 + signs.judgment - chart.horizon * scale - 3
		local shift = math.clamp(depth - (eye.Z - nearest.Z), 0, room)
		surface = origin - v(0, 0, shift)
		cues:PivotTo(surface)
	end
	local function at(offset: number)
		return if coaster then coaster.at(offset) else surface * cf(0, 0, signs.judgment - offset * scale)
	end
	local function draw(song: number, distance: number, reduced: boolean, burstAt: number?)
		if slide then
			slide(distance)
		elseif coaster then
			coaster.draw(song, surface * cf(0, 0, signs.judgment), reduced, burstAt)
		end
		local frame = chart.sample(song)
		local beat = clock.at(song)
		for _, strip in frame.bands do
			for slot, piece in bands[strip] do
				local start = math.max(strip.start, slot / 2 - beat)
				local stop = math.min(strip.stop, (slot + 1) / 2 - beat)
				if stop - start < 0.0001 then
					continue
				end
				local from, to = at(start), at(stop)
				local offset = v(strip.lane * layout.laneX, 0.4, 0)
				local a, b = from * offset, to * offset
				local length = (b - a).Magnitude
				for _, part in piece.strips do
					local size = part.Size
					if math.abs(size.Z - length) > 0.001 then
						part.Size = v(size.X, size.Y, length)
					end
				end
				place(piece, CFrame.lookAt((a + b) * 0.5, b, from.UpVector + to.UpVector))
			end
		end
		for _, m in frame.markers do
			local position = at(m.beats)
			local x = m.lane * layout.laneX
			if bridges[m] then
				local bridge = if layout.split then Layout.crossbar(position) else position * cf(x / 2, 0, 0)
				place(bridges[m], bridge * cf(0, 0.66, 0))
			end
			-- Lower the far diamonds so the intervening eighths stay distinct.
			local tilt = if layout.split or m.lane == 0 then 0.12 * math.clamp(1 - m.beats / 2.5, 0, 1) else 0.13
			local lane = if layout.split then Layout.bed(position, x) else position * cf(x, 0, 0)
			place(heads[m], lane * cf(0, 0.93, 0) * CFrame.Angles(tilt, 0, 0))
		end
		finish()
	end
	return {
		draw = draw,
		fit = fit,
		close = close,
		course = course,
		ride = if coaster then coaster.ride else nil,
		at = at,
		line = line,
		receivers = receivers,
		markers = chart.markers,
	}
end
