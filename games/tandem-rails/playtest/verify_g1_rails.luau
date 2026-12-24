--!strict
-- Studio Play / Client, from the lobby. Compare the actual 3D objects on
-- the white line to the chart, independently of the renderer’s marker list.
local run = game:GetService("RunService")
assert(run:IsStudio() and run:IsClient(), "Use Studio Play / Client")
local ride = game:GetService("Players").LocalPlayer.PlayerScripts.TandemRailsClient.RhythmRide
local shared = game:GetService("ReplicatedStorage").Shared
local Chart = require(shared.RhythmChart)
local R = require(shared.Rhythm)
local rails = require(ride.Rails)
local layout = require(ride.Layout).forMode("G-1")
local origin = CFrame.new(0, 2600, 0)
local function check(song: string?, route: string?, seed: number?)
	local round = Chart.run("G-1", R, song, nil, route, seed)
	local clock, notes = round.clock, round.notes
	local folder = Instance.new("Folder")
	folder.Name = "TwinRailTest"
	folder.Parent = workspace
	local rail = rails(folder, origin, notes, clock, layout)
	local function sweep()
		local line = rail.line
		assert(not rail.receivers[0], "unexpected middle receptor")
		local centers = {}
		for side, lane in { -1, 1 } do
			local sum = 0
			for _, part in rail.receivers[lane] do
				sum += line.CFrame:PointToObjectSpace(part.Position).X
			end
			centers[side] = sum / #rail.receivers[lane]
		end
		assert(centers[1] < -5 and centers[2] > 5 and math.abs(centers[1] + centers[2]) < 0.001, "overlapping tracks")
		local beds = {}
		for _, part in folder:GetDescendants() do
			if part:IsA("BasePart") and part.Name == "Sleeper" then
				table.insert(beds, part)
			end
		end
		-- A single translated center curve guarantees equal length on each
		-- chord. Test the built pairs throughout the bend and over distant decks.
		local spans = {}
		for _, part in folder:GetDescendants() do
			if part:IsA("BasePart") and (part.Name == "Sleeper" or part.Name == "Deck") then
				local container = part.Parent
				spans[container] = spans[container] or {}
				table.insert(spans[container], part)
			end
		end
		local function checkTwins()
			local offset = Vector3.new(centers[2] - centers[1], 0, 0)
			for _, pieces in spans do
				local visible = {}
				for _, p in pieces do
					if p.Transparency == 0 then
						table.insert(visible, p.Position)
					end
				end
				if #visible > 0 then
					table.sort(visible, function(a, b)
						return a.Z < b.Z
					end)
					for i = 1, #visible, 2 do
						local delta = visible[i + 1] - visible[i]
						if delta.X < 0 then
							delta = -delta
						end
						assert((delta - offset).Magnitude < 0.003, "unpaired G-1 bed stations: " .. tostring(delta))
					end
				end
			end
		end
		local at, pairs, relays = 1, 0, 0
		for slot = 0, clock.beats * 2 do
			local t = clock.slot(slot)
			rail.draw(t, rail.course.distance(t) - rail.course.distance(-R.countIn), false)
			if slot % 16 == 0 then
				checkTwins()
				local left, right = 0, 0
				for _, tie in beds do
					local offset = line.CFrame:PointToObjectSpace(tie.Position)
					-- Compare X on the straight section behind the line. Ahead, ties follow the curve.
					if offset.Z >= 0 and offset.Z <= 12 and tie.Transparency < 1 then
						local side = if offset.X < 0 then 1 else 2
						assert(
							math.abs(offset.X - centers[side]) < 0.01 and tie.Size.X / 2 < math.abs(offset.X),
							"track beds merged"
						)
						if side == 1 then
							left += 1
						else
							right += 1
						end
					end
				end
				assert(left > 0 and left == right, "missing parallel ties")
			end
			local heads = {}
			local link
			for _, obj in line.Parent:GetChildren() do
				if not obj:IsA("Model") then
					continue
				end
				local pos = line.CFrame:PointToObjectSpace(obj:GetPivot().Position)
				if math.abs(pos.Z) > 0.002 then
					continue
				end
				local bridge = obj:FindFirstChild("Sync") or obj:FindFirstChild("Burst")
				if bridge and bridge:IsA("BasePart") then
					assert(
						not link
							and math.abs(pos.X) < 0.001
							and math.abs(bridge.Size.X - (centers[2] - centers[1])) < 0.001,
						"incomplete bridge"
					)
					link = bridge.Name
				else
					local side = if pos.X < 0 then 1 else 2
					assert(math.abs(pos.X - centers[side]) < 0.001 and not heads[side], "head off its receptor")
					heads[side] = obj
				end
			end
			local expected
			while notes[at] and notes[at].slot == slot do
				local n = notes[at]
				local obj = assert(heads[n.side], "missing head at slot " .. slot)
				assert(obj:FindFirstChild(if n.side == 1 then "Circle" else "Diamond"), "wrong player shape")
				assert((obj:FindFirstChild("RelayStud") ~= nil) == (n.link == "relay"), "wrong pass indicator")
				if n.link == "relay" then
					relays += 1
				end
				if n.link == "sync" or n.link == "burst" then
					expected = n.link
				end
				heads[n.side] = nil
				at += 1
			end
			assert(
				not next(heads) and expected == (if link then link:lower() else nil),
				"unexpected cue or link at " .. slot
			)
			if expected then
				pairs += 1
			end
		end
		assert(at == #notes + 1 and pairs > 0 and relays > 0, "incomplete sweep")
		return { heads = at - 1, pairs = pairs, relays = relays }
	end
	local ok, result = pcall(sweep)
	rail.close()
	folder:Destroy()
	assert(ok, tostring(result))
	return result
end
return game:GetService("HttpService"):JSONEncode({
	fixed = check(),
	spool = check("g1"),
	tea = check("common"),
	boss = check("g1", "boss", 1),
	cupboard = check("g1", "cupboard"),
	teaBoss = check("common", "boss"),
	teaCupboard = check("common", "cupboard", 1),
})
