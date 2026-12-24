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
local layout = require(preview.Layout).forMode("G-2")
local r = require(shared.Rhythm)
local scene = Instance.new("Folder")
scene.Name = "RiderSightTest"
scene.Parent = workspace

local function check(seat: number)
	local origin = CFrame.new(0, 2600, 0)
	local round = require(shared.RhythmChart).run("G-2", r, "g2")
	local clock = round.clock
	local route = require(preview.Parent.RhythmPath)(clock)
	local rail = require(preview.Rails)(scene, origin, round.notes, clock, layout)
	local frame = require(shared.RhythmFeedback)(round, rail.markers, true)
	local actors = Instance.new("Folder")
	actors.Parent = scene
	local left, right, cart = require(preview.Cart)(actors, origin)
	local kind = ""
	local riders = require(preview.Riders)(actors, left, right, seat, function()
		return game:GetService("Players"):CreateHumanoidModelFromUserIdAsync(player.UserId)
	end, function(name, model)
		rail.fit(origin.Position + Vector3.new(0, 18.5, 24), model, cart, 0.012)
		kind = name
	end)
	local untilTime = os.clock() + 12
	while kind == "" and os.clock() < untilTime do
		run.Heartbeat:Wait()
	end
	assert(kind ~= "", "rider timeout")
	local move = require(preview.Handling)(origin, cart, riders, rail.receivers)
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
	local function sweep(side: number)
		local hand = frame.hands[1]
		hand.lane, hand.hold = side, round.notes[1]
		for i = -4, clock.beats * 4 do
			local t = clock.time(i / 4)
			route.update(t, line, reduced)
			move(t, t, frame, route.ride.motion, route.course.distance(t))
			local y = cart.body:GetPivot().Y - origin.Y
			low, high = math.min(low, y), math.max(high, y)
			local eye = chase(origin, route.ride, 1.7, reduced).Position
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
	return { occupant = kind, checks = checks, minY = low, maxY = high, line = line.Z }
end

local ok, result = pcall(function()
	return { standins = check(0), player = check(1), partner = check(2) }
end)
scene:Destroy()
assert(ok, tostring(result))
return game:GetService("HttpService"):JSONEncode(result)
