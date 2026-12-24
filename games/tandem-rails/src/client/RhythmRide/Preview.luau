--!strict
-- A still composition study. No audio, judgment or recording.
local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local shared = game:GetService("ReplicatedStorage").Shared
local Chart = require(shared.RhythmChart)
local Rhythm = require(shared.Rhythm)
local Layout = require(script.Parent.Layout)
local stage = require(script.Parent.Stage)
local overlay = require(script.Parent.Overlay)
local song = Rhythm.time(33, 5)

return function(port: any, course: Folder, camera: Camera, dispatch: (string) -> ())
	local gui = Instance.new("ScreenGui")
	port.close = function()
		gui:Destroy()
		port.view = nil
	end
	local scene = stage(port, course, camera, Chart.make("G-2"), 1, Layout.forMode("G-2"))
	scene.draw(song)
	gui.Name = "G2Framing"
	gui.ScreenInsets = Enum.ScreenInsets.DeviceSafeInsets
	gui.DisplayOrder = 100
	gui.ResetOnSpawn = false
	gui.Parent = Players.LocalPlayer:WaitForChild("PlayerGui")
	local update = overlay(gui, song, dispatch)

	port.view = function()
		return { status = "Preview", mode = "G-2", layout = "SideBySide", song = song, avatar = scene.avatar() }
	end
	update(scene.avatar())
	while not port.cancel do
		RunService.RenderStepped:Wait()
		if scene.avatar() ~= "Loading" then
			update(scene.avatar())
			break
		end
	end
	while not port.cancel do
		RunService.RenderStepped:Wait()
	end
end
