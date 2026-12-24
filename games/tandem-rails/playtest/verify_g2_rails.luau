--!strict
-- Run in the Studio Play client. Exercise the assembled models offscreen, without entering a trial.
local Run = game:GetService("RunService")
assert(Run:IsStudio() and Run:IsClient(), "Use Studio Play / Client")
local client = game:GetService("Players").LocalPlayer.PlayerScripts.TandemRailsClient
local shared = game:GetService("ReplicatedStorage").Shared
local chart = require(shared.RhythmChart)
local rhythm = require(shared.Rhythm)
local layout = require(client.RhythmRide.Layout).forMode("G-2")
local rails = require(client.RhythmRide.Rails)
local Transport = require(shared.RhythmTransport)
local path = require(client.RhythmPath)

-- Check the vertical profile through the crest at both limits of the rider fit.
local function checkSight()
	local clock = Transport("g2")
	local route = path(clock)
	local minimum = math.huge
	for i = 48 * 16, 80 * 16 do
		route.update(clock.time(i / 16), CFrame.new())
		for _, eye in { 41, 83 } do
			local prior = math.huge
			for j = 0, 69 do
				local p = route.at(j / 16).Position
				local slope = (18.5 - 0.93 - p.Y) / (eye - p.Z)
				assert(slope < prior, "Crest hides a note at beat " .. i / 16)
				prior = slope
				if j >= 8 then
					local prev = route.at((j - 8) / 16).Position
					local gap = math.atan((18.5 - 0.93 - prev.Y) / (eye - prev.Z)) - math.atan(slope)
					minimum = math.min(minimum, gap)
				end
			end
		end
	end
	assert(minimum > 0, "Eighths changed depth order")
	return minimum
end

-- Project all three moving lanes, including the bank of the camera. A
-- centerline-only test misses depth reversals on the outside of a bend.
local function checkProjection(choice: string?, seed: number?)
	local clock = Transport("g2", choice, seed)
	local route = path(clock)
	local chase = require(client.RhythmRide.Chase)
	local signs = require(client.RhythmRide.RailSigns)
	local origin = CFrame.new()
	local minimum = math.huge
	local low, high = 180, 0
	local stopped, stoppedField
	local frames = {}
	local history = {}
	for _, reduced in { false, true } do
		for _, z in { signs.judgment, -59 } do
			for i = -8 * 8, clock.beats * 8 do
				local beat = i / 8
				local line = CFrame.new(0, 0, z)
				route.update(clock.time(beat), line, reduced)
				assert(route.at(0) == line, "judgment frame drifted")
				local camera, field = chase(origin, route.ride, 1.1, reduced, layout)
				if reduced then
					stopped, stoppedField = stopped or camera, stoppedField or field
					assert(camera == stopped and field == stoppedField, "reduced motion moved the camera")
				end
				low, high = math.min(low, field), math.max(high, field)
				local scale = 0.5 / math.tan(math.rad(field / 2))
				local last = math.ceil(rhythm.horizon * 8)
				for j = 0, last do
					frames[j] = camera:ToObjectSpace(route.at(math.min(j / 8, rhythm.horizon)))
				end
				for _, x in { -layout.laneX, 0, layout.laneX } do
					local prior = 1
					for j = 0, last do
						local p = frames[j] * Vector3.new(x, 0.93, 0)
						local y = 0.5 + scale * p.Y / p.Z
						assert(
							p.Z < 0 and math.abs(scale * p.X / p.Z / 1.1) < 0.4 and y > 0.09 and y < 0.68,
							"cue outside safe area"
						)
						if y >= prior then
							error("cue depth reversal at beat " .. beat .. " lane " .. x .. " offset " .. j / 8)
						end
						if j >= 4 and j < last then
							minimum = math.min(minimum, history[j - 4] - y)
						end
						history[j], prior = y, y
					end
				end
			end
		end
	end
	assert(minimum > 0.002 and low <= 44 and high >= 60, "insufficient separation or missing lens travel")
	return { minGapPct = minimum * 100, narrow = low, wide = high }
