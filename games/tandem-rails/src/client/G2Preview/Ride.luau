--!strict
local RunService = game:GetService("RunService")
local shared = game:GetService("ReplicatedStorage").Shared
local R = require(shared.Rhythm)
local Chart = require(shared.RhythmChart)
local scene = require(script.Parent.Stage)
local hud = require(script.Parent.RideHud)

return function(
	gui: ScreenGui,
	controllers: { [string]: string },
	round: typeof(Chart.run("G-2", R)),
	strike: string,
	port: any,
	course: Folder,
	camera: Camera,
	dispatch: (string) -> ()
)
	gui.ScreenInsets = Enum.ScreenInsets.DeviceSafeInsets
	gui.ResetOnSpawn = false
	local owner = if controllers.Front == "human" then 1 elseif controllers.Rear == "human" then 2 else 0
	local stage = scene(port, course, camera, round.notes, owner)
	local overlay = hud(gui, controllers, round.stats, strike, dispatch)
	stage.draw(-R.countIn)
	overlay.identify(stage.avatar(), owner)
	local function loaded()
		while not port.cancel and stage.avatar() == "Loading" do
			RunService.RenderStepped:Wait()
		end
		overlay.identify(stage.avatar(), owner)
	end
	local function hit(side: number, note: Chart.Note)
		overlay.feedback[side].Text = note.result or ""
	end
	local function draw(t: number, visual: number)
		stage.draw(visual)
		overlay.draw(t)
	end
	local function finish(result: any)
		result.layout = "SideBySide"
		result.avatar = stage.avatar()
		overlay.finish(result)
	end
	return { loaded = loaded, hit = hit, draw = draw, ready = overlay.ready, finish = finish }
end
