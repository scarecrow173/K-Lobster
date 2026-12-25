--!strict
local RunService = game:GetService("RunService")
local shared = game:GetService("ReplicatedStorage").Shared
local R = require(shared.Rhythm)
local Chart = require(shared.RhythmChart)
local feedback = require(shared.RhythmFeedback)
local handling = require(script.Handling)
local resonance = require(script.Resonance)
local Layout = require(script.Layout)
local scene = require(script.Stage)
local hud = require(script.RideHud)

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
	local layout = Layout.forMode(round.mode)
	local stage = scene(port, course, camera, round.notes, owner, layout, round.clock)
	local overlay =
		hud(gui, camera, stage.line, controllers, round.stats, strike, dispatch, round.clock, stage.course, layout)
	local partnerPulse = not layout.split and workspace:GetAttribute("G2PartnerPulse") ~= false
	local state = feedback(round, stage.markers, partnerPulse)
	local cooperate = resonance(stage.scene, stage.origin, stage.kitten, layout)
	local move
	stage.draw(-R.countIn)
	overlay.identify(stage.avatar(), owner)
	local function loaded()
		while not port.cancel and stage.avatar() == "Loading" do
			RunService.RenderStepped:Wait()
		end
		if port.cancel then
			return
		end
		move = handling(stage.coaches, stage.occupants, stage.receivers)
		overlay.identify(stage.avatar(), owner)
	end
	local function draw(t: number, visual: number)
		state.step(t)
		local burstAt = if state.team.kind == "burst" then state.team.at else nil
		local motion, distance = stage.draw(visual, burstAt)
		move(t, visual, state, motion, distance)
		cooperate(t, state, if motion then motion.hang else 0)
		overlay.draw(t, state)
	end
	local function finish(result: any)
		result.layout = layout.name
		result.avatar = stage.avatar()
		if not layout.split then
			result.display.partnerPulse = partnerPulse
		end
		overlay.finish(result)
	end
	return {
		course = stage.course,
		loaded = loaded,
		control = state.control,
		hit = state.hit,
		draw = draw,
		ready = overlay.ready,
		finish = finish,
	}
end
