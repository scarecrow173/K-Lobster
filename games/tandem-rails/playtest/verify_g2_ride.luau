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
assert(first.tandem.status == "Choosing" and first.rhythm.status == "Idle", "Return to course menu first")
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
	assert(course.Parent == workspace and not workspace:FindFirstChild("G2Ride"), "Course did not return")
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

local function ready()
	local hud = gui.RhythmTrial
	local cards = { hud.Guide, hud.Track, hud.Score, hud.Front, hud.Rear, hud.Rear.StopRhythm }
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
local trial = { variant = "G-2", controllers = { Front = "human", Rear = "cpu" } }
local function press(action: string)
	assert(bridge:Invoke("dispatch", action, true), "Rejected " .. action)
	bridge:Invoke("dispatch", action, false)
end
local function verify()
	loadFailure()
	assert(endpoint:Invoke("arm", id, trial), "Could not arm")
	assert(endpoint:Invoke("cancel", id), "Cannot cancel during load")
	restored()
	assert(endpoint:Invoke("arm", id, trial), "Could not re-arm")
	waitFor(function()
		local trialHud = gui:FindFirstChild("RhythmTrial")
		return trialHud ~= nil and trialHud.Guide.Visible
	end, "pad guide")
	assert(state().rhythm.pad == 1 and not course.Parent, "Expected P1 on rails")
	assert(not bridge:Invoke("dispatch", "A1", true), "External input reached human")
	ready()
	assert(endpoint:Invoke("cancel", id), "Cannot cancel at pad wait")
	restored()
	for _, start in { "StartG2Ride", "StartG2Ride", "StartG1" } do
		press(start)
		waitFor(function()
			return state().rhythm.elapsed ~= nil
		end, "count-in")
		local ride = start == "StartG2Ride"
		assert(state().rhythm.mode == (if ride then "G-2" else "G-1"), "Unexpected song")
		assert((course.Parent == nil) == ride and (workspace:FindFirstChild("G2Ride") ~= nil) == ride, "Wrong world")
		assert(Sound:FindFirstChild("RhythmAudio") and gui:FindFirstChild("RhythmTrial"), "Missing HUD or audio")
		if ride then
			waitFor(function()
				return state().rhythm.elapsed >= 0.1
			end, "first beat")
		end
		press("StopRhythm")
		restored()
	end
	return "PASS preload failure, cancel while loading, ready layout, G-2 twice, G-1, course restoration"
end

local ok, result = pcall(verify)
if not ok and state().rhythm.status ~= "Idle" then
	if not endpoint:Invoke("cancel", id) then
		press("StopRhythm")
	end
end
assert(ok, tostring(result))
return result
