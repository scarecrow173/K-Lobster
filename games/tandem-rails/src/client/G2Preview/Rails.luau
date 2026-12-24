--!strict
local shared = game:GetService("ReplicatedStorage").Shared
local Chart = require(shared.RhythmChart)
local compile = require(shared.G2RailFrame)
local signs = require(script.Parent.RailSigns)
local track = require(script.Parent.Track)
local cf, v = CFrame.new, Vector3.new
local speed = 55

-- On the straight, the smallest slope from the eye to a rider is the top
-- of their silhouette, including accessories in their actual seat.
local function topSlope(eye: Vector3, rider: Model): number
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
						slope = math.min(slope, offset.Y / offset.Z)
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
			if (first - piece.through) / 5 > horizon then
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

return function(scene: Instance, origin: CFrame, notes: { Chart.Note })
	local slide = track(scene, origin, signs.edgeRail)
	local cues = Instance.new("Model")
	cues.Name = "Cues"
	cues.WorldPivot = origin
	cues.Parent = scene
	local receivers, line = signs.receptors(cues, origin)
	local chart = compile(notes)
	local reserve, place, finish, close = pool(cues, chart.horizon)
	local heads, bands, bridges = {}, {}, {}
	for _, m in chart.markers do
		local note = m.note
		heads[m] = reserve(m.glyph .. m.lane, note.slot, note.slot, function(model)
			signs.marker(model, m.glyph, m.lane)
		end)
		if note.side == 1 and (note.link == "sync" or note.link == "burst") then
			bridges[m] = reserve(note.link, note.slot, note.slot, function(model)
				signs.link(model, note.link == "burst")
			end)
		end
	end
	for _, b in chart.bands do
		local middle, overlap = b.lane == 0, b.note.link == "overlap"
		local key = (if middle then "Strike" else "Steer") .. (if overlap then "Overlap" else "Hold")
		local piece = reserve(key, b.first, b.last, function(model)
			signs.band(model, middle, overlap)
		end)
		if #piece.strips == 0 then
			for _, part in piece.model:GetChildren() do
				if part:IsA("BasePart") then
					table.insert(piece.strips, part)
				end
			end
		end
		bands[b] = piece
	end

	local surface = origin
	local function fit(eye: Vector3, rider: Model, margin: number)
		-- Reserve the full footprint of a head at the line, even during an empty count-in.
		local nearest = origin * v(0, 0.34, signs.judgment + 2.9)
		local depth = (eye.Y - nearest.Y) / math.max(0.01, topSlope(eye, rider) - 0.009 - margin)
		local room = 158 + signs.judgment - chart.horizon * speed - 3
		local shift = math.clamp(depth - (eye.Z - nearest.Z), 0, room)
		surface = origin - v(0, 0, shift)
		cues:PivotTo(surface)
	end
	local function draw(song: number, distance: number)
		slide(distance)
		local frame = chart.sample(song)
		for _, strip in frame.bands do
			local z = signs.judgment - (strip.start + strip.stop) * speed / 2
			local piece = bands[strip]
			local length = math.max(0.001, (strip.stop - strip.start) * speed)
			for _, part in piece.strips do
				local size = part.Size
				if math.abs(size.Z - length) > 0.001 then
					part.Size = v(size.X, size.Y, length)
				end
			end
			place(piece, surface * cf(strip.lane * signs.outer, 0.4, z))
		end
		for _, m in frame.markers do
			local z = signs.judgment - m.seconds * speed
			local x = m.lane * signs.outer
			if bridges[m] then
				place(bridges[m], surface * cf(x / 2, 0.66, z))
			end
			-- Lower the far diamonds so the intervening eighths stay distinct.
			local tilt = if m.lane == 0 then 0.12 * math.clamp(1 - m.seconds, 0, 1) else 0.13
			place(heads[m], surface * cf(x, 0.93, z) * CFrame.Angles(tilt, 0, 0))
		end
		finish()
	end
	return {
		draw = draw,
		fit = fit,
		close = close,
		speed = speed,
		line = line,
		receivers = receivers,
		markers = chart.markers,
	}
end
