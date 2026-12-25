--!strict
-- Studio Play / Client. Exercise the actual rail and workshop geometry outside
-- the play area. Query flags are enabled only on this disposable scene.
local run = game:GetService("RunService")
assert(run:IsStudio() and run:IsClient(), "Use Studio Play / Client")
local preview = game:GetService("Players").LocalPlayer.PlayerScripts.TandemRailsClient.RhythmRide
local shared = game:GetService("ReplicatedStorage").Shared
local Transport = require(shared.RhythmTransport)
local horizon = require(shared.Rhythm).horizon
local Layout = require(preview.Layout)
local chase = require(preview.Chase)
local base = CFrame.new(0, 2600, 0)

-- Follow the actual half-beat joints, including the span crossing the line.
-- A second uphill ramp can separate two markers yet buckle both rails.
local function checkCrest(at: (number) -> CFrame, beat: number): number
	local slot = math.floor(beat * 2)
	local previous = at(slot / 2 - beat).Position
	local grade, peak = 0, 0
	for i = slot + 1, math.floor((beat + horizon) * 2) do
		local point = at(i / 2 - beat).Position
		local span = point - previous
		local angle = math.atan2(span.Y, -span.Z)
		local bend = math.deg(math.abs(angle - grade))
		assert(span.Z < 0 and span.Y <= 0.001, ("second crest at beat %.3f, slot %d"):format(beat, i))
		assert(bend < 10, ("rail kink of %.2f degrees at beat %.3f, slot %d"):format(bend, beat, i))
		peak = math.max(peak, bend)
		previous, grade = point, angle
	end
	return peak
end

-- A clear ray to both notes is not enough. Two successive hits on one
-- rail can look like a single mark when little track passes in a beat.
-- Project the leading and trailing edges of the actual pooled markers.
local function checkSpacing(cues: Instance, camera: CFrame, beat: number)
	local spans = {}
	local pairsChecked = 0
	local function height(point: Vector3)
		local p = camera:PointToObjectSpace(point)
		return p.Y / -p.Z
	end
	for _, model in cues:GetChildren() do
		if not model:IsA("Model") then
			continue
		end
		local face = model:FindFirstChild("Circle")
			or model:FindFirstChild("Direction")
			or model:FindFirstChild("Diamond")
		if not face or not face:IsA("BasePart") then
			continue
		end
		local radius = face.Size.Z / 2 * (if face.Name == "Diamond" then math.sqrt(2) else 1)
		local halfHeight = (if face.Name == "Circle" then face.Size.X else face.Size.Y) / 2
		local pivot = model:GetPivot()
		local near = height(pivot * Vector3.new(0, -halfHeight, radius))
		local far = height(pivot * Vector3.new(0, halfHeight, -radius))
		local lane = model.Name:gsub("Relay$", "")
		assert(far > near, ("reversed %s at beat %.2f"):format(lane, beat))
		for _, other in spans do
			if lane == other.lane then
				assert(far < other.near or near > other.far, ("merged %s at beat %.2f"):format(lane, beat))
				pairsChecked += 1
			end
		end
		table.insert(spans, { lane = lane, near = near, far = far })
	end
	return pairsChecked
end

