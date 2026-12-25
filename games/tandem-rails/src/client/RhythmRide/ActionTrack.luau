--!strict
local shared = game:GetService("ReplicatedStorage").Shared
local Map = require(shared.RhythmActionCourse)
local Action = require(shared.RhythmActionRound)
local Layout = require(script.Parent.Layout)
local props = require(script.Parent.ActionProps)
local cf, rot = CFrame.new, CFrame.Angles
local function ease(u: number)
	local t = math.clamp(u, 0, 1)
	return t * t * (3 - 2 * t)
end

type Piece = { id: string, last: number, body: Model, cheese: Model?, active: boolean }
return function(scene: Folder, round: Action.Round, layout: Layout.CrossSection, at: (number) -> CFrame)
	local root = Instance.new("Folder")
	root.Name = "Playfield"
	root.Parent = scene
	-- Reserve once per shape and overlapping visibility window. Park out of
	-- sight but keep scene ownership so cancelling also destroys unused props.
	local parked = cf(0, -3000, 0)
	local pool: { Piece } = {}
	local slots: { Piece } = {}
	local lane = layout.laneX
	for i, s in round.course do
		local sign = if layout.split then (if s.side == 1 then -1 else 1) else s.lane
		local key = if s.kind == "rocker" or s.kind == "arch" then s.kind .. sign else s.kind
		local picked
		for _, item in pool do
			if item.id == key and item.last + Map.sight + 2 < s.beat then
				picked = item
				break
			end
		end
		if not picked then
			local body, cheese = props(root, s.kind, sign, layout.split, lane)
			body:PivotTo(parked)
			if cheese then
				cheese:PivotTo(parked)
			end
			picked = { id = key, last = s.beat, body = body, cheese = cheese, active = false }
			table.insert(pool, picked)
		end
		picked.last = s.beat
		slots[i] = picked
	end
	local function draw(beat: number, reduced: boolean)
		for _, p in pool do
			p.active = false
		end
		for index, s in round.course do
			local d = s.beat - beat
			if d > Map.sight then
				break
			end
			if d < -1.25 then
				continue
			end
			local p = slots[index]
			local sign = if layout.split then (if s.side == 1 then -1 else 1) else s.lane
			local kind = s.kind
			local plane = at(d)
			local x = if layout.split then sign * lane else s.lane * lane
			local pos = if layout.split then Layout.bed(plane, x) else plane * cf(x, 0, 0)
			local rise = 1 - ease(Map.sight - d)
			local hit = s.outcome == "bump"
			local after = math.max(-d, 0)
			if kind == "rocker" then
				local tip = if s.launched then -0.23 elseif s.armed then 0 else 0.095
				pos = Layout.crossbar(at(d - 0.39)) * rot(0, 0, sign * tip)
			elseif kind == "ramp" then
				pos = at(d - 0.45) * cf(x, 0, 0) * rot(if s.launched then 0.24 else 0, 0, 0)
			elseif kind == "arch" then
				-- Slide the lintel out of the camera ray once the axle passes.
				pos = plane * cf(0, -14 * ease(after / 0.7), 0)
			elseif kind == "paw" then
				local swipe = ease((d - 1.15) / 2)
				local out = if sign == 0 then 1 else sign
				pos *= cf(out * 15 * swipe, 4.7 * swipe, 0) * rot(0, 0, 0.32 * swipe * out)
			elseif kind == "crate" then
				pos = plane * cf(sign * 5.65, 0, 0)
			end
			if hit then
				local punch = ease(after / 0.55)
				pos *= cf(0, -4 * punch, -3 * punch) * rot(-punch, 0, punch * 0.42)
			end
			p.body:PivotTo(pos * cf(0, -12 * rise, 0))
			if p.cheese then
				-- Leaving a prize on the scrolling track brings it between the
				-- camera and the driver. Lift it away from the axle instead.
				local taken = s.outcome == "cheese"
				local fade = ease(after / (if taken then 0.52 else 0.22))
				if fade == 1 then
					p.cheese:PivotTo(parked)
				else
					local base = if d > 0 then plane else at(0)
					local center = if kind == "vault" then Layout.bed(base, x) else base * cf(-x, 0, 0)
					-- Move the prize above the ears just before the car reaches it.
					local near = ease(1 - d / 0.94)
					local height = (if kind == "vault" then 12 else 10.2) - 18 * rise + 4.75 * near
					local lift = if taken and not reduced then 10 * fade else 0
					local yaw = if reduced then 0 else 1.85 * beat + 3 * fade
					local size = (1 - 0.54 * near) * (1 - 0.95 * fade)
					if math.abs(p.cheese:GetScale() - size) > 0.001 then
						p.cheese:ScaleTo(size)
					end
					p.cheese:PivotTo(center * cf(0, height + lift, 0) * rot(0.19, yaw, 0.18))
				end
			end
			p.active = true
		end
		for _, p in pool do
			if not p.active and p.body:GetPivot().Y > -2000 then
				p.body:PivotTo(parked)
				if p.cheese then
					p.cheese:PivotTo(parked)
				end
			end
		end
	end
	return draw
end