end

-- Exercise the optical effects independently of input timing. Include a seek
-- so stale inertia cannot survive a replay or a change of motion preference.
local function checkLens()
	local clock = Transport("g2")
	local route = path(clock)
	local chase = require(client.RhythmRide.Chase)
	local origin = CFrame.new()
	local line = CFrame.new(0, 0, -17)
	local minLag, maxLag = 0, 0
	local aimedLeft, aimedRight = false, false
	for i = 0, 41 * 60 do
		route.update(i / 60, line, false)
		local rig = route.ride
		local _, _, target = chase(origin, rig, 1.7, false, layout)
		if math.abs(rig.ahead.X) > 0.25 then
			assert(target.X * rig.ahead.X > 0 and math.abs(target.X) < 2.2, "camera turned away from future rail")
			aimedLeft = aimedLeft or target.X < 0
			aimedRight = aimedRight or target.X > 0
		end
		minLag, maxLag = math.min(minLag, rig.lag), math.max(maxLag, rig.lag)
		assert(math.abs(rig.lag) <= 2.2, "camera exceeded travel")
	end
	assert(aimedLeft and aimedRight and minLag < -0.5 and maxLag > 1.25, "missing anticipation or camera inertia")
	route.update(0, line, false)
	assert(route.ride.lag == 0, "inertia leaked through a seek")
	local _, normal = chase(origin, route.ride, 1.7, false, layout)
	route.update(0, line, false, -0.18)
	local _, wide = chase(origin, route.ride, 1.7, false, layout)
	assert(wide > normal and route.at(0) == line, "burst must only change presentation")
	return { pullBack = maxLag, approach = minLag, burstFov = wide }
end

