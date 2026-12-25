--!strict
-- Run from the Studio Play client at the course menu. This does not send any pad input.
local Run = game:GetService("RunService")
local Sound = game:GetService("SoundService")
local Storage = game:GetService("ReplicatedStorage")
local StarterGui = game:GetService("StarterGui")
local Lighting = game:GetService("Lighting")
local player = game:GetService("Players").LocalPlayer
assert(Run:IsStudio() and Run:IsClient(), "Use Studio Play / Client")
local bridge = Storage:WaitForChild("__K_LOBSTER_AGENT", 5) :: BindableFunction
local endpoint = Storage:WaitForChild("RhythmSession", 5) :: BindableFunction
local gui = player.PlayerGui
local camera = assert(workspace.CurrentCamera, "Missing camera")
local course = assert(workspace:FindFirstChild("TandemRailsLocalWorld"), "Return to course menu")
local function state()
	return bridge:Invoke("observe").states
end
local first = state()
assert(
	first.tandem.status == "Choosing" and first.rhythm.status == "Idle" and first.rhythm.selectedRoute == "standard",
	"Return to course menu and choose the standard route first"
)
local effects, fov = #camera:GetChildren(), camera.FieldOfView
local chat = StarterGui:GetCoreGuiEnabled(Enum.CoreGuiType.Chat)
local light, clock = Lighting.Brightness, Lighting.ClockTime
local function waitFor(condition: () -> boolean, label: string)
	local untilTime = os.clock() + 15
	repeat
		Run.Heartbeat:Wait()
		if condition() then
			return
		end
	until os.clock() > untilTime
	error("Timed out waiting for " .. label)
