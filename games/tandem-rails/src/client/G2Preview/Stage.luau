--!strict
-- Shared track for preview and gameplay. The caller owns the clock and the GUI.
local GuiService = game:GetService("GuiService")
local Lighting = game:GetService("Lighting")
local Players = game:GetService("Players")
local StarterGui = game:GetService("StarterGui")
local shared = game:GetService("ReplicatedStorage").Shared
local Rhythm = require(shared.Rhythm)
local Transport = require(shared.RhythmTransport)
local Chart = require(shared.RhythmChart)
local rails = require(script.Parent.Rails)
local chase = require(script.Parent.Chase)
local workbench = require(script.Parent.Workbench)
local workshop = require(script.Parent.Workshop)
local cart = require(script.Parent.Cart)
local riders = require(script.Parent.Riders)
local origin = CFrame.new(0, 720, 0)

return function(
	port: any,
	course: Folder,
	camera: Camera,
	notes: { Chart.Note },
	seat: number,
	transport: Transport.Clock?
)
	local music = transport or Transport(nil)
	local original = course.Parent
	local position, focus, fov = camera.CFrame, camera.Focus, camera.FieldOfView
	local clock, brightness = Lighting.ClockTime, Lighting.Brightness
	local mist, clear, fog = Lighting.FogColor, Lighting.FogStart, Lighting.FogEnd
	local ambient, outdoor = Lighting.Ambient, Lighting.OutdoorAmbient
	local shadows, exposure, sunlight = Lighting.GlobalShadows, Lighting.ExposureCompensation, Lighting.ColorShift_Top
	local diffuse, specular = Lighting.EnvironmentDiffuseScale, Lighting.EnvironmentSpecularScale
	local chat = StarterGui:GetCoreGuiEnabled(Enum.CoreGuiType.Chat)
	local scene = Instance.new("Folder")
	local previous = port.close
	local rail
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
		if rail then
			rail.close()
		end
		scene:Destroy()
		Lighting.ClockTime, Lighting.Brightness = clock, brightness
		Lighting.FogColor, Lighting.FogStart, Lighting.FogEnd = mist, clear, fog
		Lighting.Ambient, Lighting.OutdoorAmbient = ambient, outdoor
		Lighting.GlobalShadows, Lighting.ExposureCompensation, Lighting.ColorShift_Top = shadows, exposure, sunlight
		Lighting.EnvironmentDiffuseScale, Lighting.EnvironmentSpecularScale = diffuse, specular
		camera.CFrame, camera.Focus, camera.FieldOfView = position, focus, fov
		course.Parent = original
		StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.Chat, chat)
		port.close = nil
		if previous then
			previous()
		end
	end

	scene.Name = if port.preview then "G2Preview" else "G2Ride"
	local scenery, kitten = (if music.track then workshop else workbench)(scene, origin)
	rail = rails(scene, origin, notes, music)
	local left, right, coach = cart(scene, origin)
	course.Parent = nil
	scene.Parent = workspace
	StarterGui:SetCoreGuiEnabled(Enum.CoreGuiType.Chat, false)
	Lighting.ClockTime, Lighting.Brightness = 15.75, 2.04
	Lighting.Ambient, Lighting.OutdoorAmbient = Color3.fromHex("786678"), Color3.fromHex("c9b2a7")
	Lighting.GlobalShadows, Lighting.ExposureCompensation, Lighting.ColorShift_Top =
		true, -0.29, Color3.fromRGB(68, 36, 6)
	Lighting.EnvironmentDiffuseScale, Lighting.EnvironmentSpecularScale = 0.18, 0.38
	if music.track then
		Lighting.FogColor, Lighting.FogStart, Lighting.FogEnd = Color3.fromHex("f4cba6"), 153, 850
	end
	bloom.Intensity, bloom.Size, bloom.Threshold = 0.2, 17, 1.7
	bloom.Parent = camera
	lens.NearIntensity, lens.FarIntensity = 0, 0.19
	lens.FocusDistance, lens.InFocusRadius = 55, 68
	lens.Parent = camera
	grade.Saturation, grade.Contrast, grade.TintColor = 0.1, 0.06, Color3.fromHex("fff4e2")
	grade.Parent = camera
	-- Pull back as the lens narrows so the chart gains depth without cropping the cart.
	local eye = origin * Vector3.new(0, 18.5, 24)
	camera.CFrame = CFrame.lookAt(eye, eye + Vector3.new(0, -0.37, -1))
	camera.Focus = origin * CFrame.new(0, 0, -20)
	local function frame()
		local size = camera.ViewportSize
		local aspect = size.X / math.max(size.Y, 1)
		if rail.ride then
			camera.CFrame, camera.FieldOfView, camera.Focus =
				chase(origin, rail.ride, aspect, GuiService.ReducedMotionEnabled)
		else
			camera.FieldOfView = math.deg(2 * math.atan(math.tan(math.rad(22)) * math.max(1, 1.1 / aspect)))
		end
	end
	resize = camera:GetPropertyChangedSignal("ViewportSize"):Connect(frame)
	frame()
	local avatar = "Loading"
	local occupants = riders(scene, left, right, seat, function()
		return Players:CreateHumanoidModelFromUserIdAsync(Players.LocalPlayer.UserId)
	end, function(kind, rider)
		rail.fit(eye, rider, if port.preview then 0 else 0.012)
		avatar = kind
	end)
	local warm = grade.TintColor
	local sky = Color3.fromHex("e2f2ff")
	local dawn = Color3.fromHex("ffeddb")
	local function draw(song: number, burstAt: number?)
		local distance = if port.preview
			then 0
			else rail.course.distance(math.clamp(song, -Rhythm.countIn, music.duration)) - rail.course.distance(
				-Rhythm.countIn
			)
		local reduced = GuiService.ReducedMotionEnabled
		local pitch = rail.draw(song, distance, reduced, burstAt)
		if rail.ride then
			frame()
			scenery(rail.ride.motion, rail.at, reduced)
		elseif not reduced then
			scenery(distance)
		end
		if music.track then
			local section = music.section(song)
			local tint = if section.key == "E" then sky elseif section.key == "F" then dawn else warm
			local previousSection = music.section(section.seconds - 0.01)
			local previousTint = if previousSection.key == "E"
				then sky
				elseif previousSection.key == "F" then dawn
				else warm
			grade.TintColor = previousTint:Lerp(tint, math.clamp((song - section.seconds) / 0.65, 0, 1))
		end
		return pitch, if rail.ride and not reduced then rail.ride.motion.turn else 0
	end
	return {
		scene = scene,
		course = rail.course,
		origin = origin,
		kitten = kitten,
		coach = coach,
		occupants = occupants,
		line = rail.line,
		receivers = rail.receivers,
		markers = rail.markers,
		avatar = function()
			return avatar
		end,
		draw = draw,
	}
end
