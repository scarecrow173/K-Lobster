--!strict
local storage = game:GetService("ReplicatedStorage")
local Spring = require(storage.Packages.FractalitySpring)
local Action = require(storage.Shared.RhythmActionRound)
local Motion = require(storage.Shared.RhythmMotion)
local Cart = require(script.Parent.Cart)
local Layout = require(script.Parent.Layout)
local parts = require(script.Parent.Parts)
local cf, angles, v = CFrame.new, CFrame.Angles, Vector3.new
local tint = Color3.fromHex

local function pulse(beat: number, at: number, width: number)
	return math.clamp(1 - (beat - at) / width, 0, 1)
end

return function(
	round: Action.Round,
	scene: Folder,
	coaches: { Cart.Coach },
	riders: { Model },
	layout: Layout.CrossSection
)
	local seats = {}
	for side, rider in riders do
		seats[side] = coaches[if round.split then side else 1].origin:ToObjectSpace(rider:GetPivot())
	end
	local chassis = {}
	for i, coach in coaches do
		local shadow =
			parts(scene, coach.origin).oval("Shadow", cf(), v(if round.split then 6.3 else 9, 0.11, 7.4), "392539")
		shadow.CastShadow = false
		local painted = coach.paint
		chassis[i] = {
			bob = Spring.new(0.64, 4.5, 0, 0),
			bank = Spring.new(0.8, 4.8, 0, 0),
			velvet = tint(if painted then painted.velvet else "ed9474"),
			shadow = shadow,
		}
	end
	local last: number? = nil
	return function(t: number, beat: number, motion: Motion.State, distance: number, reduced: boolean)
		local dt = if last then math.clamp(t - last, 0, 0.12) else 0
		last = t
		local scale = if reduced then 0.17 else 1
		for i, coach in coaches do
			local c, ch = round.cars[i], chassis[i]
			local x = round.across(c, beat)
			local y = round.above(c, beat)
			local slip = (x - round.across(c, beat - 0.04)) / 0.04
			local rise = (round.above(c, beat + 0.015) - y) / 0.015
			local hurt = pulse(beat, c.bump, 0.78)
			local flash = pulse(beat, c.reward, 0.58)
			local press = if c.load then math.clamp((beat - c.load) * 2, 0, 1) else 0
			local stamp = pulse(beat, c.stamp, 0.58)
			local squat = math.max(press, stamp, if c.brace then 0.7 else 0)
			local slam = pulse(beat, c.land, 0.42) * (if c.cushioned then 0.22 else 1)
			local takeoff = pulse(beat, c.lift, 0.8)
			ch.bob:setGoal(0.18 * motion.airtime - 0.27 * motion.compression - 0.53 * slam - 0.43 * squat)
			ch.bank:setGoal(-motion.turn * 0.11 - 0.056 * slip + 0.12 * hurt)
			local bob, roll = ch.bob:step(dt), ch.bank:step(dt) * scale
			local pitch = math.clamp(rise * 0.018, -0.22, 0.22)
			local axis = coach.origin * cf(x * layout.laneX, y, 0)
			local wheels = axis * angles(scale * pitch * math.min(1, y), -scale * slip * 0.028, 0)
			ch.shadow.CFrame = coach.origin * cf(x * layout.laneX, 0.22, 0)
			ch.shadow.Transparency = 0.38 + y * 0.045
			local spin = if reduced then 0 else (-distance / coach.radius) % (2 * math.pi)
			for _, wheel in coach.wheels do
				wheel.model:PivotTo(wheels * wheel.pivot * angles(spin, 0, 0))
			end
			local pose = wheels * cf(0, bob, 0) * angles(scale * (0.13 * motion.pitch + 0.16 * hurt), 0, roll)
			coach.body:PivotTo(pose)
			local flap = scale * (0.24 * takeoff + 0.16 * slam + 0.11 * motion.surge)
			coach.tail.model:PivotTo(pose * coach.tail.pivot * angles(flap - pitch, -2.8 * roll, 0))
			for sign, ear in coach.ears do
				local glow = math.max(squat, takeoff, flash, hurt)
				local light = if hurt > 0 then tint("ff4355") elseif press > 0 then tint("54ffeb") else tint("ffdf58")
				ear.model:PivotTo(pose * ear.pivot * angles(flap, 0, -sign * (0.17 * squat + flap)))
				ear.rim.Color = tint("ffcb88"):Lerp(light, glow)
				ear.velvet.Color = ch.velvet:Lerp(light, glow * 0.8)
				ear.light.Brightness = 1.6 + 2.2 * glow
			end
			for side, rider in riders do
				if not round.split or side == i then
					local brace = if round.split or side == 2 then squat else 0
					local lean = if side == 1 then roll else roll * 0.35
					rider:PivotTo(
						pose
							* cf(0, 0.27 * takeoff - 0.12 * brace, 0)
							* seats[side]
							* angles(scale * (0.05 * motion.acceleration / 43 - 0.15 * brace), 0, lean)
					)
				end
			end
		end
	end
end