end
local function restored()
	waitFor(function()
		return state().rhythm.status == "Idle"
	end, "idle")
	assert(
		course.Parent == workspace
			and not workspace:FindFirstChild("G2Ride")
			and not workspace:FindFirstChild("G1Ride")
			and not workspace:FindFirstChild("G1XRide")
			and not workspace:FindFirstChild("G2XRide"),
		"Course did not return"
	)
	assert(gui.TandemRailsHud.Enabled and not gui:FindFirstChild("RhythmTrial"), "HUD left behind")
	assert(not Sound:FindFirstChild("RhythmAudio"), "Audio left behind")
	assert(#camera:GetChildren() == effects and camera.FieldOfView == fov, "Camera did not return")
	assert(Lighting.Brightness == light and Lighting.ClockTime == clock, "Lighting changed")
	assert(StarterGui:GetCoreGuiEnabled(Enum.CoreGuiType.Chat) == chat, "Chat changed")
	assert(state().tandem.status == "Choosing", "Lost menu")
end

-- Clone only module scripts. Exercise the real load failure and teardown in isolation:
-- the ready bank, camera and running script used by the next trial remain untouched.
local function loadFailure()
	local modules = Instance.new("Folder")
	for _, child in player.PlayerScripts.TandemRailsClient:GetChildren() do
		if child:IsA("ModuleScript") then
			child:Clone().Parent = modules
		end
	end
	local sandbox = Instance.new("Folder")
	local lens = Instance.new("Camera")
	lens.FieldOfView = 64
	sandbox.Parent = modules
	local port: any = { presentation = "3d" }
	local ok, message = pcall(function()
		local audio = require(modules.RhythmAudio)
		audio.probe = {}
		local run = require(modules.RhythmTrial)
		run({ variant = "G-2", controllers = { Front = "cpu", Rear = "cpu" } }, port, sandbox, lens, function() end)
	end)
	local staged = workspace:FindFirstChild("G2Ride") and sandbox.Parent == nil
	if port.close then
		port.close()
	end
	local cleaned = lens.FieldOfView == 64 and sandbox.Parent == modules and not port.close
	lens:Destroy()
	modules:Destroy()
	assert(
		not ok and string.find(tostring(message), "empty rhythm bank", 1, true),
		"Expected preload failure, got " .. tostring(message)
	)
	assert(staged and cleaned, "Failed to restore the staged trial")
	restored()
end

local function checkPanels(cards: { GuiObject })
	for i, card in cards do
		if not card.Visible then
			continue
		end
		local a, b = card.AbsolutePosition, card.AbsolutePosition + card.AbsoluteSize
		for j = 1, i - 1 do
			local other = cards[j]
			local c, d = other.AbsolutePosition, other.AbsolutePosition + other.AbsoluteSize
			assert(
				not other.Visible or a.X >= d.X or a.Y >= d.Y or b.X <= c.X or b.Y <= c.Y,
				card.Name .. " overlaps " .. other.Name
			)
		end
		for _, label in card:GetChildren() do
			if label:IsA("TextLabel") and label.Visible then
				assert(label.TextFits, "Clipped text " .. label.Text)
			end
		end
	end
end

local id = "verify-ride"
local trial = { variant = "G-2", song = "g2", controllers = { Front = "human", Rear = "cpu" } }
local function press(action: string)
	assert(bridge:Invoke("dispatch", action, true), "Rejected " .. action)
	bridge:Invoke("dispatch", action, false)
end
-- The first four notes alternate seats. Replay the same offsets in both
-- variants; the expected contact position changes but the grades must agree.
local function grades(split: boolean)
	local run = {
		variant = if split then "G-1" else "G-2",
		song = if split then "g1" else "g2",
		controllers = { Front = "recorded", Rear = "recorded" },
		recording = {
			{ seat = "Front", at = 3.20, action = if split then "ADown" else "LDown" },
			{ seat = "Front", at = 3.28, action = if split then "AUp" else "LUp" },
			{ seat = "Rear", at = 3.65, action = "ADown" },
			{ seat = "Rear", at = 3.71, action = "AUp" },
			{ seat = "Front", at = 4.08, action = if split then "ADown" else "RDown" },
			{ seat = "Front", at = 4.20, action = if split then "AUp" else "RUp" },
		},
	}
	assert(endpoint:Invoke("start", id, run), "Cannot start grade check")
	local colors: { [Color3]: boolean } = {}
	local function check(at: number, role: string, expected: string, lane: number)
		waitFor(function()
			local t = state().rhythm.elapsed
			return t ~= nil and t >= at
		end, expected)
		local hud = gui.RhythmTrial
		local word = hud[role .. "Grade"] :: TextLabel
		assert(word.Visible and word.Text == expected and word.TextFits and word.TextTransparency < 0.5, expected)
		assert(not colors[word.TextColor3], "Duplicate grade color for " .. expected)
		colors[word.TextColor3] = true
		local scene = if split then workspace.G1Ride else workspace.G2Ride
		local line = camera:WorldToViewportPoint(scene.Cues.Judgment.Position)
		local top = word.AbsolutePosition - hud.AbsolutePosition
		local bottom = top + word.AbsoluteSize
		assert(top.Y > line.Y and bottom.Y <= hud.AbsoluteSize.Y, expected .. " should sit below the line")
		assert(top.X >= 0 and bottom.X <= hud.AbsoluteSize.X, expected .. " off screen")
		if lane == 0 then
			assert(math.abs((top.X + bottom.X) / 2 - line.X) < 2, expected .. " off center")
		else
			assert(if lane < 0 then bottom.X < line.X else top.X > line.X, expected .. " on wrong lane")
		end
	end
	check(0.08, "Front", "PERFECT", -1)
	check(0.54, "Rear", "GREAT", if split then 1 else 0)
	check(0.96, "Front", "GOOD", if split then -1 else 1)
	check(1.39, "Rear", "MISS", if split then 1 else 0)
	assert(not gui.RhythmTrial.FrontGrade.Visible, "Stale P1 grade")
	assert(endpoint:Invoke("cancel", id), "Cannot cancel grade check")
	restored()
end

local function actionRide(split: boolean)
	local mode = if split then "G-1X" else "G-2X"
	local action = if split then "StartG1X" else "StartG2X"
	local folder = if split then "G1XRide" else "G2XRide"
	local armed = {
		variant = mode,
		controllers = if split then { Front = "human", Rear = "cpu" } else { Front = "cpu", Rear = "human" },
	}
	assert(endpoint:Invoke("arm", id, armed), "Cannot arm " .. mode)
	waitFor(function()
		local hud = gui:FindFirstChild("RhythmTrial")
		local card = hud and hud:FindFirstChild("Instructions")
		if card then
			for _, label in card:GetChildren() do
				if label:IsA("TextLabel") and label.Text:find("出発", 1, true) then
					return true
				end
			end
		end
		return false
	end, mode .. " instructions")
	assert(state().rhythm.pad == (if split then 1 else 2), "Wrong action seat")
	local hud = gui.RhythmTrial
	checkPanels({ hud.Instructions, hud.Course, hud.Pair, hud.Back })
	assert(not bridge:Invoke("dispatch", if split then "A1" else "A2", true), "Agent reached a human seat")
	assert(endpoint:Invoke("cancel", id), "Cannot cancel action ride")
	restored()

	press(action)
	waitFor(function()
		local now = state().rhythm.elapsed
		return now ~= nil and now >= 0.12
	end, mode .. " scenery")
	local frame = state().rhythm
	assert(frame.mode == mode and frame.song == (if split then "g1" else "g2"), "Wrong music program")
	assert(#frame.cars == (if split then 2 else 1) and frame.obstacles[1], "No visible obstacle")
	local scene = assert(workspace:FindFirstChild(folder))
	local field = assert(scene:FindFirstChild("Playfield"))
	assert(
		not scene:FindFirstChild("Cues") and not gui.RhythmTrial:FindFirstChild("FrontGrade"),
		"Chart in action view"
	)
	local prop = assert(field:FindFirstChild(frame.obstacles[1].kind)) :: Model
	assert(prop:GetPivot().Position.Y > 0, "First obstacle still parked")
	hud = gui.RhythmTrial
	checkPanels({ hud.Course, hud.Collection, hud.Coach, hud.Pair, hud.Back })
	press("StopRhythm")
	restored()
end

local function verify()
	loadFailure()
	assert(endpoint:Invoke("arm", id, trial), "Could not arm")
	assert(endpoint:Invoke("cancel", id), "Cannot cancel during load")
	restored()
	for _, option in { { "G-2", "g2", "G2Ride" }, { "G-1", "g1", "G1Ride" } } do
		trial.variant, trial.song = option[1], option[2]
		assert(endpoint:Invoke("arm", id, trial), "Could not re-arm")
		waitFor(function()
			local trialHud = gui:FindFirstChild("RhythmTrial")
			return trialHud ~= nil and trialHud.Guide.Visible
		end, "pad guide")
		assert(
			state().rhythm.pad == 1 and not course.Parent and workspace:FindFirstChild(option[3]),
			"Expected P1 on rails"
		)
		assert(not bridge:Invoke("dispatch", "A1", true), "External input reached human")
		local hud = gui.RhythmTrial
		checkPanels({ hud.Guide, hud.Track, hud.Score, hud.Front, hud.Rear, hud.Rear.StopRhythm })
		assert(endpoint:Invoke("cancel", id), "Cannot cancel at pad wait")
		restored()
		grades(option[1] == "G-1")
	end
	for _, start in { "StartG1Ride", "StartG2Ride", "StartG1", "StartG2" } do
		press(start)
		waitFor(function()
			return state().rhythm.elapsed ~= nil
		end, "count-in")
		local ride = start:find("Ride", 1, true) ~= nil
		local split = start:find("G1", 1, true) ~= nil
		assert(state().rhythm.mode == (if split then "G-1" else "G-2"), "Unexpected mode")
		assert(state().rhythm.song == (if ride then (if split then "g1" else "g2") else nil), "Unexpected song")
		assert(
			(course.Parent == nil) == ride
				and (workspace:FindFirstChild(if split then "G1Ride" else "G2Ride") ~= nil) == ride,
			"Wrong world"
		)
		assert(Sound:FindFirstChild("RhythmAudio") and gui:FindFirstChild("RhythmTrial"), "Missing HUD or audio")
		if ride then
			waitFor(function()
				return state().rhythm.elapsed >= 0.1
			end, "first beat")
		end
		press("StopRhythm")
		restored()
	end
	actionRide(true)
	actionRide(false)
	return "PASS preload failure, cancel, original 2D/3D rides and four grades, G-1X and G-2X guides, terrain, restoration"
end

local ok, result = pcall(verify)
if not ok and state().rhythm.status ~= "Idle" then
	if not endpoint:Invoke("cancel", id) then
		press("StopRhythm")
	end
end
assert(ok, tostring(result))
return result
