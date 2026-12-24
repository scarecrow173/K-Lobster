--!strict
-- Studio-only composition study. It never starts a song, a clock, or an input journal.
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local StarterGui = game:GetService("StarterGui")
local Rhythm = require(game:GetService("ReplicatedStorage").Shared.Rhythm)
local rails = require(script.Rails)
local workbench = require(script.Workbench)
local cart = require(script.Cart)
local riders = require(script.Riders)
local overlay = require(script.Overlay)
local song = Rhythm.time(33, 5)
local origin = CFrame.new(0, 320, 0)

return function(port: any, course: Folder, camera: Camera, dispatch: (string) -> ())
	local original = course.Parent
	local position, focus, fov = camera.CFrame, camera.Focus, camera.FieldOfView
	local clock, brightness = Lighting.ClockTime, Lighting.Brightness
	local ambient, outdoor = Lighting.Ambient, Lighting.OutdoorAmbient
	local shadows, exposure, sunlight = Lighting.GlobalShadows, Lighting.ExposureCompensation, Lighting.ColorShift_Top
	local diffuse, specular = Lighting.EnvironmentDiffuseScale, Lighting.EnvironmentSpecularScale
	local chat = StarterGui:GetCoreGuiEnabled(Enum.CoreGuiType.Chat)
	local scene = Instance.new("Folder")
	local gui = Instance.new("ScreenGui")
	local bloom = Instance.new("BloomEffect")
	local lens = Instance.new("DepthOfFieldEffect")
	local grade = Instance.new("ColorCorrectionEffect")
	local resize: RBXScriptConnection? = nil
	port.close = function()
		if resize then
			resize:Disconnect()
		end
		bloom:Destroy()
		lens:Destroy()
		grade:Destroy()
		gui:Destroy()
		scene:Destroy()
		Lighting.ClockTime, Lighting.Brightness = clock, brightness
		Lighting.Ambient, Lighting.OutdoorAmbient = ambient, outdoor
		Lighting.GlobalShadows, Lighting.ExposureCompensation, Lighting.ColorShift_Top = shadows, exposure, sunlight
		Lighting.EnvironmentDiffuseScale, Lighting.EnvironmentSpecularScale = diffuse, specular
		camera.CFrame, camera.Focus, camera.FieldOfView = position, focus, fov
		course.Parent = original
		StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.Chat, chat)
		port.close, port.view = nil, nil
	end

	scene.Name = "G2Preview"
	workbench(scene, origin)
	local fit = rails(scene, origin, song)
	local layout = port.layout
	local arrange, leading = cart(scene, origin)
	local front, rear = arrange(layout)
	course.Parent = nil
	scene.Parent = workspace
	StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.Chat, false)
	Lighting.ClockTime, Lighting.Brightness = 15.75, 2.04
	Lighting.Ambient, Lighting.OutdoorAmbient = Color3.fromHex("786678"), Color3.fromHex("c9b2a7")
	Lighting.GlobalShadows, Lighting.ExposureCompensation, Lighting.ColorShift_Top =
		true, -0.29, Color3.fromRGB(68, 36, 6)
	Lighting.EnvironmentDiffuseScale, Lighting.EnvironmentSpecularScale = 0.18, 0.38
	bloom.Intensity, bloom.Size, bloom.Threshold = 0.2, 17, 1.7
	bloom.Parent = camera
	lens.NearIntensity, lens.FarIntensity = 0, 0.19
	lens.FocusDistance, lens.InFocusRadius = 55, 68
	lens.Parent = camera
	grade.Saturation, grade.Contrast, grade.TintColor = 0.1, 0.06, Color3.fromHex("fff4e2")
	grade.Parent = camera
	local eye = origin * Vector3.new(0, 17.25, 22.5)
	camera.CFrame = CFrame.lookAt(eye, eye + Vector3.new(0, -0.35, -1))
	camera.Focus = origin * CFrame.new(0, 0, -20)
	local function frame()
		local size = camera.ViewportSize
		local aspect = size.X / math.max(size.Y, 1)
		camera.FieldOfView = math.deg(2 * math.atan(math.tan(math.rad(23)) * math.max(1, 1.1 / aspect)))
	end
	resize = camera:GetPropertyChangedSignal("ViewportSize"):Connect(frame)
	frame()
	gui.Name = "G2Framing"
	gui.ScreenInsets = Enum.ScreenInsets.DeviceSafeInsets
	gui.DisplayOrder = 100
	gui.ResetOnSpawn = false
	gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	local update = overlay(gui, song, dispatch)
	local avatar = "Loading"
	update(layout, avatar)
	local move = riders(scene, front, rear, function()
		return Players:CreateHumanoidModelFromUserIdAsync(Players.LocalPlayer.UserId)
	end, function(kind, rider, seat)
		-- Use one framing for both arrangements, even if the player switched during loading.
		fit(eye, rider, leading.Position - seat.Position)
		avatar = kind
		update(layout, avatar)
	end)
	port.view = function()
		return { status = "Preview", mode = "G-2", layout = layout, song = song, avatar = avatar }
	end
	while not port.cancel do
		if layout ~= port.layout then
			layout = port.layout
			move(arrange(layout))
			update(layout, avatar)
		end
		RunService.RenderStepped:Wait()
	end
end