local function verify(song: string?, choice: string?)
	local clock = Transport(song, choice)
	local notes = chart.make("G-2", song, choice)
	local folder = Instance.new("Folder")
	local rail = rails(folder, CFrame.new(), notes, clock, layout)
	local cues = folder.Cues
	local line = cues.Judgment.Position
	local seen: { [Model]: boolean } = {}
	local function near(a: number, b: number)
		return math.abs(a - b) < 0.002
	end

	-- Derive the actual lanes from the three physical receptors. Neither the compiled
	-- frame nor the pool knows which of these models the check will find on the line.
	local target = {}
	for lane, edges in rail.receivers do
		local x = 0
		for _, part in edges do
			x += part.Position.X
		end
		target[lane] = x / #edges
	end
	assert(
		target[-1] < line.X and near(target[0], line.X) and target[1] > line.X,
		"Expected left, center and right receptors"
	)

	local function sweep()
		local count, links, holds, transfers, peak = 0, 0, 0, 0, 0
		local at = 1
		local active = {}
		local lane = { -1, 0 }
		for slot = 0, clock.beats * 2 do
			local t = clock.slot(slot)
			rail.draw(t, rail.course.distance(t) - rail.course.distance(-rhythm.countIn), false)
			if song and slot < clock.beats * 2 then
				local ties = 0
				for _, segment in folder:GetChildren() do
					if segment.Name ~= "RailSpan" then
						continue
					end
					local depth = line.Z - segment:GetPivot().Position.Z
					if depth < 0 or depth > rail.course.studsPerBeat / 2 then
						continue
					end
					for _, part in segment:GetChildren() do
						if part.Name == "Sleeper" and part:IsA("BasePart") and part.Transparency == 0 then
							ties += 1
						end
					end
				end
				local expected = if t >= 12.8 and t < 28.16 then 2 elseif t >= 28.16 and t < 38.4 then 4 else 3
				if choice and slot >= 256 and slot < 512 then
					local localBeat = slot / 2 - 128
					if choice == "boss" and localBeat >= 16 and localBeat < 96 then
						expected = 4
					elseif choice == "cupboard" and localBeat >= 32 and localBeat < 64 then
						expected = 2
					end
				end
				assert(ties == expected, "Sleeper density at slot " .. slot)
			end
			local live = 0
			local heads, bands = {}, {}
			local connection
			for _, model in cues:GetChildren() do
				if not model:IsA("Model") then
					continue
				end
				live += 1
				seen[model] = true
				local p = model:GetPivot().Position
				local hold = model:FindFirstChild("Hold")
				local side = if near(p.X, line.X) then 2 else 1
				-- A curved strip meets the receptor at its near end, not at its midpoint.
				if hold and hold:IsA("BasePart") then
					local edge = hold.CFrame * Vector3.new(0, 0, hold.Size.Z / 2)
					assert(hold.Size.Z > 0 and edge.Z <= line.Z + 0.002, "Hold overran line")
					if near(edge.Z, line.Z) then
						side = if near(edge.X, line.X) then 2 else 1
						assert(not bands[side], "More than one band on a receptor")
						bands[side] = edge.X
					end
				elseif near(p.Z, line.Z) then
					if model:FindFirstChild("Sync") or model:FindFirstChild("Burst") then
						assert(not connection, "Duplicate connector")
						connection = model
					else
						assert(not heads[side], "More than one head on a receptor")
						heads[side] = model
					end
				end
			end
			peak = math.max(peak, live)
			while notes[at] and notes[at].slot == slot do
				local note = notes[at]
				local side, key = note.side, note.key
				local head = assert(heads[side], "Missing head at slot " .. slot)
				if key == "<" or key == ">" then
					lane[side] = if key == "<" then -1 else 1
					transfers += 1
				elseif key == "u" then
					active[side] = nil
				elseif side == 1 then
					lane[side] = if key:upper() == "R" then 1 else -1
				end
				if note.finish then
					active[side] = true
					holds += 1
				end
				local shape = if key == "u"
					then "Release"
					elseif side == 2 then "Diamond"
					elseif key == "x" then "Button"
					else "Direction"
				assert(
					head:FindFirstChild(shape) and near(head:GetPivot().Position.X, target[lane[side]]),
					"Wrong lane or shape at slot " .. slot
				)
				if side == 1 and (note.link == "sync" or note.link == "burst") then
					local badge = if note.link == "sync" then "Chain" else "Sun"
					assert(connection and connection:FindFirstChild(badge), "Missing " .. badge)
					assert(
						near(connection:GetPivot().Position.X, (target[0] + target[lane[1]]) / 2),
						"Misplaced connector"
					)
					links += 1
					connection = nil
				end
				heads[side] = nil
				at += 1
				count += 1
			end
			assert(not connection and not next(heads), "Unexpected cue at slot " .. slot)
			for side = 1, 2 do
				if active[side] then
					assert(bands[side] and near(bands[side], target[lane[side]]), "Broken sustain at slot " .. slot)
				else
					assert(not bands[side], "Band after release at slot " .. slot)
				end
			end
		end
		assert(count == #notes and count > 0, "Did not traverse the whole chart")
		local models = 0
		for model in seen do
			models += 1
			assert(not model.Parent, "Still visible after the final release")
		end
		return { heads = count, holds = holds, switches = transfers, connectors = links, models = models, peak = peak }
	end

	local ok, result = pcall(function()
		local first = sweep()
		local second = sweep()
		for key, value in first do
			assert(second[key] == value, "Rewinding changed " .. key)
		end
		return first
	end)
	rail.close()
	folder:Destroy()
	assert(ok, tostring(result))
	return result
end
return game:GetService("HttpService"):JSONEncode({
	fixed = verify(nil),
	paws = verify("g2"),
	minAngleRad = checkSight(),
	projection = checkProjection(nil, nil),
	boss = verify("g2", "boss"),
	cupboard = verify("g2", "cupboard"),
	chase = checkProjection("boss", nil),
	tea = checkProjection("cupboard", nil),
	chaseMirror = checkProjection("boss", 1),
	teaMirror = checkProjection("cupboard", 1),
	lens = checkLens(),
})