local function verify(mode: string, choice: string?, seed: number?)
	local layout = Layout.forMode(mode)
	local song = if layout.split then "g1" else "g2"
	local clock = Transport(song, choice, seed)
	local scene = Instance.new("Folder")
	scene.Name = "SightlineTest"
	scene.Parent = workspace

	local function check()
		local rail = require(preview.Rails)(
			scene,
			base,
			require(shared.RhythmChart).make(mode, song, choice, seed),
			clock,
			layout
		)
		local draw = require(preview.Workshop)(scene, base, clock)
		local filter = RaycastParams.new()
		filter.FilterType = Enum.RaycastFilterType.Include
		filter.FilterDescendantsInstances = { scene }
		local wind, arches, reflectors = {}, {}, {}
		local visitor = scene:FindFirstChild("PassingScene") :: Model?
		assert((visitor ~= nil) == (choice ~= nil), "unexpected detour set")
		local shelf = scene:FindFirstChild("PassingToys")
		assert(shelf and shelf:IsA("Model"), "missing passing scenery")
		for _, part in scene:GetDescendants() do
			if part:IsA("BasePart") and not part:IsDescendantOf(scene.Cues) then
				if part.Name == "Rush" then
					table.insert(wind, part)
				else
					if part.Name == "Lintel" and part:FindFirstAncestor("TimberArch") then
						table.insert(arches, part)
					elseif part.Name == "Reflector" and part:FindFirstAncestor("DropFins") then
						table.insert(reflectors, part)
					end
					part.CanQuery = true
				end
			end
		end

		local rays, dives, pairsChecked = 0, 0, 0
		local peakBend = 0
		local hidden: { BasePart } = {}
		local yieldAt = os.clock() + 0.1
		local function sample(beat: number, reduced: boolean)
			-- Keep Studio responsive during the dense pass over both crests.
			if os.clock() >= yieldAt then
				run.Heartbeat:Wait()
				yieldAt = os.clock() + 0.1
			end
			local t = clock.time(beat)
			rail.draw(t, rail.course.distance(t), reduced)
			draw(rail.ride.motion, rail.at, reduced)
			local visible = 0
			for _, lintel in arches do
				if lintel.Transparency < 1 then
					visible += 1
				end
			end
			if reduced or beat == 48 or beat == 64 or beat == 110 then
				assert(visible == 0, "expected open sightline")
			elseif beat == 26 or beat == 90 then
				assert(visible == 4, "missing gate approach")
			end
			local camera, field = chase(base, rail.ride, 1.7, reduced, layout)
			local eye = camera.Position
			local half = math.tan(math.rad(field / 2))
			for _, drop in rail.course.drops do
				if beat >= drop - horizon and beat <= drop + 1 then
					pairsChecked += checkSpacing(scene.Cues, camera, beat)
					if beat <= drop + 0.5 then
						peakBend = math.max(peakBend, checkCrest(rail.at, beat))
					end
				end
			end
			if reduced then
				assert(math.abs(field - 49) < 0.001, "reduced-motion lens moved")
			elseif beat == 63 or beat == 63.5 or beat == 64 then
				assert(math.abs(field - 59) < 0.001, "crest should hold the lens steady")
			elseif beat == 68 then
				assert(field > 74 and field < 76 and eye.Y < base.Y + 16, "missing low chase")
			end
			if reduced or beat == 68 then
				local lit = 0
				for _, part in reflectors do
					if part.Transparency < 1 then
						lit += 1
					end
				end
				assert(if reduced then lit == 0 else lit > 0, "unexpected drop lighting")
			end
			for i = 0, math.ceil(horizon * 2) do
				local plane = rail.at(math.min(i / 2, horizon))
				for _, x in { -layout.laneX, 0, layout.laneX } do
					local target = if layout.split
						then (plane * Vector3.new(0, 0.93, 0)) + Vector3.new(x, 0, 0)
						else plane * Vector3.new(x, 0.93, 0)
					local p = camera:PointToObjectSpace(target)
					assert(math.max(math.abs(p.X) / 1.7, math.abs(p.Y)) < -p.Z * half, "cue outside the lens")
					local hit = workspace:Raycast(eye, target - eye, filter)
					-- Pooled sleepers can be parked at their last visible pose.
					-- Trace through them to catch any visible obstruction behind.
					while hit and hit.Instance.Transparency == 1 do
						local part = hit.Instance
						part.CanQuery = false
						assert(not part.CanQuery, "cannot exclude hidden " .. part:GetFullName())
						table.insert(hidden, part)
						hit = workspace:Raycast(eye, target - eye, filter)
					end
					if hit then
						error(
							("Beat %.3f lane %.2f offset %.3f hidden by %s"):format(
								beat,
								x,
								math.min(i / 2, horizon),
								hit.Instance:GetFullName()
							)
						)
					end
					rays += 1
				end
			end
			for _, part in hidden do
				part.CanQuery = true
			end
			table.clear(hidden)
			for _, part in wind do
				if part.Transparency < 1 then
					assert(not reduced and rail.ride.motion.pitch < 0, "speed streaks outside a descent")
					if clock.section(t).id == "Drop" then
						dives += 1
					end
					break
				end
			end
		end
		for slot = 0, clock.beats * 2 do
			sample(slot / 2, false)
		end
		assert(dives > 0, "missing drop streaks")
		-- Between beats the white line can lie inside the shortest span.
		for _, drop in rail.course.drops do
			for i = -math.floor(horizon * 8), 4 do
				if i % 4 ~= 0 then
					sample(drop + i / 8, false)
				end
				if i % 16 ~= 0 then
					sample(drop + i / 8, true)
				end
			end
		end
		sample(76, false)
		sample(76, true)
		local still = shelf:GetPivot()
		for beat = 0, clock.beats, 2 do
			sample(beat, true)
			if visitor and beat >= 128 and beat < 256 then
				assert(visitor:GetPivot() == still and shelf:GetPivot().Position.Z > 300, "wrong stationary scene")
			else
				assert(shelf:GetPivot() == still, "passing scenery moved under reduced motion")
			end
		end
		rail.close()
		assert(pairsChecked > 0, "no consecutive crest hits exercised")
		return { rays = rays, dropSamplesWithWind = dives, pairsChecked = pairsChecked, peakBendDegrees = peakBend }
	end
	local ok, result = pcall(check)
	scene:Destroy()
	assert(ok, tostring(result))
	return result
end
local results = {}
for _, mode in { "G-1", "G-2" } do
	local views = { main = verify(mode, nil, nil) }
	for _, choice in { "boss", "cupboard" } do
		views[choice] = verify(mode, choice, nil)
		views[choice .. "Mirror"] = verify(mode, choice, 1)
	end
	results[mode] = views
end
return game:GetService("HttpService"):JSONEncode(results)
