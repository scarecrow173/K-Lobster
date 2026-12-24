--!strict
-- Studio Play / Client, from the selection menu. Keep the live camera and
-- user inputs untouched while measuring the loaded riders on the moving cart.
local run = game:GetService("RunService")
local player = game:GetService("Players").LocalPlayer
local storage = game:GetService("ReplicatedStorage")
local shared = storage.Shared
assert(run:IsStudio() and run:IsClient(), "Use Studio Play / Client")
local preview = player.PlayerScripts.TandemRailsClient.RhythmRide
local chase = require(preview.Chase)
local Layout = require(preview.Layout)
local r = require(shared.Rhythm)
local scene = Instance.new("Folder")
scene.Name = "RiderSightTest"
scene.Parent = workspace

local function check(mode: string, seat: number)
	local layout = Layout.forMode(mode)
	local origin = CFrame.new(0, 2600, 0)
	local round = require(shared.RhythmChart).run(mode, r, if layout.split then "g1" else "g2")
	local clock = round.clock
	local route = require(preview.Parent.RhythmPath)(clock)
	local rail = require(preview.Rails)(scene, origin, round.notes, clock, layout)
	local frame = require(shared.RhythmFeedback)(round, rail.markers, true)
	local actors = Instance.new("Folder")
	actors.Parent = scene
	local left, right, coaches = require(preview.Cart)(actors, origin, layout)
	local cart = coaches[1]
	assert(#coaches == (if layout.split then 2 else 1), "wrong number of carts")
	for i, coach in coaches do
		local seats = 0
		for _, child in coach.body:GetChildren() do
			if child.Name == "Seat" then
				seats += 1
			end
		end
		assert(seats == (if layout.split then 1 else 2) and #coach.wheels == 4, "missing bucket or wheel")
		if layout.split then
			local seatX = if i == 1 then left.X else right.X
			assert(math.abs(coach.origin.X - seatX) < 0.001, "seat not centered")
			for _, wheel in coach.wheels do
				local point = wheel.model:GetPivot().X
				assert(table.find(layout.rails, point), "axle off its rail")
			end
		end
	end
	local kind = ""
	local riders = require(preview.Riders)(actors, left, right, seat, function()
		return game:GetService("Players"):CreateHumanoidModelFromUserIdAsync(player.UserId)
	end, function(name, models)
		rail.fit(origin.Position + Vector3.new(0, 18.5, 24), models, coaches, 0.012)
		kind = name
	end)
	local untilTime = os.clock() + 12
	while kind == "" and os.clock() < untilTime do
		run.Heartbeat:Wait()
	end
	assert(kind ~= "", "rider timeout")
	local move = require(preview.Handling)(coaches, riders, rail.receivers)
	for _, part in actors:GetDescendants() do
		if part:IsA("BasePart") and part.Transparency < 1 then
			part.CanQuery = true
		end
	end
	local filter = RaycastParams.new()
	filter.FilterType = Enum.RaycastFilterType.Include
	filter.FilterDescendantsInstances = { actors }
	local line = CFrame.new(rail.line.Position - Vector3.new(0, 0.5, 0))
	local low, high, checks = 0, 0, 0
	local reduced = game:GetService("GuiService").ReducedMotionEnabled
	local before = cart.wheels[1].model:GetPivot()
	local margin = 1
	local function sweep(side: number)
		local hand = frame.hands[if layout.split and side > 0 then 2 else 1]
		hand.lane = side
		if not layout.split then
			hand.hold = round.notes[1]
		end
		for i = -4, clock.beats * 4 do
			local t = clock.time(i / 4)
			route.update(t, line, reduced)
			if layout.split then
				hand.event, hand.grade, hand.changedAt = "tap", "PERFECT", t
			end
			move(t, t, frame, route.ride.motion, route.course.distance(t))
			local y = cart.body:GetPivot().Y - origin.Y
			low, high = math.min(low, y), math.max(high, y)
			local aspect = 1.1
			local camera, fov = chase(origin, route.ride, aspect, reduced, layout)
			local eye = camera.Position
			if layout.split then
				local scale = 0.5 / math.tan(math.rad(fov / 2))
				for _, coach in coaches do
					for _, ear in coach.ears do
						local p = camera:PointToObjectSpace(ear.rim.Position)
						local room = 0.5 - scale * (math.abs(p.X) + ear.rim.Size.X / 2) / -p.Z / aspect
						margin = math.min(margin, room)
						assert(room > 0.035, "wide cart outside narrow viewport")
						local active = coach.origin.X * side > 0
						assert((ear.rim.Material == Enum.Material.Neon) == active, "hit lit the wrong cart")
					end
				end
			end
			for _, lane in { -layout.laneX, 0, layout.laneX } do
				for dx = -1, 1 do
					local target = line * Vector3.new(lane + dx * 1.65, 0.34, 2.9)
					local obstruction = workspace:Raycast(eye, target - eye, filter)
					if obstruction then
						error(
							("%s beat %.2f lane %.2f hidden by %s"):format(
								kind,
								i / 4,
								lane,
								obstruction.Instance:GetFullName()
							)
						)
					end
					checks += 1
				end
			end
		end
	end
	sweep(-1)
	frame.hands[1].event, frame.hands[1].changedAt = "", -math.huge
	sweep(1)
	local after = cart.wheels[1].model:GetPivot()
	if reduced then
		assert(low == 0 and high == 0 and before == after, "motion reduction was ignored")
	else
		assert(low < -0.09 and high > 0.19, "missing valley or crest response")
		assert(before.Position == after.Position and before.Rotation ~= after.Rotation, "wheel must spin on its axle")
	end
	actors:Destroy()
	rail.close()
	return {
		occupant = kind,
		checks = checks,
		minY = low,
		maxY = high,
		line = line.Z,
		earMargin = if layout.split then margin else nil,
	}
end

local ok, result = pcall(function()
	local report = {}
	for _, mode in { "G-1", "G-2" } do
		report[mode] = { standins = check(mode, 0), player = check(mode, 1), partner = check(mode, 2) }
	end
	return report
end)
scene:Destroy()
assert(ok, tostring(result))
return game:GetService("HttpService"):JSONEncode(result)
