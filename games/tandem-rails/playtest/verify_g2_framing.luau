--!strict
-- Run from Studio Play / Client at the Tandem Rails selection screen.
-- Project the actual rendered parts with the Studio camera, independently of the rail fitting math.
local Players = game:GetService("Players")
local Storage = game:GetService("ReplicatedStorage")
local Run = game:GetService("RunService")
local Lighting = game:GetService("Lighting")
local StarterGui = game:GetService("StarterGui")
assert(Run:IsStudio() and Run:IsClient(), "Use the Studio Play client")
local player = Players.LocalPlayer
local bridge = Storage:WaitForChild("__K_LOBSTER_AGENT", 5) :: BindableFunction
local camera = workspace.CurrentCamera
assert(camera and bridge, "Start Tandem Rails in Studio first")
local menu = bridge:Invoke("observe").states
assert(menu.tandem.status == "Choosing" and menu.rhythm.status == "Idle", "Return to the course menu first")
local course = workspace:FindFirstChild("TandemRailsLocalWorld")
local gui = player:WaitForChild("PlayerGui")
local fov, effects = camera.FieldOfView, #camera:GetChildren()
local chat = StarterGui:GetCoreGuiEnabled(Enum.CoreGuiType.Chat)
local function light()
	return {
		Lighting.ClockTime,
		Lighting.Brightness,
		Lighting.ExposureCompensation,
		Lighting.Ambient,
		Lighting.OutdoorAmbient,
		Lighting.GlobalShadows,
		Lighting.ColorShift_Top,
		Lighting.EnvironmentDiffuseScale,
		Lighting.EnvironmentSpecularScale,
	}
end
local original = light()

local function press(action: string)
	assert(bridge:Invoke("dispatch", action, true), "Rejected " .. action)
	bridge:Invoke("dispatch", action, false)
	Run.Heartbeat:Wait()
end

local function waitFor(status: string, layout: string?)
	local deadline = os.clock() + 14
	repeat
		local state = bridge:Invoke("observe").states.rhythm
		if state.status == status and state.layout == layout and state.avatar ~= "Loading" then
			return state
		end
		task.wait(0.05)
	until os.clock() > deadline
	error("Timed out waiting for " .. status .. " " .. tostring(layout))
end

local function extent(part: BasePart)
	local size = part.Size / 2
	local low, high = math.huge, -math.huge
	for _, x in { -size.X, size.X } do
		for _, y in { -size.Y, size.Y } do
			for _, z in { -size.Z, size.Z } do
				local point, visible = camera:WorldToViewportPoint(part.CFrame * Vector3.new(x, y, z))
				assert(visible, part.Name .. " reaches outside the viewport")
				low, high = math.min(low, point.Y), math.max(high, point.Y)
			end
		end
	end
	return low, high
end
local function measure(scene: Instance, rider: Instance, avatar: string)
	local line = scene.Cues.Judgment
	local farZ = 0
	local edge, top = -math.huge, math.huge
	for _, part in scene.Cues:GetDescendants() do
		if part:IsA("BasePart") then
			local _, bottom = extent(part)
			if part.Name == "Receiver" then
				edge = math.max(edge, bottom)
			elseif part.Name == "Diamond" or part.Name == "Direction" then
				farZ = math.min(farZ, line.CFrame:PointToObjectSpace(part.Position).Z)
			end
		end
	end
	for _, model in { rider, scene.Partner } do
		for _, part in model:GetDescendants() do
			if part:IsA("BasePart") and part.Transparency < 1 then
				local y = extent(part)
				top = math.min(top, y)
			end
		end
	end
	assert(edge > 0 and top < math.huge and top > edge, "A rider overlaps the judgment markers")
	local ears, earTop = 0, math.huge
	for _, part in scene.Cart:GetDescendants() do
		if part.Name == "Ear" and part:IsA("BasePart") then
			ears += 1
			local y = extent(part)
			earTop = math.min(earTop, y)
		end
	end
	assert(ears == 2 and earTop > edge, "Both cart ears must be visible below the judgment markers")

	-- The chart footprint is the trapezoid on the judgment plane, ending at
	-- the farthest note's depth. Exclude the track behind the line and empty horizon.
	local function span(z: number)
		local half = line.Size.X / 2
		local left = camera:WorldToViewportPoint(line.CFrame * Vector3.new(-half, 0, z))
		local right = camera:WorldToViewportPoint(line.CFrame * Vector3.new(half, 0, z))
		return right.X - left.X, left.Y
	end
	local width, nearY = span(0)
	local farWidth, farY = span(farZ)
	local depth = nearY - farY
	assert(depth > 0 and width > farWidth and farWidth > 0, "Expected a visible chart receding into the distance")
	-- ViewportSize excludes phone cutouts. Ratios use the full captured frame.
	local probe = Instance.new("ScreenGui")
	probe.ScreenInsets = Enum.ScreenInsets.None
	probe.Enabled = false
	probe.Parent = gui
	local screen = probe.AbsoluteSize
	probe:Destroy()
	local area = (width + farWidth) * depth / 2
	return {
		avatar = avatar,
		viewport = tostring(camera.ViewportSize),
		screen = tostring(screen),
		sideBySidePx = math.floor(top) - math.ceil(edge),
		earGapPx = math.floor(earTop) - math.ceil(edge),
		judgmentWidthPct = math.round(1000 * width / screen.X) / 10,
		chartDepthPct = math.round(1000 * depth / screen.Y) / 10,
		chartAreaPct = math.round(1000 * area / (screen.X * screen.Y)) / 10,
	}
end

local function verify()
	press("PreviewG2")
	local start = waitFor("Preview", "SideBySide")
	assert(start.mode == "G-2" and start.song == 52.2, "Expected bar 33 before beat four")
	local scene = workspace.G2Preview
	local rider = scene:FindFirstChild("Rider") or scene.StandIn
	local cues = scene.Cues
	local position, line = camera.CFrame, cues.Judgment.CFrame
	assert(
		course and not course.Parent and not gui:FindFirstChild("RhythmTrial"),
		"Regular course or song still visible"
	)
	local left, right = rider:GetPivot().Position, scene.Partner:GetPivot().Position
	assert(left.X < line.X and right.X > line.X and math.abs(left.Z - right.Z) < 0.01, "Expected side-by-side seats")
	assert(not bridge:Invoke("dispatch", "PreviewG2", true), "Repeated preview action accepted")
	Run.Heartbeat:Wait()
	assert(camera.CFrame == position and cues.Judgment.CFrame == line, "Preview moved the camera or cues")
	assert(rider.Parent == scene and rider:GetPivot().Position == left, "Preview moved the rider")
	return measure(scene, rider, start.avatar)
end
local ok, result = pcall(verify)
if bridge:Invoke("observe").states.rhythm.status == "Preview" then
	press("StopRhythm")
	waitFor("Idle", nil)
end
assert(ok, tostring(result))
assert(course and course.Parent == workspace and not workspace:FindFirstChild("G2Preview"), "Restore course")
assert(not gui:FindFirstChild("G2Framing") and gui.TandemRailsHud.Enabled, "Restore menu")
assert(camera.FieldOfView == fov and #camera:GetChildren() == effects, "Restore camera")
assert(StarterGui:GetCoreGuiEnabled(Enum.CoreGuiType.Chat) == chat, "Restore chat")
for i, value in light() do
	assert(value == original[i], "Restore lighting property " .. i)
end
return game:GetService("HttpService"):JSONEncode(result)
