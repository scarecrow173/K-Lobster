--!strict
local guiService = game:GetService("GuiService")
local run = game:GetService("RunService")
local shared = game:GetService("ReplicatedStorage").Shared
local Action = require(shared.RhythmActionRound)
local Rhythm = require(shared.Rhythm)
local Layout = require(script.Parent.Layout)
local scene = require(script.Parent.Stage)
local handling = require(script.Parent.ActionHandling)
local track = require(script.Parent.ActionTrack)
local hud = require(script.Parent.ActionHud)

return function(
	gui: ScreenGui,
	controllers: { [string]: string },
	round: Action.Round,
	key: string,
	port: any,
	course: Folder,
	camera: Camera,
	dispatch: (string) -> ()
)
	gui.ScreenInsets = Enum.ScreenInsets.DeviceSafeInsets
	gui.ResetOnSpawn = false
	local seat = port.readyPad
		or (if controllers.Front == "human" then 1 elseif controllers.Rear == "human" then 2 else 0)
	local layout = Layout.forMode(round.mode)
	local stage = scene(port, course, camera, {}, seat, layout, round.clock)
	local obstacles = track(stage.scene, round, layout, stage.at)
	local overlay = hud(gui, round, controllers, key, dispatch, port.firstSide)
	local move
	local latest, burstAt = 0, nil
	stage.draw(-Rhythm.countIn)
	local function loaded()
		while not port.cancel and stage.avatar() == "Loading" do
			run.RenderStepped:Wait()
		end
		if not port.cancel then
			move = handling(round, stage.scene, stage.coaches, stage.occupants, layout)
		end
	end
	local function draw(t: number, visual: number)
		if round.stats.burst > latest then
			latest, burstAt = round.stats.burst, t
		end
		local motion, distance = stage.draw(visual, burstAt)
		local beat = round.clock.at(visual)
		local reduced = guiService.ReducedMotionEnabled
		obstacles(beat, reduced)
		move(t, beat, motion, distance, reduced)
		if not reduced then
			local recoil = math.max(0, 1 - (t - (burstAt or -10)) / 0.67)
			stage.kitten(CFrame.Angles(-0.09 * recoil, 0, 0.1 * recoil))
		end
		overlay.draw(t, beat)
	end
	local function finish(result: any)
		result.layout, result.avatar = layout.name, stage.avatar()
		overlay.finish(result)
	end
	return { course = stage.course, loaded = loaded, draw = draw, ready = overlay.ready, finish = finish }
end
