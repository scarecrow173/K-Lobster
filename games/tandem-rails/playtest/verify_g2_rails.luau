--!strict
-- Run in the Studio Play client. Exercise the assembled models offscreen, without entering a trial.
local Run = game:GetService("RunService")
assert(Run:IsStudio() and Run:IsClient(), "Use Studio Play / Client")
local client = game:GetService("Players").LocalPlayer.PlayerScripts.TandemRailsClient
local shared = game:GetService("ReplicatedStorage").Shared
local chart = require(shared.RhythmChart)
local rhythm = require(shared.Rhythm)
local rails = require(client.G2Preview.Rails)
local Transport = require(shared.RhythmTransport)
local path = require(client.RhythmPath)

-- Check the actual chase transform near the crest with both an unobstructed
-- cart and the deepest allowed receptor adjustment for a tall rider.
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

local function verify(song: string?)
	local clock = Transport(song)
	local notes = chart.make("G-2", song)
	local folder = Instance.new("Folder")
	local rail = rails(folder, CFrame.new(), notes, clock)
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
				if hold and hold:IsA("BasePart") then
					local edge = hold.CFrame * Vector3.new(0, 0, hold.Size.Z / 2)
					assert(hold.Size.Z > 0 and edge.Z <= line.Z + 0.002, "Hold overran line")
					if near(edge.Z, line.Z) then
						assert(not bands[side], "More than one band on a receptor")
						bands[side] = hold.Position.X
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
return game:GetService("HttpService")
	:JSONEncode({ fixed = verify(nil), paws = verify("g2"), minAngleRad = checkSight() })
